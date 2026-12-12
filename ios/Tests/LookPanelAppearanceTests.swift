import AtumChat
import Foundation
import XCTest
@testable import AtumNativeAPI

/// spec/look-pack/v1.3 fixtures (`Fixtures/look-pack-v1.3`, pinned).
enum LookAppearanceFixtures {
    static func data(_ path: String) throws -> Data {
        let folder = try XCTUnwrap(Bundle.module.url(forResource: "look-pack-v1.3", withExtension: nil))
        return try Data(contentsOf: folder.appendingPathComponent(path))
    }

    static func object(_ name: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data("fixtures/\(name).published.json")) as? [String: Any])
    }

    static func cases(_ name: String) throws -> [[String: Any]] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data("fixtures/\(name).json")) as? [[String: Any]])
    }

    static func pack(_ name: String) throws -> LookPack {
        try LookFixtures.decode(LookPack.self, object(name))
    }

    static func appearance(_ value: Any?) throws -> LookAppearance? {
        guard let raw = value as? String else { return nil }
        return try XCTUnwrap(LookAppearance(rawValue: raw))
    }
}

/// spec/look-pack/v1.3 `panel_appearance`: Atum's controls on an integrated
/// app's pages stand light, dark or automatic (the outer Atum appearance).
/// Exact route > default > legacy; the page base and web content are kept.
final class LookPanelAppearanceTests: XCTestCase {
    func testPinnedFixtureDigests() throws {
        let pins = try XCTUnwrap(String(data: LookAppearanceFixtures.data("PINNED-SHA256"), encoding: .utf8))
        let lines = pins.split(separator: "\n").map { $0.split(separator: " ", omittingEmptySubsequences: true) }
        XCTAssertEqual(lines.count, 9)
        for line in lines {
            let path = String(line[1])
            XCTAssertEqual(LookFixtures.digest(try LookAppearanceFixtures.data(path)), String(line[0]), path)
        }
    }

    /// Older rules still hold: the legacy pack has no preference, the
    /// page-base pack keeps the same page base, and the no-art pack carries
    /// a preference with no panel and no assets.
    func testPublishedPacksKeepLegacyAndCarryNoArtPreference() throws {
        let legacy = try LookAppearanceFixtures.pack("legacy")
        let pageBase = try LookAppearanceFixtures.pack("page-base")
        let noArt = try LookAppearanceFixtures.pack("no-art")
        XCTAssertNil(legacy.panelAppearance)
        XCTAssertEqual(pageBase.panel, legacy.panel)
        XCTAssertEqual(pageBase.panelAppearance, LookPanelAppearance(defaultMode: nil, routes: ["home": .dark]))
        XCTAssertNil(noArt.panel)
        XCTAssertTrue(noArt.assets.isEmpty)
        XCTAssertEqual(noArt.panelAppearance, LookPanelAppearance(defaultMode: .dark, routes: [
            "home": .light, "chat": .automatic, "reports-reader": .light,
        ]))
        for outer in LookAppearance.allCases {
            let old = LookResolver.appPanel(pack: legacy, appearance: outer)
            let new = LookResolver.appPanel(pack: pageBase, appearance: outer)
            XCTAssertEqual(new.pageBase, old.pageBase)
            XCTAssertEqual(new.pageTone, old.pageTone)
            XCTAssertEqual(old.pages.surface(route: "home"), ResolvedAppPageSurface(base: "#FFFFFF", tone: .light))
        }

        // The frozen v1 Moon pack is legacy too.
        let moon = try LookFixtures.decode(LookPack.self, LookFixtures.object())
        XCTAssertNil(moon.panelAppearance)
        let moonPages = LookResolver.appPanel(pack: moon, appearance: .dark).pages
        XCTAssertEqual(moonPages.surface(route: "home"), moonPages.legacy)
    }

