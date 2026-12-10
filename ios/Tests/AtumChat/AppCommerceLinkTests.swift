import XCTest
@testable import AtumChat

/// REL-B4 fix round r19 (Sol review of `dadc7f85`, finding 1): a known Atum
/// app's commerce page is held from every room, not only the app's own chat.
/// `https://moon.atumplatform.com/top-up` pasted into a people chat must not
/// open in `SFSafariViewController`.
final class AppCommerceLinkTests: XCTestCase {
    private func decision(_ text: String) -> LinkPolicy.Decision { LinkPolicy.decision(for: text) }

    func testFirstPartyAppCommercePagesAreHeldInAnyRoom() {
        for text in ["https://moon.atumplatform.com/top-up", "https://moon.atumplatform.com/top_up?pack=1",
                     "https://MOON.atumplatform.com./Top-Up/", "https://andy.atumplatform.com/en/pricing",
                     "https://atumplatform.com/checkout", "https://moon.atumplatform.com/account/billing#x"] {
            XCTAssertEqual(decision(text), .hold, text)
            XCTAssertTrue(LinkPolicy.isAppCommerceLink(URL(string: text)!), text)
        }
    }

    func testFirstPartyAppPagesThatSellNothingStillOpen() {
        for text in ["https://moon.atumplatform.com/readings", "https://atumplatform.com/moon?x=1#top",
                     "https://moon.atumplatform.com/top-ups-explained-blog"] {
            guard case .openInApp = decision(text) else { return XCTFail("\(text) should open") }
            XCTAssertTrue(LinkPolicy.isAppOriginLink(URL(string: text)!), text)
        }
    }

    /// Outside the known app origins a commerce-looking path is an ordinary
    /// page in a people chat; the app chat's own rule (`appContentDecision`)
    /// is unchanged.
    func testUnknownOriginsKeepTheirOrdinaryDecision() {
        guard case .openInApp = decision("https://example.org/pricing") else { return XCTFail("should open") }
        XCTAssertFalse(LinkPolicy.isAppOriginLink(URL(string: "https://example.org/pricing")!))
        XCTAssertFalse(LinkPolicy.isAppOriginLink(URL(string: "https://notatumplatform.com/x")!))
        XCTAssertEqual(LinkPolicy.appContentDecision(for: URL(string: "https://example.org/pricing")!), .block)
        // A lookalike host is not first-party.
        guard case .openInApp = decision("https://atumplatform.com.evil.test/top-up") else {
            return XCTFail("lookalike is not an app origin")
        }
    }

    /// A catalog app on its own origin: its `web_origin` and the paths of its
    /// commerce routes, recorded when its workspace is read, hold its
    /// checkout page whatever the path is called.
    func testRecordedAppOriginHoldsItsCommerceRoutePaths() {
        let origin = URL(string: "https://shop-app.r19-fixture.test")!
        let page = URL(string: "https://shop-app.r19-fixture.test/credits")!
        guard case .openInApp = LinkPolicy.decision(for: page) else { return XCTFail("unknown origin opens") }
        LinkPolicy.appOrigins.record(origin: origin, commerceRoutePaths: ["/credits/", "/en/Store?tab=1"])

        for text in ["https://shop-app.r19-fixture.test/credits", "https://SHOP-APP.r19-fixture.test/credits/",
                     "https://shop-app.r19-fixture.test/credits/pack/3?x=1", "https://shop-app.r19-fixture.test/en/store",
                     "https://shop-app.r19-fixture.test/top-up"] {
            XCTAssertEqual(decision(text), .hold, text)
            XCTAssertEqual(LinkPolicy.appContentDecision(for: URL(string: text)!), .block, text)
        }
        // iOS reviewed-route allow-list: every other page on the registered
        // origin is held too (it opens only through the signed launch).
        for text in ["https://shop-app.r19-fixture.test/credits-faq", "https://shop-app.r19-fixture.test/",
                     "https://shop-app.r19-fixture.test/readings"] {
            XCTAssertEqual(decision(text), .hold, text)
            XCTAssertTrue(LinkPolicy.isAppOriginLink(URL(string: text)!), text)
            XCTAssertEqual(LinkPolicy.appContentDecision(for: URL(string: text)!), .allow, "no commerce: \(text)")
        }
        // Another host never inherits the recorded paths.
        guard case .openInApp = decision("https://other.r19-fixture.test/credits") else {
            return XCTFail("paths are per origin")
        }
    }

    func testOriginsThatAreNotWebOriginsAreIgnored() {
        LinkPolicy.appOrigins.record(origin: URL(string: "mailto:pay@ignored.r19-fixture.test")!,
                                     commerceRoutePaths: ["/x"])
        LinkPolicy.appOrigins.record(origin: URL(string: "https://root-only.r19-fixture.test")!,
                                     commerceRoutePaths: ["/", ""])
        XCTAssertFalse(LinkPolicy.appOrigins.contains(host: "ignored.r19-fixture.test"))
        // `/` is never a commerce path, but every link to a registered app
        // origin is held (iOS reviewed-route allow-list).
        XCTAssertFalse(LinkPolicy.isAppCommerceLink(URL(string: "https://root-only.r19-fixture.test/")!))
        XCTAssertEqual(decision("https://root-only.r19-fixture.test/"), .hold)
        XCTAssertEqual(decision("https://root-only.r19-fixture.test/checkout"), .hold)
    }

