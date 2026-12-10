import Foundation

/// The one gate for every link tap in a chat (plan B17, §4.2 item 6): links
/// in answers, notices and message text, and (from S5) bot buttons. The view
/// asks it before opening anything, and opens allowed links inside the app
/// in `SFSafariViewController` (§4.5), never in the Safari app.
///
/// Proton packs are sold only through Apple in-app purchase (App Review
/// 3.1.1); third-party payment pages (`purchaseHosts`) and an app's purchase
/// route never open. The chat shows the held-link line instead (exported copy,
/// `src.matrix.mobile-copy.mobileChatCopy.linkHeld`).
public enum LinkPolicy {
    /// What a tap on a link does.
    public enum Decision: Equatable, Hashable, Sendable {
        /// An ordinary web page: open it in the app.
        case openInApp(URL)
        /// A purchase page or route: never opened on iOS; the held-link line
        /// shows instead.
        case hold
        /// Not a web link (another scheme, no host, unparsable): nothing
        /// happens. Markdown parsing already drops such links
        /// (`MessageMarkup.canOpen`); this is the last line of defence.
        case refuse
    }

    /// Hosts that take payments, matched with their subdomains. PayOS: the
    /// plan's list (§4.2 item 6), the hosts atum-app and atum-platform send
    /// (`pay.payos.vn`, `payos.vn`). VietQR: held until the Moon lane
    /// confirms the hosts (§4.2 item 6 leaves them to it; coordinator
    /// decision 12 records the gap as "held until confirmed"), because §0.2
    /// forbids VietQR on iOS and the plan's list is explicitly incomplete:
    /// holding a page that takes no payment costs nothing, opening one that
    /// does (an `img.vietqr.io` payment QR in a bot's reply) would break the
    /// purchase rule.
    ///
    /// REL-B4 (App Store 3.1.1 / 3.1.3(b), owner decision 1 Dec 2026): the
    /// hosted checkout, payment-link and billing-portal hosts a third-party
    /// Atum app (Moon, Andy, any catalog app) could send a person to are held
    /// too, so no in-app page or link reaches a purchase outside Apple IAP:
    /// Stripe Checkout, Payment Links, Billing portal, hosted invoices and
    /// the Elements card frames;
    /// PayPal; Paddle and Lemon Squeezy checkouts; and the Vietnamese wallets
    /// and gateways (MoMo, ZaloPay, VNPay). The list is a denylist because the
    /// catalog declares no allowed web origins (`AppDescriptor` carries none);
    /// `docs/release/b4-iap-position.md` records it.
    public static let purchaseHosts: Set<String> = [
        "payos.vn", "vietqr.io", "vietqr.net",
        "checkout.stripe.com", "buy.stripe.com", "billing.stripe.com", "invoice.stripe.com",
        // Stripe Elements' embedded card-field frames.
        "js.stripe.com", "m.stripe.network",
        "paypal.com", "paypal.me",
        "checkout.paddle.com", "buy.paddle.com", "lemonsqueezy.com",
        "momo.vn", "zalopay.vn", "vnpay.vn", "vnpayment.vn",
    ]

    /// Route IDs and URL path segments that sell or price digital goods. An
    /// app route with one of these IDs never opens on iOS, and inside a
    /// third-party app page (`appContentDecision`) a navigation whose path
    /// has one of these segments is cancelled. Compared lowercased, with `_`
    /// read as `-` (`top_up` is `top-up`).
    public static let commerceRouteIDs: Set<String> = [
        "top-up", "topup", "purchase", "purchases", "buy", "pricing", "plans", "upgrade",
        "checkout", "billing", "payment", "payments", "subscribe", "subscription", "wallet",
    ]

    /// Whether `routeID` (an app route ID or one URL path segment) is commerce.
    public static func isCommerceRoute(_ routeID: String) -> Bool {
        commerceRouteIDs.contains(routeID.lowercased().replacingOccurrences(of: "_", with: "-"))
    }