    /// `navigation.json` in order with the named cached packs: open, `⋯`
    /// switches, an outer change, Back, replacement, removal and an account
    /// change each resolve synchronously from the pack in hand.
    func testNavigationSequence() throws {
        var history = AppContentRouteHistory()
        let authority = AppContentContainerAuthority(accountKey: "a", accountGeneration: 1,
                                                     appID: "test", bindingKey: "binding")
        var route: String?
        for (index, step) in try LookAppearanceFixtures.cases("navigation").enumerated() {
            let label = "#\(index) \(step["event"] ?? "")"
            let pack = try (step["pack"] as? String).map(LookAppearanceFixtures.pack)
            let outer = try XCTUnwrap(LookAppearanceFixtures.appearance(step["outer"]), label)
            switch step["event"] as? String {
            case "switch":
                route = try XCTUnwrap(step["route"] as? String)
                history.committed(try XCTUnwrap(route), authority: authority)
            case "back":
                let action = history.back(webCanGoBack: false, current: route, authority: authority)
                guard case let .relaunch(previous) = action else { return XCTFail(label) }
                history.leaveCurrentRoute()
                route = previous
                history.committed(previous, authority: authority)
            default:
                break
            }
            XCTAssertEqual(route, step["route"] as? String, label)
            let expected = try LookAppearanceFixtures.appearance(step["expected"])
            let look = LookResolver.appPanel(pack: pack, appearance: outer)
            let pages = look.pages
            XCTAssertEqual(pages.declaredTone(route: route), expected, label)
            // Before a page is selected the panel home takes the same tone.
            if route == nil { XCTAssertEqual(look.home?.tone, expected, label) }
            guard let expected else {
                XCTAssertEqual(pages.surface(route: route), pages.legacy, label)
                continue
            }
            let surface = try XCTUnwrap(pages.surface(route: route), label)
            XCTAssertEqual(surface.tone, expected, label)
            XCTAssertEqual(surface.base, pages.legacy?.base, label)
        }

        // The page-base home case: dark controls on an opaque Atum backing
        // above the white page, which keeps its base.
        let home = try XCTUnwrap(LookResolver.appPanel(pack: LookAppearanceFixtures.pack("page-base"),
                                                       appearance: .light).pages.surface(route: "home"))
        XCTAssertEqual(home, ResolvedAppPageSurface(base: "#FFFFFF", tone: .dark, backsControls: true))
        // No page base: the controls' own Atum ground needs no backing.
        let noArt = try XCTUnwrap(LookResolver.appPanel(pack: LookAppearanceFixtures.pack("no-art"),
                                                        appearance: .light).pages.surface(route: "reports"))
        XCTAssertEqual(noArt, ResolvedAppPageSurface(base: nil, tone: .dark))
    }

    /// `fallback.json`: each preference substituted into the decoded no-art
    /// input before preference parsing.
    func testFallbackPreferences() throws {
        for (index, item) in try LookAppearanceFixtures.cases("fallback").enumerated() {
            var raw = try LookAppearanceFixtures.object("no-art")
            raw["panel_appearance"] = item["preference"] ?? NSNull()
            let pack = try LookFixtures.decode(LookPack.self, raw)
            let outer = try XCTUnwrap(LookAppearanceFixtures.appearance(item["outer"]))
            let pages = LookResolver.appPanel(pack: pack, appearance: outer).pages
            XCTAssertEqual(pages.declaredTone(route: item["route"] as? String),
                           try LookAppearanceFixtures.appearance(item["expected"]), "#\(index)")
        }
    }

