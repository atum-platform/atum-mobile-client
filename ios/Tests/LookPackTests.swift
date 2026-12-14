import CryptoKit
import Foundation
import XCTest
@testable import AtumNativeAPI

enum LookFixtures {
    static let moonID = "00000000-0000-4000-8000-177920da9661"

    static func data(_ path: String) throws -> Data {
        let folder = try XCTUnwrap(Bundle.module.url(forResource: "look-pack-v1", withExtension: nil))
        return try Data(contentsOf: folder.appendingPathComponent(path))
    }

    static func object(_ path: String = "fixtures/moon.published.json") throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data(path)) as? [String: Any])
    }

    static func decode<T: Decodable>(_ type: T.Type, _ object: [String: Any]) throws -> T {
        try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: object))
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func ground(base: String, tone: String, layers: [[String: Any]]) -> [String: Any] {
        ["base": base, "tone": tone, "layers": layers]
    }

    static func backgrounds(light: [String: Any], dark: Any = NSNull()) -> [String: Any] {
        ["light": light, "dark": dark]
    }

    static func lightGround(in pack: [String: Any]) throws -> [String: Any] {
        let chat = try XCTUnwrap(pack["chat"] as? [String: Any])
        let background = try XCTUnwrap(chat["background"] as? [String: Any])
        return try XCTUnwrap(background["light"] as? [String: Any])
    }

    static func variant(mime: String, data: Data, width: Int = 1, height: Int = 1) -> [String: Any] {
        ["mime": mime, "sha256": digest(data), "bytes": data.count, "width": width,
         "height": height, "use": "full"]
    }

    static func layer(variant: [String: Any]) -> [String: Any] {
        let asset: [String: Any] = ["sha256": variant["sha256"]!, "width": variant["width"]!,
            "height": variant["height"]!, "kind": "raster", "variants": [variant]]
        return ["asset": asset, "opacity": 0.38, "fit": "cover", "tile_px": NSNull(), "position": "center"]
    }
}

final class LookPackTests: XCTestCase {
    func testFrozenFixtureDigestsAndMoonRasterSelection() throws {
        let pins = [
            "contract.json": "286f5fdd635e66a12e43fb4c2e73497bd908a09b69f06382990671eab84f31d1",
            "assets/moon-gravity-well-atum.svg": "7b6e946ecb9cbbe0dd1fe6ea799150b2394694f608f5350223265509d34c62dc",
            "assets/script.svg": "3a6d368f9295306fb82df7a9aa392a468d69bb948b7fcc0151ae92cdc631a8b8",
            "assets/external.svg": "b72fecfc18c4b94962eff258d30c57840c8398c01b94c9d03090c097769ab363",
            "fixtures/acme.submission.json": "a4501543f3e18d4d8cc2247e5c59693fa3b144ca5f7def37f3384a17fbf5515b",
            "fixtures/moon.published.json": "402ea7a69d3fe1f4880d84c5f7314b76e8f93c033e04523d2c8cb04b9ad7ee6d",
        ]
        for (path, hash) in pins {
            XCTAssertEqual(LookFixtures.digest(try LookFixtures.data(path)), hash, path)
        }
        let pack = try LookFixtures.decode(LookPack.self, LookFixtures.object())
        XCTAssertEqual(pack.id, LookFixtures.moonID)
        let ground = try XCTUnwrap(pack.chat?.background?.light)
        XCTAssertEqual(ground.base, "#0E1D60")
        XCTAssertEqual(ground.tone, .dark)
        XCTAssertNil(pack.chat?.background?.dark)
        let layer = try XCTUnwrap(ground.layers.first)
        XCTAssertEqual(layer.fit, .cover)
        XCTAssertEqual(layer.opacity, 0.38)
        XCTAssertEqual(layer.asset.variants.first?.sha256, pins["assets/moon-gravity-well-atum.svg"])
        XCTAssertEqual(layer.asset.preferredRaster()?.mime, .webp)
        XCTAssertEqual(layer.asset.preferredRaster()?.width, 2880)
        XCTAssertEqual(layer.asset.preferredRaster(use: .thumb)?.width, 240)
        XCTAssertEqual(pack.chat?.tokens?.fonts.ui, .beVietnamPro)
        XCTAssertEqual(pack.chat?.tokens?.fonts.body, .literata)
    }

