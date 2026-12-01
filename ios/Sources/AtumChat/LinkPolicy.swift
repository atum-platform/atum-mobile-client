import Foundation

/// The one gate for every link tap in a chat (plan B17, §4.2 item 6): links
/// in answers, notices and message text, and (from S5) bot buttons. The view
/// asks it before opening anything, and opens allowed links inside the app
/// in `SFSafariViewController` (§4.5), never in the Safari app.
///
/// Purchases are held back on iOS until the server-validated StoreKit path
/// exists (AGENTS.md; plan §0.2: "No PayOS or VietQR until StoreKit is
/// validated"): PayOS and VietQR pages and an app's purchase route never
/// open. The chat shows the held-link line instead (exported copy,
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

    /// What a navigation inside a third-party app's page does (REL-B4). The
    /// page is the app's own web content in Atum's in-app browser
    /// (`AppContentBrowser`): its signed launch, its terms, and every link
    /// and redirect it follows.
    public enum AppContentDecision: Equatable, Sendable {
        case allow
        /// A checkout, payment or pricing page: cancelled silently. No text
        /// says where else to buy (guideline 3.1.1 anti-steering).
        case block
    }

    /// The decision for one navigation inside a third-party app's page.
    /// Web pages open unless their host takes payments or their path names
    /// a commerce page; `about:`, `blob:` and `data:` frames the page builds
    /// itself stay allowed; any other scheme (mail, phone, store or custom
    /// app links) never leaves the page.
    public static func appContentDecision(for url: URL) -> AppContentDecision {
        guard let scheme = url.scheme?.lowercased() else { return .block }
        if ["about", "blob", "data"].contains(scheme) { return .allow }
        guard scheme == "https" || scheme == "http", let host = normalizedHost(of: url), !host.isEmpty,
              !isPurchaseHost(host) else { return .block }
        let segments = url.path.split(separator: "/").map { String($0) }
        if segments.contains(where: isCommerceRoute) { return .block }
        return appOrigins.isCommerceRoutePath(url.path, host: host) ? .block : .allow
    }

    /// The decision for a tapped URL, from any link source and in any room
    /// (REL-B4, fix round r19): payment hosts are held, and so is a known Atum
    /// app's commerce page (`isAppCommerceLink`): `https://moon.atumplatform.com/top-up`
    /// pasted into a people chat is held exactly as in Moon's own chat.
    public static func decision(for url: URL) -> Decision {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = normalizedHost(of: url), !host.isEmpty else { return .refuse }
        if isPurchaseHost(host) || isAppCommerceLink(url, host: host) { return .hold }
        return .openInApp(url)
    }

    /// Hosts that are Atum's own (`atumplatform.com` and its subdomains:
    /// Moon at `moon.atumplatform.com`, the API, the website). A commerce
    /// path there is an Atum or Atum-app purchase page, known before any app
    /// workspace has been read.
    public static let firstPartyAppDomains: Set<String> = ["atumplatform.com"]

    /// Whether `url` is a known Atum app's commerce page: its host is
    /// first-party (`firstPartyAppDomains`) or a catalog app's declared
    /// `web_origin` (`appOrigins`, recorded when the app's workspace is read),
    /// and its path has a commerce segment (`commerceRouteIDs`) or is one of
    /// that app's commerce route paths (a commerce route ID or the catalog's
    /// `purchase_route_id`, whatever path the manifest gives it).
    public static func isAppCommerceLink(_ url: URL) -> Bool {
        guard let host = normalizedHost(of: url), !host.isEmpty else { return false }
        return isAppCommerceLink(url, host: host)
    }

    static func isAppCommerceLink(_ url: URL, host: String) -> Bool {
        if isAppOrigin(host: host),
           url.path.split(separator: "/").contains(where: { isCommerceRoute(String($0)) }) {
            return true
        }
        return appOrigins.isCommerceRoutePath(url.path, host: host)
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
    /// `AppWorkspaceReads`). Process-wide and only ever added to: a stale
    /// entry can only hold a link, never open one.
    public static let appOrigins = AppOrigins()

    public final class AppOrigins: @unchecked Sendable {
        private let lock = NSLock()
        /// Host (normalized) → that app's commerce route paths (normalized).
        private var commercePaths: [String: Set<String>] = [:]

        init() {}

        /// Record an app's `web_origin` and the paths of its commerce routes.
        /// An origin that is not an http(s) URL with a host is ignored.
        public func record(origin: URL, commerceRoutePaths: [String]) {
            guard let scheme = origin.scheme?.lowercased(), scheme == "https" || scheme == "http",
                  let host = LinkPolicy.normalizedHost(of: origin), !host.isEmpty else { return }
            let paths = commerceRoutePaths.compactMap(Self.normalizedPath)
            lock.lock()
            defer { lock.unlock() }
            commercePaths[host, default: []].formUnion(paths)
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

        /// Lowercased, without query or fragment, without a trailing slash,
        /// always with a leading one; `/` itself is never a commerce path.
        static func normalizedPath(_ raw: String) -> String? {
            var path = String(raw.prefix { $0 != "?" && $0 != "#" }).lowercased()
            path = path.removingPercentEncoding ?? path
            while path.hasSuffix("/") { path.removeLast() }
            if !path.hasPrefix("/") { path = "/" + path }
            return path == "/" ? nil : path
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

    /// The host as a browser would resolve it: percent-decoded, lowercased,
    /// with a trailing dot and IPv6 brackets removed. `URLComponents` keeps
    /// user info apart, so `https://payos.vn@example.com` is example.com and
    /// `https://example.com@pay.payos.vn` is pay.payos.vn.
    static func normalizedHost(of url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              var host = components.percentEncodedHost else { return nil }
        host = host.removingPercentEncoding ?? host
        host = host.lowercased()
        while host.hasSuffix(".") { host.removeLast() }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        return host
    }
}
