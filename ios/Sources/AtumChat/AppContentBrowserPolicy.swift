import Foundation

/// Pure-Swift session and enforcement state machine for `AppContentBrowser`
/// (Stage A4-S0).
///
/// Enforces exact top-level `https` origin pinning and path + fragment/hash
/// commerce rules across all three WebKit layers:
/// 1. `decidePolicyFor navigationAction` and `createWebViewWith` (new window),
/// 2. `decidePolicyFor navigationResponse` (before commit, blocking redirects),
/// 3. `WKWebView.url` KVO observation on the active document (plus optional
///    cooperative document-start History/hash observer preflight).
///
/// Any top-level violation transitions immediately and fail-closed into `.held`
/// so the UI can cover the sheet with an opaque native hold and discard the
/// compromised `WKWebView`. Recovery is explicit user action only: Close, or
/// returning to the fresh known-allowed initial entry URL in a brand-new
/// non-persistent `WKWebView` (incrementing `sessionID`).
///
/// Residual honesty: URL-only gating cannot prevent URL-less in-page commerce
/// (for example an inline checkout modal that never changes `location`);
/// reviewed non-commerce app surfaces remain required.
public struct AppContentBrowserPolicy: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        /// A live non-persistent `WKWebView` keyed by `sessionID` is showing
        /// allowed content for `allowedOrigin`.
        case active(sessionID: Int)
        /// Fail-closed opaque native hold. No `WKWebView` is mounted and no
        /// automatic timer or blind `goBack()` reveals the page.
        case held
    }

    public enum EnforcementOutcome: Equatable, Sendable {
        /// Navigation or document URL satisfies policy for the active session.
        case allow
        /// Non-main-frame (subframe) navigation violated policy: cancel the
        /// subframe request and log `navigation_blocked`, keeping the allowed
        /// top-level document active.
        case blockSubframe
        /// Top-level navigation, response, new window, or observed document URL
        /// violated policy (or arrived for a stale/held session): cancel,
        /// quarantine/discard the `WKWebView`, and present the opaque native
        /// hold. `newlyHeld` is true only on the transition into `.held`.
        case holdTopLevel(newlyHeld: Bool)
    }

    /// Script message handler name for the optional cooperative page-world
    /// document-start History/hash observer. Native delegate + KVO layers
    /// remain authoritative; JS messages can only trigger a native re-check
    /// and can never grant permission.
    public static let cooperativeHandlerName = "atumAppContentNavigation"

    /// Optional cooperative page-world `.atDocumentStart` observer script for
    /// main-frame SPA `history.pushState` / `history.replaceState` /
    /// `hashchange` / `popstate` transitions. Injects no privileged globals and
    /// never blocks or mutates page state on its own.
    public static let cooperativeNavigationObserverScript: String = """
    (function() {
      if (window !== window.top) { return; }
      var notify = function(candidate) {
        try {
          var handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(cooperativeHandlerName);
          if (!handler) { return; }
          var href = candidate == null ? window.location.href : new URL(String(candidate), window.location.href).href;
          handler.postMessage(href);
        } catch (_) {}
      };
      var wrap = function(name) {
        var original = window.history && window.history[name];
        if (typeof original !== 'function') { return; }
        window.history[name] = function() {
          var result = original.apply(this, arguments);
          notify(window.location.href);
          return result;
        };
      };
      wrap('pushState');
      wrap('replaceState');
      window.addEventListener('hashchange', function() { notify(window.location.href); }, { passive: true });
      window.addEventListener('popstate', function() { notify(window.location.href); }, { passive: true });
    })();
    """

    /// Path segments that indicate a one-time launch or authentication handoff
    /// endpoint whose URL must never be replayed on return from a hold.
    private static let nonReplayablePathSegments: Set<String> = [
        "launch", "callback", "auth", "sso", "redeem", "exchange",
    ]

    /// Whether `url` is a static, query-free, non-launch entry that may safely
    /// be loaded again in a fresh non-persistent `WKWebView` when a caller
    /// explicitly opts in. One-time signed launch URLs (any query string or
    /// launch/auth path segment) are always Close-only until the caller can
    /// mint a fresh signed launch.
    public static func isDirectReturnSafe(url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true) else {
            return false
        }
        if components.query != nil {
            return false
        }
        let segments = components.path
            .lowercased()
            .split(separator: "/")
            .map(String.init)
        return !segments.contains(where: { nonReplayablePathSegments.contains($0) })
    }

    /// Who started the session, as the caller declares it (never inferred
    /// from the URL). On a registered app origin top-level documents must be
    /// reviewed paths (`LinkPolicy.isReviewedAppPage`); only a verified
    /// caller's own entry is admitted beyond them.
    public enum Entry: Equatable, Sendable {
        /// A link (chat, shared links, an app chat's links): no exemption.
        case link
        /// The signed route launch (`AppContentLaunch`): the launch URL's
        /// path, any query, for the policy's life (the app redirects from it
        /// to the route; the endpoint itself refuses unreviewed routes).
        case signedLaunch
        /// A declared legal page (catalog / copy-export terms or privacy):
        /// exactly its path and query; any fragment.
        case legalPage
    }

    public let initialURL: URL
    public let allowedOrigin: LinkPolicy.HTTPSOrigin?
    public let entry: Entry
    public let canReturnToInitialEntry: Bool
    public private(set) var state: State
    private var nextSessionID: Int

    /// Creates an enforcement policy for `initialURL`.
    /// - Parameters:
    ///   - initialURL: Entry URL pinned for the sheet session.
    ///   - allowsDirectReturn: Whether the caller guarantees `initialURL` is a
    ///     non-signed, static entry safe to reopen directly from a hold.
    ///     Defaults to `false` (Close-only) so signed/one-time launch entries
    ///     never replay a launch code. Even when `true`, query-bearing or
    ///     launch/auth-path URLs remain Close-only.
    public init(initialURL: URL, allowsDirectReturn: Bool = false, entry: Entry = .link) {
        self.initialURL = initialURL
        self.entry = entry
        let origin = LinkPolicy.HTTPSOrigin(url: initialURL)
        let allowed = origin != nil && LinkPolicy.appContentDecision(
            for: initialURL,
            isMainFrame: true,
            allowedOrigin: origin
        ) == .allow && Self.admitsTopLevel(initialURL, entry: entry, initialURL: initialURL)
        self.allowedOrigin = allowed ? origin : nil
        self.canReturnToInitialEntry = allowed
            && allowsDirectReturn
            && Self.isDirectReturnSafe(url: initialURL)
        if allowed {
            self.state = .active(sessionID: 1)
            self.nextSessionID = 2
        } else {
            self.state = .held
            self.nextSessionID = 1
        }
    }

    public var isHeld: Bool { state == .held }

    /// Layer 1: `decidePolicyFor navigationAction`.
    public mutating func evaluateNavigationAction(
        url: URL?,
        isMainFrame: Bool,
        sessionID: Int
    ) -> EnforcementOutcome {
        evaluate(url: url, isMainFrame: isMainFrame, sessionID: sessionID)
    }

    /// Layer 1b: `createWebViewWith` (new window / `target=_blank` / `window.open`).
    /// Always evaluated under top-level policy; never allows Safari handoff.
    public mutating func evaluateNewWindow(
        url: URL?,
        sessionID: Int
    ) -> EnforcementOutcome {
        evaluate(url: url, isMainFrame: true, sessionID: sessionID)
    }

    /// Layer 2: `decidePolicyFor navigationResponse`, validating the final
    /// response URL before commit so redirects cannot bypass preflight.
    public mutating func evaluateNavigationResponse(
        url: URL?,
        isForMainFrame: Bool,
        sessionID: Int
    ) -> EnforcementOutcome {
        evaluate(url: url, isMainFrame: isForMainFrame, sessionID: sessionID)
    }

    /// Layer 3: authoritative `WKWebView.url` KVO observation on the active
    /// document (catches SPA `history.pushState` / `replaceState` and
    /// `location.hash` changes that bypass `WKNavigationDelegate`).
    public mutating func evaluateObservedDocumentURL(
        _ url: URL?,
        sessionID: Int
    ) -> EnforcementOutcome {
        guard state == .active(sessionID: sessionID) else {
            return .holdTopLevel(newlyHeld: false)
        }
        // A nil URL (e.g. before initial commit or on an offline load error)
        // carries no navigable document; any non-nil URL must pass top-level
        // exact-origin + path + fragment checks.
        guard let url else { return .allow }
        return evaluate(url: url, isMainFrame: true, sessionID: sessionID)
    }

    /// Layer 3b: optional cooperative JS preflight notification from the main
    /// frame. Invalid or unparseable candidates still fail closed when non-empty.
    public mutating func evaluateCooperativePreflight(
        urlString: String?,
        isMainFrame: Bool,
        sessionID: Int
    ) -> EnforcementOutcome {
        guard isMainFrame else { return .allow }
        guard state == .active(sessionID: sessionID) else {
            return .holdTopLevel(newlyHeld: false)
        }
        guard let urlString, !urlString.isEmpty else { return .allow }
        guard let url = URL(string: urlString) else {
            state = .held
            return .holdTopLevel(newlyHeld: true)
        }
        return evaluate(url: url, isMainFrame: true, sessionID: sessionID)
    }

    /// Explicit user return to the fresh known-allowed initial entry URL in a
    /// brand-new non-persistent `WKWebView` session. Returns the new
    /// `sessionID` if the initial entry is still admissible, or `nil` (staying
    /// `.held`) if it is not.
    @discardableResult
    public mutating func returnToInitialEntry() -> Int? {
        guard canReturnToInitialEntry,
              let allowedOrigin,
              LinkPolicy.appContentDecision(
                  for: initialURL,
                  isMainFrame: true,
                  allowedOrigin: allowedOrigin
              ) == .allow,
              Self.admitsTopLevel(initialURL, entry: entry, initialURL: initialURL) else {
            state = .held
            return nil
        }
        let sessionID = nextSessionID
        nextSessionID += 1
        state = .active(sessionID: sessionID)
        return sessionID
    }

    private mutating func evaluate(
        url: URL?,
        isMainFrame: Bool,
        sessionID: Int
    ) -> EnforcementOutcome {
        guard state == .active(sessionID: sessionID) else {
            return .holdTopLevel(newlyHeld: false)
        }
        guard let url,
              LinkPolicy.appContentDecision(
                  for: url,
                  isMainFrame: isMainFrame,
                  allowedOrigin: allowedOrigin
              ) == .allow,
              // iOS reviewed-route allow-list: a top-level document on a
              // registered app origin stays on reviewed paths (or the entry).
              !isMainFrame || Self.admitsTopLevel(url, entry: entry, initialURL: initialURL) else {
            if isMainFrame {
                state = .held
                return .holdTopLevel(newlyHeld: true)
            }
            return .blockSubframe
        }
        return .allow
    }

    /// The reviewed-path rule plus the declared entry's exemption.
    static func admitsTopLevel(_ url: URL, entry: Entry, initialURL: URL) -> Bool {
        if LinkPolicy.isReviewedAppPage(url) { return true }
        guard LinkPolicy.HTTPSOrigin(url: url) == LinkPolicy.HTTPSOrigin(url: initialURL) else { return false }
        let samePath = LinkPolicy.AppOrigins.routePath(url.path) == LinkPolicy.AppOrigins.routePath(initialURL.path)
        switch entry {
        case .link:
            return false
        case .signedLaunch:
            return samePath
        case .legalPage:
            return samePath && url.query == initialURL.query
        }
    }
}
