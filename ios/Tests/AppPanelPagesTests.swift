import AtumChat
import Foundation
import XCTest
@testable import AtumNativeAPI

/// AS-11: an app chat's side panel pages (desktop `matrix/app-bots/panel.tsx`,
/// `shared/app-panel.ts`).
final class AppPanelPagesTests: XCTestCase {
    private let version = "00000000-0000-4000-8000-088a99dcb870"

    private func route(_ id: String, _ en: String, icon: String = "book",
                       placements: String = #"["menu"]"#, session: String = "required") -> String {
        #"{"id":"\#(id)","label":{"vi":"vi-\#(en)","en":"\#(en)"},"icon":"\#(icon)","path":"/\#(id)","placements":\#(placements),"session":"\#(session)"}"#
    }

    private func workspace(routes: [String], panel: String? = nil, launch: String = #"{"profile":"atum.app-launch/1","path":"/atum/launch"}"#,
                           version: String? = nil) throws -> AppWorkspaceSnapshot {
        let v = version ?? self.version
        let sibling = panel.map { #","app_panel":\#($0)"# } ?? ""
        let data = Data("""
        {"profile":"atum.app-workspace/1","descriptor":{"app":"moon","app_version_id":"\(v)"},
         "manifest":{"profile":"atum.remote-app-manifest/1","app":{"slug":"moon","app_version_id":"\(v)"},
          "launch":\(launch),"routes":[\(routes.joined(separator: ","))]},
         "web_origin":"https://moon.atumplatform.com","network_origins":[]\(sibling)}
        """.utf8)
        return try NativeAPI.decode(AppWorkspaceSnapshot.self, from: data)
    }

    private func app(link: String = "linked", mode: String = "external_account", availability: String = "available",
                     state: String = "active", consent: String = "accepted", transport: String? = nil) throws -> AppDescriptor {
        let device = state == "active"
            ? #"{"device_id":"MOON.1","ed25519":"\#(String(repeating: "A", count: 43))","curve25519":"\#(String(repeating: "B", count: 43))"}"#
            : "null"
        let transportField = transport.map { #","transport_mode":"\#($0)""# } ?? ""
        let data = Data("""
        {"profile":"\(AppCatalogResponse.profile)","apps":[{
         "app":"moon","app_id":"00000000-0000-4000-8000-00000000a001","app_version_id":"\(version)",
         "name":{"vi":"Moon","en":"Moon"},"subtitle":{"vi":"Lắng nghe","en":"Listens"},
         "description":{"vi":"Mô tả","en":"About Moon"},"icon":null,"accent":null,"affiliation":"first_party",
         "verified":true,"verification":"official","availability":"\(availability)","roster_default":true,
         "roster_order":0,"supported_modes":["direct"],"matrix_room_context":"addressed_only","has_surface":true,
         "link":{"mode":"\(mode)","state":"\(link)"},
         "bot":{"v":1,"user_id":"@app-moon:atumplatform.com","handle":"moon_bot","display_name":"Moon",
          "avatar":{"url":"https://moon.atumplatform.com/a.png","sha256":"\(String(repeating: "a", count: 64))"},
          "device_generation":1,"device":\(device),"state":"\(state)","groups":true,"consent":"\(consent)",
          "disclosure_version":3,"open_route_id":"chat","open_shared_memory":false,
          "purchase_route_id":"top-up"\(transportField)}}]}
        """.utf8)
        return try NativeAPI.decode(AppCatalogResponse.self, from: data).apps[0]
    }

    private var moonRoutes: [String] {
        [route("chat", "Chat", icon: "message"), route("library", "Library", icon: "books"),
         route("readings", "Readings", icon: "book-2"), route("match", "Match", icon: "hearts"),
         route("top-up", "Top up", icon: "coin", placements: #"["composer"]"#)]
    }

    func testWorkspaceKeepsRouteLabelsIconsAndTheDeclaredPanel() throws {
        let value = try workspace(routes: moonRoutes, panel: """
        {"profile":"atum.app-panel/1","default_page":"readings","pages":[
          {"route_id":"readings","glyph":"book-open-text","tag":{"vi":"Mới","en":"New"}},
          {"route_id":"library","glyph":"books"}]}
        """)
        XCTAssertEqual(value.routes.first { $0.id == "readings" }?.label.localized(locale: "vi"), "vi-Readings")
        XCTAssertEqual(value.routes.first { $0.id == "readings" }?.label.localized(locale: "ja"), "Readings")
        XCTAssertEqual(value.routes.first { $0.id == "library" }?.icon, "books")
        XCTAssertEqual(value.panel?.pages.map(\.routeID), ["readings", "library"])
        XCTAssertEqual(value.panel?.pages.map(\.glyph), ["book-open-text", "books"])
        XCTAssertEqual(value.panel?.defaultPage, "readings")
    }

    /// Desktop `decodeAppPanel`: an invalid declaration is dropped, never the manifest.
    func testInvalidPanelIsDroppedAndTheManifestStands() throws {
        for panel in [
            #"{"profile":"atum.app-panel/2","pages":[{"route_id":"library","glyph":"books"}]}"#,
            #"{"profile":"atum.app-panel/1","pages":[]}"#,
            #"{"profile":"atum.app-panel/1","pages":[{"route_id":"top-up","glyph":"coins"}]}"#,
            #"{"profile":"atum.app-panel/1","pages":[{"route_id":"nope","glyph":"coins"}]}"#,
            #"{"profile":"atum.app-panel/1","pages":[{"route_id":"library","glyph":"books"},{"route_id":"library","glyph":"books"}]}"#,
            #"{"profile":"atum.app-panel/1","default_page":"match","pages":[{"route_id":"library","glyph":"books"}]}"#,
            #"{"profile":"atum.app-panel/1","pages":[{"route_id":"library","glyph":"Books!"}]}"#,
            #"{"profile":"atum.app-panel/1","pages":[{"route_id":"library","glyph":"books","extra":1}]}"#,
            #"{"profile":"atum.app-panel/1","pages":[{"route_id":"library","glyph":"books","tag":{"vi":"quá dài để làm nhãn","en":"x"}}]}"#,
            #""not an object""#,
        ] {
            let value = try workspace(routes: moonRoutes, panel: panel)
            XCTAssertNil(value.panel, panel)
            XCTAssertEqual(value.routes.count, 5, panel)
        }
        XCTAssertNil(try workspace(routes: moonRoutes).panel)
    }

    func testPagesFollowTheDeclarationAndNeverRepeatTheChat() throws {
        let declared = try workspace(routes: moonRoutes, panel: """
        {"profile":"atum.app-panel/1","pages":[{"route_id":"match","glyph":"heart"},
          {"route_id":"chat","glyph":"chat-circle"},{"route_id":"readings","glyph":"book-open-text"}]}
        """)
        let pages = AppPanelPagesPolicy.pages(declared, app: try app())
        XCTAssertEqual(pages.map(\.id), ["match", "readings"])
        XCTAssertEqual(pages.map(\.glyph), ["heart", "book-open-text"])

        // Without a declaration: the menu routes, in manifest order, with their icons.
        let menu = AppPanelPagesPolicy.pages(try workspace(routes: moonRoutes), app: try app())
        XCTAssertEqual(menu.map(\.id), ["library", "readings", "match"])
        XCTAssertEqual(menu.map(\.glyph), ["books", "book-2", "hearts"])
    }

    /// Every declared session page opens, as on desktop. REL-B4: commerce
    /// pages (the app's purchase route and `LinkPolicy.commerceRouteIDs`)
    /// are not drawn at all.
    func testDeclaredSessionPagesOpenExceptCommerce() throws {
        let value = try workspace(routes: moonRoutes)
        let pages = AppPanelPagesPolicy.pages(value, app: try app())
        XCTAssertEqual(pages.filter(\.opens).map(\.id), ["library", "readings", "match"])
        let withShop = try workspace(routes: moonRoutes + [route("pricing", "Pricing")])
        XCTAssertNil(AppPanelPagesPolicy.pages(withShop, app: try app()).first { $0.id == "pricing" })
        let withTopUp = try workspace(routes: moonRoutes + [route("top_up", "Top up"), route("upgrade", "Upgrade")])
        XCTAssertEqual(AppPanelPagesPolicy.pages(withTopUp, app: try app()).map(\.id), ["library", "readings", "match"])
        XCTAssertTrue(AppPanelPagesPolicy.pages(value, app: try app(consent: "required")).allSatisfy { !$0.opens })
        let noLaunch = try workspace(routes: moonRoutes.map { $0.replacingOccurrences(of: "required", with: "none") },
                                     launch: "null")
        XCTAssertTrue(AppPanelPagesPolicy.pages(noLaunch, app: try app()).allSatisfy { !$0.opens })
    }

    func testPrivateBotReaderUsesSignedPanelWithoutSpecialistLink() throws {
        let reader = route("reports-reader", "Reports", placements: #"["menu","composer"]"#)
        let panel = try workspace(routes: [reader, route("top-up", "Shop"), route("about", "About", session: "none")],
                                  launch: #"{"profile":"atum.app-launch/2","path":"/atum/launch/panel"}"#)
        let bot = try app(link: "never_linked", transport: "bot_api")
        let pages = AppPanelPagesPolicy.pages(panel, app: bot)
        XCTAssertEqual(pages.filter(\.opens).map(\.id), ["reports-reader"])
        XCTAssertTrue(AppPanelPagesPolicy.opensChatRoute("reports-reader", workspace: panel, app: bot))
        XCTAssertFalse(AppPanelPagesPolicy.opensChatRoute("reports", workspace: panel, app: bot))
        XCTAssertFalse(AppPanelPagesPolicy.canRequestLaunch(app: bot, workspace: try workspace(routes: [reader])))
        XCTAssertFalse(AppPanelPagesPolicy.canRequestLaunch(app: bot, workspace: nil))
        for blocked in [try app(link: "never_linked"), try app(link: "unlinked", transport: "bot_api"),
                        try app(consent: "required", transport: "bot_api"), try app(state: "paused", transport: "bot_api")] {
            XCTAssertFalse(AppPanelPagesPolicy.opensChatRoute("reports-reader", workspace: panel, app: blocked))
        }
    }

    /// REQ-APP-PAGE-UNIFIED-LAUNCH-01: a chat route (composer `+`, chip, Bot
    /// API route button, notice) opens in the panel's browser sheet behind the
    /// composer route's gate; every gate fails closed.
    func testChatRouteGateMatchesTheComposerRouteAndFailsClosed() throws {
        let composerRoutes = moonRoutes + [route("birth_intake", "Intake", placements: #"["composer"]"#),
                                           route("about", "About", session: "none"),
                                           route("pricing", "Pricing", placements: #"["composer"]"#)]
        let value = try workspace(routes: composerRoutes)
        let linked = try app()
        // A declared session route opens, menu page or not.
        XCTAssertTrue(AppPanelPagesPolicy.opensChatRoute("readings", workspace: value, app: linked))
        XCTAssertTrue(AppPanelPagesPolicy.opensChatRoute("birth_intake", workspace: value, app: linked))
        // No manifest, another version, an undeclared route.
        XCTAssertFalse(AppPanelPagesPolicy.opensChatRoute("readings", workspace: nil, app: linked))
        let stale = try workspace(routes: composerRoutes, version: "00000000-0000-4000-8000-000000000bad")
        XCTAssertFalse(AppPanelPagesPolicy.opensChatRoute("readings", workspace: stale, app: linked))
        XCTAssertFalse(AppPanelPagesPolicy.opensChatRoute("nope", workspace: value, app: linked))
        // No session, the purchase route, a commerce route.
        XCTAssertFalse(AppPanelPagesPolicy.opensChatRoute("about", workspace: value, app: linked))
        XCTAssertFalse(AppPanelPagesPolicy.opensChatRoute("top-up", workspace: value, app: linked))
        XCTAssertFalse(AppPanelPagesPolicy.opensChatRoute("pricing", workspace: value, app: linked))
        // Consent not accepted, account not linked.
        XCTAssertFalse(AppPanelPagesPolicy.opensChatRoute("readings", workspace: value, app: try app(consent: "required")))
        XCTAssertFalse(AppPanelPagesPolicy.opensChatRoute("readings", workspace: value, app: try app(link: "unlinked")))
        // A manifest without a launch (whose routes then declare no session).
        let noLaunch = try workspace(routes: composerRoutes.map { $0.replacingOccurrences(of: "required", with: "none") },
                                     launch: "null")
        XCTAssertFalse(AppPanelPagesPolicy.opensChatRoute("readings", workspace: noLaunch, app: linked))
    }

    private func declared(_ ids: [String], defaultPage: String?) -> String {
        let pages = ids.map { #"{"route_id":"\#($0)","glyph":"book"}"# }.joined(separator: ",")
        let fallback = defaultPage.map { #","default_page":"\#($0)""# } ?? ""
        return #"{"profile":"atum.app-panel/1"\#(fallback),"pages":[\#(pages)]}"#
    }

    /// Stage A4-S1I (T11): a valid declared `default_page` opens straight into
    /// the browser sheet when the panel shows its pages; otherwise the page
    /// list stays. A commerce default never auto-opens on iPhone.
    func testDefaultPageOpensOnlyWhenLinkedAvailableAndNonCommerce() throws {
        let linked = try app()
        let panel = declared(["library", "readings", "match"], defaultPage: "readings")
        let value = try workspace(routes: moonRoutes, panel: panel)
        XCTAssertEqual(AppPanelPagesPolicy.defaultPage(app: linked, workspace: value, readFailed: false), "readings")
        // A failed refresh that keeps the current manifest keeps its default.
        XCTAssertEqual(AppPanelPagesPolicy.defaultPage(app: linked, workspace: value, readFailed: true), "readings")

        let absent = try workspace(routes: moonRoutes, panel: declared(["library", "readings"], defaultPage: nil))
        XCTAssertNil(AppPanelPagesPolicy.defaultPage(app: linked, workspace: absent, readFailed: false))
        XCTAssertNil(AppPanelPagesPolicy.defaultPage(app: linked, workspace: try workspace(routes: moonRoutes),
                                                     readFailed: false), "no declaration, no default")
        XCTAssertNil(AppPanelPagesPolicy.defaultPage(app: try app(link: "unlinked"), workspace: value,
                                                     readFailed: false), "unlinked shows Connect")
        XCTAssertNil(AppPanelPagesPolicy.defaultPage(app: try app(availability: "unavailable"), workspace: value,
                                                     readFailed: false))
        XCTAssertNil(AppPanelPagesPolicy.defaultPage(app: try app(state: "paused"), workspace: value,
                                                     readFailed: false))
        XCTAssertNil(AppPanelPagesPolicy.defaultPage(app: try app(consent: "required"), workspace: value,
                                                     readFailed: false), "a page the phone cannot open now")
        XCTAssertNil(AppPanelPagesPolicy.defaultPage(app: linked, workspace: nil, readFailed: false))
        let other = try workspace(routes: moonRoutes, panel: panel, version: "00000000-0000-4000-8000-0000000000ff")
        XCTAssertNil(AppPanelPagesPolicy.defaultPage(app: linked, workspace: other, readFailed: false),
                     "a manifest for another version")

        // Commerce: a commerce route ID and the app's purchase route.
        let shop = try workspace(routes: moonRoutes + [route("pricing", "Pricing")],
                                 panel: declared(["library", "pricing"], defaultPage: "pricing"))
        XCTAssertNil(AppPanelPagesPolicy.defaultPage(app: linked, workspace: shop, readFailed: false))
        let purchaseRoutes = moonRoutes.filter { !$0.contains(#""id":"top-up""#) } + [route("top-up", "Top up")]
        let purchase = try workspace(routes: purchaseRoutes,
                                     panel: declared(["library", "top-up"], defaultPage: "top-up"))
        XCTAssertNil(AppPanelPagesPolicy.defaultPage(app: linked, workspace: purchase, readFailed: false))
    }

    /// T11: the default page opens once per panel open; closing its sheet
    /// returns to the page list without re-opening it in a loop.
    func testDefaultPageGateOpensOncePerPanelOpen() {
        var gate = AppPanelDefaultPageGate()
        XCTAssertNil(gate.admit(nil, atHome: true), "nothing to open yet (manifest loading)")
        XCTAssertFalse(gate.consumed)
        XCTAssertEqual(gate.admit("readings", atHome: true), "readings")
        XCTAssertNil(gate.admit("readings", atHome: true), "closing the sheet does not re-open it")
        XCTAssertTrue(gate.consumed)

        var tapped = AppPanelDefaultPageGate()
        tapped.noteUserOpened()
        XCTAssertNil(tapped.admit("readings", atHome: true), "the person chose a page first")

        var away = AppPanelDefaultPageGate()
        XCTAssertNil(away.admit("readings", atHome: false), "a pushed page or open sheet ends the auto-open")
        XCTAssertNil(away.admit("readings", atHome: true))
    }

    /// Desktop's order of checks: connect, unavailable, loading, empty, pages.
    func testStateFollowsDesktopOrder() throws {
        let moon = try app()
        let value = try workspace(routes: moonRoutes)
        XCTAssertEqual(AppPanelPagesPolicy.state(app: try app(link: "unlinked"), workspace: value, readFailed: false),
                       .connect)
        XCTAssertEqual(AppPanelPagesPolicy.state(app: try app(link: "never_linked", mode: "none"), workspace: nil,
                                                 readFailed: false), .loading)
        XCTAssertEqual(AppPanelPagesPolicy.state(app: try app(link: "unlinked", transport: "bot_api"),
                                                 workspace: nil, readFailed: false), .loading)
        XCTAssertEqual(AppPanelPagesPolicy.state(app: try app(state: "paused"), workspace: value, readFailed: false),
                       .unavailable(retry: false))
        XCTAssertEqual(AppPanelPagesPolicy.state(app: try app(availability: "unavailable"), workspace: value,
                                                 readFailed: false), .unavailable(retry: false))
        XCTAssertEqual(AppPanelPagesPolicy.state(app: moon, workspace: nil, readFailed: true),
                       .unavailable(retry: true))
        XCTAssertEqual(AppPanelPagesPolicy.state(app: moon, workspace: nil, readFailed: false), .loading)
        // A failed refresh keeps the pages already read.
        guard case let .pages(pages) = AppPanelPagesPolicy.state(app: moon, workspace: value, readFailed: true) else {
            return XCTFail("a failed refresh dropped the pages")
        }
        XCTAssertEqual(pages.map(\.id), ["library", "readings", "match"])
        XCTAssertEqual(AppPanelPagesPolicy.state(app: moon, workspace: try workspace(routes: [moonRoutes[0]]),
                                                 readFailed: false), .empty)
        // A manifest for another version of the app is a failed read.
        let other = try workspace(routes: moonRoutes, version: "00000000-0000-4000-8000-0000000000ff")
        XCTAssertEqual(AppPanelPagesPolicy.state(app: moon, workspace: other, readFailed: false),
                       .unavailable(retry: true))
    }
}

/// REL-B4 fix round r19: the workspace keeps its `web_origin` and route paths
/// so `LinkPolicy` can hold the app's commerce pages from any room.
final class AppWorkspaceCommerceOriginTests: XCTestCase {
    private let version = "00000000-0000-4000-8000-00000000b0a1"

    private func workspace(origin: String, routes: [(String, String)]) throws -> AppWorkspaceSnapshot {
        let routeJSON = routes.map { id, path in
            #"{"id":"\#(id)","label":{"vi":"\#(id)","en":"\#(id)"},"icon":"book","path":"\#(path)","placements":["menu"],"session":"required"}"#
        }.joined(separator: ",")
        let data = Data("""
        {"profile":"atum.app-workspace/1","descriptor":{"app":"moon","app_version_id":"\(version)"},
         "manifest":{"profile":"atum.remote-app-manifest/1","app":{"slug":"moon","app_version_id":"\(version)"},
          "launch":{"profile":"atum.app-launch/1","path":"/atum/launch"},"routes":[\(routeJSON)]},
         "web_origin":\(origin),"network_origins":[]}
        """.utf8)
        return try NativeAPI.decode(AppWorkspaceSnapshot.self, from: data)
    }

    func testWorkspaceRetainsWebOriginAndRoutePaths() throws {
        let value = try workspace(origin: #""https://moon.atumplatform.com""#,
                                  routes: [("readings", "/readings"), ("top-up", "/wallet/refill"), ("gems", "/gems")])
        XCTAssertEqual(value.webOrigin, URL(string: "https://moon.atumplatform.com"))
        XCTAssertEqual(value.routes.map(\.path), ["/readings", "/wallet/refill", "/gems"])
        XCTAssertEqual(value.commerceRoutePaths(purchaseRouteID: nil), ["/wallet/refill"])
        XCTAssertEqual(value.commerceRoutePaths(purchaseRouteID: "gems"), ["/wallet/refill", "/gems"])
    }

    func testMalformedWebOriginIsDroppedWithoutFailingTheManifest() throws {
        for origin in [#""not a url""#, #""ftp://moon.example""#, "null", "42"] {
            XCTAssertNil(try workspace(origin: origin, routes: [("chat", "/chat")]).webOrigin, origin)
        }
    }

    func testRecordingHoldsTheAppsPurchasePathEverywhere() throws {
        let value = try workspace(origin: #""https://gem-app.r19-workspace.test""#,
                                  routes: [("readings", "/readings"), ("gems", "/gem-shop")])
        let shop = URL(string: "https://gem-app.r19-workspace.test/gem-shop/42")!
        guard case .openInApp = LinkPolicy.decision(for: shop) else { return XCTFail("unrecorded origin opens") }
        value.recordCommerceOrigin(purchaseRouteID: "gems")
        XCTAssertEqual(LinkPolicy.decision(for: shop), .hold)
        guard case .openInApp = LinkPolicy.decision(for: URL(string: "https://gem-app.r19-workspace.test/readings")!) else {
            return XCTFail("non-commerce route opens")
        }
    }
}
