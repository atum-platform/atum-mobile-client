import XCTest
@testable import AtumChat

/// Stage A4-S0: standalone iOS `LinkPolicy` & SPA policy integrity repair.
/// Verifies exact top-level HTTPS origin enforcement, subframe separation,
/// fragment/hash-route classification, registered purchase-path matching across
/// paths and hash routes, and the three-layer `AppContentBrowserPolicy` state
/// machine.
final class AppContentBrowserPolicyTests: XCTestCase {
    private func url(_ text: String) -> URL { URL(string: text)! }

    // MARK: - Exact HTTPS origin matching

    func testExactHTTPSOriginNormalizationAndPortMatching() {
        let base = LinkPolicy.httpsOrigin(of: url("https://app.example/home"))
        XCTAssertEqual(base, LinkPolicy.HTTPSOrigin(host: "app.example", port: 443))

        guard let allowedOrigin = base else { return XCTFail("expected valid origin") }
        for matching in [
            "https://app.example/readings",
            "https://APP.EXAMPLE/readings",
            "https://app.example:443/readings",
            "https://app%2Eexample/readings",
        ] {
            XCTAssertTrue(LinkPolicy.matchesExactHTTPSOrigin(url(matching), allowedOrigin: allowedOrigin), matching)
        }

        for rejected in [
            "https://app.example./readings",
            "https://APP.EXAMPLE./readings",
            "http://app.example/readings",
            "https://sub.app.example/readings",
            "https://partner.example/readings",
            "https://app.example:8443/readings",
            "https://app.example:0/readings",
            "https://user@app.example/readings",
            "https://app.example@partner.example/readings",
            "about:blank",
            "blob:https://app.example/123",
            "data:text/html,<h1>hi</h1>",
            "javascript:alert(1)",
            "custom://app.example/readings",
        ] {
            XCTAssertFalse(LinkPolicy.matchesExactHTTPSOrigin(url(rejected), allowedOrigin: allowedOrigin), rejected)
        }

        // Trailing-dot host stays distinct in origin comparison while denylist normalization
        // still blocks payment hosts on neutral non-commerce paths (both top-level and subframe).
        XCTAssertNotEqual(
            LinkPolicy.HTTPSOrigin(host: "app.example"),
            LinkPolicy.HTTPSOrigin(host: "app.example.")
        )
        XCTAssertEqual(LinkPolicy.decision(for: url("https://payos.vn./receipt")), .hold)
        XCTAssertEqual(
            LinkPolicy.appContentDecision(
                for: url("https://payos.vn./receipt"),
                isMainFrame: true,
                allowedOrigin: LinkPolicy.HTTPSOrigin(host: "payos.vn.")
            ),
            .block
        )
        XCTAssertEqual(
            LinkPolicy.appContentDecision(
                for: url("https://payos.vn./receipt"),
                isMainFrame: false,
                allowedOrigin: allowedOrigin
            ),
            .block
        )
    }

    func testCustomPortHTTPSOriginMatchesOnlyExactPort() {
        guard let origin = LinkPolicy.httpsOrigin(of: url("https://app.example:8443/home")) else {
            return XCTFail("expected valid custom-port origin")
        }
        XCTAssertEqual(origin.port, 8443)
        XCTAssertTrue(LinkPolicy.matchesExactHTTPSOrigin(url("https://app.example:8443/profile"), allowedOrigin: origin))
        XCTAssertFalse(LinkPolicy.matchesExactHTTPSOrigin(url("https://app.example/profile"), allowedOrigin: origin))
        XCTAssertFalse(LinkPolicy.matchesExactHTTPSOrigin(url("https://app.example:443/profile"), allowedOrigin: origin))
    }

    // MARK: - Fragment & hash-route classification