    /// iOS reviewed-route allow-list (App Store 3.1): every entry decision
    /// that goes through `LinkPolicy.decision` holds a registered app origin:
    /// the chat link router, Bot API rich `url` buttons, card URL actions and
    /// link previews, and shared links. An unregistered origin is unchanged.
    func testEveryLinkToARegisteredAppOriginIsHeldFromEveryEntry() {
        let page = URL(string: "https://reviewed-app.rr-fixture.test/reader/tarot?focus=birth")!
        let other = URL(string: "https://unregistered.rr-fixture.test/reader/tarot")!
        guard case .openInApp = decision(page.absoluteString) else { return XCTFail("unregistered origin opens") }
        LinkPolicy.appOrigins.record(origin: URL(string: "https://reviewed-app.rr-fixture.test")!,
                                     commerceRoutePaths: ["/shop"], reviewedRoutePaths: ["/reader/tarot"])

        // Chat link router (`ChatLinkRouter.open`) and every text link.
        XCTAssertEqual(decision(page.absoluteString), .hold)
        XCTAssertEqual(decision("http://REVIEWED-APP.rr-fixture.test./"), .hold)
        // Bot API rich `url` buttons and card URL actions: not drawn.
        let button = BotAPIRichMessage.Button.url(label: "Open", url: page)
        let context = BotAPIRichMessage.DisplayContext(purchaseRouteID: nil, acceptsReplies: true)
        XCTAssertFalse(BotAPIRichMessage.opens(page))
        XCTAssertEqual(BotAPIRichMessage.availability(of: button, in: context), .hidden)
        XCTAssertNil(BotAPIRichMessage.visibleAction(of: .init(title: "T", action: .url(page)), in: context))
        // Shared links: still listed, but a tap is held.
        XCTAssertEqual(SharedCollectionsPolicy.links(in: "see " + page.absoluteString), [page.absoluteString])
        let shared = SharedCollectionItem(id: "l", eventID: "$e", sender: "@a:b.test", timestamp: Date(),
                                          kind: .link, name: nil, url: page.absoluteString, media: nil, thumbnail: nil)
        XCTAssertEqual(shared.linkDecision, .hold)

        // Any other origin behaves exactly as before.
        guard case .openInApp = decision(other.absoluteString) else { return XCTFail("other origin opens") }
        XCTAssertTrue(BotAPIRichMessage.opens(other))
        XCTAssertTrue(LinkPolicy.isReviewedAppPage(other), "no rule off a registered origin")
    }

    /// The browser's reviewed-path rule: whole path segments under a reviewed
    /// route path; query and fragment ignored; hold-only (commerce) and
    /// undeclared paths refused. Entry exemptions are the browser policy's.
    func testReviewedPathsMatchWholeSegments() {
        LinkPolicy.appOrigins.record(origin: URL(string: "https://paths-app.rr-fixture.test")!,
                                     commerceRoutePaths: ["/wallet/refill", "/gems"],
                                     reviewedRoutePaths: ["/reader/tarot", "/Library/", "/"])
        func reviewed(_ path: String) -> Bool {
            LinkPolicy.isReviewedAppPage(URL(string: "https://paths-app.rr-fixture.test" + path)!)
        }
        for path in ["/reader/tarot", "/reader/tarot/", "/reader/tarot/123", "/reader/tarot?focus=birth",
                     "/reader/tarot/123#notes", "/READER/Tarot", "/library", "/library/a/b", "/", ""] {
            XCTAssertTrue(reviewed(path), path)
        }
        for path in ["/reader/tarot-extra", "/reader", "/reader/tarotx/1", "/wallet/refill", "/gems/1",
                     "/settings", "/reader/tarot/../../settings", "/libraryx"] {
            XCTAssertFalse(reviewed(path), path)
        }
        // A reviewed `/` admits only the root, never the whole site.
        XCTAssertFalse(reviewed("/anything"))
        XCTAssertFalse(reviewed("/atum/launch"), "no entry is admitted here")
        // The latest manifest replaces the reviewed set.
        LinkPolicy.appOrigins.record(origin: URL(string: "https://paths-app.rr-fixture.test")!,
                                     commerceRoutePaths: [], reviewedRoutePaths: ["/library"])
        XCTAssertFalse(reviewed("/reader/tarot"))
        XCTAssertTrue(reviewed("/library/a"))
        XCTAssertTrue(LinkPolicy.isAppCommerceLink(URL(string: "https://paths-app.rr-fixture.test/gems")!),
                      "commerce paths are never dropped")
        // A catalog registration (no reviewed paths given) keeps the set.
        LinkPolicy.appOrigins.record(origin: URL(string: "https://paths-app.rr-fixture.test")!, commerceRoutePaths: [])
        XCTAssertTrue(reviewed("/library/a"))
        // An origin known only from the catalog holds every page.
        LinkPolicy.appOrigins.record(origin: URL(string: "https://catalog-only.rr-fixture.test")!, commerceRoutePaths: [])
        XCTAssertFalse(LinkPolicy.isReviewedAppPage(URL(string: "https://catalog-only.rr-fixture.test/library")!))
        XCTAssertEqual(decision("https://catalog-only.rr-fixture.test/library"), .hold)
        XCTAssertTrue(LinkPolicy.isRegisteredAppOrigin(URL(string: "https://catalog-only.rr-fixture.test/x")!))
        XCTAssertFalse(LinkPolicy.isRegisteredAppOrigin(URL(string: "https://not-registered.rr-fixture.test/x")!))
    }

    /// Payment hosts keep their hold through the same gate.
    func testPaymentHostsStayHeld() {
        XCTAssertEqual(decision("https://checkout.stripe.com/c/pay/cs_1"), .hold)
        XCTAssertEqual(decision("https://pay.payos.vn/web/abc"), .hold)
    }
}