    func testMalformedRouteSiblingsAreIgnoredOneByOne() throws {
        var raw = try LookAppearanceFixtures.object("no-art")
        raw["panel_appearance"] = [
            "default": "dark",
            "unknown": "field",
            "routes": [
                "home": "light", "reports-reader": "automatic",
                "reports": "sepia", "chat": "Light", "number": 3, "null": NSNull(),
                "https://app.example/home": "light", "Home": "light", "/home": "light", "": "light",
            ] as [String: Any],
        ] as [String: Any]
        let appearance = try XCTUnwrap(try LookFixtures.decode(LookPack.self, raw).panelAppearance)
        XCTAssertEqual(appearance.routes, ["home": .light, "reports-reader": .automatic])
        for route in ["reports", "chat", "number", "null", "https://app.example/home", "Home", "ho", "homes", "constructor"] {
            XCTAssertEqual(appearance.mode(route: route), .dark, route)
        }
        XCTAssertEqual(appearance.mode(route: nil), .dark)

        // An oversized route map is ignored as a whole; the default stays.
        let routes = Dictionary(uniqueKeysWithValues: (0...128).map { ("r\($0)", "light") })
        raw["panel_appearance"] = ["default": "light", "routes": routes] as [String: Any]
        let oversized = try XCTUnwrap(try LookFixtures.decode(LookPack.self, raw).panelAppearance)
        XCTAssertEqual(oversized.routes, [:])
        XCTAssertEqual(oversized.mode(route: "r1"), .light)

        // A gallery publisher's pack ignores the extension.
        raw["publisher"] = ["kind": "atum"]
        raw["panel_appearance"] = ["default": "dark"]
        XCTAssertNil(try LookFixtures.decode(LookPack.self, raw).panelAppearance)
    }

    /// Light is dark Atum ink, dark is light ink, in either outer appearance;
    /// automatic (even over a fixed default) follows Atum's.
    func testOppositeThemesKeepThePageBase() throws {
        var raw = try LookAppearanceFixtures.object("page-base")
        raw["panel_appearance"] = ["default": "light", "routes": ["home": "dark", "chat": "automatic"]] as [String: Any]
        let pack = try LookFixtures.decode(LookPack.self, raw)
        for outer in LookAppearance.allCases {
            let pages = LookResolver.appPanel(pack: pack, appearance: outer).pages
            XCTAssertEqual(pages.surface(route: "home"),
                           ResolvedAppPageSurface(base: "#FFFFFF", tone: .dark, backsControls: true))
            XCTAssertEqual(pages.surface(route: "reports"), ResolvedAppPageSurface(base: "#FFFFFF", tone: .light))
            XCTAssertEqual(pages.surface(route: "chat"),
                           ResolvedAppPageSurface(base: "#FFFFFF", tone: outer, backsControls: outer == .dark))
        }
    }

    /// Rendering 1: before a page is selected the panel home (its bar, the
    /// app's name, the capsules) goes straight to the app default, never to
    /// a route's value, with or without art. No default keeps legacy.
    func testPanelHomeTakesTheDefaultBeforeAPageIsSelected() throws {
        let noArt = try LookAppearanceFixtures.pack("no-art")
        for outer in LookAppearance.allCases {
            let look = LookResolver.appPanel(pack: noArt, appearance: outer)
            // "home" is a route ID (light); the panel home takes the default.
            XCTAssertEqual(look.home, ResolvedAppPanelHome(tone: .dark, keepsArt: false), "\(outer)")
            XCTAssertEqual(look.pages.surface(route: "home")?.tone, .light, "\(outer)")
            XCTAssertNil(look.ground)
            // The web content keeps the outer tone (no page base, no art).
            XCTAssertEqual(look.pages.contentTone, outer, "\(outer)")
            XCTAssertNil(LookResolver.appPanel(pack: try LookAppearanceFixtures.pack("page-base"),
                                               appearance: outer).home, "routes only: legacy home")
            XCTAssertNil(LookResolver.appPanel(pack: try LookAppearanceFixtures.pack("legacy"),
                                               appearance: outer).home)
            XCTAssertNil(LookResolver.appPanel(pack: nil, appearance: outer).home)
        }
    }