    func testFragmentClassificationDistinguishesStartParamAnchorsAndHashRoutes() {
        XCTAssertEqual(LinkPolicy.classifyFragment(of: url("https://app.example/readings")), .none)
        XCTAssertEqual(LinkPolicy.classifyFragment(of: url("https://app.example/readings#")), .none)

        // Launch start_param must never false-positive, even when the token contains commerce words.
        for startParamURL in [
            "https://app.example/launch?code=abc#atum_start_param=rep_9k2m",
            "https://app.example/launch?code=abc#atum_start_param=pricing",
            "https://app.example/launch?code=abc#atum_start_param=buy_guide",
            "https://app.example/launch?code=abc#atum_start_param=top-up",
        ] {
            let result = LinkPolicy.classifyFragment(of: url(startParamURL))
            XCTAssertEqual(result, .startParam, startParamURL)
            XCTAssertFalse(result.isCommerce, startParamURL)
        }

        // Ordinary document anchors must never false-positive.
        for anchorURL in [
            "https://app.example/readings#top",
            "https://app.example/readings#section-2",
            "https://app.example/readings#pricing-faq",
            "https://app.example/readings#billing-help",
        ] {
            let result = LinkPolicy.classifyFragment(of: url(anchorURL))
            XCTAssertEqual(result, .anchor, anchorURL)
            XCTAssertFalse(result.isCommerce, anchorURL)
        }

        // Non-commerce hash routes remain allowed.
        XCTAssertEqual(LinkPolicy.classifyFragment(of: url("https://app.example/#/readings")), .hashRoute("/readings"))
        XCTAssertEqual(LinkPolicy.classifyFragment(of: url("https://app.example/#!/settings?tab=checkout")), .hashRoute("/settings"))
        XCTAssertEqual(LinkPolicy.classifyFragment(of: url("https://app.example/#/")), .hashRoute("/"))
    }

    func testFragmentClassificationBlocksCommerceHashRoutesAndSmuggledFragments() {
        for blocked in [
            "https://app.example/#/checkout",
            "https://app.example/#/buy",
            "https://app.example/#/top-up",
            "https://app.example/#/top_up",
            "https://app.example/#top-up",
            "https://app.example/#top_up",
            "https://app.example/#pricing",
            "https://app.example/#billing",
            "https://app.example/#payment",
            "https://app.example/#subscribe",
            "https://app.example/#!/upgrade?tier=pro",
            "https://app.example/#en/Pricing/",
            "https://app.example/#%2Fcheckout",
            "https://app.example/#/app/foo/../checkout",
            "https://app.example/#top#/checkout",
            "https://app.example/#top#pricing",
            "https://app.example/#atum_start_param=ok#/checkout",
            "https://app.example/#atum_start_param=ok/checkout",
            "https://app.example/#atum_start_param=ok#pricing",
        ] {
            let classification = LinkPolicy.classifyFragment(of: url(blocked))
            XCTAssertTrue(classification.isCommerce, "\(blocked) -> \(classification)")
            XCTAssertEqual(LinkPolicy.appContentDecision(for: url(blocked)), .block, blocked)
        }
    }

    func testRegisteredPurchaseRoutePathsBlockBothPathsAndHashRoutes() {
        let originURL = url("https://catalog-app.a4s0-fixture.example")
        LinkPolicy.appOrigins.record(origin: originURL, commerceRoutePaths: ["/credits/", "/en/Store?tab=1"])
        let origin = LinkPolicy.httpsOrigin(of: originURL)

        for blocked in [
            "https://catalog-app.a4s0-fixture.example/credits",
            "https://catalog-app.a4s0-fixture.example/en/foo/../store",
            "https://catalog-app.a4s0-fixture.example/#/credits",
            "https://catalog-app.a4s0-fixture.example/#credits",
            "https://catalog-app.a4s0-fixture.example/#credits/pack/2",
            "https://catalog-app.a4s0-fixture.example/#!/en/Store?tab=2",
            "https://catalog-app.a4s0-fixture.example/#/en/foo/../store",
        ] {
            XCTAssertEqual(
                LinkPolicy.appContentDecision(for: url(blocked), isMainFrame: true, allowedOrigin: origin),
                .block,
                blocked
            )
            XCTAssertEqual(LinkPolicy.decision(for: url(blocked)), .hold, blocked)
        }

        for allowed in [
            "https://catalog-app.a4s0-fixture.example/readings#section-2",
            "https://catalog-app.a4s0-fixture.example/readings#credits-faq",
            "https://catalog-app.a4s0-fixture.example/#/readings",
            "https://catalog-app.a4s0-fixture.example/launch?code=1#atum_start_param=credits",
        ] {
            XCTAssertEqual(
                LinkPolicy.appContentDecision(for: url(allowed), isMainFrame: true, allowedOrigin: origin),
                .allow,
                allowed
            )
        }

        // Registered commerce paths also match normalized host keys when the URL carries a trailing dot.
        let dottedOrigin = LinkPolicy.HTTPSOrigin(host: "catalog-app.a4s0-fixture.example.")
        for dottedBlocked in [
            "https://catalog-app.a4s0-fixture.example./credits",
            "https://catalog-app.a4s0-fixture.example./#/credits",
        ] {
            XCTAssertEqual(
                LinkPolicy.appContentDecision(for: url(dottedBlocked), isMainFrame: true, allowedOrigin: dottedOrigin),
                .block,
                dottedBlocked
            )
            XCTAssertEqual(
                LinkPolicy.appContentDecision(for: url(dottedBlocked), isMainFrame: false, allowedOrigin: origin),
                .block,
                dottedBlocked
            )
        }
    }

