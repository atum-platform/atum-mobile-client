import AtumChat
import AtumNativeAPI
import Observation
import SafariServices
import SwiftUI
import WebKit

/// Every link tap in a chat lands here (B17, §4.2 item 6, §4.5): `LinkPolicy`
/// decides; allowed pages open in `SFSafariViewController` inside the app;
/// purchase pages show the held-link line ("Liên kết này chưa mở được trên
/// iPhone.", exported copy) instead; anything else does nothing.
@MainActor
@Observable
final class ChatLinkRouter {
    struct Page: Identifiable {
        let url: URL
        var id: String { url.absoluteString }
    }

    var presented: Page?
    var showsHeld = false
    /// A first-party company board link (desktop `parseCompanyBoardLink`) opens
    /// the company's board in Team space, never the website. Nil outside a chat.
    @ObservationIgnored var openCompanyBoard: (@MainActor (CompanyBoardLinkTarget) -> Void)?

    @ObservationIgnored private weak var routedStore: LiveConversationStore?
    @ObservationIgnored private var routedActions = ChatActions.none

    /// The row actions with link taps routed here, made once per store: a new
    /// value on every render would re-render every row that reads it from the
    /// environment. `base` is the store's actions as the screen wraps them
    /// (the reaction tick, `ChatHaptics.actions(of:)`, itself made once per
    /// store); it is used only when the store changes.
    func actions(for store: LiveConversationStore, base: ChatActions) -> ChatActions {
        if routedStore !== store {
            var actions = base
            actions.openLink = { [weak self] url in self?.open(url) }
            routedStore = store
            routedActions = actions
        }
        return routedActions
    }

    func open(_ text: String) {
        if let openCompanyBoard, let board = CompanyBoardLinkTarget.parse(text) {
            openCompanyBoard(board)
            return
        }
        // REL-B4 (fix round r19): in every room, `LinkPolicy.decision` holds
        // payment hosts and a known Atum app's commerce pages
        // (`isAppCommerceLink`: `moon.atumplatform.com/top-up` pasted into a
        // people chat is held, as in Moon's own chat).
        switch LinkPolicy.decision(for: text) {
        case let .openInApp(url):
            // In a third-party app's chat (Moon, Andy) any commerce path is
            // held too, whatever host it is on.
            if routesAppChat, LinkPolicy.appContentDecision(for: url) == .block {
                showsHeld = true
            } else {
                presented = Page(url: url)
            }
        case .hold: showsHeld = true
        case .refuse: break
        }
    }

    /// REL-B4: whether the presented page opens in `AppContentBrowser` (every
    /// navigation through `LinkPolicy.appContentDecision`) rather than
    /// `SFSafariViewController`. True for every link in a third-party app's
    /// chat and, from any room, for a page on a known Atum app origin
    /// (`LinkPolicy.isAppOriginLink`), so an allowed Moon page cannot be
    /// tapped through to Moon's checkout. Read by the chat's link cover; the
    /// name predates the second case.
    var isAppChat: Bool {
        routesAppChat || presented.map { LinkPolicy.isAppOriginLink($0.url) } == true
    }

    /// The routed chat is a third-party app's.
    private var routesAppChat: Bool { routedStore?.kind == .appBot }
}

/// A link page from a chat surface outside the chat screen (shared links):
/// a known Atum app's page opens in `AppContentBrowser`, anything else in
/// `SafariView` (REL-B4 fix round r19).
struct ChatLinkPage: View {
    let page: ChatLinkRouter.Page
    let design: LiveDesign
    let close: () -> Void

    var body: some View {
        if LinkPolicy.isAppOriginLink(page.url) {
            AppContentBrowser(url: page.url, design: design, close: close)
        } else {
            SafariView(url: page.url)
        }
    }
}

/// `SFSafariViewController` for SwiftUI: content links and app routes stay in
/// the app, never in a web view Atum controls and never in the Safari app.
struct SafariView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let configuration = SFSafariViewController.Configuration()
        configuration.entersReaderIfAvailable = false
        let controller = SFSafariViewController(url: url, configuration: configuration)
        controller.dismissButtonStyle = .close
        return controller
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

/// Pinned copy keys reused by `AppContentBrowser` (no new copy keys and no
/// anti-steering language).
private enum AppContentBrowserCopy {
    static let linkHeld = "src.matrix.mobile-copy.mobileChatCopy.linkHeld"
    static let close = "shared.matrix-app-onboarding-copy.matrixAppOnboardingCopy.close"
    /// The opaque hold's explicit return (A4-S0, unchanged).
    static let back = "desktop.common.back"
    static let browserBack = "desktop.atum.browser.back"
    static let forward = "desktop.atum.browser.forward"
    static let reload = "desktop.atum.browser.reload"
    static let more = "desktop.atum.chat.more"
    static let retry = "src.matrix.app-copy.matrixAppCopy.retry"
    static let loading = "src.matrix.app-copy.matrixAppCopy.loading"
    static let failed = AppPanelCopy.failed
}

/// Stage A4-S1I: a page the browser sheet reaches through a fresh signed
/// launch (an app panel page or its declared `default_page`). The sheet is
/// presented at once and mints the launch itself, so the person sees the
/// ground, the bar and the progress hairline before the network answers.
struct AppContentLaunch: Sendable {
    /// One declared, non-commerce page the phone can open now.
    struct Page: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
    }

    let routeID: String
    /// Every page the `⋯` menu may switch to (each through its own fresh
    /// signed launch, never a reused session).
    let pages: [Page]
    /// Identifier prefix for the minting, failure and Retry elements.
    var accessibilityPrefix = "app-content"
    /// One page's fresh signed launch URL; nil when it could not be minted.
    let mint: @MainActor (String) async -> URL?
    /// Stage A4-S2I: the current `{account, generation, app, binding}`
    /// authority, read live (nil when unavailable). A route switch reuses the
    /// visible container only while this is unchanged; it is re-read when
    /// each mint completes.
    var authority: @MainActor () -> AppContentContainerAuthority? = { nil }
    /// Account-settings slice 1 (review R1 P1-5): the app's pages were closed
    /// on this phone by a Disconnect or Withdraw. The sheet then closes itself
    /// rather than showing a Retry that can only fail.
    var withdrawn: @MainActor () -> Bool = { false }
    /// REQ-APP-PAGE-UNIFIED-LAUNCH-01: a Bot API route button's `start_param`,
    /// carried as `#atum_start_param=…` on `routeID`'s launches (first and
    /// Retry) only, never onto a `⋯` switch (`AppContentStartParamScope`).
    var startParam: String? = nil
}

/// Stage A4-S2I: the mounted `WKWebView`'s SwiftUI identity. It changes only
/// when a brand-new container is mounted, never on a route switch the live
/// container serves.
private struct AppContentWebViewKey: Hashable {
    let presentationID: UUID
    let containerGeneration: Int
}

/// Stage A4-S2I: the navigation intent the mounted container should load.
private struct AppContentWebViewIntent: Equatable {
    let intentID: Int
    let url: URL
}

@MainActor
@Observable
private final class AppContentBrowserSession {
    /// The A4-S0 enforcement policy of the live launch; nil while a cold
    /// launch is minting or once closed. During a reuse switch's mint it is
    /// still the live document's policy, so that document stays gated.
    var policy: AppContentBrowserPolicy? = nil
    /// The load lifecycle; `load.generation` is the navigation `intentID`.
    var load: AppContentLoadState
    /// Stage A4-S2I: the one visible container's identity and generation.
    var container = AppContentContainerState()
    var routeID: String? = nil
    var title: String = ""
    private var routeHistory = AppContentRouteHistory()
    var canGoBack = false
    var canGoForward = false
    var currentURL: URL? = nil

    let presentationID = UUID()
    let launch: AppContentLaunch?
    @ObservationIgnored private(set) var initialURL: URL?
    @ObservationIgnored private var allowsDirectReturn: Bool
    /// The one-time URL the current intent loads; never reloaded in place.
    @ObservationIgnored private(set) var launchURL: URL?
    @ObservationIgnored weak var webView: WKWebView?
    @ObservationIgnored weak var coordinator: AppContentWebView.Coordinator?
    /// The intent whose URL the coordinator has issued into the container.
    @ObservationIgnored var loadedIntentID: Int?
    @ObservationIgnored private var mintTask: Task<Void, Never>?
    /// The authority captured when the current mint began (compared live if
    /// authority changes before the first container is mounted, and rechecked
    /// on mint completion).
    @ObservationIgnored private var pendingMintAuthority: AppContentContainerAuthority?
    /// The opening route's `start_param`, dropped on the first `⋯` switch.
    @ObservationIgnored private var startParamScope = AppContentStartParamScope(startParam: nil)
    @ObservationIgnored private var started = false
    @ObservationIgnored private var loggedInitialHold = false
    /// Stage A4-S2I: privacy-safe timing/memory/crash/idle telemetry.
    @ObservationIgnored private var telemetry = AppContentBrowserTelemetryTracker()
    /// Injectable emission (os.Logger + `onTelemetry` callback).
    @ObservationIgnored var telemetrySink = AppContentBrowserTelemetrySink()

    init(initialURL: URL, allowsDirectReturn: Bool) {
        launch = nil
        self.initialURL = initialURL
        self.allowsDirectReturn = allowsDirectReturn
        let policy = AppContentBrowserPolicy(initialURL: initialURL, allowsDirectReturn: allowsDirectReturn)
        self.policy = policy
        load = .loading(isLaunch: true)
        launchURL = AppContentBrowserPolicy.isDirectReturnSafe(url: initialURL) ? nil : initialURL
        beginStaticIntent(policy: policy)
    }

