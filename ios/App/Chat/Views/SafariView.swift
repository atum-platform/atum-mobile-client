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

/// REL-B4 (App Store 3.1.1 / 3.1.3(b), owner decision 1 Dec 2026): a
/// third-party Atum app's own pages (Moon, Andy or any catalog app: a signed
/// route launch, a panel page, the app's terms). `SFSafariViewController`
/// cannot refuse a navigation, and an app's page may link to its own web
/// checkout, so these pages open in a `WKWebView` whose every navigation,
/// redirect and new window passes `LinkPolicy.appContentDecision`: payment
/// hosts and commerce paths (top-up, pricing, checkout, billing…) are
/// cancelled silently, with no words about buying elsewhere (3.1.1
/// anti-steering), and no page can hand off to another app or Safari. The
/// store is non-persistent: each signed launch is its own session, as before.
/// Message links and Atum's own legal pages keep `SafariView`.
struct AppContentBrowser: View {
    let url: URL
    let design: LiveDesign
    let close: () -> Void

    @State private var title = ""

    var body: some View {
        NavigationStack {
            AppContentWebView(url: url, title: $title)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(action: close) {
                            AtumVisualSystem(design: design).barIcon(.close)
                        }
                        .accessibilityLabel(design.text("shared.matrix-app-onboarding-copy.matrixAppOnboardingCopy.close"))
                        .accessibilityIdentifier("app-content.close")
                    }
                }
        }
        .accessibilityIdentifier("app-content.browser")
    }
}

private struct AppContentWebView: UIViewRepresentable {
    let url: URL
    @Binding var title: String

    func makeCoordinator() -> Coordinator { Coordinator(title: $title) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.allowsLinkPreview = false
        if LinkPolicy.appContentDecision(for: url) == .allow {
            view.load(URLRequest(url: url))
        }
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        private let title: Binding<String>

        init(title: Binding<String>) { self.title = title }

        func webView(_ webView: WKWebView,
                     decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let target = navigationAction.request.url,
                  LinkPolicy.appContentDecision(for: target) == .allow else {
                LiveFlowLog.session(.appContent, outcome: "navigation_blocked")
                return .cancel
            }
            return .allow
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            title.wrappedValue = webView.title ?? ""
        }

        /// A new window (`target=_blank`, `window.open`) opens in this page,
        /// through the same decision; nothing leaves for Safari.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let target = navigationAction.request.url, LinkPolicy.appContentDecision(for: target) == .allow {
                webView.load(URLRequest(url: target))
            } else {
                LiveFlowLog.session(.appContent, outcome: "navigation_blocked")
            }
            return nil
        }
    }
}