    // MARK: - iOS reviewed-route allow-list

    /// On a registered app origin the signed launch's entry path is admitted
    /// (its redirect lands on the route), then top-level documents stay on
    /// reviewed paths; a sibling prefix, a hold-only route and an undeclared
    /// path hold the sheet. Subframes are not governed by this rule.
    func testLaunchSessionKeepsTopLevelDocumentsOnReviewedPaths() {
        LinkPolicy.appOrigins.record(origin: url("https://reviewed.rr-browser.example"),
                                     commerceRoutePaths: ["/wallet/refill"],
                                     reviewedRoutePaths: ["/reader/tarot", "/library"])
        let launch = url("https://reviewed.rr-browser.example/atum/launch?code=one#atum_start_param=x")
        var policy = AppContentBrowserPolicy(initialURL: launch, entry: .signedLaunch)
        XCTAssertEqual(policy.state, .active(sessionID: 1))
        XCTAssertEqual(policy.evaluateNavigationAction(url: launch, isMainFrame: true, sessionID: 1), .allow)
        for allowed in ["https://reviewed.rr-browser.example/reader/tarot",
                        "https://reviewed.rr-browser.example/reader/tarot/123?focus=birth",
                        "https://reviewed.rr-browser.example/library#top"] {
            XCTAssertEqual(policy.evaluateNavigationResponse(url: url(allowed), isForMainFrame: true, sessionID: 1),
                           .allow, allowed)
            XCTAssertEqual(policy.evaluateObservedDocumentURL(url(allowed), sessionID: 1), .allow, allowed)
        }
        XCTAssertEqual(policy.evaluateNavigationAction(url: url("https://reviewed.rr-browser.example/settings"),
                                                       isMainFrame: false, sessionID: 1), .allow,
                       "subframes keep their own rules")

        for refused in ["https://reviewed.rr-browser.example/reader/tarot-extra",
                        "https://reviewed.rr-browser.example/wallet/refill",
                        "https://reviewed.rr-browser.example/settings",
                        "https://reviewed.rr-browser.example/atum/launch/other"] {
            var fresh = AppContentBrowserPolicy(initialURL: launch, entry: .signedLaunch)
            XCTAssertEqual(fresh.evaluateNavigationAction(url: url(refused), isMainFrame: true, sessionID: 1),
                           .holdTopLevel(newlyHeld: true), refused)
            XCTAssertTrue(fresh.isHeld, refused)
            var observed = AppContentBrowserPolicy(initialURL: launch, entry: .signedLaunch)
            XCTAssertEqual(observed.evaluateCooperativePreflight(urlString: refused, isMainFrame: true, sessionID: 1),
                           .holdTopLevel(newlyHeld: true), refused)
        }
        // The launch path keeps any query on that one path for the session.
        var relaunch = AppContentBrowserPolicy(initialURL: launch, entry: .signedLaunch)
        XCTAssertEqual(relaunch.evaluateNavigationResponse(
            url: url("https://reviewed.rr-browser.example/atum/launch?code=two"), isForMainFrame: true, sessionID: 1),
            .allow)
        // An unregistered origin is not governed by the rule.
        var plain = AppContentBrowserPolicy(initialURL: url("https://app.example/home"))
        XCTAssertEqual(plain.evaluateNavigationAction(url: url("https://app.example/anything/else"),
                                                      isMainFrame: true, sessionID: 1), .allow)
    }

