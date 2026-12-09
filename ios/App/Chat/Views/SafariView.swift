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
    static let back = "desktop.common.back"
}

@MainActor
@Observable
private final class AppContentBrowserSession {
    var policy: AppContentBrowserPolicy
    var title: String = ""

    @ObservationIgnored private var loggedInitialHold = false

    init(initialURL: URL, allowsDirectReturn: Bool = false) {
        self.policy = AppContentBrowserPolicy(
            initialURL: initialURL,
            allowsDirectReturn: allowsDirectReturn
        )
    }

    func reset(for newURL: URL, allowsDirectReturn: Bool = false) {
        policy = AppContentBrowserPolicy(
            initialURL: newURL,
            allowsDirectReturn: allowsDirectReturn
        )
        title = ""
        loggedInitialHold = false
    }

    func logInitialHoldIfNeeded() {
        guard policy.isHeld, !loggedInitialHold else { return }
        loggedInitialHold = true
        LiveFlowLog.session(.appContent, outcome: "navigation_blocked")
    }

    func returnToInitialEntry() {
        title = ""
        policy.returnToInitialEntry()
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
/// the compromised `WKWebView`. Explicit return is only via Close or loading
/// the fresh known-allowed initial entry in a brand-new non-persistent
/// `WKWebView` (no blind `goBack()`, no reload of offending URLs, no timeout
/// auto-reveal).
///
/// Residual boundary: URL-only gating cannot prevent URL-less in-page commerce,
/// so reviewed non-commerce app surfaces remain required.
struct AppContentBrowser: View {
    let url: URL
    let design: LiveDesign
    let allowsDirectReturn: Bool
    let close: () -> Void

    @Environment(\.colorScheme) private var scheme
    @State private var session: AppContentBrowserSession

    init(
        url: URL,
        design: LiveDesign,
        allowsDirectReturn: Bool = false,
        close: @escaping () -> Void
    ) {
        self.url = url
        self.design = design
        self.allowsDirectReturn = allowsDirectReturn
        self.close = close
        _session = State(
            initialValue: AppContentBrowserSession(
                initialURL: url,
                allowsDirectReturn: allowsDirectReturn
            )
        )
    }

    var body: some View {
        NavigationStack {
            ZStack {
                if case let .active(sessionID) = session.policy.state {
                    AppContentWebView(
                        url: session.policy.initialURL,
                        sessionID: sessionID,
                        session: session
                    )
                    .id(sessionID)
                    .ignoresSafeArea(edges: .bottom)
                }
                if session.policy.isHeld {
                    opaqueHoldView
                }
            }
            .navigationTitle(session.policy.isHeld ? "" : session.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: close) {
                        AtumVisualSystem(design: design).barIcon(.close)
                    }
                    .accessibilityLabel(design.text(AppContentBrowserCopy.close))
                    .accessibilityIdentifier("app-content.close")
                }
            }
        }
        .atumDesign(design)
        .onAppear { session.logInitialHoldIfNeeded() }
        .onChange(of: url) { _, newURL in
            session.reset(for: newURL, allowsDirectReturn: allowsDirectReturn)
            session.logInitialHoldIfNeeded()
        }
        .accessibilityIdentifier("app-content.browser")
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
        .background(AtumVisualSystem(design: design).color(.ground, scheme: scheme).ignoresSafeArea())
        .accessibilityIdentifier("app-content.hold")
    }

    @ViewBuilder
    private var holdActions: some View {
        if session.policy.canReturnToInitialEntry {
            Button(design.text(AppContentBrowserCopy.back)) {
                session.returnToInitialEntry()
            }
            .buttonStyle(.atumSecondary)
            .accessibilityIdentifier("app-content.hold.return")
        }
        Button(design.text(AppContentBrowserCopy.close), action: close)
            .buttonStyle(AtumKitButtonStyle(kind: .primary, height: .regular))
            .accessibilityIdentifier("app-content.hold.close")
    }
}

private struct AppContentWebView: UIViewRepresentable {
    let url: URL
    let sessionID: Int
    let session: AppContentBrowserSession

    func makeCoordinator() -> Coordinator {
        Coordinator(session: session, sessionID: sessionID)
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
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.allowsLinkPreview = false
        context.coordinator.attach(to: view)

        if LinkPolicy.appContentDecision(
            for: url,
            isMainFrame: true,
            allowedOrigin: session.policy.allowedOrigin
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
            let activeSessionID = self.sessionID
            Task { @MainActor in
                if case let .holdTopLevel(newlyHeld) = session.policy.evaluateNavigationAction(
                    url: targetURL,
                    isMainFrame: true,
                    sessionID: activeSessionID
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
        private let sessionID: Int
        private weak var webView: WKWebView?
        private var urlObservation: NSKeyValueObservation?

        init(session: AppContentBrowserSession, sessionID: Int) {
            self.session = session
            self.sessionID = sessionID
        }

        func attach(to view: WKWebView) {
            webView = view
            urlObservation?.invalidate()
            urlObservation = view.observe(\.url, options: [.new]) { [weak self] _, change in
                let observedURL: URL? = change.newValue ?? nil
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        self?.handleObservedURL(observedURL)
                    }
                } else {
                    Task { @MainActor [weak self] in
                        self?.handleObservedURL(observedURL)
                    }
                }
            }
        }

        func teardown(_ view: WKWebView?) {
            urlObservation?.invalidate()
            urlObservation = nil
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
            session.title = ""
            if newlyHeld {
                LiveFlowLog.session(.appContent, outcome: "navigation_blocked")
            }
        }

        /// Layer 1: precheck every navigation action against top-level exact
        /// origin + path + fragment policy (or subframe policy for non-main
        /// frames).
        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
            switch session.policy.evaluateNavigationAction(
                url: navigationAction.request.url,
                isMainFrame: isMainFrame,
                sessionID: sessionID
            ) {
            case .allow:
                return .allow
            case .blockSubframe:
                LiveFlowLog.session(.appContent, outcome: "navigation_blocked")
                return .cancel
            case let .holdTopLevel(newlyHeld):
                quarantine(webView, newlyHeld: newlyHeld)
                return .cancel
            }
        }

        /// Layer 2: validate the final response URL before commit so server
        /// redirects cannot bypass Layer 1 preflight.
        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            switch session.policy.evaluateNavigationResponse(
                url: navigationResponse.response.url,
                isForMainFrame: navigationResponse.isForMainFrame,
                sessionID: sessionID
            ) {
            case .allow:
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
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            handleObservedURL(webView.url)
            guard session.policy.state == .active(sessionID: sessionID) else { return }
            session.title = webView.title ?? ""
        }

        /// Layer 1b: a new window (`target=_blank`, `window.open`) passes the
        /// exact same top-level policy; nothing leaves for Safari.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            switch session.policy.evaluateNewWindow(
                url: navigationAction.request.url,
                sessionID: sessionID
            ) {
            case .allow:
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
            switch session.policy.evaluateObservedDocumentURL(observedURL, sessionID: sessionID) {
            case .allow:
                if let currentURL = webView?.url, currentURL != observedURL {
                    if case let .holdTopLevel(newlyHeld) = session.policy.evaluateObservedDocumentURL(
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
            let candidate = message.body as? String
            switch session.policy.evaluateCooperativePreflight(
                urlString: candidate,
                isMainFrame: message.frameInfo.isMainFrame,
                sessionID: sessionID
            ) {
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