    func testAdditiveFieldsAndComponentDegradation() throws {
        var raw = try LookFixtures.object()
        let original = try LookFixtures.decode(LookPack.self, raw)
        var ground = try LookFixtures.lightGround(in: raw)
        var layer = try XCTUnwrap((ground["layers"] as? [[String: Any]])?.first)
        var chat = try XCTUnwrap(raw["chat"] as? [String: Any])
        var tokens = try XCTUnwrap(chat["tokens"] as? [String: Any])

        raw["future_root"] = true
        ground["future_ground"] = true
        layer["future_layer"] = true
        ground["layers"] = [layer]
        chat["background"] = LookFixtures.backgrounds(light: ground)
        raw["chat"] = chat
        XCTAssertEqual(try LookFixtures.decode(LookPack.self, raw), original)

        tokens["fonts"] = ["ui": "be-vietnam-pro", "body": "future-font"]
        chat["tokens"] = tokens
        raw["chat"] = chat
        let degraded = try LookFixtures.decode(LookPack.self, raw)
        XCTAssertNil(degraded.chat?.tokens)
        XCTAssertEqual(degraded.chat?.background, original.chat?.background)

        var invalid = layer
        invalid["opacity"] = 4
        ground["layers"] = [layer, invalid]
        chat["background"] = LookFixtures.backgrounds(light: ground)
        raw["chat"] = chat
        let plain = try XCTUnwrap(LookFixtures.decode(LookPack.self, raw).chat?.background?.light)
        XCTAssertEqual(plain.base, "#0E1D60")
        XCTAssertEqual(plain.tone, .dark)
        XCTAssertTrue(plain.layers.isEmpty)
    }

    func testUnknownAppSubmissionWithPublishedEnvelope() throws {
        var acme = try LookFixtures.object("fixtures/acme.submission.json")
        acme["pack_id"] = "00000000-0000-4000-8000-6d00a0a7b337"
        acme["version"] = 1
        acme["digest"] = String(repeating: "a", count: 64)
        acme["publisher"] = ["kind": "app", "app_id": "00000000-0000-4000-8000-4b2f94c54b02"]
        acme["derived"] = [
            "light": ["worst": "#F1F5F4", "ink": "#151515FF", "ink_soft": "#151515F2",
                      "ink_muted": "#151515E6", "ink_faint": "#151515B3", "line": "#151515A6", "scrim": "#F1F5F4"],
            "dark": ["worst": "#172421", "ink": "#FFFFFFFF", "ink_soft": "#FFFFFFF2",
                     "ink_muted": "#FFFFFFE6", "ink_faint": "#FFFFFFB3", "line": "#FFFFFFA6", "scrim": "#172421"],
        ]
        let pack = try LookFixtures.decode(LookPack.self, acme)
        XCTAssertEqual(pack.name, ["en": "Acme"])
        XCTAssertEqual(pack.chat?.background?.light.base, "#F1F5F4")
        XCTAssertEqual(pack.chat?.background?.dark?.base, "#172421")
        XCTAssertNil(pack.chat?.tokens)
        let light = LookResolver.conversation(selection: .default, identity: pack, available: [], appearance: .light)
        let dark = LookResolver.conversation(selection: .default, identity: pack, available: [], appearance: .dark)
        XCTAssertEqual(light.bubbles, .opaqueAtum(tone: .light))
        XCTAssertEqual(dark.bubbles, .opaqueAtum(tone: .dark))
    }