    /// Only a declared legal-page opener pins its own page: exactly its path
    /// and query, any fragment; everything else on the app origin must be a
    /// reviewed path.
    func testLegalPageEntryPinsItsPathAndQuery() {
        LinkPolicy.appOrigins.record(origin: url("https://legal.rr-browser.example"), commerceRoutePaths: [],
                                     reviewedRoutePaths: ["/library"])
        let terms = url("https://legal.rr-browser.example/legal?doc=privacy")
        var policy = AppContentBrowserPolicy(initialURL: terms, entry: .legalPage)
        XCTAssertEqual(policy.state, .active(sessionID: 1))
        XCTAssertEqual(policy.evaluateNavigationAction(url: terms, isMainFrame: true, sessionID: 1), .allow)
        XCTAssertEqual(policy.evaluateObservedDocumentURL(url("https://legal.rr-browser.example/legal?doc=privacy#s2"),
                                                          sessionID: 1), .allow)
        XCTAssertEqual(policy.evaluateObservedDocumentURL(url("https://legal.rr-browser.example/library/1"),
                                                          sessionID: 1), .allow, "reviewed paths stay open")
        for refused in ["https://legal.rr-browser.example/legal?doc=other", "https://legal.rr-browser.example/legal",
                        "https://legal.rr-browser.example/legal/more?doc=privacy",
                        "https://legal.rr-browser.example/settings"] {
            var fresh = AppContentBrowserPolicy(initialURL: terms, entry: .legalPage)
            XCTAssertEqual(fresh.evaluateNavigationAction(url: url(refused), isMainFrame: true, sessionID: 1),
                           .holdTopLevel(newlyHeld: true), refused)
        }
    }

    /// A link session (chat, shared links, an app chat's links) gets no entry
    /// exemption: a page on a registered app origin that is no reviewed path
    /// is held from the start, even if it was the URL the session opened,
    /// and a session that began before the host registered holds its next
    /// navigation there.
    func testLinkSessionGetsNoEntryExemption() {
        LinkPolicy.appOrigins.record(origin: url("https://linked.rr-browser.example"), commerceRoutePaths: [],
                                     reviewedRoutePaths: ["/library"])
        let unreviewed = AppContentBrowserPolicy(initialURL: url("https://linked.rr-browser.example/settings"))
        XCTAssertEqual(unreviewed.entry, .link, "link is the default")
        XCTAssertTrue(unreviewed.isHeld)
        var reviewed = AppContentBrowserPolicy(initialURL: url("https://linked.rr-browser.example/library/2"))
        XCTAssertEqual(reviewed.state, .active(sessionID: 1))
        XCTAssertEqual(reviewed.evaluateNavigationAction(url: url("https://linked.rr-browser.example/library"),
                                                         isMainFrame: true, sessionID: 1), .allow)
        XCTAssertEqual(reviewed.evaluateNavigationAction(url: url("https://linked.rr-browser.example/library/2?x=1"),
                                                         isMainFrame: true, sessionID: 1), .allow)
        XCTAssertEqual(reviewed.evaluateNavigationAction(url: url("https://linked.rr-browser.example/settings"),
                                                         isMainFrame: true, sessionID: 1), .holdTopLevel(newlyHeld: true))

        // Opened before its host registered, then the catalog registers it.
        let early = url("https://late.rr-browser.example/account")
        var session = AppContentBrowserPolicy(initialURL: early)
        XCTAssertEqual(session.state, .active(sessionID: 1))
        LinkPolicy.appOrigins.record(origin: url("https://late.rr-browser.example"), commerceRoutePaths: [])
        XCTAssertEqual(session.evaluateObservedDocumentURL(early, sessionID: 1), .holdTopLevel(newlyHeld: true))
    }