    /// Dark Atum host with a light app and the inverse, with no art: the
    /// home's controls take the app's tone on an opaque Atum ground in it,
    /// while the web content keeps the host's tone. `automatic` follows it.
    func testPanelHomeOppositeHostAndAppTones() throws {
        var raw = try LookAppearanceFixtures.object("no-art")
        for (host, app) in [(LookAppearance.dark, LookAppearance.light), (.light, .dark)] {
            raw["panel_appearance"] = ["default": app.rawValue, "routes": ["reports": host.rawValue]] as [String: Any]
            let look = LookResolver.appPanel(pack: try LookFixtures.decode(LookPack.self, raw), appearance: host)
            XCTAssertEqual(look.home, ResolvedAppPanelHome(tone: app, keepsArt: false), "host \(host)")
            XCTAssertEqual(look.pages.contentTone, host, "host \(host)")
            XCTAssertEqual(look.pages.surface(route: nil), ResolvedAppPageSurface(base: nil, tone: app))
            XCTAssertEqual(look.pages.surface(route: "reports"), ResolvedAppPageSurface(base: nil, tone: host))
        }
        raw["panel_appearance"] = ["default": "automatic"]
        let pack = try LookFixtures.decode(LookPack.self, raw)
        for outer in LookAppearance.allCases {
            XCTAssertEqual(LookResolver.appPanel(pack: pack, appearance: outer).home?.tone, outer)
        }
    }

    /// With art, the home keeps it when it reads in the declared tone; in the
    /// other tone the panel stands on an opaque Atum ground (`keepsArt`
    /// false), and the page base and web content keep the legacy tones.
    func testPanelHomeKeepsMatchingArtAndBacksConflictingArt() throws {
        var raw = try LookAppearanceFixtures.object("no-art")
        raw["panel"] = ["chrome": LookFixtures.backgrounds(
            light: LookFixtures.ground(base: "#F4EFE6", tone: "light", layers: []),
            dark: LookFixtures.ground(base: "#101418", tone: "dark", layers: []))]
        for (host, app) in [(LookAppearance.dark, LookAppearance.light), (.light, .dark),
                            (.light, .light), (.dark, .dark)] {
            raw["panel_appearance"] = ["default": app.rawValue]
            let look = LookResolver.appPanel(pack: try LookFixtures.decode(LookPack.self, raw), appearance: host)
            let label = "host \(host) app \(app)"
            XCTAssertEqual(look.ground?.tone, host, label)
            XCTAssertEqual(look.home, ResolvedAppPanelHome(tone: app, keepsArt: host == app), label)
            // Legacy: a light ground is the page base; a dark one leaves none.
            XCTAssertEqual(look.pages.contentTone, host, label)
            let page = try XCTUnwrap(look.pages.surface(route: "reports"), label)
            XCTAssertEqual(page.tone, app, label)
            XCTAssertEqual(page.base, host == .light ? "#F4EFE6" : nil, label)
            XCTAssertEqual(page.backsControls, host == .light && app == .dark, label)
        }
        // No declaration: the art and its tone, exactly as before.
        raw["panel_appearance"] = NSNull()
        let legacy = LookResolver.appPanel(pack: try LookFixtures.decode(LookPack.self, raw), appearance: .dark)
        XCTAssertNil(legacy.home)
        XCTAssertEqual(legacy.pages.contentTone, .dark)
    }

