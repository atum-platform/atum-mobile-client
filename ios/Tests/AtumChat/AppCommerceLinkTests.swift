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
        for text in ["https://shop-app.r19-fixture.test/credits-faq", "https://shop-app.r19-fixture.test/",
                     "https://shop-app.r19-fixture.test/readings"] {
            guard case .openInApp = decision(text) else { return XCTFail("\(text) should open") }
            XCTAssertTrue(LinkPolicy.isAppOriginLink(URL(string: text)!), text)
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
        // `/` is never a commerce path: the app's home page still opens.
        guard case .openInApp = decision("https://root-only.r19-fixture.test/") else {
            return XCTFail("root opens")
        }
        XCTAssertEqual(decision("https://root-only.r19-fixture.test/checkout"), .hold)
    }

    /// Payment hosts keep their hold through the same gate.
    func testPaymentHostsStayHeld() {
        XCTAssertEqual(decision("https://checkout.stripe.com/c/pay/cs_1"), .hold)
        XCTAssertEqual(decision("https://pay.payos.vn/web/abc"), .hold)
    }
}
