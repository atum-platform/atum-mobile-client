import XCTest
@testable import AtumChat

/// REL-B4 (App Store 3.1.1 / 3.1.3(b)): on iPhone no third-party app's
/// purchase, checkout or upgrade entry is drawn or opened, and the in-app
/// browser that shows an app's own pages never reaches a checkout.
final class IAPPositionTests: XCTestCase {
    private func url(_ text: String) -> URL { URL(string: text)! }

    func testHostedCheckoutsAndWalletsAreHeldAsLinks() {
        for text in ["https://checkout.stripe.com/c/pay/cs_live_x", "https://buy.stripe.com/abc",
                     "https://billing.stripe.com/p/session/x", "https://invoice.stripe.com/i/x",
                     "https://js.stripe.com/v3/elements-inner-card.html",
                     "https://www.paypal.com/checkoutnow?token=x", "https://paypal.me/someone",
                     "https://checkout.paddle.com/x", "https://moon.lemonsqueezy.com/checkout/buy/x",
                     "https://payment.momo.vn/x", "https://sandbox.vnpayment.vn/paymentv2/x",
                     "https://qcgateway.zalopay.vn/openinapp?order=x"] {
            XCTAssertEqual(LinkPolicy.decision(for: text), .hold, text)
        }
        // A Stripe marketing page, or an ordinary site, still opens.
        for text in ["https://stripe.com/docs", "https://example.com/plans-for-the-weekend"] {
            guard case .openInApp = LinkPolicy.decision(for: text) else { return XCTFail(text) }
        }
    }

    func testEveryCommerceRouteIsHeldWhateverThePurchaseRouteIs() {
        for route in ["top-up", "top_up", "TopUp", "purchase", "pricing", "plans", "upgrade", "checkout",
                      "billing", "subscribe", "subscription", "wallet", "buy"] {
            XCTAssertTrue(LinkPolicy.holdsAppRoute(route, purchaseRouteID: nil), route)
            XCTAssertTrue(LinkPolicy.holdsAppRoute(route, purchaseRouteID: "readings-pack"), route)
        }
        XCTAssertTrue(LinkPolicy.holdsAppRoute("readings-pack", purchaseRouteID: "readings-pack"))
        for route in ["readings", "chat", "profile", "history", "settings"] {
            XCTAssertFalse(LinkPolicy.holdsAppRoute(route, purchaseRouteID: "top-up"), route)
        }
    }

    func testNoticeButtonForAnyCommerceRouteIsHidden() {
        let notice = AppBotNoticeButtons.Notice(id: "n", message: .init(code: .busy,
                                                                         action: .openAppRoute(app: "moon", routeID: "pricing")))
        let context = AppBotNoticeButtons.Context(currentRoomID: "!moon", botIsSetUp: true,
                                                  purchaseRouteID: "top_up", botRoomIDByApp: [:])
        XCTAssertTrue(AppBotNoticeButtons.actions(for: [notice], context: context).isEmpty)
    }

    func testAppPageNavigationBlocksCheckoutHostsAndPaths() {
        for text in ["https://moon.atum.example/top-up", "https://moon.atum.example/app/checkout?plan=x",
                     "https://andy.atum.example/en/pricing", "https://moon.atum.example/Billing/",
                     "https://moon.atum.example/top_up", "https://checkout.stripe.com/c/pay/x",
                     "https://www.paypal.com/webapps/x", "https://js.stripe.com/v3/x"] {
            XCTAssertEqual(LinkPolicy.appContentDecision(for: url(text)), .block, text)
        }
    }

    func testAppPageNavigationKeepsTheAppsOwnPages() {
        for text in ["https://moon.atum.example/readings", "https://moon.atum.example/launch?t=signed",
                     "https://moon.atum.example/terms", "https://andy.atum.example/chat/123",
                     "https://moon.atum.example/readings?ref=pricing",
                     "https://app.example/readings#section-2",
                     "https://app.example/launch?code=abc#atum_start_param=rep_1"] {
            XCTAssertEqual(LinkPolicy.appContentDecision(for: url(text)), .allow, text)
        }
        // Top-level app sheets never admit non-HTTPS schemes (Stage A4-S0).
        for text in ["http://app.example/readings", "about:blank",
                     "blob:https://app.example/x", "data:text/html,hi"] {
            XCTAssertEqual(LinkPolicy.appContentDecision(for: url(text)), .block, text)
        }
        // Subframes may still use `about:blank`, same-origin `blob:`, and `data:`.
        let origin = LinkPolicy.HTTPSOrigin(host: "app.example")
        for text in ["about:blank", "blob:https://app.example/x", "data:text/html,hi"] {
            XCTAssertEqual(
                LinkPolicy.appContentDecision(for: url(text), isMainFrame: false, allowedOrigin: origin),
                .allow,
                text
            )
        }
    }

    func testAppPageNavigationNeverLeavesThePageForOtherSchemes() {
        for text in ["itms-apps://apps.apple.com/app/id1", "mailto:a@b.test", "tel:+12025550133",
                     "moon://buy", "javascript:alert(1)"] {
            XCTAssertEqual(LinkPolicy.appContentDecision(for: url(text)), .block, text)
        }
    }
}