    init(launch: AppContentLaunch) {
        self.launch = launch
        initialURL = nil
        allowsDirectReturn = false
        routeID = launch.routeID
        startParamScope = AppContentStartParamScope(startParam: launch.startParam)
        policy = nil
        load = .minting()
    }

    var isClosed: Bool { load.isClosed }
    var isDismissing: Bool { load.isDismissing }
    var isHeld: Bool { !isClosed && policy?.isHeld == true }

    /// The mounted container's identity. A route switch inside a healthy
    /// container keeps it (no teardown, no white flash); a cold launch, a
    /// reopen or a hold return is always a brand-new non-persistent
    /// `WKWebView`. Never mount a new web view while an interactive dismissal
    /// is in flight.
    var webViewKey: AppContentWebViewKey? {
        guard !isClosed, container.isMounted, let policy,
              case .active = policy.state else { return nil }
        switch load.phase {
        case .loading:
            break
        case .minting:
            // A reuse switch keeps the painted container while it mints.
            guard container.intentRung == .reuseNavigate, webView != nil else { return nil }
        case .failed, .closed:
            return nil
        }
        if isDismissing, webView == nil { return nil }
        return AppContentWebViewKey(presentationID: presentationID,
                                    containerGeneration: container.containerGeneration)
    }

    /// What the mounted container should load now (nil while minting).
    var webViewIntent: AppContentWebViewIntent? {
        guard !isClosed, load.phase == .loading, let policy,
              case .active = policy.state else { return nil }
        return AppContentWebViewIntent(intentID: load.generation, url: policy.initialURL)
    }

    /// The container is on screen: its current intent committed, or a reuse
    /// switch keeps the previous document's paint until the new one commits.
    var showsContainer: Bool { load.revealed || container.painted }

    var displayTitle: String {
        if isClosed || isHeld || load.failure != nil { return "" }
        if !title.isEmpty { return title }
        guard let launch, let routeID else { return "" }
        return launch.pages.first { $0.id == routeID }?.title ?? ""
    }

    var canOfferReload: Bool {
        resolveReload(useLiveWebView: false) != nil
    }

    private func resolveReload(useLiveWebView: Bool) -> AppContentRecovery? {
        let committedURL: URL?
        let committedInitialURL: URL?
        let liveURL: URL?
        if useLiveWebView {
            if let webView {
                let item = webView.backForwardList.currentItem
                committedURL = item?.url
                committedInitialURL = item?.initialURL
                liveURL = webView.url
            } else {
                committedURL = nil
                committedInitialURL = nil
                liveURL = nil
            }
        } else {
            committedURL = load.committedURL
            committedInitialURL = load.committedInitialURL
            liveURL = currentURL
        }
        return AppContentRecovery.reload(
            committedURL: committedURL,
            committedInitialURL: committedInitialURL,
            currentURL: liveURL,
            launchURL: launchURL,
            initialURL: initialURL,
            canRelaunch: launch != nil,
            phase: load.phase,
            isHeld: isHeld,
            hasCommittedDocument: load.revealed,
            hasProvisionalNavigation: load.hasProvisionalNavigation,
            committedRequestIsGET: load.committedRequestIsGET
        )
    }

    var retryAction: AppContentRecovery {
        AppContentRecovery.retry(canRelaunch: launch != nil, initialURL: initialURL)
    }

    /// The hold's explicit return: a fresh signed launch when the sheet can
    /// mint one, else A4-S0's fresh known-allowed static entry.
    var canReturnFromHold: Bool {
        !isClosed && (launch != nil || policy?.canReturnToInitialEntry == true)
    }

    func start() {
        guard !started, !isClosed, !isDismissing else { return }
        started = true
        if launch != nil {
            beginLaunchIntent()
        } else {
            logInitialHoldIfNeeded()
        }
    }

    func reset(for newURL: URL, allowsDirectReturn: Bool) {
        guard !isClosed, !isDismissing, launch == nil else { return }
        mintTask?.cancel()
        teardownContainer(.superseded)
        resetChrome()
        initialURL = newURL
        self.allowsDirectReturn = allowsDirectReturn
        let policy = AppContentBrowserPolicy(initialURL: newURL, allowsDirectReturn: allowsDirectReturn)
        self.policy = policy
        launchURL = AppContentBrowserPolicy.isDirectReturnSafe(url: newURL) ? nil : newURL
        load.beginLoad(isLaunch: true)
        beginStaticIntent(policy: policy)
        loggedInitialHold = false
        logInitialHoldIfNeeded()
    }

    /// A route switch (`⋯` declared page), Retry, or hold return: always a
    /// fresh signed launch (T1). The live container serves it when continuity
    /// holds (`reuseNavigate`); otherwise (and on signed route-level Back, so
    /// returning to a previously visited route starts a clean WebKit history
    /// stack with no stale duplicate URL below the history floor) it is
    /// destroyed and a brand-new one is created (`coldCreate`).
    func relaunch(routeID newRouteID: String? = nil, isRouteReturn: Bool = false) {
        guard !isClosed, !isDismissing, launch != nil else { return }
        if let newRouteID {
            startParamScope.noteRouteSwitch(from: routeID, to: newRouteID)
            routeID = newRouteID
        }
        telemetry.noteInteraction(nowMs: telemetrySink.now())
        beginLaunchIntent(isRouteReturn: isRouteReturn)
    }

    /// Starts a navigation intent for the current route.
    private func beginLaunchIntent(isRouteReturn: Bool = false) {
        guard !isClosed, !isDismissing, let launch else { return }
        guard let authority = launch.authority() else {
            mintTask?.cancel()
            mintTask = nil
            pendingMintAuthority = nil
            teardownContainer(.accountUnavailable)
            resetChrome()
            policy = nil
            launchURL = nil
            loadedIntentID = nil
            loggedInitialHold = false
            let generation = load.generation
            load.fail(.launchUnavailable, generation: generation)
            LiveFlowLog.session(.appContent, outcome: "launch_failed")
            return
        }
        let reuse = AppContentContainerState.canReuse(
            identity: container.identity,
            authority: authority,
            phase: load.phase,
            isHeld: isHeld,
            isDismissing: isDismissing,
            hasLiveView: webView != nil,
            isRouteReturn: isRouteReturn
        )
        if reuse {
            // Supersede everything the previous route had in flight; its
            // delegate callbacks, KVO and response headers now name a stale
            // intent. The painted document stays on screen, inert.
            webView?.stopLoading()
            coordinator?.raiseHistoryFloor()
            container.beginReuseIntent()
            resetIntentChrome()
            loadedIntentID = nil
            pendingMintAuthority = authority
            let intent = load.beginMint()
            emit(telemetry.beginIntent(.reuseNavigate, nowMs: telemetrySink.now(), loadsImmediately: false))
            mint(intent: intent, requestedAuthority: authority)
        } else {
            if container.isMounted {
                let mounted = container.identity?.authority
                let reason: AppContentTeardownReason = mounted == nil || mounted == authority
                    ? .superseded
                    : .revoked
                teardownContainer(reason)
            }
            container.beginColdIntent()
            resetChrome()
            policy = nil
            launchURL = nil
            loadedIntentID = nil
            loggedInitialHold = false
            pendingMintAuthority = authority
            let intent = load.beginMint()
            emit(telemetry.beginIntent(.coldCreate, nowMs: telemetrySink.now(), loadsImmediately: false))
            mint(intent: intent, requestedAuthority: authority)
        }
    }

    /// A static entry's container (no authority: never reused).
    private func beginStaticIntent(policy: AppContentBrowserPolicy) {
        container.beginColdIntent()
        if let origin = policy.allowedOrigin, !policy.isHeld {
            container.mount(AppContentContainerIdentity(authority: nil, allowedOrigin: origin))
        }
        emit(telemetry.beginIntent(.coldCreate, nowMs: telemetrySink.now(), loadsImmediately: true))
        if policy.isHeld {
            emit(telemetry.failed(.policyHold, nowMs: telemetrySink.now()))
        }
    }

    /// Interactive sheet dismissal started (swipe down). Synchronously cancels
    /// any in-flight mint; a pending launch (minting, or minted but not yet
    /// loaded into the container) destroys the container so no signed URL can
    /// be installed or loaded into a departing sheet. A canceled swipe resumes
    /// with a fresh cold launch.
    func beginDismissal() {
        guard !isClosed, !isDismissing else { return }
        mintTask?.cancel()
        mintTask = nil
        pendingMintAuthority = nil
        let pendingMint = launch != nil && load.phase == .minting
        let unloadedSignedLaunch = launch != nil && load.phase == .loading && loadedIntentID != load.generation
        if pendingMint || unloadedSignedLaunch {
            teardownContainer(.closed)
            policy = nil
            launchURL = nil
            loggedInitialHold = false
            resetChrome()
        }
        load.beginDismissal(invalidateUnmountedLoad: unloadedSignedLaunch)
    }

    /// Interactive sheet dismissal was canceled and the sheet sprang back.
    func cancelDismissal() {
        guard !isClosed, isDismissing else { return }
        let shouldRestartMint = load.cancelDismissal()
        if shouldRestartMint, launch != nil {
            started = true
            beginLaunchIntent()
        } else if !started {
            start()
        }
    }

