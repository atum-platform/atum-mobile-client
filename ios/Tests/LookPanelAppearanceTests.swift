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
        for (index, step) in try LookAppearanceFixtures.cases("navigation").enumerated() {
            let label = "#\(index) \(step["event"] ?? "")"
            let pack = try (step["pack"] as? String).map(LookAppearanceFixtures.pack)
            let outer = try XCTUnwrap(LookAppearanceFixtures.appearance(step["outer"]), label)
            let route = step["route"] as? String
            let expected = try LookAppearanceFixtures.appearance(step["expected"])
            let pages = LookResolver.appPanel(pack: pack, appearance: outer).pages
            XCTAssertEqual(pages.declaredTone(route: route), expected, label)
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
