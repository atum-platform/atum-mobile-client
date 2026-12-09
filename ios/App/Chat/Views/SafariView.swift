import AtumChat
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
}

private struct AppContentWebViewKey: Hashable {
    let presentationID: UUID
    let generation: Int
    let sessionID: Int
}

@MainActor
@Observable
private final class AppContentBrowserSession {
    /// The A4-S0 enforcement policy of the live launch; nil while minting or closed.
    var policy: AppContentBrowserPolicy? = nil
    var load: AppContentLoadState
    var routeID: String? = nil
    var title: String = ""
    var canGoBack = false
    var canGoForward = false
    var currentURL: URL? = nil

    let presentationID = UUID()
    let launch: AppContentLaunch?
    @ObservationIgnored private(set) var initialURL: URL?
    @ObservationIgnored private var allowsDirectReturn: Bool
    /// The one-time URL this session loaded; never reloaded in place.
    @ObservationIgnored private(set) var launchURL: URL?
    @ObservationIgnored weak var webView: WKWebView?
    @ObservationIgnored private var mintTask: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var loggedInitialHold = false

    init(initialURL: URL, allowsDirectReturn: Bool) {
        launch = nil
        self.initialURL = initialURL
        self.allowsDirectReturn = allowsDirectReturn
        policy = AppContentBrowserPolicy(initialURL: initialURL, allowsDirectReturn: allowsDirectReturn)
        load = .loading(isLaunch: true)
        launchURL = AppContentBrowserPolicy.isDirectReturnSafe(url: initialURL) ? nil : initialURL
    }

    init(launch: AppContentLaunch) {
        self.launch = launch
        initialURL = nil
        allowsDirectReturn = false
        routeID = launch.routeID
        policy = nil
        load = .minting()
    }

    var isClosed: Bool { load.isClosed }
    var isDismissing: Bool { load.isDismissing }
    var isHeld: Bool { !isClosed && policy?.isHeld == true }