    // MARK: - Top-level vs subframe separation

    func testTopLevelRejectsNonHTTPSAndCrossOriginWhileSubframeStaysScoped() {
        let origin = LinkPolicy.HTTPSOrigin(host: "app.example")

        // Top-level blocks non-HTTPS, subdomains, other hosts, and nil allowedOrigin.
        for topLevelBlocked in [
            "http://app.example/home",
            "about:blank",
            "about:srcdoc",
            "blob:https://app.example/123",
            "data:text/html,hello",
            "javascript:alert(1)",
            "https://sub.app.example/home",
            "https://partner.example/home",
            "https://app.example:8443/home",
        ] {
            XCTAssertEqual(
                LinkPolicy.appContentDecision(for: url(topLevelBlocked), isMainFrame: true, allowedOrigin: origin),
                .block,
                topLevelBlocked
            )
        }
        XCTAssertEqual(
            LinkPolicy.appContentDecision(for: url("https://app.example/home"), isMainFrame: true, allowedOrigin: nil),
            .block
        )
        XCTAssertEqual(
            LinkPolicy.appContentDecision(for: url("about:blank"), isMainFrame: false, allowedOrigin: nil),
            .block
        )

        // Subframe permits about:blank/srcdoc, same-origin blob:, data:, and non-commerce HTTPS embeds.
        for subframeAllowed in [
            "about:blank",
            "about:srcdoc",
            "blob:https://app.example/123",
            "data:text/html,hello",
            "https://app.example/embed/chart",
            "https://partner.example/embed/map#section-1",
        ] {
            XCTAssertEqual(
                LinkPolicy.appContentDecision(for: url(subframeAllowed), isMainFrame: false, allowedOrigin: origin),
                .allow,
                subframeAllowed
            )
        }

        // Subframe rejects payment hosts, commerce paths/hashes, cross-origin blobs, http, and custom schemes.
        for subframeBlocked in [
            "about:preferences",
            "blob:https://partner.example/123",
            "blob:https://checkout.stripe.com/123",
            "blob:http://app.example/123",
            "http://app.example/embed",
            "https://js.stripe.com/v3/elements-inner-card.html",
            "https://partner.example/checkout",
            "https://partner.example/#/pricing",
            "javascript:alert(1)",
            "mailto:help@partner.example",
        ] {
            XCTAssertEqual(
                LinkPolicy.appContentDecision(for: url(subframeBlocked), isMainFrame: false, allowedOrigin: origin),
                .block,
                subframeBlocked
            )
        }
    }

    // MARK: - Three-layer AppContentBrowserPolicy state machine

    func testThreeLayerPolicyAllowsValidFlowAndKeepsSignedLaunchCloseOnlyOnHold() {
        let entry = url("https://app.example/launch?code=signed#atum_start_param=item_7")
        var policy = AppContentBrowserPolicy(initialURL: entry)
        XCTAssertEqual(policy.state, .active(sessionID: 1))
        XCTAssertFalse(policy.canReturnToInitialEntry)

        // Layer 1: initial navigation and same-origin non-commerce follow-up.
        XCTAssertEqual(policy.evaluateNavigationAction(url: entry, isMainFrame: true, sessionID: 1), .allow)
        XCTAssertEqual(
            policy.evaluateNavigationResponse(url: url("https://app.example/readings"), isForMainFrame: true, sessionID: 1),
            .allow
        )
        XCTAssertEqual(
            policy.evaluateObservedDocumentURL(url("https://app.example/readings#section-2"), sessionID: 1),
            .allow
        )
        XCTAssertEqual(
            policy.evaluateNavigationAction(url: url("https://app.example/go"), isMainFrame: true, sessionID: 1),
            .allow
        )

        // Layer 2: server redirected /go to a commerce URL before commit.
        XCTAssertEqual(
            policy.evaluateNavigationResponse(url: url("https://app.example/checkout"), isForMainFrame: true, sessionID: 1),
            .holdTopLevel(newlyHeld: true)
        )
        XCTAssertTrue(policy.isHeld)

        // Trailing callbacks from the discarded session remain held without duplicate newlyHeld signals.
        XCTAssertEqual(
            policy.evaluateObservedDocumentURL(url("https://app.example/checkout"), sessionID: 1),
            .holdTopLevel(newlyHeld: false)
        )

        // Signed / one-time launch entries stay Close-only so Back never replays a one-time launch code.
        XCTAssertNil(policy.returnToInitialEntry())
        XCTAssertTrue(policy.isHeld)

        // Even if a caller passes allowsDirectReturn: true, query-bearing or launch-path URLs stay Close-only.
        for nonReplayable in [
            "https://app.example/launch?code=signed#atum_start_param=item_7",
            "https://app.example/readings?token=abc",
            "https://app.example/launch/panel",
            "https://app.example/auth/callback",
        ] {
            var guarded = AppContentBrowserPolicy(initialURL: url(nonReplayable), allowsDirectReturn: true)
            XCTAssertFalse(guarded.canReturnToInitialEntry, nonReplayable)
            XCTAssertEqual(
                guarded.evaluateNavigationResponse(url: url("https://app.example/checkout"), isForMainFrame: true, sessionID: 1),
                .holdTopLevel(newlyHeld: true),
                nonReplayable
            )
            XCTAssertNil(guarded.returnToInitialEntry(), nonReplayable)
            XCTAssertTrue(guarded.isHeld, nonReplayable)
        }
    }