    /// Resolves Reload against the live session and `WKWebView` at tap time,
    /// never relying on a decision captured when the menu opened.
    func reload(close: () -> Void) {
        guard !isClosed, let recovery = resolveReload(useLiveWebView: true) else { return }
        perform(recovery, close: close)
    }

    func perform(_ recovery: AppContentRecovery, close: () -> Void) {
        guard !isClosed else { return }
        switch recovery {
        case .reloadInPlace:
            // Only on a replay-safe committed GET document (`AppContentRecovery`).
            guard let webView, container.isMounted else { return }
            telemetry.noteInteraction(nowMs: telemetrySink.now())
            let reloadIntent = load.beginReload()
            container.beginReloadIntent()
            loadedIntentID = reloadIntent
            emit(telemetry.beginIntent(.reloadInPlace, nowMs: telemetrySink.now(), loadsImmediately: true))
            coordinator?.beginReload(intentID: reloadIntent, navigation: webView.reload())
        case .relaunch:
            relaunch()
        case .reopenInitial:
            reopenInitial()
        case .close:
            close()
        }
    }

    func returnFromHold() {
        guard !isClosed else { return }
        if launch != nil {
            relaunch()
        } else if policy?.canReturnToInitialEntry == true {
            resetChrome()
            if policy?.returnToInitialEntry() != nil, let policy {
                load.beginLoad(isLaunch: true)
                beginStaticIntent(policy: policy)
            }
        }
    }

    var backAction: AppContentRouteHistory.Back? {
        guard !isClosed, !isDismissing, !isHeld, webViewKey != nil,
              load.revealed, !load.hasProvisionalNavigation else { return nil }
        let authority = launch?.authority()
        if launch != nil {
            guard let authority, authority == container.identity?.authority else { return nil }
        }
        return routeHistory.back(webCanGoBack: canGoBack, current: routeID, authority: authority)
    }

    func goBack() {
        switch backAction {
        case .web:
            telemetry.noteInteraction(nowMs: telemetrySink.now())
            webView?.goBack()
        case let .relaunch(previous):
            routeHistory.leaveCurrentRoute()
            relaunch(routeID: previous, isRouteReturn: true)
        case nil:
            break
        }
    }

    func goForward() {
        guard !isClosed, !isHeld, webViewKey != nil, canGoForward else { return }
        telemetry.noteInteraction(nowMs: telemetrySink.now())
        webView?.goForward()
    }

    /// Synchronously invalidates this presentation when dismissal begins so no
    /// in-flight mint or departing web view can install content or mutate
    /// state, and destroys the container (zero parked views, T10).
    func close() {
        guard !isClosed else { return }
        mintTask?.cancel()
        mintTask = nil
        pendingMintAuthority = nil
        teardownContainer(.closed)
        load.close()
        routeHistory = AppContentRouteHistory()
        policy = nil
        launchURL = nil
        resetChrome()
    }

    /// Stage A4-S2I: the live authority changed while the sheet is open
    /// (account hand-off, sign-out, generation bump, app withdrawal or binding
    /// change), whether a container is already mounted or the first mint is
    /// still in flight. The container and any pending mint are invalidated at
    /// once; Retry is a fresh launch under current authority.
    func authorityChanged(_ authority: AppContentContainerAuthority?) {
        guard !isClosed, launch != nil else { return }
        let expected = container.identity?.authority ?? pendingMintAuthority
        if expected != authority { routeHistory = AppContentRouteHistory() }
        guard let expected, expected != authority else { return }
        mintTask?.cancel()
        mintTask = nil
        pendingMintAuthority = nil
        teardownContainer(authority == nil ? .accountUnavailable : .revoked)
        policy = nil
        launchURL = nil
        resetChrome()
        let generation = load.generation
        load.fail(.launchUnavailable, generation: generation)
    }

    // MARK: Coordinator callbacks (already guarded by the coordinator)

    /// A4-S0 opaque hold: the container is destroyed; return is explicit.
    func enterHold(newlyHeld: Bool) {
        mintTask?.cancel()
        mintTask = nil
        pendingMintAuthority = nil
        teardownContainer(.policyHold)
        resetChrome()
        if newlyHeld {
            LiveFlowLog.session(.appContent, outcome: "navigation_blocked")
        }
    }

    /// A terminal launch/load failure: the container is destroyed and the
    /// native notice replaces it. Never a reload of the launch-code URL.
    func discardForFailure(_ failure: AppContentLoadFailure, outcome: String) {
        teardownContainer(.failed(failure))
        resetChrome()
        LiveFlowLog.session(.appContent, outcome: outcome)
    }

    /// WebKit's renderer died: one fresh launch is offered.
    func contentProcessTerminated() {
        guard !isClosed else { return }
        emit(telemetry.crashed(nowMs: telemetrySink.now()))
        mintTask?.cancel()
        mintTask = nil
        pendingMintAuthority = nil
        teardownContainer(.crashed)
        resetChrome()
        let generation = load.generation
        load.fail(.contentProcessTerminated, generation: generation)
        LiveFlowLog.session(.appContent, outcome: "content_process_terminated")
    }

    /// The committed document is below the history floor (defence in depth):
    /// destroy the container and start over with a fresh launch.
    func historyFloorBreached() {
        guard !isClosed else { return }
        teardownContainer(.superseded)
        resetChrome()
        if launch != nil {
            beginLaunchIntent()
        } else {
            let generation = load.generation
            load.fail(.loadFailed, generation: generation)
        }
        LiveFlowLog.session(.appContent, outcome: "navigation_blocked")
    }

    /// WebKit actually received `load(_:)` for the current signed intent.
    func noteLoadIssued() {
        telemetry.loadStarted(nowMs: telemetrySink.now())
    }

    /// The current intent's first main-frame commit. Returns the documentID.
    func noteCommitted() -> Int {
        if let routeID, let authority = container.identity?.authority {
            routeHistory.committed(routeID, authority: authority)
        }
        telemetry.committed(nowMs: telemetrySink.now())
        return container.noteCommit()
    }

    /// The current intent's main frame finished.
    func noteFinished() {
        emit(telemetry.finished(nowMs: telemetrySink.now()))
    }

    func logInitialHoldIfNeeded() {
        guard isHeld, !loggedInitialHold else { return }
        loggedInitialHold = true
        LiveFlowLog.session(.appContent, outcome: "navigation_blocked")
    }

    /// Clears every chrome mirror and drops the view reference.
    func resetChrome() {
        resetIntentChrome()
        webView = nil
    }

    /// Clears the per-intent chrome (title, Back/Forward, URL) but keeps the
    /// live container.
    private func resetIntentChrome() {
        title = ""
        canGoBack = false
        canGoForward = false
        currentURL = nil
    }

    /// Stage A4-S2I: destroys the visible container synchronously: hidden,
    /// loading stopped, delegates and observers detached, scripts removed,
    /// its non-persistent data store cleared, every reference dropped. A
    /// pending intent is reported as `open_failed` (unless the intent goes on
    /// in a new container), then `teardown`.
    private func teardownContainer(_ reason: AppContentTeardownReason, endsPendingIntent: Bool = true) {
        let hadContainer = container.teardown()
        if let coordinator {
            coordinator.teardown(webView)
        } else if let webView {
            AppContentWebView.scrub(webView)
        }
        webView = nil
        coordinator = nil
        loadedIntentID = nil
        let now = telemetrySink.now()
        if hadContainer {
            emit(telemetry.teardown(reason.telemetryOutcome, nowMs: now, endsPendingIntent: endsPendingIntent))
        } else if endsPendingIntent {
            emit(telemetry.failed(reason.telemetryOutcome, nowMs: now))
        }
    }

    private func reopenInitial() {
        guard !isClosed, launch == nil, let initialURL else { return }
        teardownContainer(.superseded)
        resetChrome()
        let policy = AppContentBrowserPolicy(initialURL: initialURL, allowsDirectReturn: allowsDirectReturn)
        self.policy = policy
        load.beginLoad(isLaunch: true)
        beginStaticIntent(policy: policy)
        loggedInitialHold = false
        logInitialHoldIfNeeded()
    }

    private func emit(_ record: AppContentBrowserTelemetryRecord?) {
        telemetrySink.emit(record)
    }

    private func emit(_ records: [AppContentBrowserTelemetryRecord]) {
        telemetrySink.emit(records)
    }

    /// Mints the current route's fresh signed launch for `intent`. The
    /// completion is ignored unless `{presentation, containerGeneration,
    /// intentID}` still match, nothing is closing, and no hold is active.
    private func mint(intent: Int, requestedAuthority: AppContentContainerAuthority) {
        guard !isClosed, !isDismissing, let launch, let routeID else { return }
        let presentationID = self.presentationID
        let containerGeneration = container.containerGeneration
        mintTask?.cancel()
        mintTask = Task { [weak self] in
            let url = await launch.mint(routeID)
            guard let self,
                  !self.isClosed,
                  !self.isDismissing,
                  self.presentationID == presentationID,
                  !Task.isCancelled,
                  self.load.generation == intent,
                  self.load.phase == .minting,
                  self.policy?.isHeld != true,
                  self.container.containerGeneration == containerGeneration else { return }
            self.finishMint(url: url, intent: intent, requestedAuthority: requestedAuthority)
        }
    }