    /// The live web view's identity: a new launch, reopen or hold return is
    /// always a brand-new non-persistent `WKWebView`, tied to this presentation.
    /// Never mount a new web view while an interactive dismissal is in flight.
    var webViewKey: AppContentWebViewKey? {
        guard !isClosed, load.phase == .loading, let policy,
              case let .active(sessionID) = policy.state else { return nil }
        if isDismissing, webView == nil { return nil }
        return AppContentWebViewKey(presentationID: presentationID,
                                    generation: load.generation,
                                    sessionID: sessionID)
    }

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
            mint(generation: load.generation)
        } else {
            logInitialHoldIfNeeded()
        }
    }

    func reset(for newURL: URL, allowsDirectReturn: Bool) {
        guard !isClosed, !isDismissing, launch == nil else { return }
        mintTask?.cancel()
        resetChrome()
        initialURL = newURL
        self.allowsDirectReturn = allowsDirectReturn
        policy = AppContentBrowserPolicy(initialURL: newURL, allowsDirectReturn: allowsDirectReturn)
        launchURL = AppContentBrowserPolicy.isDirectReturnSafe(url: newURL) ? nil : newURL
        load.beginLoad(isLaunch: true)
        loggedInitialHold = false
        logInitialHoldIfNeeded()
    }

    /// A fresh signed launch (new mint, brand-new web view) of `routeID`, or
    /// of the current route.
    func relaunch(routeID newRouteID: String? = nil) {
        guard !isClosed, !isDismissing, launch != nil else { return }
        if let newRouteID { routeID = newRouteID }
        resetChrome()
        policy = nil
        launchURL = nil
        loggedInitialHold = false
        mint(generation: load.beginMint())
    }

    /// Interactive sheet dismissal started (swipe down). Synchronously cancels
    /// any in-flight mint and discards any unmounted signed launch so no URL
    /// can be installed or loaded into a departing sheet; a canceled swipe
    /// resumes cleanly.
    func beginDismissal() {
        guard !isClosed, !isDismissing else { return }
        mintTask?.cancel()
        mintTask = nil
        let unmountedSignedLaunch = launch != nil && load.phase == .loading && webView == nil
        if unmountedSignedLaunch {
            policy = nil
            launchURL = nil
            loggedInitialHold = false
        }
        load.beginDismissal(invalidateUnmountedLoad: unmountedSignedLaunch)
    }

    /// Interactive sheet dismissal was canceled and the sheet sprang back.
    func cancelDismissal() {
        guard !isClosed, isDismissing else { return }
        let shouldRestartMint = load.cancelDismissal()
        if shouldRestartMint, launch != nil {
            started = true
            mint(generation: load.beginMint())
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
            webView?.reload()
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
            if policy?.returnToInitialEntry() != nil {
                load.beginLoad(isLaunch: true)
            }
        }
    }

    func goBack() {
        guard !isClosed, !isHeld, webViewKey != nil else { return }
        webView?.goBack()
    }

    func goForward() {
        guard !isClosed, !isHeld, webViewKey != nil else { return }
        webView?.goForward()
    }

    /// Synchronously invalidates this presentation when dismissal begins so no
    /// in-flight mint or departing web view can install content or mutate state.
    func close() {
        guard !isClosed else { return }
        mintTask?.cancel()
        mintTask = nil
        load.close()
        policy = nil
        launchURL = nil
        if let view = webView {
            view.stopLoading()
            view.isHidden = true
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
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
        resetChrome()
    }

    func logInitialHoldIfNeeded() {
        guard isHeld, !loggedInitialHold else { return }
        loggedInitialHold = true
        LiveFlowLog.session(.appContent, outcome: "navigation_blocked")
    }

    func resetChrome() {
        title = ""
        canGoBack = false
        canGoForward = false
        currentURL = nil
        webView = nil
    }

    private func reopenInitial() {
        guard !isClosed, launch == nil, let initialURL else { return }
        resetChrome()
        policy = AppContentBrowserPolicy(initialURL: initialURL, allowsDirectReturn: allowsDirectReturn)
        load.beginLoad(isLaunch: true)
        loggedInitialHold = false
        logInitialHoldIfNeeded()
    }

    private func mint(generation: Int) {
        guard !isClosed, !isDismissing, let launch, let routeID else { return }
        let presentationID = self.presentationID
        mintTask?.cancel()
        mintTask = Task { [weak self] in
            let url = await launch.mint(routeID)
            guard let self,
                  !self.isClosed,
                  !self.isDismissing,
                  self.presentationID == presentationID,
                  !Task.isCancelled,
                  self.load.generation == generation,
                  self.load.phase == .minting else { return }
            if let url {
                self.launchURL = url
                self.policy = AppContentBrowserPolicy(initialURL: url)
                self.load.mintFinished(generation: generation, launched: true)
                self.logInitialHoldIfNeeded()
            } else {
                self.load.mintFinished(generation: generation, launched: false)
                LiveFlowLog.session(.appContent, outcome: "launch_failed")
            }
        }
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
/// Stage A4-S1I chrome: Close and a conditional Back (live `canGoBack`), the
/// live KVO title, and a `⋯` menu (declared pages through fresh signed
/// launches, a replay-safe Reload, Forward); native swipe back/forward; the
/// ground colour (the look's page base, else Atum's ground) with a 2 pt
/// `estimatedProgress` hairline until the first main-frame commit, so there
/// is no white flash. `atum-launch-error`, load failures, offline and WebKit
/// content-process termination become one native notice with one Retry that
/// never reloads a launch-code URL (`AppContentRecovery`).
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
    /// W4-AH2: on an app's look the page's host is its declared page base.
    @Environment(\.lookPanelPage) private var lookPage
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

    private var ground: Color {
        lookPage.map { Color(lookHex: $0.base) } ?? atum.color(.ground, scheme: scheme)
    }

    private var accessibilityPrefix: String {
        session.launch?.accessibilityPrefix ?? "app-content"
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                ground.ignoresSafeArea()
                if let key = session.webViewKey, let policy = session.policy {
                    AppContentWebView(
                        url: policy.initialURL,
                        key: key,
                        session: session,
                        ground: UIColor(ground)
                    )
                    .id(key)
                    .opacity(session.load.revealed ? 1 : 0)
                    .allowsHitTesting(session.load.revealed)
                    .accessibilityHidden(!session.load.revealed)
                    .ignoresSafeArea(edges: .bottom)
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
                        tint: atum.kitColor(.ink2, scheme: scheme)
                    )
                    .accessibilityLabel(design.text(AppContentBrowserCopy.loading))
                    .accessibilityIdentifier(accessibilityPrefix + ".opening")
                }
            }
            .modifier(AppPanelPageHost())
            .navigationTitle(session.displayTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
        }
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
        .task { session.start() }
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
        ToolbarItemGroup(placement: .topBarLeading) {
            Button(action: dismissSheet) {
                atum.barIcon(.close)
            }
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel(design.text(AppContentBrowserCopy.close))
            .accessibilityIdentifier("app-content.close")
            if session.canGoBack, session.webViewKey != nil, !session.isHeld {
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
                    // Every page switch is its own fresh signed launch.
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
    let url: URL
    let key: AppContentWebViewKey
    let session: AppContentBrowserSession
    let ground: UIColor

    func makeCoordinator() -> Coordinator {
        Coordinator(session: session,
                    presentationID: key.presentationID,
                    sessionID: key.sessionID,
                    generation: key.generation)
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
        view.allowsBackForwardNavigationGestures = true

        guard !session.isClosed,
              !session.isDismissing,
              session.presentationID == key.presentationID,
              session.load.generation == key.generation else {
            view.isHidden = true
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
            return view
        }

        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        context.coordinator.attach(to: view)

        if LinkPolicy.appContentDecision(
            for: url,
            isMainFrame: true,
            allowedOrigin: session.policy?.allowedOrigin
        ) == .allow {
            view.load(URLRequest(url: url))
        } else {
            view.isHidden = true
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
            context.coordinator.teardown(view)
            let coordinator = context.coordinator
            let session = self.session
            let targetURL = self.url
            let activeKey = self.key
            Task { @MainActor in
                guard !session.isClosed,
                      session.presentationID == activeKey.presentationID,
                      session.load.generation == activeKey.generation else { return }
                if case let .holdTopLevel(newlyHeld)? = session.policy?.evaluateNavigationAction(
                    url: targetURL,
                    isMainFrame: true,
                    sessionID: activeKey.sessionID
                ) {
                    coordinator.quarantine(nil, newlyHeld: newlyHeld)
                }
            }
        }
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.teardown(view)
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

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        private let session: AppContentBrowserSession
        private let presentationID: UUID
        private let sessionID: Int
        private let generation: Int
        private weak var webView: WKWebView?
        private var hasBeenInWindow = false
        private var urlObservation: NSKeyValueObservation?
        private var chromeObservations: [NSKeyValueObservation] = []

        init(session: AppContentBrowserSession, presentationID: UUID, sessionID: Int, generation: Int) {
            self.session = session
            self.presentationID = presentationID
            self.sessionID = sessionID
            self.generation = generation
        }

        /// This coordinator's web view is the live one for this presentation.
        /// Events from a departing, detached or discarded web view never touch
        /// the current policy or load state.
        private func isCurrent(for view: WKWebView? = nil) -> Bool {
            guard !session.isClosed,
                  session.presentationID == presentationID,
                  session.load.generation == generation,
                  session.policy?.state == .active(sessionID: sessionID),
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

        func attach(to view: WKWebView) {
            webView = view
            session.webView = view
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

        /// Mirrors WebKit's live chrome state (progress, title, Back/Forward,
        /// URL) into the session for the bar and the `⋯` menu.
        func syncChrome() {
            guard isCurrent(), let webView else { return }
            session.load.observeProgress(webView.estimatedProgress, generation: generation)
            session.title = webView.title ?? ""
            session.canGoBack = webView.canGoBack
            session.canGoForward = webView.canGoForward
            session.currentURL = webView.url
        }

        func teardown(_ view: WKWebView?) {
            urlObservation?.invalidate()
            urlObservation = nil
            chromeObservations.forEach { $0.invalidate() }
            chromeObservations = []
            guard let target = view ?? webView else { return }
            target.stopLoading()
            target.navigationDelegate = nil
            target.uiDelegate = nil
            let controller = target.configuration.userContentController
            controller.removeScriptMessageHandler(forName: AppContentBrowserPolicy.cooperativeHandlerName)
            controller.removeAllUserScripts()
            target.configuration.websiteDataStore.removeData(
                ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                modifiedSince: .distantPast
            ) {}
            if webView === target {
                webView = nil
            }
            if session.webView === target {
                session.webView = nil
            }
        }

        func quarantine(_ view: WKWebView?, newlyHeld: Bool) {
            if let target = view ?? webView {
                target.isHidden = true
                target.isUserInteractionEnabled = false
                target.accessibilityElementsHidden = true
                teardown(target)
            } else {
                teardown(nil)
            }
            session.resetChrome()
            if newlyHeld {
                LiveFlowLog.session(.appContent, outcome: "navigation_blocked")
            }
        }

        /// A4-S1I: the load failed (launch error, network, crash). The web
        /// view is hidden and discarded; the native notice replaces it. Never
        /// a reload of the launch-code URL.
        private func discardForFailure(_ view: WKWebView?, outcome: String) {
            if let target = view ?? webView {
                target.isHidden = true
                target.isUserInteractionEnabled = false
                target.accessibilityElementsHidden = true
                teardown(target)
            }
            session.resetChrome()
            LiveFlowLog.session(.appContent, outcome: outcome)
        }

        /// A stale coordinator's web view: cancel and discard quietly.
        private func discardStale(_ view: WKWebView) {
            view.isHidden = true
            view.isUserInteractionEnabled = false
            teardown(view)
        }

        /// Layer 1: precheck every navigation action against top-level exact
        /// origin + path + fragment policy (or subframe policy for non-main
        /// frames).
        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard isCurrent(for: webView) else {
                discardStale(webView)
                return .cancel
            }
            let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
            switch session.policy?.evaluateNavigationAction(
                url: navigationAction.request.url,
                isMainFrame: isMainFrame,
                sessionID: sessionID
            ) ?? .holdTopLevel(newlyHeld: false) {
            case .allow:
                if isMainFrame {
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
            guard isCurrent(for: webView) else {
                discardStale(webView)
                return
            }
            session.load.beginProvisionalNavigation(generation: generation)
        }

        /// Layer 2: validate the final response URL before commit so server
        /// redirects cannot bypass Layer 1 preflight. A4-S1I: then read the
        /// launch's `atum-launch-error` landing header (first main-frame
        /// response only, as desktop does) and reject terminal non-committing
        /// responses (`204`, `205`, unrenderable MIME type) into native Retry.
        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            guard isCurrent(for: webView) else {
                discardStale(webView)
                return .cancel
            }
            switch session.policy?.evaluateNavigationResponse(
                url: navigationResponse.response.url,
                isForMainFrame: navigationResponse.isForMainFrame,
                sessionID: sessionID
            ) ?? .holdTopLevel(newlyHeld: false) {
            case .allow:
                guard navigationResponse.isForMainFrame else { return .allow }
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
                    discardForFailure(webView, outcome: outcome)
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
            guard isCurrent(for: webView) else { return }
            let committedItem = webView.backForwardList.currentItem
            session.load.committed(
                url: committedItem?.url ?? webView.url,
                initialURL: committedItem?.initialURL,
                isGET: session.load.committedRequestIsGET,
                generation: generation
            )
            syncChrome()
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            handleObservedURL(webView.url)
            guard isCurrent(for: webView) else { return }
            let committedItem = webView.backForwardList.currentItem
            session.load.didFinish(
                url: committedItem?.url ?? webView.url,
                initialURL: committedItem?.initialURL,
                generation: generation
            )
            syncChrome()
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                     withError error: Error) {
            fail(webView, error: error)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            fail(webView, error: error)
        }

        /// A4-S1I: WebKit's renderer died. Discard the web view and offer one
        /// fresh launch; never reload the launch-code URL.
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            guard isCurrent(for: webView),
                  session.load.fail(.contentProcessTerminated, generation: generation) else { return }
            discardForFailure(webView, outcome: "content_process_terminated")
        }

        private func fail(_ webView: WKWebView, error: Error) {
            guard isCurrent(for: webView) else {
                discardStale(webView)
                return
            }
            session.load.didCancelProvisionalNavigation(generation: generation)
            let nsError = error as NSError
            guard let failure = AppContentLoadFailure.classify(
                domain: nsError.domain,
                code: nsError.code,
                isHeld: session.isHeld,
                hasCommittedDocument: session.load.revealed
            ),
                  session.load.fail(failure, generation: generation) else { return }
            discardForFailure(webView, outcome: failure.isOffline ? "offline" : "load_failed")
        }

        /// Layer 1b: a new window (`target=_blank`, `window.open`) passes the
        /// exact same top-level policy; nothing leaves for Safari.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            guard isCurrent(for: webView) else {
                discardStale(webView)
                return nil
            }
            switch session.policy?.evaluateNewWindow(
                url: navigationAction.request.url,
                sessionID: sessionID
            ) ?? .holdTopLevel(newlyHeld: false) {
            case .allow:
                let method = navigationAction.request.httpMethod?.uppercased() ?? "GET"
                if method != "GET"
                    || navigationAction.navigationType == .formSubmitted
                    || navigationAction.navigationType == .formResubmitted {
                    session.load.noteNonGETMainFrameNavigation(generation: generation)
                }
                if let target = navigationAction.request.url {
                    webView.load(URLRequest(url: target))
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
        func handleObservedURL(_ observedURL: URL?) {
            guard isCurrent() else {
                if let webView { discardStale(webView) }
                return
            }
            switch session.policy?.evaluateObservedDocumentURL(observedURL, sessionID: sessionID)
                ?? .holdTopLevel(newlyHeld: false) {
            case .allow:
                if let currentURL = webView?.url, currentURL != observedURL {
                    if case let .holdTopLevel(newlyHeld)? = session.policy?.evaluateObservedDocumentURL(
                        currentURL,
                        sessionID: sessionID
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
            guard isCurrent() else {
                if let webView { discardStale(webView) }
                return
            }
            let candidate = message.body as? String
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