    /// An exact HTTPS origin (`https`, lowercased host preserving any trailing
    /// dot per WHATWG URL host semantics, without IPv6 brackets, explicit or
    /// default 443 port, and no userinfo). Used to pin top-level documents in
    /// `AppContentBrowser` so a page cannot escape to another origin,
    /// browser-distinct dotted host, subdomain, port, or non-HTTPS scheme.
    public struct HTTPSOrigin: Equatable, Hashable, Sendable {
        public let host: String
        public let port: Int

        /// Trailing-dot-stripped host for payment-host denylist and registered
        /// commerce-path lookups (`payos.vn.` -> `payos.vn`). Never used for
        /// exact origin equality (`==` compares `host` verbatim).
        var normalizedDenylistHost: String {
            var value = host
            while value.hasSuffix(".") { value.removeLast() }
            return value
        }

        public init?(url: URL) {
            guard let scheme = url.scheme?.lowercased(), scheme == "https",
                  let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
                  components.user == nil, components.password == nil,
                  let host = LinkPolicy.exactOriginHost(of: url), !host.isEmpty else {
                return nil
            }
            let port = components.port ?? 443
            guard (1...65535).contains(port) else { return nil }
            self.host = host
            self.port = port
            guard !normalizedDenylistHost.isEmpty else { return nil }
        }

        public init?(host: String, port: Int = 443) {
            var normalized = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if normalized.hasPrefix("["), normalized.hasSuffix("]") {
                normalized = String(normalized.dropFirst().dropLast())
            }
            guard !normalized.isEmpty, (1...65535).contains(port) else { return nil }
            self.host = normalized
            self.port = port
            guard !normalizedDenylistHost.isEmpty else { return nil }
        }
    }

    /// Classification of a URL's fragment for app-sheet and app-link policy.
    public enum FragmentClassification: Equatable, Hashable, Sendable {
        /// No fragment or an empty `#`.
        case none
        /// Client-side launch start parameter (`#atum_start_param=<token>`).
        case startParam
        /// Ordinary non-commerce in-page document anchor (`#top`, `#section-2`).
        case anchor
        /// Non-commerce hash route (`#/readings`, `#!/settings`).
        case hashRoute(String)
        /// Commerce hash route or commerce/registered-purchase fragment
        /// (`#/checkout`, `#top-up`, `#pricing`, or a host's registered purchase path).
        case commerceHashRoute(String)

        public var isCommerce: Bool {
            if case .commerceHashRoute = self { return true }
            return false
        }
    }

    /// Extracts an exact HTTPS origin from `url`, or `nil` when `url` is not a
    /// valid userinfo-free `https` URL with a non-empty host and valid port.
    public static func httpsOrigin(of url: URL) -> HTTPSOrigin? {
        HTTPSOrigin(url: url)
    }

    /// Whether `url` matches `allowedOrigin` on exact `https` scheme, normalized
    /// lowercase host (no subdomain creep), and explicit/default port.
    public static func matchesExactHTTPSOrigin(_ url: URL, allowedOrigin: HTTPSOrigin) -> Bool {
        HTTPSOrigin(url: url) == allowedOrigin
    }