    private func finishMint(url: URL?, intent: Int, requestedAuthority: AppContentContainerAuthority) {
        pendingMintAuthority = nil
        // A route button's `start_param` rides the opening route only.
        guard let url = url.flatMap(startParamScope.target(for:)) else {
            teardownContainer(.failed(.launchUnavailable))
            resetChrome()
            load.mintFinished(generation: intent, launched: false)
            LiveFlowLog.session(.appContent, outcome: "launch_failed")
            return
        }
        let newPolicy = AppContentBrowserPolicy(initialURL: url)
        // Re-read authority now: never trust the value seen at intent start.
        let authority = launch?.authority()
        let admission = container.admit(
            authority: authority,
            requestedAuthority: requestedAuthority,
            origin: newPolicy.allowedOrigin
        )
        switch admission {
        case .reuse:
            break
        case let .coldCreate(teardown):
            if let teardown {
                // The intent goes on, demoted to a cold create.
                teardownContainer(teardown, endsPendingIntent: false)
                resetChrome()
            }
            telemetry.demote(to: .coldCreate)
            if let origin = newPolicy.allowedOrigin {
                container.mount(AppContentContainerIdentity(authority: authority, allowedOrigin: origin))
            }
        case let .reject(teardown):
            // Authority was withdrawn or changed while minting: never mount
            // or remount the stale signed URL.
            teardownContainer(teardown)
            resetChrome()
            policy = nil
            launchURL = nil
            load.mintFinished(generation: intent, launched: false)
            LiveFlowLog.session(.appContent, outcome: "launch_failed")
            return
        case .hold:
            teardownContainer(.policyHold)
            resetChrome()
        }
        telemetry.mintFinished(nowMs: telemetrySink.now())
        launchURL = url
        policy = newPolicy
        load.mintFinished(generation: intent, launched: true)
        logInitialHoldIfNeeded()
    }
}

/// REL-B4 / Stage A4-S0 (App Store 3.1.1 / 3.1.3(b)): in-app browser sheet for
/// an integrated app's own pages (a signed route launch, a panel page, or the
/// app's terms). `SFSafariViewController` cannot refuse navigation, so these
/// pages open in a non-persistent `WKWebView` pinned to the entry URL's exact
/// `https` origin across three authoritative layers:
/// 1. `decidePolicyFor navigationAction` and `createWebViewWith` (new window),
/// 2. `decidePolicyFor navigationResponse` (before commit, blocking redirects),
/// 3. `WKWebView.url` KVO on the active document (plus a cooperative
///    document-start History/hash observer for SPA `pushState`/`replaceState`
///    and hash-route transitions).
///
/// Any top-level violation immediately switches to an opaque native hold
/// (reusing `linkHeld` verbatim, with no anti-steering language), stops loading,
/// disables interaction and accessibility on the held web view, and discards
/// the compromised `WKWebView`. Explicit return is only via Close, a fresh
/// signed launch, or loading the fresh known-allowed initial entry in a
/// brand-new non-persistent `WKWebView` (no blind `goBack()`, no reload of
/// offending URLs, no timeout auto-reveal).
///
/// Stage A4-S1I chrome: Close and a conditional Back (WebKit first, then a signed page), the
/// live KVO title, and a `⋯` menu (declared pages through fresh signed
/// launches, a replay-safe Reload, Forward); native swipe back/forward; the
/// ground colour (the look's page base, else Atum's ground) with a 2 pt
/// `estimatedProgress` hairline until the first main-frame commit, so there
/// is no white flash. `atum-launch-error`, load failures, offline and WebKit
/// content-process termination become one native notice with one Retry that
/// never reloads a launch-code URL (`AppContentRecovery`).
///
/// Stage A4-S2I (T1, T10): exactly one visible `WKWebView`, never a parked
/// pool. A `⋯` route switch inside a healthy container mints a fresh signed
/// launch and loads it into the live container (`reuseNavigate`, new
/// `intentID`, history floor raised so WebKit never crosses into the previous
/// route or a launch-code URL). Close, swipe dismissal with a pending launch,
/// account/generation/app/origin/binding change, policy hold, content-process
/// termination and terminal failures destroy the container; the next open is
/// a `coldCreate`. Privacy-safe telemetry (`AppContentBrowserTelemetry`)
/// records closed rungs/outcomes and bounded timings/memory only.
///
/// Residual boundary: URL-only gating cannot prevent URL-less in-page commerce,
/// so reviewed non-commerce app surfaces remain required.
struct AppContentBrowser: View {
    let url: URL?
    let design: LiveDesign
    let allowsDirectReturn: Bool
    let isPresented: Bool
    let close: () -> Void

    @Environment(\.colorScheme) private var scheme
    /// W4-AH2, spec/look-pack/v1.3: on an app's look, the page base and the
    /// tone of Atum's controls for each route.
    @Environment(\.appPageSurfaces) private var pageSurfaces
    @State private var session: AppContentBrowserSession

    init(
        url: URL,
        design: LiveDesign,
        allowsDirectReturn: Bool = false,
        isPresented: Bool = true,
        close: @escaping () -> Void
    ) {
        self.url = url
        self.design = design
        self.allowsDirectReturn = allowsDirectReturn
        self.isPresented = isPresented
        self.close = close
        _session = State(
            initialValue: AppContentBrowserSession(
                initialURL: url,
                allowsDirectReturn: allowsDirectReturn
            )
        )
    }

    /// A4-S1I: presented at once; the sheet mints the signed launch itself.
    init(
        design: LiveDesign,
        launch: AppContentLaunch,
        isPresented: Bool = true,
        close: @escaping () -> Void
    ) {
        url = nil
        self.design = design
        allowsDirectReturn = false
        self.isPresented = isPresented
        self.close = close
        _session = State(initialValue: AppContentBrowserSession(launch: launch))
    }

    private func dismissSheet() {
        session.close()
        close()
    }

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    /// The open route's page, resolved from the cached pack on every frame
    /// (first paint, a `⋯` switch, Back, an outer appearance change). A
    /// plain link keeps the legacy page base.
    private var page: ResolvedAppPageSurface? {
        session.launch == nil ? pageSurfaces?.legacy : pageSurfaces?.surface(route: session.routeID)
    }

    /// Atum's controls (bar, progress, notices, hold) take the page's tone,
    /// never the panel ground's inherited from the presenter.
    private var pageScheme: ColorScheme { page?.tone.colorScheme ?? scheme }

    /// The web content keeps the legacy page tone: neither a route's v1.3
    /// preference nor the panel home's declared default (inherited as
    /// `scheme` from the panel) reaches it.
    private var contentScheme: ColorScheme { pageSurfaces?.contentTone.colorScheme ?? scheme }

    private var ground: Color {
        page?.base.map { Color(lookHex: $0) } ?? atum.color(.ground, scheme: pageScheme)
    }

    private var webGround: Color {
        pageSurfaces?.legacy?.base.map { Color(lookHex: $0) } ?? atum.color(.ground, scheme: contentScheme)
    }

    /// v1.3: the page base reads in the other tone than Atum's controls.
    private var backsControls: Bool { page?.backsControls == true }

    /// v1.3: an opaque Atum surface behind the controls when the page base
    /// reads in the other tone. Clear otherwise, so no branch ever swaps the
    /// web view's identity on a route switch.
    private var controlBacking: Color {
        backsControls ? atum.color(.ground, scheme: pageScheme) : .clear
    }