    func testGalleryBoundsInvalidEntriesAndCaseInsensitiveDuplicateIDs() throws {
        let moon = try LookFixtures.object()
        var upper = moon
        upper["pack_id"] = LookFixtures.moonID.uppercased()
        let decoded = try LookFixtures.decode(LookGallery.self, [
            "profile": LookPackContract.galleryProfile, "items": [["profile": "future"], moon, upper, NSNull()],
        ])
        XCTAssertEqual(decoded.items.map(\.id), [LookFixtures.moonID])
        XCTAssertThrowsError(try LookFixtures.decode(LookGallery.self, ["profile": "future", "items": []]))
        XCTAssertThrowsError(try LookFixtures.decode(LookGallery.self, [
            "profile": LookPackContract.galleryProfile, "items": Array(repeating: NSNull(), count: 25),
        ]))
    }

    func testPanelArtRampsAndChromeOnlyAssetInventory() throws {
        var raw = try LookFixtures.object()
        let original = try LookFixtures.decode(LookPack.self, raw)
        var panelGround = try LookFixtures.lightGround(in: raw)
        var layer = try XCTUnwrap((panelGround["layers"] as? [[String: Any]])?.first)
        var asset = try XCTUnwrap(layer["asset"] as? [String: Any])
        let otherDigest = String(repeating: "a", count: 64)
        asset["sha256"] = otherDigest
        layer["asset"] = asset
        panelGround["layers"] = [layer]
        panelGround["base"] = "#102030"
        let panelRamps = try XCTUnwrap(raw["derived"] as? [String: Any])
        raw["panel"] = ["background": LookFixtures.backgrounds(light: panelGround), "derived": panelRamps]
        let withPanel = try LookFixtures.decode(LookPack.self, raw)
        XCTAssertEqual(withPanel.chat, original.chat)
        XCTAssertEqual(withPanel.panel?.background?.light.base, "#102030")
        XCTAssertEqual(withPanel.panel?.derived, original.derived)
        XCTAssertTrue(withPanel.assets.map(\.sha256).contains(otherDigest))
        XCTAssertFalse(original.assets.map(\.sha256).contains(otherDigest))

        raw["start_card"] = NSNull()
        raw["chat"] = NSNull()
        raw["panel"] = ["chrome": LookFixtures.backgrounds(light: panelGround), "chrome_derived": panelRamps,
                        "page_base": ["light": "#F7F6F2", "dark": NSNull()]]
        let chromeOnly = try LookFixtures.decode(LookPack.self, raw)
        XCTAssertEqual(chromeOnly.panel?.chromeDerived, original.derived)
        XCTAssertEqual(chromeOnly.assets.map(\.sha256), [otherDigest])
        let panel = LookResolver.appPanel(pack: chromeOnly, appearance: .dark)
        XCTAssertEqual(panel.ground?.base, "#102030")
        XCTAssertEqual(panel.ground?.ink, original.derived[.light])
        XCTAssertEqual(panel.pageBase, "#F7F6F2")
        XCTAssertEqual(panel.pageTone, .light)
        XCTAssertEqual(panel.accent, "#D8612F")

        raw["panel"] = ["chrome": LookFixtures.backgrounds(light: panelGround),
                        "page_base": ["light": "#fff", "dark": NSNull()]]
        XCTAssertNil(try LookFixtures.decode(LookPack.self, raw).panel?.pageBase)
    }

    /// REQ-APP-PAGE-UNIFIED-LAUNCH-01: a page opened from the chat stands on
    /// the target app's panel page base (Moon's light ground) in either
    /// window appearance, exactly as from the side panel; only an app without
    /// a pack falls back to Atum's ground (no page base).
    func testChatOpenedAppPageTakesTheTargetAppsPageBase() throws {
        var raw = try LookFixtures.object()
        let ground = LookFixtures.ground(base: "#F4EFE6", tone: "light", layers: [])
        raw["panel"] = ["chrome": LookFixtures.backgrounds(light: ground),
                        "page_base": ["light": "#F7F6F2", "dark": NSNull()]]
        let pack = try LookFixtures.decode(LookPack.self, raw)
        for appearance in [LookAppearance.light, .dark] {
            let look = LookResolver.appPanel(pack: pack, appearance: appearance)
            XCTAssertEqual(look.pageBase, "#F7F6F2", "\(appearance)")
            XCTAssertEqual(look.pageTone, .light, "\(appearance)")
            XCTAssertEqual(look.ground?.tone, .light, "\(appearance)")
        }
        // Without a declared page base, a light ground is the page base.
        raw["panel"] = ["chrome": LookFixtures.backgrounds(light: ground)]
        let derived = LookResolver.appPanel(pack: try LookFixtures.decode(LookPack.self, raw), appearance: .dark)
        XCTAssertEqual(derived.pageBase, "#F4EFE6")
        XCTAssertEqual(derived.pageTone, .light)
        // No pack: no page base, so the sheet keeps Atum's own ground.
        let none = LookResolver.appPanel(pack: nil, appearance: .dark)
        XCTAssertNil(none.pageBase)
        XCTAssertNil(none.ground)
    }