    /// Classifies `url`'s fragment separately into launch start parameters,
    /// ordinary document anchors, non-commerce hash routes, and commerce hash
    /// routes (including any registered purchase path for `host`).
    public static func classifyFragment(of url: URL, host: String? = nil) -> FragmentClassification {
        let resolvedHost = host ?? normalizedHost(of: url)
        let rawFragment: String?
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: true) {
            rawFragment = components.percentEncodedFragment
        } else {
            rawFragment = url.fragment
        }
        return classifyFragment(rawFragment, host: resolvedHost)
    }

    /// Classifies a raw URL fragment string (without the leading `#`).
    public static func classifyFragment(_ rawFragment: String?, host: String? = nil) -> FragmentClassification {
        guard let rawFragment else { return .none }
        let decoded = rawFragment.removingPercentEncoding ?? rawFragment
        let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .none }

        let startParamPrefix = BotAPIRichMessage.startParamFragmentKey + "="
        if decoded.hasPrefix(startParamPrefix) {
            let value = String(decoded.dropFirst(startParamPrefix.count))
            if BotAPIRichMessage.isStartParam(value) {
                return .startParam
            }
        }

        // Inspect each `#`-separated sub-fragment so chained fragments such as
        // `#top#/checkout` or `#top#pricing` cannot hide a commerce route.
        let subFragments = decoded.split(separator: "#", omittingEmptySubsequences: true).map(String.init)
        for part in subFragments {
            if let commercePath = commerceHashRoutePath(in: part, host: host) {
                return .commerceHashRoute(commercePath)
            }
        }

        let withoutBang = decoded.hasPrefix("!/") ? String(decoded.dropFirst()) : decoded
        let routeBody = String(withoutBang.prefix { $0 != "?" })
        if withoutBang.hasPrefix("/") || routeBody.contains("/") {
            let normalized = resolveNormalizedRoutePath(routeBody) ?? "/"
            return .hashRoute(normalized)
        }
        return .anchor
    }

    /// What a navigation inside a third-party app's page does (REL-B4 / A4-S0).
    /// Top-level app-sheet documents require an exact approved `https` origin
    /// and are checked on both path and fragment/hash route. Subframes stay
    /// scoped to non-main-frame checks and still reject payment hosts, commerce
    /// paths/fragments, and non-HTTPS external schemes.
    public enum AppContentDecision: Equatable, Sendable {
        case allow
        /// A disallowed origin, scheme, checkout, payment, or pricing target:
        /// cancelled and held natively with no anti-steering language.
        case block
    }

    /// The decision for one navigation inside an app-content browser sheet,
    /// separating top-level document navigation (`isMainFrame == true`) from
    /// subframe navigation (`isMainFrame == false`).
    ///
    /// Top-level documents MUST match `allowedOrigin` on exact `https` scheme,
    /// normalized host, and explicit/default port; `http`, `about`, `blob`,
    /// `data`, `javascript`, and custom schemes are always blocked at top level.
    /// Fails closed whenever `allowedOrigin` is `nil`.
    public static func appContentDecision(
        for url: URL,
        isMainFrame: Bool,
        allowedOrigin: HTTPSOrigin?
    ) -> AppContentDecision {
        guard let allowedOrigin,
              !isPurchaseHost(allowedOrigin.normalizedDenylistHost) else { return .block }

        if isMainFrame {
            guard let origin = HTTPSOrigin(url: url),
                  origin == allowedOrigin else {
                return .block
            }
            let denylistHost = origin.normalizedDenylistHost
            if isPurchaseHost(denylistHost) { return .block }
            if isCommercePath(of: url, host: denylistHost) { return .block }
            if classifyFragment(of: url, host: denylistHost).isCommerce { return .block }
            return .allow
        }

        guard let scheme = url.scheme?.lowercased() else { return .block }
        switch scheme {
        case "about":
            let normalized = url.absoluteString.lowercased()
            return (normalized == "about:blank" || normalized == "about:srcdoc") ? .allow : .block
        case "blob":
            let inner = String(url.absoluteString.dropFirst("blob:".count))
            guard let innerURL = URL(string: inner),
                  let innerOrigin = HTTPSOrigin(url: innerURL),
                  innerOrigin == allowedOrigin,
                  !isPurchaseHost(innerOrigin.normalizedDenylistHost) else {
                return .block
            }
            return .allow
        case "data":
            return .allow
        case "https":
            guard let origin = HTTPSOrigin(url: url) else {
                return .block
            }
            let denylistHost = origin.normalizedDenylistHost
            if isPurchaseHost(denylistHost) { return .block }
            if isCommercePath(of: url, host: denylistHost) { return .block }
            if classifyFragment(of: url, host: denylistHost).isCommerce { return .block }
            return .allow
        default:
            return .block
        }
    }

    /// Entry-URL top-level admissibility check when no prior app-sheet origin
    /// is pinned yet (for example, gating a tapped link in an app chat before
    /// presenting `AppContentBrowser`). Requires a valid `https` origin,
    /// rejects payment hosts, and blocks commerce paths and commerce hash
    /// routes.
    public static func appContentDecision(for url: URL) -> AppContentDecision {
        guard let origin = HTTPSOrigin(url: url) else { return .block }
        return appContentDecision(for: url, isMainFrame: true, allowedOrigin: origin)
    }

    /// The decision for a tapped URL, from any link source and in any room
    /// (REL-B4, fix round r19): payment hosts are held, and so is a known Atum
    /// app's commerce page (`isAppCommerceLink`): `https://moon.atumplatform.com/top-up`
    /// pasted into a people chat is held exactly as in Moon's own chat.
    ///
    /// iOS reviewed-route allow-list (App Store 3.1): every page on a catalog
    /// app's registered `web_origin` (`appOrigins`) is held too. An app's
    /// pages open on iPhone only through its signed route launch, whose
    /// browser keeps to the reviewed paths (`isReviewedAppPage`); a link,
    /// bot `url` button or shared link is never a second door. The app's
    /// legal pages and the Platform's app-link callback do not come through
    /// this decision.
    public static func decision(for url: URL) -> Decision {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = normalizedHost(of: url), !host.isEmpty else { return .refuse }
        if isPurchaseHost(host) || isAppCommerceLink(url, host: host) || appOrigins.contains(host: host) {
            return .hold
        }
        return .openInApp(url)
    }

    /// Whether a top-level document in the app-content browser stays on what
    /// iOS may show of a registered app origin (`appOrigins`): a path that is,
    /// or sits under, one of the app's reviewed route paths
    /// (`AppOrigins.isReviewedPath`). Query and fragment never take part
    /// (commerce rules check them separately). Any other origin is not
    /// governed by this rule. A session's own entry is admitted only by
    /// `AppContentBrowserPolicy.Entry`, never here.
    public static func isReviewedAppPage(_ url: URL) -> Bool {
        guard let host = normalizedHost(of: url), appOrigins.contains(host: host) else { return true }
        return appOrigins.isReviewedPath(url.path, host: host)
    }

    /// Whether `url` is on a registered app origin (`appOrigins`).
    public static func isRegisteredAppOrigin(_ url: URL) -> Bool {
        guard let host = normalizedHost(of: url), !host.isEmpty else { return false }
        return appOrigins.contains(host: host)
    }

    /// Hosts that are Atum's own (`atumplatform.com` and its subdomains:
    /// Moon at `moon.atumplatform.com`, the API, the website). A commerce
    /// path there is an Atum or Atum-app purchase page, known before any app
    /// workspace has been read.
    public static let firstPartyAppDomains: Set<String> = ["atumplatform.com"]

    /// Whether `url` is a known Atum app's commerce page: its host is
    /// first-party (`firstPartyAppDomains`) or a catalog app's declared
    /// `web_origin` (`appOrigins`, recorded when the app's workspace is read),
    /// and its path or hash route has a commerce segment (`commerceRouteIDs`)
    /// or is one of that app's commerce route paths (a commerce route ID or the
    /// catalog's `purchase_route_id`, whatever path the manifest gives it).
    public static func isAppCommerceLink(_ url: URL) -> Bool {
        guard let host = normalizedHost(of: url), !host.isEmpty else { return false }
        return isAppCommerceLink(url, host: host)
    }

    static func isAppCommerceLink(_ url: URL, host: String) -> Bool {
        guard isAppOrigin(host: host) else { return false }
        if isCommercePath(of: url, host: host) { return true }
        return classifyFragment(of: url, host: host).isCommerce
    }

    static func isCommercePath(of url: URL, host: String) -> Bool {
        let rawSegments = url.path.split(separator: "/").map(String.init)
        if rawSegments.contains(where: isCommerceRoute) { return true }
        if let resolved = resolveNormalizedRoutePath(url.path) {
            let resolvedSegments = resolved.split(separator: "/").map(String.init)
            if resolvedSegments.contains(where: isCommerceRoute) { return true }
            if appOrigins.isCommerceRoutePath(resolved, host: host) { return true }
        }
        return appOrigins.isCommerceRoutePath(url.path, host: host)
    }

    private static func commerceHashRoutePath(in rawPart: String, host: String?) -> String? {
        let withoutBang = rawPart.hasPrefix("!") ? String(rawPart.dropFirst()) : rawPart
        let body = String(withoutBang.prefix { $0 != "?" })
        let rawSegments = body.split(separator: "/").map(String.init)
        let resolvedPath = resolveNormalizedRoutePath(body)
        let resolvedSegments = resolvedPath?.split(separator: "/").map(String.init) ?? []

        if rawSegments.contains(where: isCommerceRoute) || resolvedSegments.contains(where: isCommerceRoute) {
            if let resolvedPath { return resolvedPath }
            return "/" + rawSegments.joined(separator: "/").lowercased()
        }

        if let host, !host.isEmpty {
            if let resolvedPath, appOrigins.isCommerceRoutePath(resolvedPath, host: host) {
                return resolvedPath
            }
            if appOrigins.isCommerceRoutePath(body, host: host) {
                return AppOrigins.normalizedPath(body) ?? "/" + body.lowercased()
            }
        }
        return nil
    }

    static func resolveNormalizedRoutePath(_ raw: String) -> String? {
        var path = String(raw.prefix { $0 != "?" && $0 != "#" }).lowercased()
        path = path.removingPercentEncoding ?? path
        var stack: [String] = []
        for segment in path.split(separator: "/") {
            switch segment {
            case "", ".": continue
            case "..":
                if !stack.isEmpty { stack.removeLast() }
            default:
                stack.append(String(segment))
            }
        }
        guard !stack.isEmpty else { return nil }
        return "/" + stack.joined(separator: "/")
    }

    /// Whether `url` is on a known Atum app origin (first-party or a recorded
    /// `web_origin`). Such a page opens in `AppContentBrowser`, which cancels
    /// every navigation to a commerce page, from any room: in
    /// `SFSafariViewController` a person could tap through from an allowed
    /// page to the app's checkout, and that navigation cannot be refused.
    public static func isAppOriginLink(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = normalizedHost(of: url), !host.isEmpty else { return false }
        return isAppOrigin(host: host)
    }

    static func isAppOrigin(host: String) -> Bool {
        firstPartyAppDomains.contains { host == $0 || host.hasSuffix("." + $0) } || appOrigins.contains(host: host)
    }

    /// The catalog apps' web origins and commerce route paths, as their
    /// workspaces declare them (`AppWorkspaceSnapshot.webOrigin`,
    /// `AppWorkspaceReads`). Origins and commerce paths are process-wide and
    /// only ever added to: a stale entry can only hold a link, never open one.
    /// Reviewed paths are each host's latest manifest's, replaced on every
    /// read, so a route the platform stops listing stops opening.
    public static let appOrigins = AppOrigins()

    public final class AppOrigins: @unchecked Sendable {
        private let lock = NSLock()
        /// Host (normalized) → that app's commerce route paths (normalized).
        private var commercePaths: [String: Set<String>] = [:]
        /// Host (normalized) → its latest manifest's reviewed route paths
        /// (`routePath`); absent or empty shows no page on that host.
        private var reviewedPaths: [String: Set<String>] = [:]

        init() {}

        /// Record an app's `web_origin`, the paths of its commerce routes, and
        /// the paths of its reviewed routes (every route iOS does not hold;
        /// `AppWorkspaceSnapshot.reviewedRoutePaths`). An origin that is not an
        /// http(s) URL with a host is ignored.
        /// `reviewedRoutePaths` nil (a catalog registration) leaves the host's
        /// reviewed set as it is: none until its manifest records one.
        public func record(origin: URL, commerceRoutePaths: [String], reviewedRoutePaths: [String]? = nil) {
            guard let scheme = origin.scheme?.lowercased(), scheme == "https" || scheme == "http",
                  let host = LinkPolicy.normalizedHost(of: origin), !host.isEmpty else { return }
            let paths = commerceRoutePaths.compactMap(Self.normalizedPath)
            let reviewed = reviewedRoutePaths.map { Set($0.map(Self.routePath)) }
            lock.lock()
            defer { lock.unlock() }
            commercePaths[host, default: []].formUnion(paths)
            if let reviewed { reviewedPaths[host] = reviewed }
        }

        /// Whether `path` is, or sits under (whole segments: `/reader` admits
        /// `/reader/1`, never `/reader-extra`), one of `host`'s reviewed route
        /// paths. A reviewed `/` admits only `/` itself, never the whole site.
        public func isReviewedPath(_ path: String, host: String) -> Bool {
            let path = Self.routePath(path)
            lock.lock()
            let paths = reviewedPaths[host] ?? []
            lock.unlock()
            return paths.contains { path == $0 || ($0 != "/" && path.hasPrefix($0 + "/")) }
        }

        /// A route path as the reviewed-path rule compares it: lowercased,
        /// dot-segment-resolved, without query, fragment or trailing slash;
        /// the root is `/`.
        static func routePath(_ raw: String) -> String {
            LinkPolicy.resolveNormalizedRoutePath(raw) ?? "/"
        }

        public func contains(host: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return commercePaths[host] != nil
        }

        /// Whether `path` is, or is under, one of the commerce route paths
        /// recorded for `host`.
        public func isCommerceRoutePath(_ path: String, host: String) -> Bool {
            guard let path = Self.normalizedPath(path) else { return false }
            lock.lock()
            let paths = commercePaths[host] ?? []
            lock.unlock()
            return paths.contains { path == $0 || path.hasPrefix($0 + "/") }
        }

        /// Lowercased, dot-segment-resolved, without query or fragment, without
        /// a trailing slash, always with a leading one; `/` itself is never a
        /// commerce path.
        static func normalizedPath(_ raw: String) -> String? {
            LinkPolicy.resolveNormalizedRoutePath(raw)
        }
    }

    /// The decision for a URL as text (a bot button's target, S5).
    public static func decision(for text: String) -> Decision {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else { return .refuse }
        return decision(for: url)
    }

    /// An app route a bot button opens (S5, `open_app_route`): the app's
    /// purchase route (`purchase_route_id` in the catalog) is held, whatever
    /// URL it would resolve to. REL-B4: so is any commerce route
    /// (`commerceRouteIDs`), whatever the catalog names its purchase route,
    /// so no button for a page the phone refuses to open is ever drawn.
    public static func holdsAppRoute(_ routeID: String, purchaseRouteID: String?) -> Bool {
        if isCommerceRoute(routeID) { return true }
        guard let purchaseRouteID, !purchaseRouteID.isEmpty else { return false }
        return routeID == purchaseRouteID
    }

    /// Whether `host` (already lowercased, without a trailing dot) is a
    /// purchase host or one of its subdomains.
    public static func isPurchaseHost(_ host: String) -> Bool {
        purchaseHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// Exact origin host matching WHATWG URL / WebKit origin comparison:
    /// percent-decoded, lowercased, IPv6 brackets removed, trailing dot
    /// preserved so `app.example` and `app.example.` remain distinct origins.
    private static func exactOriginHost(of url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              var host = components.percentEncodedHost else { return nil }
        host = host.removingPercentEncoding ?? host
        host = host.lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        return host.isEmpty ? nil : host
    }

    /// Denylist host normalization: percent-decoded, lowercased, with trailing
    /// dots and IPv6 brackets removed so `payos.vn.` still hits the purchase
    /// denylist. `URLComponents` keeps user info apart, so
    /// `https://payos.vn@example.com` is `example.com` and
    /// `https://example.com@pay.payos.vn` is `pay.payos.vn`.
    static func normalizedHost(of url: URL) -> String? {
        guard var host = exactOriginHost(of: url) else { return nil }
        while host.hasSuffix(".") { host.removeLast() }
        return host.isEmpty ? nil : host
    }
}