    private var accessibilityPrefix: String {
        session.launch?.accessibilityPrefix ?? "app-content"
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                ground.ignoresSafeArea()
                if let key = session.webViewKey {
                    AppContentWebView(
                        intent: session.webViewIntent,
                        key: key,
                        session: session,
                        ground: UIColor(webGround)
                    )
                    .id(key)
                    // A4-S2I: a reuse switch keeps the previous document's
                    // paint (inert) until the new route commits.
                    .opacity(session.showsContainer ? 1 : 0)
                    .allowsHitTesting(session.load.revealed)
                    .accessibilityHidden(!session.load.revealed)
                    .ignoresSafeArea(edges: .bottom)
                    .environment(\.colorScheme, contentScheme)
                }
                if let failure = session.load.failure, !session.isHeld {
                    failureView(failure)
                }
                if session.isHeld {
                    opaqueHoldView
                }
                if session.load.showsProgress, !session.isHeld {
                    AppContentProgressHairline(
                        progress: session.load.isIndeterminate ? nil : session.load.progress,
                        tint: atum.kitColor(.ink2, scheme: pageScheme)
                    )
                    .background(controlBacking)
                    .accessibilityLabel(design.text(AppContentBrowserCopy.loading))
                    .accessibilityIdentifier(accessibilityPrefix + ".opening")
                }
            }
            // v1.3: in a tone conflict the bar itself stands on an opaque
            // Atum ground (the native toolbar background, always visible).
            // It lives in a background so adding or removing it never
            // changes the web view's identity; otherwise the bar keeps the
            // system's own background (legacy).
            .background {
                if backsControls {
                    Color.clear
                        .toolbarBackground(controlBacking, for: .navigationBar)
                        .toolbarBackground(.visible, for: .navigationBar)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .navigationTitle(session.displayTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .toolbarColorScheme(page?.tone.colorScheme, for: .navigationBar)
        }
        // Atum owns the bar, menus, progress and notices in the page's tone;
        // nil keeps the presenter's tint.
        .tint(page.map { _ in atum.kitColor(.ink, scheme: pageScheme) })
        .environment(\.colorScheme, pageScheme)
        .atumDesign(design)
        .background {
            AppContentSheetDismissalObserver(
                onBeginDismissal: { session.beginDismissal() },
                onCancelDismissal: { session.cancelDismissal() },
                onDismissed: { session.close() }
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .task {
            // Pages closed before the sheet could start: nothing mints.
            if session.launch?.withdrawn() == true { dismissSheet() } else { session.start() }
        }
        // Account-settings slice 1 (review R1 P1-5): a Disconnect or Withdraw
        // closed the app's pages. The mint and container are torn down and
        // the sheet closes through its own closure; no Retry is offered.
        .onChange(of: session.launch?.withdrawn() ?? false) { _, withdrawn in
            if withdrawn { dismissSheet() }
        }
        // A4-S2I: account hand-off, sign-out, generation, app or binding
        // change hides and destroys the container at once.
        .onChange(of: session.launch?.authority()) { _, authority in
            session.authorityChanged(authority)
        }
        .onChange(of: isPresented) { _, presented in
            if !presented { session.close() }
        }
        .onDisappear { session.close() }
        .onChange(of: url) { _, newURL in
            guard let newURL else { return }
            session.reset(for: newURL, allowsDirectReturn: allowsDirectReturn)
        }
        .accessibilityIdentifier("app-content.browser")
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if page != nil {
            ToolbarItem(placement: .principal) {
                Text(verbatim: session.displayTitle)
                    .font(.headline)
                    .foregroundStyle(atum.kitColor(.ink, scheme: pageScheme))
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
            }
        }
        ToolbarItemGroup(placement: .topBarLeading) {
            Button(action: dismissSheet) {
                atum.barIcon(.close)
            }
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel(design.text(AppContentBrowserCopy.close))
            .accessibilityIdentifier("app-content.close")
            if session.backAction != nil {
                Button { session.goBack() } label: {
                    atum.barIcon(.chevronLeft)
                }
                .accessibilityLabel(design.text(AppContentBrowserCopy.browserBack))
                .accessibilityIdentifier("app-content.back")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            if hasMenuItems {
                Menu {
                    menuItems
                } label: {
                    atum.barIcon(.moreHorizontal)
                }
                .accessibilityLabel(design.text(AppContentBrowserCopy.more))
                .accessibilityIdentifier("app-content.more")
            }
        }
    }

    private var otherPages: [AppContentLaunch.Page] {
        (session.launch?.pages ?? []).filter { $0.id != session.routeID }
    }

    private var showsForward: Bool {
        session.canGoForward && session.webViewKey != nil && !session.isHeld
    }

    private var hasMenuItems: Bool {
        !otherPages.isEmpty || showsForward || session.canOfferReload
    }

    @ViewBuilder private var menuItems: some View {
        if !otherPages.isEmpty {
            Section {
                ForEach(otherPages) { page in
                    // Every page switch is its own fresh signed launch (T1),
                    // loaded into the live container when continuity holds.
                    Button(page.title) { session.relaunch(routeID: page.id) }
                        .accessibilityIdentifier("app-content.page." + page.id)
                }
            }
        }
        if showsForward {
            Button(design.text(AppContentBrowserCopy.forward)) { session.goForward() }
                .accessibilityIdentifier("app-content.forward")
        }
        if session.canOfferReload {
            Button(design.text(AppContentBrowserCopy.reload)) {
                session.reload(close: dismissSheet)
            }
            .accessibilityIdentifier("app-content.reload")
        }
    }

    private func failureView(_ failure: AppContentLoadFailure) -> some View {
        let kit = design.kit
        let retry = session.retryAction
        return AtumNotice(
            glyph: failure.isOffline ? .cloudOff : .alertCircle,
            title: design.text(AppContentBrowserCopy.failed)
        ) {
            if retry == .close {
                Button(design.text(AppContentBrowserCopy.close), action: dismissSheet)
                    .buttonStyle(.atumPlain)
                    .accessibilityIdentifier(accessibilityPrefix + ".retry")
            } else {
                Button(design.text(AppContentBrowserCopy.retry)) {
                    session.perform(retry, close: dismissSheet)
                }
                .buttonStyle(.atumPlain)
                .accessibilityIdentifier(accessibilityPrefix + ".retry")
            }
        }
        .padding(.horizontal, kit.space(.s4))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(controlBacking.ignoresSafeArea())
        .accessibilityIdentifier(accessibilityPrefix + ".failed")
    }

    private var opaqueHoldView: some View {
        let kit = design.kit
        return VStack(spacing: kit.space(.s4)) {
            AtumNotice(
                glyph: .info,
                title: design.text(AppContentBrowserCopy.linkHeld)
            ) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: kit.space(.s2)) {
                        holdActions
                    }
                    VStack(alignment: .leading, spacing: kit.space(.s2)) {
                        holdActions
                    }
                }
            }
            .accessibilityIdentifier("app-content.hold.notice")
        }
        .padding(.horizontal, kit.space(.s5))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(controlBacking.ignoresSafeArea())
        .background(ground.ignoresSafeArea())
        .accessibilityIdentifier("app-content.hold")
    }

    @ViewBuilder
    private var holdActions: some View {
        if session.canReturnFromHold {
            Button(design.text(AppContentBrowserCopy.back)) {
                session.returnFromHold()
            }
            .buttonStyle(.atumSecondary)
            .accessibilityIdentifier("app-content.hold.return")
        }
        Button(design.text(AppContentBrowserCopy.close), action: dismissSheet)
            .buttonStyle(AtumKitButtonStyle(kind: .primary, height: .regular))
            .accessibilityIdentifier("app-content.hold.close")
    }
}

/// The sheet's 2 pt progress hairline under the bar: indeterminate while the
/// launch is minted (or before WebKit reports progress), then driven by
/// `WKWebView.estimatedProgress`. Under Reduce Motion the indeterminate bar
/// stands still.
private struct AppContentProgressHairline: View {
    /// Nil animates indeterminately.
    let progress: Double?
    let tint: Color

    /// Master spec A4-S1I: a 2 pt hairline.
    private static let thickness: CGFloat = 2
    /// The indeterminate segment's share of the width.
    private static let segment: CGFloat = 0.3

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sweep = false

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                if let progress {
                    Rectangle()
                        .fill(tint)
                        .frame(width: width * CGFloat(max(progress, 0.05)))
                        .motion(.standard, value: progress)
                } else {
                    Rectangle()
                        .fill(tint)
                        .frame(width: width * Self.segment)
                        .offset(x: reduceMotion ? 0 : (sweep ? width : -width * Self.segment))
                        .onAppear {
                            guard !reduceMotion else { return }
                            withAnimation(Motion.standard.animation.repeatForever(autoreverses: false)) {
                                sweep = true
                            }
                        }
                }
            }
            .frame(width: width, alignment: .leading)
        }
        .frame(height: Self.thickness)
        .clipped()
        .accessibilityElement(children: .ignore)
    }
}

private struct AppContentWebView: UIViewRepresentable {
    let intent: AppContentWebViewIntent?
    let key: AppContentWebViewKey
    let session: AppContentBrowserSession
    let ground: UIColor

    func makeCoordinator() -> Coordinator {
        Coordinator(session: session,
                    presentationID: key.presentationID,
                    containerGeneration: key.containerGeneration,
                    authority: session.container.identity?.authority)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false

        let userContentController = configuration.userContentController
        let cooperativeScript = WKUserScript(
            source: AppContentBrowserPolicy.cooperativeNavigationObserverScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true,
            in: .page
        )
        userContentController.addUserScript(cooperativeScript)
        userContentController.add(
            WeakScriptMessageHandler(coordinator: context.coordinator),
            name: AppContentBrowserPolicy.cooperativeHandlerName
        )

        let view = WKWebView(frame: .zero, configuration: configuration)
        // Zero white flash: an opaque ground until the page paints.
        view.isOpaque = true
        view.backgroundColor = ground
        view.scrollView.backgroundColor = ground
        view.allowsLinkPreview = false
        view.allowsBackForwardNavigationGestures = false

        guard !session.isClosed,
              !session.isDismissing,
              session.presentationID == key.presentationID,
              session.container.isMounted,
              session.container.containerGeneration == key.containerGeneration else {
            view.isHidden = true
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
            return view
        }

        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        context.coordinator.attach(to: view)
        context.coordinator.syncIntent(view, intent: intent)
        return view
    }

    /// Stage A4-S2I: a route switch the live container serves arrives here as
    /// a new intent; its fresh signed launch loads into the existing
    /// `WKWebView` (no teardown, no recreate, no white flash).
    func updateUIView(_ view: WKWebView, context: Context) {
        if view.backgroundColor != ground { view.backgroundColor = ground }
        if view.scrollView.backgroundColor != ground { view.scrollView.backgroundColor = ground }
        context.coordinator.syncIntent(view, intent: intent)
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.teardown(view)
    }