    func testExactIdentityBubblesWithBorrowedGroundAndWhenArtIsDisabled() throws {
        let moon = try LookFixtures.decode(LookPack.self, LookFixtures.object())
        var borrowedRaw = try LookFixtures.object()
        let borrowedID = "00000000-0000-4000-8000-000000000099"
        borrowedRaw["pack_id"] = borrowedID
        borrowedRaw["chat"] = ["background": LookFixtures.backgrounds(
            light: LookFixtures.ground(base: "#FFFFFF", tone: "light", layers: []),
            dark: LookFixtures.ground(base: "#050505", tone: "dark", layers: [])
        )]
        let borrowed = try LookFixtures.decode(LookPack.self, borrowedRaw)
        let styled = LookResolver.conversation(selection: .pack(borrowedID), identity: moon,
                                               available: [borrowed], appearance: .dark)
        XCTAssertEqual(styled.ground?.base, "#050505")
        XCTAssertEqual(styled.interfaceFont, .sans)
        XCTAssertEqual(styled.bodyFont, .serif)
        guard case .pack(let owner, let app) = styled.bubbles else { return XCTFail("Lost identity tokens") }
        XCTAssertEqual(owner.fill, "#F7F6F2")
        XCTAssertEqual(app.fill, "#FFFFFF")
        XCTAssertEqual(owner.text, "#151515")
        XCTAssertEqual(app.text, owner.text)
        XCTAssertEqual(app.border, "#DDDFE7")
        XCTAssertEqual(owner.border, app.border)
        XCTAssertEqual(owner.corners.bottomEnd, .xs)
        XCTAssertEqual(owner.corners.bottomStart, .xl)
        XCTAssertEqual(app.corners.bottomStart, .xs)
        XCTAssertEqual(app.corners.bottomEnd, .xl)

        let plain = LookResolver.conversation(selection: .none, identity: moon, available: [borrowed], appearance: .light)
        XCTAssertNil(plain.ground)
        XCTAssertEqual(plain.bubbles, styled.bubbles)
        let missing = LookResolver.conversation(selection: .pack(borrowedID), identity: moon,
                                                available: [], appearance: .dark)
        XCTAssertEqual(missing.backgroundPack, moon)
        XCTAssertEqual(missing.ground?.tone, .dark)
        let generic = LookResolver.conversation(selection: .pack(moon.id), identity: nil,
                                                 available: [moon], appearance: .light)
        XCTAssertEqual(generic.bubbles, .opaqueAtum(tone: .dark))
        XCTAssertNil(generic.accent)
    }

    func testAValidVectorOnlyLayerDegradesTheWholeAppearanceForPhone() throws {
        var raw = try LookFixtures.object()
        var ground = try LookFixtures.lightGround(in: raw)
        let layers = try XCTUnwrap(ground["layers"] as? [[String: Any]])
        var layer = try XCTUnwrap(layers.first)
        var asset = try XCTUnwrap(layer["asset"] as? [String: Any])
        let variants = try XCTUnwrap(asset["variants"] as? [[String: Any]])
        asset["variants"] = [try XCTUnwrap(variants.first)]
        layer["asset"] = asset
        ground["layers"] = layers + [layer]
        raw["chat"] = ["background": LookFixtures.backgrounds(light: ground)]
        let pack = try LookFixtures.decode(LookPack.self, raw)
        XCTAssertEqual(pack.chat?.background?.light.layers.count, 2)
        let resolved = try XCTUnwrap(LookResolver.preview(pack, appearance: .light, use: .full))
        XCTAssertEqual(resolved.base, "#0E1D60")
        XCTAssertTrue(resolved.layers.isEmpty)
    }

