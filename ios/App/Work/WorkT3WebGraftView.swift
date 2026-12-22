import AtumChat
import AtumNativeAPI
import SwiftUI
import UIKit
import WebKit

/// Real T3 Code mobile web graft for the personal Work tab (`REQ-MOBILE-WORK-GRAFT-NAV-01`).
///
/// Hosts a compact native Mac switcher bar above a top-level `WKWebView` backed by a
/// per-`(accountGeneration, hostID, sessionNonce)` `WKWebsiteDataStore.nonPersistent()`.
struct WorkT3WebGraftView: View {
    typealias P = MobileWorkPresentation

    let design: LiveDesign
    let store: WorkMobileSyncStore
    let priority: WorkRelayPriorityStore

    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var webLoading = false
    @State private var webLoadFailed = false
    @State private var showsPriority = false

    private var kit: AtumKit { design.kit }
    private var copy: WorkCopyResolver { WorkCopyResolver(design: design) }

    private var groundUIColor: UIColor {
        UIColor(kit.color(.ground, scheme: scheme))
    }

    private var selectedHost: WorkMobileSyncHost? {
        // A Mac that was just removed is not replaced by another's name.
        store.selectedHost ?? (store.endedHostName == nil ? store.orderedHosts.first : nil)
    }

    private var selectedHostName: String {
        selectedHost?.displayName ?? store.controlHostName ?? copy.pinned(.work)
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Rectangle()
                .fill(kit.color(.line, scheme: scheme))
                .frame(height: 1)
            contentArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(kit.color(.ground, scheme: scheme))
        .toolbar(.hidden, for: .navigationBar)
        .accessibilityIdentifier("work.graft.root")
        .task(id: store.isOffline) {
            // Account changes remount this view. A foreground tick must not restart
            // an exchange or bypass the one-retry limit after a /pair failure.
            guard !Task.isCancelled else { return }
            if store.phase == .idle {
                await store.loadAndConnect()
            } else {
                await store.revalidateActivePeer()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await store.revalidateActivePeer() } }
        }
        // The order arrives beside the page, never ahead of it, and only
        // re-sorts the Macs: the one in use stays.
        .task(id: priority.generation) {
            if priority.savedOrder == nil { await priority.load() }
        }
        .onChange(of: priority.savedOrder, initial: true) { _, order in
            store.applyPriority(order)
        }
        .atumSheet(isPresented: $showsPriority) {
            NavigationStack {
                WorkMacPriorityPage(design: design, store: priority)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button { showsPriority = false } label: { AtumVisualSystem(design: design).barIcon(.close) }
                                .accessibilityLabel(ChatCopy.text(design, .dismiss))
                                .accessibilityIdentifier("work.priority.close")
                        }
                    }
            }
        }
    }

    // MARK: - Compact Top Bar

    private var topBar: some View {
        HStack(spacing: kit.space(.s2)) {
            hostSwitcherControl
            Spacer(minLength: 0)
            reloadButton
        }
        .padding(.horizontal, kit.space(.s3))
        .padding(.vertical, kit.space(.s1))
        .background(kit.color(.ground, scheme: scheme))
    }

    @ViewBuilder
    private var hostSwitcherControl: some View {
        if store.hosts.count > 1 {
            Menu {
                ForEach(store.orderedHosts) { host in
                    Button {
                        webLoadFailed = false
                        Task { await store.selectHost(host.deviceServiceId) }
                    } label: {
                        HStack {
                            Text(verbatim: hostMenuTitle(host))
                            if host.deviceServiceId == store.selectedHostID {
                                Image(design.symbol(AtumGlyph.check.rawValue))
                            }
                        }
                    }
                }
                Divider()
                Button(MultiMacText.text(design, .prioritySectionTitle)) { showsPriority = true }
                    .accessibilityIdentifier("work.graft.priority")
            } label: {
                hostPill(showChevron: true)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("work.graft.switcher")
        } else {
            hostPill(showChevron: false)
                .accessibilityIdentifier("work.graft.host")
        }
    }

    private func hostPill(showChevron: Bool) -> some View {
        HStack(spacing: kit.space(.s2)) {
            Circle()
                .fill(statusDotColor(for: selectedHost))
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            Text(verbatim: selectedHostName)
                .font(kit.font(.callout))
                .foregroundStyle(kit.color(.ink, scheme: scheme))
                .lineLimit(1)
                .truncationMode(.tail)
            if let state = store.controlState {
                Text(verbatim: MultiMacText.text(design, state.badge))
                    .font(kit.font(.caption))
                    .foregroundStyle(kit.color(.ink3, scheme: scheme))
                    .lineLimit(1)
            }
            if showChevron {
                Image(design.symbol(AtumGlyph.chevronUpDown.rawValue))
                    .font(kit.font(.caption))
                    .foregroundStyle(kit.color(.ink3, scheme: scheme))
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, kit.space(.s3))
        .padding(.vertical, kit.space(.s1))
        .background(kit.color(.fillQuiet, scheme: scheme), in: Capsule())
    }

    private var reloadButton: some View {
        Button {
            webLoadFailed = false
            Task { await store.reload() }
        } label: {
            Group {
                if isBusy {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(design.symbol("Refresh"))
                        .font(kit.font(.callout))
                        .foregroundStyle(kit.color(.ink2, scheme: scheme))
                }
            }
            .frame(width: 36, height: 36)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .accessibilityLabel(copy.pinned(.refresh))
        .accessibilityIdentifier("work.graft.reload")
    }

    private var isBusy: Bool {
        switch store.phase {
        case .loadingHosts, .connecting: return true
        case .ready: return webLoading
        default: return false
        }
    }

    private func statusDotColor(for host: WorkMobileSyncHost?) -> Color {
        guard let host else { return kit.color(.ink3, scheme: scheme) }
        if host.isOnlineAndReachable { return kit.color(.ok, scheme: scheme) }
        if host.livenessState == .sleeping { return kit.color(.warn, scheme: scheme) }
        return kit.color(.ink3, scheme: scheme)
    }

    private func hostMenuTitle(_ host: WorkMobileSyncHost) -> String {
        let status: String
        if host.isOnlineAndReachable {
            status = copy.pending(.hostOnline)
        } else if host.livenessState == .sleeping {
            status = copy.pending(.hostAsleep)
        } else if host.livenessState == .unknown {
            status = MultiMacText.text(design, .priorityStatusUnknown)
        } else {
            status = copy.pinned(.offline)
        }
        let rank = store.ranks.rank(host.deviceServiceId).map {
            MultiMacText.text(design, .priorityRankLabel, rank: $0)
        }
        return [rank, host.displayName, status].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: - Main Content

    @ViewBuilder
    private var contentArea: some View {
        switch store.phase {
        case .idle, .loadingHosts, .connecting:
            loadingStateView
        case let .ready(session):
            if webLoadFailed {
                stateCard(
                    title: copy.pending(.errorMacUnreachableTitle, .text(session.hostName)),
                    body: copy.pending(.errorMacUnreachableBody),
                    footnote: nil,
                    tone: .attention,
                    showRetry: true
                )
            } else {
                ZStack {
                    WorkT3WebViewRepresentable(
                        session: session,
                        groundColor: groundUIColor,
                        onLoadingChanged: { loading in
                            if store.activeSession?.sessionNonce == session.sessionNonce { webLoading = loading }
                        },
                        onLoadFailed: {
                            if store.activeSession?.sessionNonce == session.sessionNonce { webLoadFailed = true }
                        },
                        onSessionExpired: {
                            Task { await store.handleSessionExpired(for: session.sessionNonce) }
                        }
                    )
                    .id(WebViewIdentity(
                        accountGeneration: store.accountGeneration,
                        hostID: session.hostID,
                        sessionNonce: session.sessionNonce
                    ))
                    if webLoading {
                        loadingStateView
                            .background(kit.color(.ground, scheme: scheme))
                    }
                }
            }
        case .noHosts:
            stateCard(
                title: copy.pending(.emptyNoMacTitle),
                body: copy.pending(.emptyNoMacBody),
                footnote: nil,
                tone: .neutral,
                showRetry: true
            )
        case let .hostUnavailable(host):
            let sleeping = host.livenessState == .sleeping
            stateCard(
                title: copy.pending(sleeping ? .emptyMacAsleepTitle : .emptyMacOfflineTitle,
                                    .text(host.displayName)),
                body: copy.pending(sleeping ? .emptyMacAsleepBody : .emptyMacOfflineBody),
                footnote: copy(P.lastSeen(host.lastSeenAt, now: Date(), language: copy.language)),
                tone: .neutral,
                showRetry: true
            )
        case .offline:
            stateCard(
                title: copy.pending(.errorPhoneOfflineTitle),
                body: copy.pending(.errorPhoneOfflineBody),
                footnote: nil,
                tone: .attention,
                showRetry: true
            )
        case let .failed(error):
            if let state = store.controlState {
                controlCard(state)
            } else {
                let presentation = errorPresentation(for: error)
                stateCard(
                    title: presentation.title,
                    body: presentation.body,
                    footnote: nil,
                    tone: presentation.tone,
                    showRetry: presentation.showRetry
                )
            }
        }
    }

    /// The locked words for a peer state: removed, expired, needs an update
    /// and could-not-check never stand in for each other.
    private func controlCard(_ state: WorkPeerControlState) -> some View {
        stateCard(
            title: controlText(state.title(named: store.controlHostName != nil)),
            body: state.body(named: store.controlHostName != nil).map { controlText($0) },
            footnote: nil,
            tone: .attention,
            showRetry: state.action != nil,
            retryTitle: state.action.map { controlText($0) }
        )
        .accessibilityIdentifier(state.badge.rawValue)
    }

    private func controlText(_ key: MultiMacCopy.Key) -> String {
        MultiMacText.text(design, key, macName: store.controlHostName)
    }

    private var loadingText: String {
        store.controlState.map { controlText($0.title(named: store.controlHostName != nil)) } ?? copy.pinned(.loading)
    }

    private var loadingStateView: some View {
        VStack(spacing: kit.space(.s3)) {
            ProgressView()
            Text(verbatim: loadingText)
                .multilineTextAlignment(.center)
                .font(kit.font(.callout))
                .foregroundStyle(kit.color(.ink2, scheme: scheme))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func stateCard(
        title: String,
        body: String?,
        footnote: String?,
        tone: P.Tone,
        showRetry: Bool,
        retryTitle: String? = nil
    ) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: kit.space(.s3)) {
                VStack(alignment: .leading, spacing: kit.space(.s1)) {
                    Text(verbatim: title)
                        .font(kit.font(.bodyStrong))
                        .foregroundStyle(kit.color(.ink, scheme: scheme))
                    if let body, !body.isEmpty {
                        Text(verbatim: body)
                            .font(kit.font(.callout))
                            .foregroundStyle(kit.color(.ink2, scheme: scheme))
                    }
                    if let footnote, !footnote.isEmpty {
                        Text(verbatim: footnote)
                            .font(kit.font(.caption))
                            .foregroundStyle(kit.color(.ink3, scheme: scheme))
                    }
                }
                .padding(kit.space(.s4))
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    kit.color(tone == .danger ? .dangerFill : (tone == .attention ? .warnFill : .surface),
                              scheme: scheme),
                    in: RoundedRectangle(cornerRadius: kit.phoneRadius(.lg), style: .continuous)
                )

                if showRetry {
                    Button(retryTitle ?? copy.pinned(.tryAgain)) {
                        webLoadFailed = false
                        Task { await store.reload() }
                    }
                    .buttonStyle(AtumKitButtonStyle(kind: .secondary, height: .regular))
                    .accessibilityIdentifier("work.graft.retry")
                }
            }
            .padding(kit.space(.s4))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The states the lock has no words for; `controlCard` draws the rest.
    private func errorPresentation(
        for error: WorkMobileSyncError
    ) -> (title: String, body: String?, tone: P.Tone, showRetry: Bool) {
        switch error {
        case .server(.capabilityOff), .server(.callerDenied):
            return (copy.pending(.errorFeatureUnavailableTitle),
                    copy.pending(.errorFeatureUnavailableBody), .neutral, false)
        case .server(.companyHostRestricted):
            return (copy.pending(.hostRestrictedTitle, .text(selectedHostName)),
                    copy.pending(.hostRestrictedBody), .attention, false)
        case .server(.rateLimited):
            return (copy.pinned(.rateLimited), nil, .attention, true)
        case .server(.targetOffline), .server(.targetUnavailable), .invalidEndpoint, .redirectRefused:
            return (copy.pending(.errorMacUnreachableTitle, .text(selectedHostName)),
                    copy.pending(.errorMacUnreachableBody), .attention, true)
        default:
            return (copy.pending(.errorGenericTitle), copy.pending(.errorGenericBody), .attention, true)
        }
    }
}

private struct WebViewIdentity: Hashable {
    let accountGeneration: UInt64
    let hostID: String
    let sessionNonce: UInt64
}

// MARK: - Top-Level Scoped WKWebView

private struct WorkT3WebViewRepresentable: UIViewRepresentable {
    let session: WorkMobileSyncBrowserSession
    let groundColor: UIColor
    let onLoadingChanged: @MainActor (Bool) -> Void
    let onLoadFailed: @MainActor () -> Void
    let onSessionExpired: @MainActor () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            session: session,
            onLoadingChanged: onLoadingChanged,
            onLoadFailed: onLoadFailed,
            onSessionExpired: onSessionExpired
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.allowsInlineMediaPlayback = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = true
        webView.backgroundColor = groundColor
        webView.scrollView.backgroundColor = groundColor
        webView.allowsBackForwardNavigationGestures = true
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator

        context.coordinator.start(webView: webView)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        if webView.backgroundColor != groundColor { webView.backgroundColor = groundColor }
        if webView.scrollView.backgroundColor != groundColor {
            webView.scrollView.backgroundColor = groundColor
        }
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.teardown(webView)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        private let session: WorkMobileSyncBrowserSession
        private let onLoadingChanged: @MainActor (Bool) -> Void
        private let onLoadFailed: @MainActor () -> Void
        private let onSessionExpired: @MainActor () -> Void

        private var bootstrapTask: Task<Void, Never>?
        private var urlObservation: NSKeyValueObservation?
        private var isTornDown = false
        private var didSignalExpiry = false
        private var hasDocument = false

        init(
            session: WorkMobileSyncBrowserSession,
            onLoadingChanged: @escaping @MainActor (Bool) -> Void,
            onLoadFailed: @escaping @MainActor () -> Void,
            onSessionExpired: @escaping @MainActor () -> Void
        ) {
            self.session = session
            self.onLoadingChanged = onLoadingChanged
            self.onLoadFailed = onLoadFailed
            self.onSessionExpired = onSessionExpired
        }

        func start(webView: WKWebView) {
            urlObservation = webView.observe(\.url, options: [.new]) { [weak self] view, change in
                guard let url = change.newValue ?? nil else { return }
                Task { @MainActor [weak self, weak view] in
                    guard let self, let view, !self.isTornDown else { return }
                    if WorkMobileSyncEndpointValidator.isSameOrigin(url, origin: self.session.originURL),
                       Self.isPairPath(url.path) {
                        view.stopLoading()
                        self.triggerSessionExpiredOnce()
                    }
                }
            }
            let cookies = session.makeCookies()
            let originURL = session.originURL
            bootstrapTask = Task { @MainActor [weak self, weak webView] in
                guard let self, let webView, !self.isTornDown else { return }
                self.onLoadingChanged(true)
                let cookieStore = webView.configuration.websiteDataStore.httpCookieStore
                for cookie in cookies {
                    guard !self.isTornDown, !Task.isCancelled else { return }
                    await cookieStore.setCookie(cookie)
                    if self.isTornDown || Task.isCancelled {
                        await cookieStore.deleteCookie(cookie)
                        return
                    }
                }
                guard !self.isTornDown, !Task.isCancelled else { return }
                var request = URLRequest(url: originURL)
                request.cachePolicy = .reloadIgnoringLocalCacheData
                webView.load(request)
            }
        }

        func teardown(_ webView: WKWebView) {
            isTornDown = true
            bootstrapTask?.cancel()
            bootstrapTask = nil
            urlObservation?.invalidate()
            urlObservation = nil
            webView.stopLoading()
            webView.navigationDelegate = nil
            webView.uiDelegate = nil
            webView.configuration.websiteDataStore.removeData(
                ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                modifiedSince: .distantPast
            ) {}
        }

        private func triggerSessionExpiredOnce() {
            guard !isTornDown, !didSignalExpiry else { return }
            didSignalExpiry = true
            onLoadingChanged(false)
            onSessionExpired()
        }

        static func isPairPath(_ path: String) -> Bool {
            path == "/pair" || path.hasPrefix("/pair/")
        }

        // MARK: WKNavigationDelegate

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            guard !isTornDown, !didSignalExpiry, let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
            if WorkMobileSyncEndpointValidator.isSameOrigin(url, origin: session.originURL) {
                if isMainFrame, Self.isPairPath(url.path) {
                    decisionHandler(.cancel)
                    triggerSessionExpiredOnce()
                    return
                }
                decisionHandler(.allow)
                return
            }
            if !isMainFrame, url.absoluteString == "about:blank" {
                decisionHandler(.allow)
                return
            }
            if isMainFrame, navigationAction.navigationType == .linkActivated || navigationAction.targetFrame == nil {
                openExternalLink(url)
            }
            decisionHandler(.cancel)
            if navigationAction.targetFrame?.isMainFrame == true { refusedDocument() }
        }

        // A refused redirect may only report WebKit's policy cancellation. Leave
        // a committed page intact, or show Retry if even the first load was refused.
        private func refusedDocument() {
            guard !isTornDown, !didSignalExpiry else { return }
            onLoadingChanged(false)
            if !hasDocument { onLoadFailed() }
        }

        private func openExternalLink(_ url: URL) {
            guard url.user == nil, url.password == nil,
                  case .openInApp = LinkPolicy.decision(for: url) else { return }
            UIApplication.shared.open(url)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse,
            decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void
        ) {
            guard !isTornDown, !didSignalExpiry, let url = navigationResponse.response.url,
                  WorkMobileSyncEndpointValidator.isSameOrigin(url, origin: session.originURL) else {
                decisionHandler(.cancel)
                if navigationResponse.isForMainFrame { refusedDocument() }
                return
            }
            if navigationResponse.isForMainFrame, Self.isPairPath(url.path) {
                decisionHandler(.cancel)
                triggerSessionExpiredOnce()
                return
            }
            if navigationResponse.isForMainFrame,
               let http = navigationResponse.response as? HTTPURLResponse, http.statusCode >= 400 {
                decisionHandler(.cancel)
                // The Mac refused this page's session: retire it with its
                // cookies and ask the platform again, never a plain Retry.
                if http.statusCode == 401 || http.statusCode == 403 {
                    triggerSessionExpiredOnce()
                } else {
                    refusedDocument()
                }
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            hasDocument = true
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            guard !isTornDown else { return }
            onLoadingChanged(true)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !isTornDown else { return }
            onLoadingChanged(false)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            handleNavigationError(error)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            handleNavigationError(error)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            guard !isTornDown else { return }
            onLoadingChanged(false)
            onLoadFailed()
        }

        private func handleNavigationError(_ error: Error) {
            guard !isTornDown, !didSignalExpiry else { return }
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled {
                return
            }
            if nsError.domain == "WebKitErrorDomain", nsError.code == 102 {
                return
            }
            onLoadingChanged(false)
            onLoadFailed()
        }

        // MARK: WKUIDelegate

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            guard !isTornDown, !didSignalExpiry, let url = navigationAction.request.url else { return nil }
            if WorkMobileSyncEndpointValidator.isSameOrigin(url, origin: session.originURL) {
                if Self.isPairPath(url.path) {
                    triggerSessionExpiredOnce()
                } else {
                    webView.load(URLRequest(url: url))
                }
            } else {
                openExternalLink(url)
            }
            return nil
        }
    }
}