    /// Hides and neuters a web view and clears its non-persistent store.
    static func scrub(_ view: WKWebView) {
        view.stopLoading()
        view.isHidden = true
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        view.allowsBackForwardNavigationGestures = false
        view.navigationDelegate = nil
        view.uiDelegate = nil
        let controller = view.configuration.userContentController
        controller.removeScriptMessageHandler(forName: AppContentBrowserPolicy.cooperativeHandlerName)
        controller.removeAllUserScripts()
        view.configuration.websiteDataStore.removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
            modifiedSince: .distantPast
        ) {}
    }

    @MainActor
    private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
        private weak var coordinator: Coordinator?

        init(coordinator: Coordinator) {
            self.coordinator = coordinator
        }

        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            coordinator?.handleCooperativeScriptMessage(message)
        }
    }

    /// Which intent (and, once committed, which document) a `WKNavigation`
    /// belongs to.
    fileprivate struct NavigationTag {
        let navigation: WKNavigation
        let intentID: Int
        var documentID: Int?
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        private let session: AppContentBrowserSession
        private let presentationID: UUID
        private let containerGeneration: Int
        private let authority: AppContentContainerAuthority?
        private weak var webView: WKWebView?
        private var hasBeenInWindow = false
        private var urlObservation: NSKeyValueObservation?
        private var chromeObservations: [NSKeyValueObservation] = []
        /// The intent whose URL this container has been asked to load.
        private var loadedIntentID: Int?
        /// The exact `WKNavigation` created by `view.load(_:)` or `view.reload()`
        /// for the uncommitted current intent, so outgoing-document navigations
        /// can never be attributed to the new intent.
        private var expectedIntentNavigationID: ObjectIdentifier?
        private var expectedNavigationURL: URL?
        private var initialActionAdmitted = false
        private var expectedNavigationStarted = false
        private var nonIntentNavigationActive = false
        /// Set on a reuse switch so `didCommit` snapshots any late `pushState`
        /// entries Route A appended while Route B was minting or loading.
        private var pendingFloorSnapOnCommit = false
        private var navigationTags: [ObjectIdentifier: NavigationTag] = [:]
        private var historyFloor = AppContentHistoryFloor<ObjectIdentifier>()
        /// Retained so a floor item's `ObjectIdentifier` is never reused.
        private var floorItems: [WKBackForwardListItem] = []

        init(session: AppContentBrowserSession,
             presentationID: UUID,
             containerGeneration: Int,
             authority: AppContentContainerAuthority?) {
            self.session = session
            self.presentationID = presentationID
            self.containerGeneration = containerGeneration
            self.authority = authority
        }

        // MARK: Continuation guards

        /// This coordinator's web view is the live container for this
        /// presentation: `{presentation, account, containerGeneration}` match
        /// and the view is attached. Events from a departing, detached or
        /// discarded web view never touch the current policy or load state.
        private func isLiveContainer(for view: WKWebView? = nil) -> Bool {
            guard !session.isClosed,
                  session.presentationID == presentationID,
                  session.container.isMounted,
                  session.container.containerGeneration == containerGeneration,
                  session.container.identity?.authority == authority,
                  case .active? = session.policy?.state,
                  let attached = webView,
                  session.webView === attached else {
                return false
            }
            if let view, view !== attached {
                return false
            }
            if attached.window != nil {
                hasBeenInWindow = true
            } else if hasBeenInWindow {
                return false
            }
            return true
        }

        /// The live container is showing the current intent (not a reuse
        /// switch still minting, not a superseded intent).
        private var isLiveIntent: Bool {
            isLiveContainer()
                && session.load.phase == .loading
                && loadedIntentID == session.load.generation
        }

        private var activeSessionID: Int {
            if case let .active(sessionID)? = session.policy?.state { return sessionID }
            return -1
        }

        /// The full `{account, containerGeneration, intentID, documentID}`
        /// guard for a navigation callback. Returns the intent it belongs to,
        /// or nil when it is stale. A navigation this container did not start
        /// (link, back/forward) adopts the loaded intent at `didStart`.
        private func acceptedIntent(_ view: WKWebView,
                                    navigation: WKNavigation?,
                                    scopedToDocument: Bool = false) -> Int? {
            guard isLiveContainer(for: view) else { return nil }
            let tag = navigation.flatMap { navigationTags[ObjectIdentifier($0)] }
            // A non-nil WKNavigation that was never tagged for the current
            // intent belongs to a superseded or rogue navigation: never adopt it.
            if navigation != nil, tag == nil { return nil }
            guard let intentID = tag?.intentID ?? loadedIntentID,
                  loadedIntentID == intentID,
                  session.load.phase == .loading else { return nil }
            let token = AppContentContinuation(
                authority: authority,
                containerGeneration: containerGeneration,
                intentID: intentID,
                documentID: scopedToDocument ? tag?.documentID : nil
            )
            return session.container.accepts(token, load: session.load) ? intentID : nil
        }

        // MARK: Lifecycle

        func attach(to view: WKWebView) {
            webView = view
            session.webView = view
            session.coordinator = self
            if view.window != nil {
                hasBeenInWindow = true
            }
            urlObservation?.invalidate()
            urlObservation = view.observe(\.url, options: [.new]) { [weak self] _, change in
                let observedURL: URL? = change.newValue ?? nil
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        self?.handleObservedURL(observedURL)
                        self?.syncChrome()
                    }
                } else {
                    Task { @MainActor [weak self] in
                        self?.handleObservedURL(observedURL)
                        self?.syncChrome()
                    }
                }
            }
            chromeObservations.forEach { $0.invalidate() }
            chromeObservations = [
                observeChrome(view, \.estimatedProgress),
                observeChrome(view, \.title),
                observeChrome(view, \.canGoBack),
                observeChrome(view, \.canGoForward),
            ]
        }

        /// Loads the session's current intent into this container once.
        func syncIntent(_ view: WKWebView, intent: AppContentWebViewIntent?) {
            guard let intent,
                  !session.isDismissing,
                  isLiveContainer(for: view),
                  loadedIntentID != intent.intentID,
                  session.load.phase == .loading,
                  session.load.generation == intent.intentID else { return }
            loadedIntentID = intent.intentID
            session.loadedIntentID = intent.intentID
            if LinkPolicy.appContentDecision(
                for: intent.url,
                isMainFrame: true,
                allowedOrigin: session.policy?.allowedOrigin
            ) == .allow {
                expectedNavigationURL = intent.url
                initialActionAdmitted = false
                expectedNavigationStarted = false
                nonIntentNavigationActive = false
                session.noteLoadIssued()
                let navigation = view.load(URLRequest(url: intent.url))
                expectedIntentNavigationID = navigation.map(ObjectIdentifier.init)
                track(navigation)
            } else {
                // Never loaded: hide and discard now; the policy flips to its
                // opaque hold outside the view update.
                teardown(view)
                let session = self.session
                let presentationID = self.presentationID
                let sessionID = activeSessionID
                Task { @MainActor in
                    guard !session.isClosed,
                          session.presentationID == presentationID,
                          session.load.generation == intent.intentID else { return }
                    if case let .holdTopLevel(newlyHeld)? = session.policy?.evaluateNavigationAction(
                        url: intent.url,
                        isMainFrame: true,
                        sessionID: sessionID
                    ) {
                        session.enterHold(newlyHeld: newlyHeld)
                    }
                }
            }
        }

        /// Starts an in-place reload under a fresh `intentID` so a late
        /// `didFinish` from the outgoing document can never complete the
        /// reload or clear the provisional flag.
        func beginReload(intentID: Int, navigation: WKNavigation?) {
            loadedIntentID = intentID
            expectedIntentNavigationID = navigation.map(ObjectIdentifier.init)
            expectedNavigationURL = nil
            initialActionAdmitted = true
            expectedNavigationStarted = false
            nonIntentNavigationActive = false
            track(navigation)
        }

        /// Tags a navigation this container started with the loaded intent.
        func track(_ navigation: WKNavigation?) {
            guard let navigation, let loadedIntentID else { return }
            navigationTags[ObjectIdentifier(navigation)] = NavigationTag(
                navigation: navigation, intentID: loadedIntentID, documentID: nil)
        }

        private func untrack(_ navigation: WKNavigation?) {
            guard let navigation else { return }
            navigationTags[ObjectIdentifier(navigation)] = nil
        }

        /// A route switch inside this container: every history item it holds
        /// now goes below the floor, and `didCommit` of the new intent
        /// snapshots again to catch any late `pushState` added during the switch.
        func raiseHistoryFloor() {
            guard let webView else { return }
            let list = webView.backForwardList
            var items = list.backList
            if let current = list.currentItem { items.append(current) }
            items.append(contentsOf: list.forwardList)
            floorItems.append(contentsOf: items)
            historyFloor.raise(above: items.map { ObjectIdentifier($0) })
            pendingFloorSnapOnCommit = true
            // Superseded navigations of the previous route stay tagged with
            // their stale intent; nothing new is admitted until the fresh
            // launch is loaded.
            loadedIntentID = nil
            expectedIntentNavigationID = nil
            expectedNavigationURL = nil
            initialActionAdmitted = false
            expectedNavigationStarted = false
            nonIntentNavigationActive = false
            webView.allowsBackForwardNavigationGestures = false
        }

        private func observeChrome<Value>(_ view: WKWebView,
                                          _ keyPath: KeyPath<WKWebView, Value>) -> NSKeyValueObservation {
            view.observe(keyPath, options: [.new]) { [weak self] _, _ in
                if Thread.isMainThread {
                    MainActor.assumeIsolated { self?.syncChrome() }
                } else {
                    Task { @MainActor [weak self] in self?.syncChrome() }
                }
            }
        }

        /// Mirrors WebKit's live chrome state (progress, title, Back/Forward
        /// above the history floor, URL) into the session for the bar and the
        /// `⋯` menu. A superseded intent's document never updates it.
        func syncChrome() {
            guard isLiveIntent, let webView else { return }
            let generation = session.load.generation
            session.load.observeProgress(webView.estimatedProgress, generation: generation)
            guard session.container.intentCommitted else { return }
            let list = webView.backForwardList
            let canGoBack = historyFloor.allowsBack(
                webKitCanGoBack: webView.canGoBack,
                backItem: list.backItem.map { ObjectIdentifier($0) }
            )
            let canGoForward = historyFloor.allowsForward(
                webKitCanGoForward: webView.canGoForward,
                forwardItem: list.forwardItem.map { ObjectIdentifier($0) }
            )
            session.title = webView.title ?? ""
            session.canGoBack = canGoBack
            session.canGoForward = canGoForward
            session.currentURL = webView.url
            webView.allowsBackForwardNavigationGestures = canGoBack || canGoForward
        }

        func teardown(_ view: WKWebView?) {
            urlObservation?.invalidate()
            urlObservation = nil
            chromeObservations.forEach { $0.invalidate() }
            chromeObservations = []
            navigationTags.removeAll()
            floorItems.removeAll()
            historyFloor.reset()
            loadedIntentID = nil
            expectedIntentNavigationID = nil
            expectedNavigationURL = nil
            initialActionAdmitted = false
            expectedNavigationStarted = false
            nonIntentNavigationActive = false
            pendingFloorSnapOnCommit = false
            guard let target = view ?? webView else {
                if session.coordinator === self { session.coordinator = nil }
                return
            }
            AppContentWebView.scrub(target)
            if webView === target {
                webView = nil
            }
            if session.webView === target {
                session.webView = nil
            }
            if session.coordinator === self {
                session.coordinator = nil
            }
        }

        /// A4-S0 hold: the container is destroyed and the opaque hold shown.
        func quarantine(_ view: WKWebView?, newlyHeld: Bool) {
            let target = view ?? webView
            if let target {
                target.isHidden = true
                target.isUserInteractionEnabled = false
                target.accessibilityElementsHidden = true
            }
            session.enterHold(newlyHeld: newlyHeld)
            // Idempotent: also covers a view the session no longer references.
            if let target { teardown(target) }
        }

        /// A stale coordinator's web view: cancel and discard quietly.
        private func discardStale(_ view: WKWebView) {
            view.isHidden = true
            view.isUserInteractionEnabled = false
            teardown(view)
        }

        private func historyEntries(_ view: WKWebView) -> [(item: ObjectIdentifier, url: URL?)] {
            let list = view.backForwardList
            var items = list.backList
            items.append(contentsOf: list.forwardList)
            return items.map { (item: ObjectIdentifier($0), url: $0.url) }
        }

        // MARK: WKNavigationDelegate

        /// Layer 1: precheck every navigation action against top-level exact
        /// origin + path + fragment policy (or subframe policy for non-main
        /// frames). A4-S2I: while a reuse switch mints, or before the new
        /// intent's first commit, nothing but the fresh launch (and its
        /// redirects) may navigate the main frame; back/forward never crosses
        /// the history floor.
        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard isLiveContainer(for: webView) else {
                discardStale(webView)
                return .cancel
            }
            let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
            let sessionID = activeSessionID
            switch session.policy?.evaluateNavigationAction(
                url: navigationAction.request.url,
                isMainFrame: isMainFrame,
                sessionID: sessionID
            ) ?? .holdTopLevel(newlyHeld: false) {
            case .allow:
                if isMainFrame {
                    guard isLiveIntent else { return .cancel }
                    let generation = session.load.generation
                    if !session.container.intentCommitted {
                        if session.container.intentRung == .reloadInPlace {
                            let isExpectedReload = navigationAction.navigationType == .reload
                                || (expectedNavigationStarted && !nonIntentNavigationActive && navigationAction.navigationType == .other)
                            guard isExpectedReload else { return .cancel }
                        } else if !initialActionAdmitted {
                            guard navigationAction.navigationType == .other,
                                  navigationAction.request.url == expectedNavigationURL else { return .cancel }
                            initialActionAdmitted = true
                        } else {
                            // Only HTTP server redirects of the already-started
                            // expected launch navigation may proceed before commit.
                            guard expectedNavigationStarted,
                                  !nonIntentNavigationActive,
                                  navigationAction.navigationType == .other else { return .cancel }
                        }
                    }
                    if navigationAction.navigationType == .backForward,
                       !historyFloor.admitsBackForward(targetURL: navigationAction.request.url,
                                                       history: historyEntries(webView)) {
                        syncChrome()
                        return .cancel
                    }
                    let method = navigationAction.request.httpMethod?.uppercased() ?? "GET"
                    let isNonGET = method != "GET"
                        || navigationAction.navigationType == .formSubmitted
                        || navigationAction.navigationType == .formResubmitted
                    if isNonGET {
                        session.load.noteNonGETMainFrameNavigation(generation: generation)
                    }
                    let committed = webView.backForwardList.currentItem?.url ?? session.load.committedURL
                    let isSameDocumentFragment = !isNonGET
                        && navigationAction.request.url != nil
                        && committed != nil
                        && AppContentRecovery.sameDocument(navigationAction.request.url!, committed!)
                    if !isSameDocumentFragment {
                        session.load.beginProvisionalNavigation(generation: generation)
                    }
                }
                return .allow
            case .blockSubframe:
                LiveFlowLog.session(.appContent, outcome: "navigation_blocked")
                return .cancel
            case let .holdTopLevel(newlyHeld):
                quarantine(webView, newlyHeld: newlyHeld)
                return .cancel
            }
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            guard isLiveContainer(for: webView) else {
                discardStale(webView)
                return
            }
            if !session.container.intentCommitted {
                let isExpected = navigation.map { ObjectIdentifier($0) == expectedIntentNavigationID } ?? false
                guard isExpected else {
                    // An outgoing document started a navigation while the new
                    // intent was uncommitted: never adopt it, and surface a
                    // native Retry instead of leaving the old page stuck inert.
                    nonIntentNavigationActive = true
                    let generation = session.load.generation
                    if session.load.fail(.loadFailed, generation: generation) {
                        session.discardForFailure(.loadFailed, outcome: "load_failed")
                    }
                    return
                }
                expectedNavigationStarted = true
                nonIntentNavigationActive = false
            } else if let navigation, navigationTags[ObjectIdentifier(navigation)] == nil, isLiveIntent {
                track(navigation)
            }
            guard let intentID = acceptedIntent(webView, navigation: navigation) else { return }
            session.load.beginProvisionalNavigation(generation: intentID)
        }

        /// Layer 2: validate the final response URL before commit so server
        /// redirects cannot bypass Layer 1 preflight. A4-S1I: then read the
        /// launch's `atum-launch-error` landing header (first main-frame
        /// response of the current intent only, as desktop does) and reject
        /// terminal non-committing responses (`204`, `205`, unrenderable MIME
        /// type) into native Retry. A superseded intent's response is
        /// cancelled without touching the current one.
        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            guard isLiveContainer(for: webView) else {
                discardStale(webView)
                return .cancel
            }
            let sessionID = activeSessionID
            switch session.policy?.evaluateNavigationResponse(
                url: navigationResponse.response.url,
                isForMainFrame: navigationResponse.isForMainFrame,
                sessionID: sessionID
            ) ?? .holdTopLevel(newlyHeld: false) {
            case .allow:
                guard navigationResponse.isForMainFrame else { return .allow }
                guard isLiveIntent else { return .cancel }
                // Before the new intent commits, only the response belonging
                // to the expected intent navigation may consume landing headers
                // or trigger non-committing response failures.
                if !session.container.intentCommitted,
                   (!expectedNavigationStarted || nonIntentNavigationActive || expectedIntentNavigationID == nil) {
                    return .cancel
                }
                let generation = session.load.generation
                let httpResponse = navigationResponse.response as? HTTPURLResponse
                let landing = httpResponse?.value(forHTTPHeaderField: AppContentLaunchError.headerName)
                if let failure = session.load.consumeMainFrameResponse(
                    statusCode: httpResponse?.statusCode,
                    canShowMIMEType: navigationResponse.canShowMIMEType,
                    launchErrorHeader: landing,
                    generation: generation
                ) {
                    let outcome: String = switch failure {
                    case .launchError: "launch_error"
                    case .offline: "offline"
                    default: "load_failed"
                    }
                    session.discardForFailure(failure, outcome: outcome)
                    return .cancel
                }
                if AppContentLoadFailure.isUnrenderableMainFrameResponse(
                    statusCode: httpResponse?.statusCode,
                    canShowMIMEType: navigationResponse.canShowMIMEType
                ) {
                    session.load.didCancelProvisionalNavigation(generation: generation)
                    return .cancel
                }
                return .allow
            case .blockSubframe:
                LiveFlowLog.session(.appContent, outcome: "navigation_blocked")
                return .cancel
            case let .holdTopLevel(newlyHeld):
                quarantine(webView, newlyHeld: newlyHeld)
                return .cancel
            }
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            handleObservedURL(webView.url)
            guard let intentID = acceptedIntent(webView, navigation: navigation) else { return }
            if pendingFloorSnapOnCommit {
                // Capture any late `pushState`/`replaceState` entries the
                // previous route appended while the new route was minting or
                // loading: everything in `backList` and `forwardList` sits
                // below the new intent's floor.
                let list = webView.backForwardList
                var priorItems = list.backList
                priorItems.append(contentsOf: list.forwardList)
                floorItems.append(contentsOf: priorItems)
                historyFloor.raise(above: priorItems.map { ObjectIdentifier($0) })
                pendingFloorSnapOnCommit = false
            }
            expectedIntentNavigationID = nil
            expectedNavigationURL = nil
            nonIntentNavigationActive = false
            let committedItem = webView.backForwardList.currentItem
            let itemID = committedItem.map { ObjectIdentifier($0) }
            if historyFloor.hasCrossed(currentItem: itemID) {
                session.historyFloorBreached()
                return
            }
            if let committedItem, let launchURL = session.launchURL,
               AppContentRecovery.sameDocument(committedItem.url, launchURL) {
                floorItems.append(committedItem)
            }
            historyFloor.noteCommitted(item: itemID, url: committedItem?.url, launchURL: session.launchURL)
            let documentID = session.noteCommitted()
            if let navigation, var tag = navigationTags[ObjectIdentifier(navigation)] {
                tag.documentID = documentID
                navigationTags[ObjectIdentifier(navigation)] = tag
            }
            let isGET = session.load.committedRequestIsGET
            session.load.committed(
                url: committedItem?.url ?? webView.url,
                initialURL: committedItem?.initialURL,
                isGET: isGET,
                generation: intentID
            )
            syncChrome()
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            handleObservedURL(webView.url)
            defer { untrack(navigation) }
            guard let intentID = acceptedIntent(webView, navigation: navigation, scopedToDocument: true) else { return }
            let committedItem = webView.backForwardList.currentItem
            session.load.didFinish(
                url: committedItem?.url ?? webView.url,
                initialURL: committedItem?.initialURL,
                generation: intentID
            )
            session.noteFinished()
            syncChrome()
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                     withError error: Error) {
            fail(webView, navigation: navigation, error: error)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            fail(webView, navigation: navigation, error: error)
        }

        /// A4-S1I: WebKit's renderer died. The container is destroyed and one
        /// fresh launch offered; never a reload of the launch-code URL. Applies
        /// to the live container whatever intent it is serving.
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            guard isLiveContainer(for: webView) else { return }
            session.contentProcessTerminated()
        }

        private func fail(_ webView: WKWebView, navigation: WKNavigation?, error: Error) {
            defer { untrack(navigation) }
            guard isLiveContainer(for: webView) else {
                discardStale(webView)
                return
            }
            let isExpectedUncommitted = !session.container.intentCommitted
                && navigation.map { ObjectIdentifier($0) == expectedIntentNavigationID } == true
            guard let intentID = acceptedIntent(webView, navigation: navigation) else { return }
            session.load.didCancelProvisionalNavigation(generation: intentID)
            let nsError = error as NSError
            guard let failure = AppContentLoadFailure.classify(
                domain: nsError.domain,
                code: nsError.code,
                isHeld: session.isHeld,
                hasCommittedDocument: session.load.revealed,
                isExpectedUncommittedIntent: isExpectedUncommitted
            ),
                  session.load.fail(failure, generation: intentID) else { return }
            session.discardForFailure(failure, outcome: failure.isOffline ? "offline" : "load_failed")
        }

        /// Layer 1b: a new window (`target=_blank`, `window.open`) passes the
        /// exact same top-level policy; nothing leaves for Safari.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            guard isLiveContainer(for: webView) else {
                discardStale(webView)
                return nil
            }
            let sessionID = activeSessionID
            switch session.policy?.evaluateNewWindow(
                url: navigationAction.request.url,
                sessionID: sessionID
            ) ?? .holdTopLevel(newlyHeld: false) {
            case .allow:
                guard isLiveIntent, session.container.intentCommitted else { return nil }
                let method = navigationAction.request.httpMethod?.uppercased() ?? "GET"
                if method != "GET"
                    || navigationAction.navigationType == .formSubmitted
                    || navigationAction.navigationType == .formResubmitted {
                    let generation = session.load.generation
                    session.load.noteNonGETMainFrameNavigation(generation: generation)
                }
                if let target = navigationAction.request.url {
                    track(webView.load(URLRequest(url: target)))
                }
            case .blockSubframe:
                LiveFlowLog.session(.appContent, outcome: "navigation_blocked")
            case let .holdTopLevel(newlyHeld):
                quarantine(webView, newlyHeld: newlyHeld)
            }
            return nil
        }

        /// Layer 3: authoritative `WKWebView.url` KVO re-validation for SPA
        /// `history.pushState` / `replaceState` and `location.hash` changes.
        /// Policy is enforced on whatever document the live container shows
        /// (fail-closed, even mid-switch); a superseded intent's URL never
        /// updates the current intent's chrome (`syncChrome`).
        func handleObservedURL(_ observedURL: URL?) {
            guard isLiveContainer() else {
                if let webView { discardStale(webView) }
                return
            }
            let sessionID = activeSessionID
            switch session.policy?.evaluateObservedDocumentURL(observedURL, sessionID: sessionID)
                ?? .holdTopLevel(newlyHeld: false) {
            case .allow:
                if let currentURL = webView?.url, currentURL != observedURL {
                    let currentSessionID = activeSessionID
                    if case let .holdTopLevel(newlyHeld)? = session.policy?.evaluateObservedDocumentURL(
                        currentURL,
                        sessionID: currentSessionID
                    ) {
                        quarantine(webView, newlyHeld: newlyHeld)
                    }
                }
            case .blockSubframe:
                LiveFlowLog.session(.appContent, outcome: "navigation_blocked")
            case let .holdTopLevel(newlyHeld):
                quarantine(webView, newlyHeld: newlyHeld)
            }
        }

        /// Layer 3b: optional cooperative JS preflight notification from the
        /// main frame. Never grants permission; only triggers native policy
        /// enforcement early.
        func handleCooperativeScriptMessage(_ message: WKScriptMessage) {
            guard isLiveContainer() else {
                if let webView { discardStale(webView) }
                return
            }
            let candidate = message.body as? String
            let sessionID = activeSessionID
            switch session.policy?.evaluateCooperativePreflight(
                urlString: candidate,
                isMainFrame: message.frameInfo.isMainFrame,
                sessionID: sessionID
            ) ?? .holdTopLevel(newlyHeld: false) {
            case .allow:
                handleObservedURL(webView?.url)
            case .blockSubframe:
                LiveFlowLog.session(.appContent, outcome: "navigation_blocked")
            case let .holdTopLevel(newlyHeld):
                quarantine(webView, newlyHeld: newlyHeld)
            }
        }
    }
}