    func testExplicitDirectReturnForStaticEntryStartsFreshSessionAndRejectsTrailingDotOrigin() {
        let entry = url("https://app.example/readings")
        var policy = AppContentBrowserPolicy(initialURL: entry, allowsDirectReturn: true)
        XCTAssertEqual(policy.state, .active(sessionID: 1))
        XCTAssertTrue(policy.canReturnToInitialEntry)

        // Browser-distinct trailing-dot host is rejected across all layers.
        XCTAssertEqual(
            policy.evaluateNavigationResponse(url: url("https://app.example./readings"), isForMainFrame: true, sessionID: 1),
            .holdTopLevel(newlyHeld: true)
        )
        XCTAssertTrue(policy.isHeld)

        // Explicit return starts a brand-new sessionID for a fresh non-persistent WKWebView.
        let freshSession = policy.returnToInitialEntry()
        XCTAssertEqual(freshSession, 2)
        XCTAssertEqual(policy.state, .active(sessionID: 2))

        // Late callback from session 1 cannot hijack or mutate session 2.
        XCTAssertEqual(
            policy.evaluateNavigationAction(url: url("https://app.example/readings"), isMainFrame: true, sessionID: 1),
            .holdTopLevel(newlyHeld: false)
        )
        XCTAssertEqual(policy.state, .active(sessionID: 2))
    }