    // MARK: chat.tokens_dark (optional dark sibling of chat.tokens)

    static let darkTokens: [String: Any] = [
        "colors": ["foreground": "#F7F6F2", "background": "#05070F", "owner_bubble": "#1C2340",
                   "app_bubble": "#11162B", "bubble_foreground": "#F7F6F2", "border": "#2A3150"],
        "radii": ["owner_bubble": "md", "app_bubble": "sm", "composer": "lg"],
        "fonts": ["ui": "system-serif", "body": "system-sans"],
        "composer": ["fill": "#1C2340", "ink": "#F7F6F2", "action": "#7C8CFF", "action_ink": "#05070F"],
    ]

    private func moon(tokensDark: Any?) throws -> LookPack {
        var raw = try LookFixtures.object()
        var chat = try XCTUnwrap(raw["chat"] as? [String: Any])
        if let tokensDark { chat["tokens_dark"] = tokensDark } else { chat.removeValue(forKey: "tokens_dark") }
        raw["chat"] = chat
        return try LookFixtures.decode(LookPack.self, raw)
    }

    func testTokensDarkDecodesAlongsideTokensAndRoundTrips() throws {
        let legacy = try moon(tokensDark: nil)
        let pack = try moon(tokensDark: Self.darkTokens)
        let dark = try XCTUnwrap(pack.chat?.tokensDark)
        XCTAssertEqual(pack.chat?.tokens, legacy.chat?.tokens)
        XCTAssertEqual(pack.chat?.background, legacy.chat?.background)
        XCTAssertEqual(dark.colors.ownerBubble, "#1C2340")
        XCTAssertEqual(dark.fonts.ui, .systemSerif)
        XCTAssertEqual(dark.composer?.action, "#7C8CFF")
        XCTAssertNotEqual(dark, pack.chat?.tokens)
        XCTAssertEqual(pack.chat?.tokens(for: .light), legacy.chat?.tokens)
        XCTAssertEqual(pack.chat?.tokens(for: .dark), dark)
        let restored = try JSONDecoder().decode(LookPack.self, from: JSONEncoder().encode(pack))
        XCTAssertEqual(restored, pack)
        XCTAssertEqual(restored.chat?.tokensDark, dark)
    }