/// Observes UIKit's interactive sheet dismissal lifecycle (`viewWillDisappear`
/// + `transitionCoordinator`) without replacing SwiftUI's internal
/// `UIPresentationController.delegate`. Notifies the session the moment a
/// swipe-down dismissal starts, resumes cleanly if the swipe is canceled, and
/// closes permanently when dismissal completes.
private struct AppContentSheetDismissalObserver: UIViewControllerRepresentable {
    let onBeginDismissal: @MainActor () -> Void
    let onCancelDismissal: @MainActor () -> Void
    let onDismissed: @MainActor () -> Void

    func makeUIViewController(context: Context) -> ObserverController {
        ObserverController(
            onBeginDismissal: onBeginDismissal,
            onCancelDismissal: onCancelDismissal,
            onDismissed: onDismissed
        )
    }

    func updateUIViewController(_ uiViewController: ObserverController, context: Context) {
        uiViewController.onBeginDismissal = onBeginDismissal
        uiViewController.onCancelDismissal = onCancelDismissal
        uiViewController.onDismissed = onDismissed
    }

    @MainActor
    final class ObserverController: UIViewController {
        var onBeginDismissal: @MainActor () -> Void
        var onCancelDismissal: @MainActor () -> Void
        var onDismissed: @MainActor () -> Void
        private var dismissing = false