    /// The declaration comes only from the current account's validated pack
    /// for the exact app (catalog projection first, then the workspace), so
    /// a replacement, a removal, a catalog withdrawal and an account change
    /// each resolve on the next frame with no stale preference.
    @available(macOS 14.0, *)
    @MainActor
    func testDeclarationFollowsCatalogAndWorkspaceIdentity() async throws {
        let noArt = try LookAppearanceFixtures.object("no-art")
        let pageBase = try LookAppearanceFixtures.object("page-base")
        let reads = AppWorkspaceReads()
        func home(_ app: AppDescriptor) -> ResolvedAppPanelHome? {
            LookResolver.appPanel(pack: reads.look(for: app), appearance: .light).home
        }

        // Catalog projection: the pack, its replacement and its removal.
        let catalog = try appCatalog(look: noArt)
        let app = try XCTUnwrap(catalog.apps.first)
        reads.updateCatalog(catalog)
        XCTAssertEqual(reads.look(for: app)?.digest, noArt["digest"] as? String)
        XCTAssertEqual(home(app)?.tone, .dark)
        let replacedCatalog = try appCatalog(look: pageBase)
        reads.updateCatalog(replacedCatalog)
        let replaced = try XCTUnwrap(replacedCatalog.apps.first)
        XCTAssertEqual(reads.look(for: replaced)?.version, 2)
        XCTAssertNil(home(replaced))
        XCTAssertEqual(LookResolver.appPanel(pack: reads.look(for: replaced), appearance: .light)
            .pages.surface(route: "home"), ResolvedAppPageSurface(base: "#FFFFFF", tone: .dark, backsControls: true))
        let removedCatalog = try appCatalog(look: NSNull())
        reads.updateCatalog(removedCatalog)
        let removed = try XCTUnwrap(removedCatalog.apps.first)
        XCTAssertNil(reads.look(for: removed))
        XCTAssertNil(home(removed))

        // Legacy catalog entry (no projection): the workspace's pack.
        let legacyCatalog = try appCatalog(look: nil)
        let legacyApp = try XCTUnwrap(legacyCatalog.apps.first)
        reads.updateCatalog(legacyCatalog)
        let workspace = try LookFixtures.decode(AppWorkspaceSnapshot.self, [
            "profile": "atum.app-workspace/1",
            "descriptor": ["app": legacyApp.app, "app_version_id": legacyApp.appVersionID.rawValue, "look": noArt],
            "manifest": ["profile": "atum.remote-app-manifest/1",
                         "app": ["slug": legacyApp.app, "app_version_id": legacyApp.appVersionID.rawValue],
                         "routes": [], "launch": NSNull()],
        ])
        let read = await reads.refresh(legacyApp) { _ in workspace }
        XCTAssertTrue(read)
        XCTAssertEqual(home(legacyApp)?.tone, .dark)
        // Another version of the app never borrows this version's pack.
        let otherVersion = try XCTUnwrap(try appCatalog(look: nil, version: "00000000-0000-4000-8000-00000000a003").apps.first)
        XCTAssertNil(reads.look(for: otherVersion))
        // Catalog withdrawn, then an account change: nothing survives.
        reads.updateCatalog(nil)
        XCTAssertNil(home(legacyApp))
        reads.updateCatalog(legacyCatalog)
        _ = await reads.refresh(legacyApp) { _ in workspace }
        XCTAssertEqual(home(legacyApp)?.tone, .dark)
        reads.reset()
        XCTAssertNil(reads.look(for: legacyApp))
        XCTAssertNil(home(legacyApp))
    }

    /// One app in the catalog; `look` nil omits the projection (legacy).
    private func appCatalog(look: Any?, version: String = "00000000-0000-4000-8000-00000000a002") throws
        -> AppCatalogResponse {
        var app: [String: Any] = [
            "app": "river", "app_id": "13800000-0000-4000-8000-000000000010", "app_version_id": version,
            "name": ["vi": "River", "en": "River"], "subtitle": NSNull(), "description": NSNull(),
            "icon": NSNull(), "accent": NSNull(), "affiliation": NSNull(), "verified": true,
            "availability": "available", "roster_default": false, "roster_order": 0,
            "supported_modes": ["direct"], "has_surface": true,
            "link": ["mode": "none", "state": "never_linked"], "bot": NSNull(),
        ]
        if let look { app["look"] = look }
        return try NativeAPI.decode(AppCatalogResponse.self, from: JSONSerialization.data(withJSONObject: [
            "profile": "atum.app-catalog/1", "apps": [app],
        ] as [String: Any]))
    }

    /// The disk cache stores the decoded projection: a cold start's first
    /// frame keeps the preference, and a legacy pack stays without one.
    func testCacheRoundTripKeepsThePreference() throws {
        for name in ["legacy", "page-base", "no-art"] {
            let original = try LookAppearanceFixtures.pack(name)
            let restored = try JSONDecoder().decode(LookPack.self, from: JSONEncoder().encode(original))
            XCTAssertEqual(restored, original, name)
        }
    }
}