    func testLegacyAndNullTokensDarkDecodeIdenticallyToNil() throws {
        let original = try LookFixtures.decode(LookPack.self, LookFixtures.object())
        XCTAssertNil(original.chat?.tokensDark)
        XCTAssertNotNil(original.chat?.tokens)
        XCTAssertEqual(try moon(tokensDark: nil), original)
        XCTAssertEqual(try moon(tokensDark: NSNull()), original)
        XCTAssertEqual(original.chat?.tokens(for: .dark), original.chat?.tokens)
        let restored = try JSONDecoder().decode(LookPack.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(restored, original)
    }

    func testCachedChatOmitsUnavailableDarkTokens() throws {
        for tokensDark: Any? in [nil, NSNull(), "malformed"] {
            let data = try JSONEncoder().encode(moon(tokensDark: tokensDark))
            let pack = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let chat = try XCTUnwrap(pack["chat"] as? [String: Any])
            XCTAssertNil(chat["tokens_dark"])
            XCTAssertNotNil(chat["tokens"] as? [String: Any])
            XCTAssertNotNil(chat["background"] as? [String: Any])
        }
    }

    func testMalformedTokensDarkDropsOnlyTokensDark() throws {
        let original = try LookFixtures.decode(LookPack.self, LookFixtures.object())
        var badFont = Self.darkTokens
        badFont["fonts"] = ["ui": "system-sans", "body": "future-font"]
        var extraKey = Self.darkTokens
        extraKey["colors"] = (Self.darkTokens["colors"] as? [String: Any] ?? [:]).merging(["glow": "#FFFFFF"]) { $1 }
        var badColor = Self.darkTokens
        badColor["colors"] = (Self.darkTokens["colors"] as? [String: Any] ?? [:]).merging(["border": "blue"]) { $1 }
        for malformed: Any in [badFont, extraKey, badColor, "dark", 7, [Self.darkTokens], [String: Any]()] {
            let pack = try moon(tokensDark: malformed)
            XCTAssertNil(pack.chat?.tokensDark, "\(malformed)")
            XCTAssertEqual(pack.chat?.tokens, original.chat?.tokens)
            XCTAssertEqual(pack.chat?.background, original.chat?.background)
            XCTAssertEqual(pack, original)
        }
    }

    func testConversationUsesTokensInLightAndTokensDarkInDark() throws {
        let legacy = try moon(tokensDark: nil)
        let pack = try moon(tokensDark: Self.darkTokens)
        let light = LookResolver.conversation(selection: .default, identity: pack, available: [], appearance: .light)
        let legacyLight = LookResolver.conversation(selection: .default, identity: legacy, available: [],
                                                    appearance: .light)
        XCTAssertEqual(light.bubbles, legacyLight.bubbles)
        XCTAssertEqual(light.interfaceFont, .sans)
        XCTAssertEqual(light.bodyFont, .serif)
        XCTAssertEqual(light.composer, legacy.chat?.tokens?.composer)
        XCTAssertEqual(light.composer?.fill, "#F7F6F2")
        XCTAssertEqual(light.composerRadius, .full)
        guard case .pack(let lightOwner, _) = light.bubbles else { return XCTFail("Lost light tokens") }
        XCTAssertEqual(lightOwner.fill, "#F7F6F2")

        let dark = LookResolver.conversation(selection: .default, identity: pack, available: [], appearance: .dark)
        guard case .pack(let owner, let app) = dark.bubbles else { return XCTFail("Lost dark tokens") }
        XCTAssertEqual(owner.fill, "#1C2340")
        XCTAssertEqual(app.fill, "#11162B")
        XCTAssertEqual(owner.text, "#F7F6F2")
        XCTAssertEqual(app.text, owner.text)
        XCTAssertEqual(owner.border, "#2A3150")
        XCTAssertEqual(app.border, owner.border)
        XCTAssertEqual(owner.corners, LookBubbleCorners(.md))
        XCTAssertEqual(app.corners, LookBubbleCorners(.sm))
        XCTAssertEqual(dark.interfaceFont, .serif)
        XCTAssertEqual(dark.bodyFont, .sans)
        XCTAssertEqual(dark.composer, pack.chat?.tokensDark?.composer)
        XCTAssertEqual(dark.composer?.action, "#7C8CFF")
        XCTAssertEqual(dark.composerRadius, .lg)
        let legacyDark = LookResolver.conversation(selection: .default, identity: legacy, available: [],
                                                   appearance: .dark)
        XCTAssertEqual(dark.ground, legacyDark.ground)
        XCTAssertEqual(dark.accent, legacyDark.accent)
    }

    func testConversationInDarkFallsBackToTokensWhenTokensDarkIsAbsent() throws {
        for tokensDark: Any? in [nil, NSNull(), "malformed"] {
            let pack = try moon(tokensDark: tokensDark)
            let dark = LookResolver.conversation(selection: .default, identity: pack, available: [], appearance: .dark)
            let light = LookResolver.conversation(selection: .default, identity: pack, available: [], appearance: .light)
            guard case .pack(let owner, let app) = dark.bubbles else { return XCTFail("Lost fallback tokens") }
            XCTAssertEqual(owner.fill, "#F7F6F2")
            XCTAssertEqual(app.fill, "#FFFFFF")
            XCTAssertEqual(dark.bubbles, light.bubbles)
            XCTAssertEqual(dark.interfaceFont, .sans)
            XCTAssertEqual(dark.bodyFont, .serif)
            XCTAssertEqual(dark.composer, pack.chat?.tokens?.composer)
            XCTAssertEqual(dark.composerRadius, .full)
        }
    }
}