    func testLayer3KVOAndCooperativePreflightCatchSPAPushStateReplaceStateAndHashTransitions() {
        let entry = url("https://app.example/readings")

        // KVO catches history.pushState / replaceState to a commerce path.
        var pushStatePolicy = AppContentBrowserPolicy(initialURL: entry)
        XCTAssertEqual(
            pushStatePolicy.evaluateObservedDocumentURL(url("https://app.example/top-up"), sessionID: 1),
            .holdTopLevel(newlyHeld: true)
        )
        XCTAssertTrue(pushStatePolicy.isHeld)

        // KVO catches location.hash transitions to commerce hash routes.
        var hashPolicy = AppContentBrowserPolicy(initialURL: entry)
        XCTAssertEqual(
            hashPolicy.evaluateObservedDocumentURL(url("https://app.example/readings#pricing"), sessionID: 1),
            .holdTopLevel(newlyHeld: true)
        )
        XCTAssertTrue(hashPolicy.isHeld)

        // KVO catches document escape to about:blank or another origin.
        var escapePolicy = AppContentBrowserPolicy(initialURL: entry)
        XCTAssertEqual(
            escapePolicy.evaluateObservedDocumentURL(url("about:blank"), sessionID: 1),
            .holdTopLevel(newlyHeld: true)
        )
        XCTAssertTrue(escapePolicy.isHeld)

        // Nil URL observation (e.g. before commit / offline failure) does not falsely trigger commerce hold.
        var nilURLPolicy = AppContentBrowserPolicy(initialURL: entry)
        XCTAssertEqual(nilURLPolicy.evaluateObservedDocumentURL(nil, sessionID: 1), .allow)
        XCTAssertFalse(nilURLPolicy.isHeld)

        // Cooperative preflight catches SPA transitions early, ignores subframe messages, and fails closed on bad URLs.
        var coopPolicy = AppContentBrowserPolicy(initialURL: entry)
        XCTAssertEqual(
            coopPolicy.evaluateCooperativePreflight(
                urlString: "https://app.example/#/checkout",
                isMainFrame: false,
                sessionID: 1
            ),
            .allow
        )
        XCTAssertEqual(
            coopPolicy.evaluateCooperativePreflight(
                urlString: "https://app.example/#/checkout",
                isMainFrame: true,
                sessionID: 1
            ),
            .holdTopLevel(newlyHeld: true)
        )
        XCTAssertTrue(coopPolicy.isHeld)

        var malformedPolicy = AppContentBrowserPolicy(initialURL: entry)
        XCTAssertEqual(
            malformedPolicy.evaluateCooperativePreflight(urlString: "ht tp://bad url", isMainFrame: true, sessionID: 1),
            .holdTopLevel(newlyHeld: true)
        )
    }

    func testNewWindowAndSubframeViolationsEnforceCorrectBoundaries() {
        var policy = AppContentBrowserPolicy(initialURL: url("https://app.example/home"))

        // Subframe violation cancels subframe only and keeps active top-level page alive.
        XCTAssertEqual(
            policy.evaluateNavigationAction(
                url: url("https://js.stripe.com/v3/elements-inner-card.html"),
                isMainFrame: false,
                sessionID: 1
            ),
            .blockSubframe
        )
        XCTAssertEqual(
            policy.evaluateNavigationResponse(
                url: url("https://partner.example/billing"),
                isForMainFrame: false,
                sessionID: 1
            ),
            .blockSubframe
        )
        XCTAssertEqual(policy.state, .active(sessionID: 1))

        // Allowed same-origin new window stays in-sheet.
        XCTAssertEqual(policy.evaluateNewWindow(url: url("https://app.example/help"), sessionID: 1), .allow)

        // Cross-origin or commerce new window triggers immediate top-level hold.
        XCTAssertEqual(
            policy.evaluateNewWindow(url: url("https://partner.example/home"), sessionID: 1),
            .holdTopLevel(newlyHeld: true)
        )
        XCTAssertTrue(policy.isHeld)
    }

    func testDisallowedInitialURLStartsHeldWithoutReturnOption() {
        for invalidInitial in [
            "http://app.example/home",
            "about:blank",
            "blob:https://app.example/123",
            "data:text/html,hi",
            "https://app.example/checkout",
            "https://app.example/#/top-up",
            "https://checkout.stripe.com/c/pay/123",
        ] {
            var policy = AppContentBrowserPolicy(initialURL: url(invalidInitial))
            XCTAssertTrue(policy.isHeld, invalidInitial)
            XCTAssertNil(policy.allowedOrigin, invalidInitial)
            XCTAssertFalse(policy.canReturnToInitialEntry, invalidInitial)
            XCTAssertNil(policy.returnToInitialEntry(), invalidInitial)
            XCTAssertTrue(policy.isHeld, invalidInitial)
        }
    }

    func testCooperativeScriptGuardsMainFrameAndInjectsNoPrivilegedGlobal() {
        let script = AppContentBrowserPolicy.cooperativeNavigationObserverScript
        XCTAssertTrue(script.contains("window !== window.top"))
        XCTAssertTrue(script.contains("pushState"))
        XCTAssertTrue(script.contains("replaceState"))
        XCTAssertTrue(script.contains("hashchange"))
        XCTAssertTrue(script.contains("popstate"))
        XCTAssertTrue(script.contains(AppContentBrowserPolicy.cooperativeHandlerName))
        XCTAssertFalse(script.contains("window.atum"))
    }
}