        init(
            onBeginDismissal: @escaping @MainActor () -> Void,
            onCancelDismissal: @escaping @MainActor () -> Void,
            onDismissed: @escaping @MainActor () -> Void
        ) {
            self.onBeginDismissal = onBeginDismissal
            self.onCancelDismissal = onCancelDismissal
            self.onDismissed = onDismissed
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func loadView() {
            let empty = UIView(frame: .zero)
            empty.isHidden = true
            empty.isUserInteractionEnabled = false
            view = empty
        }

        private func dismissingAncestor() -> UIViewController? {
            var current: UIViewController? = self
            while let controller = current {
                if controller.isBeingDismissed { return controller }
                current = controller.parent
            }
            return nil
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            guard let ancestor = dismissingAncestor() else { return }
            dismissing = true
            onBeginDismissal()
            let coordinator = ancestor.transitionCoordinator ?? transitionCoordinator
            coordinator?.notifyWhenInteractionChanges { [weak self] context in
                guard let self else { return }
                if context.isCancelled {
                    self.dismissing = false
                    self.onCancelDismissal()
                }
            }
            coordinator?.animate(alongsideTransition: nil) { [weak self] context in
                guard let self else { return }
                if context.isCancelled {
                    self.dismissing = false
                    self.onCancelDismissal()
                } else {
                    self.dismissing = false
                    self.onDismissed()
                }
            }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            if dismissing {
                dismissing = false
                onCancelDismissal()
            }
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            if dismissing {
                dismissing = false
                onDismissed()
            }
        }
    }
}
