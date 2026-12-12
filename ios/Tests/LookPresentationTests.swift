import CoreGraphics
import Foundation
import XCTest
@testable import AtumNativeAPI

/// W4-AH2: the picker, preview, layer placement and colour glue the look
/// pack views draw from (desktop `look/look-picker.tsx`, `look/resolve-look.ts`,
/// `look/look.css`, `app.tsx` preview).
final class LookPresentationTests: XCTestCase {
    private func moon() throws -> LookPack {
        try LookFixtures.decode(LookPack.self, LookFixtures.object())
    }

    private func gallery(id: String = "00000000-0000-4000-8000-0000000000a1") throws -> LookPack {
        var raw = try LookFixtures.object()
        raw["pack_id"] = id
        raw["publisher"] = ["kind": "atum"]
        raw["name"] = ["en": "Dusk", "vi": "Hoàng hôn"]
        raw["chat"] = ["background": LookFixtures.backgrounds(
            light: LookFixtures.ground(base: "#F4EFE6", tone: "light", layers: []))]
        return try LookFixtures.decode(LookPack.self, raw)
    }

    // MARK: Picker

    func testTilesLeadWithDefaultThenAtumThenAppsWithDesktopIDs() throws {
        let moon = try moon()
        let dusk = try gallery()
        let choices = [LookPickerChoice(pack: dusk, section: .atum, title: "Dusk"),
                       LookPickerChoice(pack: moon, section: .apps, title: "Moon")]
        let tiles = LookPickerLayout.tiles(defaultTitle: "Default", defaultPack: moon, choices: choices)
        XCTAssertEqual(tiles.map(\.id), ["default", "atum:" + dusk.id, "app:" + moon.id])
        XCTAssertEqual(tiles.map(\.section), [.default, .atum, .apps])
        XCTAssertEqual(tiles[0].selection, .default)
        XCTAssertEqual(tiles[0].pack, moon, "Default previews the room's identity ground")
        XCTAssertEqual(tiles[2].selection, .pack(moon.id))
        XCTAssertEqual(LookPickerLayout.sections(tiles), [.default, .atum, .apps])
        let onlyDefault = LookPickerLayout.tiles(defaultTitle: "Default", defaultPack: nil, choices: [])
        XCTAssertEqual(LookPickerLayout.sections(onlyDefault), [.default])
        XCTAssertNil(onlyDefault[0].pack)
    }

    func testSelectionMatchesKindAndPackIDAndNoneMarksNoTile() throws {
        let moon = try moon()
        let tiles = LookPickerLayout.tiles(defaultTitle: "Default", defaultPack: nil,
                                           choices: [LookPickerChoice(pack: moon, section: .apps, title: "Moon")])
        XCTAssertEqual(tiles.filter { LookPickerLayout.isSelected($0, current: .default) }.map(\.id), ["default"])
        XCTAssertEqual(tiles.filter { LookPickerLayout.isSelected($0, current: .pack(moon.id)) }.map(\.id),
                       ["app:" + moon.id])
        XCTAssertTrue(tiles.allSatisfy { !LookPickerLayout.isSelected($0, current: .none) })
        XCTAssertTrue(tiles.allSatisfy {
            !LookPickerLayout.isSelected($0, current: .pack("00000000-0000-4000-8000-0000000000ff"))
        })
    }

    // MARK: Preview while saving

    func testPreviewShowsAtOnceAndClearsOnTheSyncEcho() {
        var session = LookSelectionSession()
        let pack = RoomLookSelection.pack("00000000-0000-4000-8000-0000000000a1")
        XCTAssertTrue(session.begin(pack, current: .default))
        XCTAssertTrue(session.pending)
        XCTAssertEqual(session.effective(current: .default), pack)
        XCTAssertFalse(session.begin(.default, current: .default), "a second save while one is pending")
        session.finish(saved: true, current: .default)
        XCTAssertFalse(session.pending)
        XCTAssertFalse(session.failed)
        XCTAssertEqual(session.effective(current: .default), pack, "the preview holds until sync agrees")
        session.observe(current: pack)
        XCTAssertNil(session.preview)
        XCTAssertEqual(session.effective(current: pack), pack)
    }

    func testRefusedSaveShowsThePreviousChoiceAndTheFailureUntilDismissed() {
        var session = LookSelectionSession()
        let pack = RoomLookSelection.pack("00000000-0000-4000-8000-0000000000a1")
        XCTAssertTrue(session.begin(pack, current: .default))
        session.finish(saved: false, current: .default)
        XCTAssertTrue(session.failed)
        XCTAssertNil(session.preview, "the previous choice equals the room's, so no preview remains")
        XCTAssertEqual(session.effective(current: .default), .default)
        XCTAssertTrue(session.begin(pack, current: .default), "a retry is allowed")
        XCTAssertFalse(session.failed, "a new attempt clears the band")
        session.finish(saved: false, current: .default)
        session.dismissed()
        XCTAssertFalse(session.failed)
    }

    func testChoosingTheShownChoiceDoesNothingAndResetForgetsEverything() {
        var session = LookSelectionSession()
        XCTAssertFalse(session.begin(.default, current: .default))
        XCTAssertFalse(session.pending)
        let pack = RoomLookSelection.pack("00000000-0000-4000-8000-0000000000a1")
        XCTAssertTrue(session.begin(pack, current: .default))
        session.reset()
        // Everything but the save count, which carries over on purpose
        // (review r1: an old room's echo bound never matches a new save).
        XCTAssertNil(session.preview)
        XCTAssertFalse(session.pending)
        XCTAssertFalse(session.failed)
        XCTAssertFalse(session.awaitingEcho)
        XCTAssertEqual(session.save, 1)
        XCTAssertEqual(session.effective(current: .none), .none)
        XCTAssertTrue(session.begin(pack, current: .default), "a reset session saves again")
    }

    func testPreviewIsNotClearedByAnEchoWhileStillPending() {
        var session = LookSelectionSession()
        let pack = RoomLookSelection.pack("00000000-0000-4000-8000-0000000000a1")
        XCTAssertTrue(session.begin(pack, current: .default))
        session.observe(current: pack)
        XCTAssertEqual(session.preview, pack)
        session.finish(saved: true, current: pack)
        XCTAssertNil(session.preview)
    }

    // MARK: Layer placement

    /// Review r1: a desktop write that conflicts with ours wins. With the
    /// save confirmed by an authoritative read, the preview ends on the
    /// server's value, not ours.
    func testAConfirmedSaveShowsTheServersValueEvenWhenDesktopWroteOverIt() {
        var session = LookSelectionSession()
        let dusk = RoomLookSelection.pack("dusk")
        let moon = RoomLookSelection.pack("moon")
        XCTAssertTrue(session.begin(dusk, current: .default))
        session.finish(saved: true, current: moon, confirmed: true)
        XCTAssertNil(session.preview)
        XCTAssertFalse(session.awaitingEcho)
        XCTAssertEqual(session.effective(current: moon), moon)
    }

    /// Review r1: without a confirmation the next sync change decides, even
    /// one that is not the value we wrote (the poll missed our echo).
    func testAnUnconfirmedSaveYieldsToTheNextSyncChange() {
        var session = LookSelectionSession()
        let dusk = RoomLookSelection.pack("dusk")
        let moon = RoomLookSelection.pack("moon")
        XCTAssertTrue(session.begin(dusk, current: .default))
        session.finish(saved: true, current: .default)
        XCTAssertEqual(session.preview, dusk, "the preview holds until sync speaks")
        XCTAssertTrue(session.awaitingEcho)
        session.observe(current: .default)
        XCTAssertEqual(session.preview, dusk, "no change yet")
        session.observe(current: moon)
        XCTAssertNil(session.preview, "desktop's conflicting write stayed hidden")
        XCTAssertEqual(session.effective(current: moon), moon)
    }

    /// Review r1: a desktop write that puts back the value sync already held
    /// is never reported as a change; the bound then ends the preview. A
    /// bound from an older save leaves a newer one alone.
    func testTheEchoBoundEndsAnUnconfirmedPreviewOfItsOwnSaveOnly() {
        var session = LookSelectionSession()
        let dusk = RoomLookSelection.pack("dusk")
        let moon = RoomLookSelection.pack("moon")
        XCTAssertTrue(session.begin(dusk, current: .default))
        let first = session.save
        session.finish(saved: true, current: .default)
        XCTAssertTrue(session.begin(moon, current: .default))
        session.finish(saved: true, current: .default)
        session.echoExpired(save: first)
        XCTAssertEqual(session.preview, moon, "an old bound ended a newer save")
        session.echoExpired(save: session.save)
        XCTAssertNil(session.preview)
        XCTAssertEqual(session.effective(current: .default), .default)

        // A new room keeps counting, so the old room's bound cannot match.
        session.reset()
        XCTAssertTrue(session.begin(dusk, current: .default))
        session.finish(saved: true, current: .default)
        session.echoExpired(save: first)
        XCTAssertEqual(session.preview, dusk)
    }

    /// Review r1: secondary ink is measured against each side's own fill. A
    /// near-threshold pack (black on `#777777`, 4.69:1, which publication
    /// accepts) drops the time's 0.66 and the quote's 0.72 to full strength;
    /// a white fill keeps both dimmed. Each side is decided on its own.
    func testSecondaryInkKeepsItsDimOnlyWhereItStillReads() throws {
        let black = try XCTUnwrap(LookColorComponents(hex: "#000000"))
        let grey = try XCTUnwrap(LookColorComponents(hex: "#777777"))
        XCTAssertEqual(LookColorComponents.contrast(black, grey), 4.69, accuracy: 0.01)
        XCTAssertEqual(LookSecondaryInk.contrast(black, at: 0.66, over: grey), 3.29, accuracy: 0.05)
        XCTAssertLessThan(LookSecondaryInk.contrast(black, at: 0.72, over: grey), 4.5)

        // Owner side: the near-threshold fill. App side: white.
        XCTAssertEqual(LookSecondaryInk.opacity(foreground: "#000000", fill: "#777777", dimmed: 0.66), 1)
        XCTAssertEqual(LookSecondaryInk.opacity(foreground: "#000000", fill: "#777777", dimmed: 0.72), 1)
        XCTAssertEqual(LookSecondaryInk.opacity(foreground: "#000000", fill: "#FFFFFF", dimmed: 0.66), 0.66)
        XCTAssertEqual(LookSecondaryInk.opacity(foreground: "#000000", fill: "#FFFFFF", dimmed: 0.72), 0.72)
        // Moon's own tokens keep the desktop dim: #151515 on #F7F6F2 and #FFFFFF.
        XCTAssertEqual(LookSecondaryInk.opacity(foreground: "#151515", fill: "#F7F6F2", dimmed: 0.66), 0.66)
        XCTAssertEqual(LookSecondaryInk.opacity(foreground: "#151515", fill: "#FFFFFF", dimmed: 0.66), 0.66)
        // White text on a dark fill is measured the same way.
        XCTAssertEqual(LookSecondaryInk.opacity(foreground: "#FFFFFF", fill: "#767676", dimmed: 0.66), 1)
        // A colour that does not parse keeps what the view draws.
        XCTAssertEqual(LookSecondaryInk.opacity(foreground: "ink", fill: "#777777", dimmed: 0.66), 0.66)
    }

    /// Review r1: a pack accent picks its fill and ink together through the
    /// app accent policy. Moon's `#D8612F` takes the dark label at 4.55:1
    /// (white was 3.70:1), and its pressed fill only gains contrast. An
    /// accent no label reads on falls back to the Kit primary (nil).
    func testAccentFillPicksItsInkAndAPressedFillThatStillReads() throws {
        let moon = try XCTUnwrap(LookAccentFill(accentHex: "#D8612F"))
        XCTAssertEqual(moon.fill, "#D8612F")
        XCTAssertEqual(moon.ink, "#1B1D22")
        let fill = try XCTUnwrap(LookColorComponents(hex: moon.fill))
        let ink = try XCTUnwrap(LookColorComponents(hex: moon.ink))
        let white = try XCTUnwrap(LookColorComponents(hex: "#FFFFFF"))
        let pressed = try XCTUnwrap(LookColorComponents(hex: moon.pressedFill))
        XCTAssertEqual(LookColorComponents.contrast(ink, fill), 4.55, accuracy: 0.01)
        XCTAssertEqual(LookColorComponents.contrast(white, fill), 3.70, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(LookColorComponents.contrast(ink, pressed), LookColorComponents.contrast(ink, fill),
                                    "pressing must not lower the glyph's contrast")
        XCTAssertNotEqual(moon.pressedFill, moon.fill, "pressed still shows")
        XCTAssertNil(LookAccentFill(accentHex: "#0E1D60"), "no label reads on it: the Kit primary draws")
        XCTAssertNil(LookAccentFill(accentHex: nil))
        XCTAssertNil(LookAccentFill(accentHex: "#D8612F80"), "only an opaque catalog colour")
        XCTAssertEqual(LookColorComponents(red: 1, green: 0.5, blue: 0).hex, "#FF8000")
    }

    func testCoverAndContainScaleAndAnchorLikeCSSBackgrounds() {
        let viewport = CGSize(width: 390, height: 844)
        let image = CGSize(width: 1440, height: 1440)
        let cover = LookLayerGeometry.frame(fit: .cover, tilePoints: nil, position: .center,
                                            imageSize: image, in: viewport)
        XCTAssertEqual(cover.width, 844, accuracy: 0.001)
        XCTAssertEqual(cover.height, 844, accuracy: 0.001)
        XCTAssertEqual(cover.midX, 195, accuracy: 0.001)
        XCTAssertEqual(cover.minY, 0, accuracy: 0.001)
        let contain = LookLayerGeometry.frame(fit: .contain, tilePoints: nil, position: .top,
                                              imageSize: image, in: viewport)
        XCTAssertEqual(contain.width, 390, accuracy: 0.001)
        XCTAssertEqual(contain.minY, 0, accuracy: 0.001)
        let bottom = LookLayerGeometry.frame(fit: .contain, tilePoints: nil, position: .bottom,
                                             imageSize: image, in: viewport)
        XCTAssertEqual(bottom.maxY, 844, accuracy: 0.001)
        let start = LookLayerGeometry.frame(fit: .cover, tilePoints: nil, position: .start,
                                            imageSize: image, in: viewport)
        XCTAssertEqual(start.minX, 0, accuracy: 0.001)
        let end = LookLayerGeometry.frame(fit: .cover, tilePoints: nil, position: .end,
                                          imageSize: image, in: viewport)
        XCTAssertEqual(end.maxX, 390, accuracy: 0.001)
        XCTAssertEqual(LookLayerGeometry.frame(fit: .cover, tilePoints: nil, position: .center,
                                               imageSize: .zero, in: viewport), .zero)
    }

    func testTilesRepeatFromTheAnchoredTileAndCoverTheViewport() {
        let viewport = CGSize(width: 100, height: 50)
        let first = LookLayerGeometry.frame(fit: .tile, tilePoints: 40, position: .center,
                                            imageSize: CGSize(width: 80, height: 80), in: viewport)
        XCTAssertEqual(first.size, CGSize(width: 40, height: 40))
        XCTAssertLessThanOrEqual(first.minX, 0)
        XCTAssertGreaterThan(first.minX, -40)
        XCTAssertLessThanOrEqual(first.minY, 0)
        // The anchored tile (x 30, y 5) is one of the repeats.
        let tiles = LookLayerGeometry.tiles(first: first, in: viewport)
        XCTAssertTrue(tiles.contains { abs($0.minX - 30) < 0.001 && abs($0.minY - 5) < 0.001 })
        let union = tiles.reduce(CGRect.null) { $0.union($1) }
        XCTAssertTrue(union.contains(CGRect(origin: .zero, size: viewport)))
        XCTAssertEqual(LookLayerGeometry.tiles(first: .zero, in: viewport), [])
        XCTAssertEqual(LookLayerGeometry.tiles(first: CGRect(x: 0, y: 0, width: 1, height: 1),
                                               in: CGSize(width: 1_000, height: 1_000), limit: 10).count, 10)
    }

    func testContrastHalvesAndReducedTransparencyRemovesTheArt() {
        XCTAssertEqual(LookLayerGeometry.opacity(0.38, increasedContrast: false, reduceTransparency: false), 0.38)
        XCTAssertEqual(LookLayerGeometry.opacity(0.38, increasedContrast: true, reduceTransparency: false), 0.19,
                       accuracy: 0.0001)
        XCTAssertEqual(LookLayerGeometry.opacity(0.38, increasedContrast: true, reduceTransparency: true), 0)
        XCTAssertEqual(LookLayerGeometry.opacity(3, increasedContrast: false, reduceTransparency: false), 1)
    }

    // MARK: Colour

    func testHexComponentsToneAndContrast() throws {
        let navy = try XCTUnwrap(LookColorComponents(hex: "#0E1D60"))
        XCTAssertEqual(navy.red, 14 / 255, accuracy: 0.0001)
        XCTAssertEqual(navy.alpha, 1)
        XCTAssertEqual(navy.tone, .dark)
        let paper = try XCTUnwrap(LookColorComponents(hex: "#F7F6F2"))
        XCTAssertEqual(paper.tone, .light)
        let ink = try XCTUnwrap(LookColorComponents(hex: "#151515"))
        XCTAssertGreaterThan(LookColorComponents.contrast(paper, ink), 4.5,
                             "Moon's declared bubble text reads on its bubble")
        let faint = try XCTUnwrap(LookColorComponents(hex: "#FFFFFFB3"))
        XCTAssertEqual(faint.alpha, 179 / 255, accuracy: 0.0001)
        XCTAssertNil(LookColorComponents(hex: "FFFFFF"))
        XCTAssertNil(LookColorComponents(hex: "#FFF"))
        XCTAssertNil(LookColorComponents(hex: "#GG0000"))
    }

    func testDebugMaterializedGroundKeepsThePlacements() throws {
        let moon = try moon()
        let ground = try XCTUnwrap(LookResolver.preview(moon, appearance: .light, use: .full))
        let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let materialized = MaterializedLookGround(ground: ground, images: [image])
        XCTAssertEqual(materialized.base, "#0E1D60")
        XCTAssertEqual(materialized.tone, .dark)
        XCTAssertEqual(materialized.layers.count, ground.layers.count)
        XCTAssertEqual(materialized.layers.first?.placement.opacity, 0.38)
    }
}

/// REQ-MOON-LOOK-CHIPS-IOS-01: the composer chips' tone → look-token table
/// (`LookChipColors`, Platform's mapping shared with Desktop), measured
/// against a dark navy app look (Moon's fixture) and a light look.
final class LookChipColorsTests: XCTestCase {
    private static let lightRamp: [String: Any] = [
        "worst": "#E8E2D6", "ink": "#151515FF", "ink_soft": "#151515F2", "ink_muted": "#151515E6",
        "ink_faint": "#151515B3", "line": "#151515A6", "scrim": "#F4EFE6",
    ]

    private func look(_ edit: (inout [String: Any]) throws -> Void = { _ in },
                      selection: RoomLookSelection = .default) throws -> ResolvedConversationLook {
        var raw = try LookFixtures.object()
        try edit(&raw)
        let pack = try LookFixtures.decode(LookPack.self, raw)
        return LookResolver.conversation(selection: selection, identity: pack, available: [pack],
                                         appearance: .light)
    }

    /// Moon's identity on a light cream ground, with a ramp for that ground.
    private func lightLook() throws -> ResolvedConversationLook {
        try look { raw in
            var chat = try XCTUnwrap(raw["chat"] as? [String: Any])
            var background = try XCTUnwrap(chat["background"] as? [String: Any])
            var ground = try XCTUnwrap(background["light"] as? [String: Any])
            ground["base"] = "#F4EFE6"
            ground["tone"] = "light"
            background["light"] = ground
            chat["background"] = background
            raw["chat"] = chat
            raw["derived"] = ["light": Self.lightRamp]
        }
    }

    private func withoutComposer(_ raw: inout [String: Any]) throws {
        var chat = try XCTUnwrap(raw["chat"] as? [String: Any])
        var tokens = try XCTUnwrap(chat["tokens"] as? [String: Any])
        tokens["composer"] = NSNull()
        chat["tokens"] = tokens
        raw["chat"] = chat
    }

    private func edge(_ hex: String, ground: String) -> Double {
        LookChipColors(fill: hex, ink: ground, border: nil).textContrast(on: ground)
    }

    func testMoonNavyTakesPlatformsTable() throws {
        let moon = try look()
        let neutral = try XCTUnwrap(LookChipColors.resolve(.neutral, look: moon))
        XCTAssertEqual(neutral, LookChipColors(fill: "#F7F6F2", ink: "#151515", border: nil, corner: .full))
        XCTAssertEqual(neutral.textContrast(on: "#0E1D60"), 16.89, accuracy: 0.01)
        XCTAssertEqual(edge("#F7F6F2", ground: "#0E1D60"), 14.24, accuracy: 0.01)

        // No accent ink in the look: black (5.67:1) beats white (3.70:1).
        let accent = try XCTUnwrap(LookChipColors.resolve(.accent, look: moon))
        XCTAssertEqual(accent, LookChipColors(fill: "#D8612F", ink: "#000000", border: nil, corner: .full))
        XCTAssertEqual(accent.textContrast(on: "#0E1D60"), 5.67, accuracy: 0.01)
        XCTAssertEqual(edge("#D8612F", ground: "#0E1D60"), 4.16, accuracy: 0.01)

        let subtle = try XCTUnwrap(LookChipColors.resolve(.subtle, look: moon))
        XCTAssertEqual(subtle, LookChipColors(fill: nil, ink: "#FFFFFFF2", border: "#FFFFFFA6", corner: .full))
        XCTAssertEqual(subtle.textContrast(on: "#0E1D60"), 13.95, accuracy: 0.01)
        XCTAssertEqual(subtle.textContrast(on: "#606A96"), 4.92, accuracy: 0.01, "the ramp's worst region")
        XCTAssertEqual(edge("#FFFFFFA6", ground: "#0E1D60"), 7.17, accuracy: 0.01)
    }

    func testALightLookKeepsTheTableAndItsLabelsRead() throws {
        let light = try lightLook()
        let neutral = try XCTUnwrap(LookChipColors.resolve(.neutral, look: light))
        XCTAssertEqual(neutral, LookChipColors(fill: "#F7F6F2", ink: "#151515", border: "#151515A6", corner: .full))
        XCTAssertEqual(neutral.textContrast(on: "#F4EFE6"), 16.89, accuracy: 0.01)
        // The pill is 1.06:1 against a cream ground (under 3:1), so it takes the derived hairline.
        XCTAssertEqual(edge("#F7F6F2", ground: "#F4EFE6"), 1.06, accuracy: 0.01)

        let accent = try XCTUnwrap(LookChipColors.resolve(.accent, look: light))
        XCTAssertEqual(accent, LookChipColors(fill: "#D8612F", ink: "#000000", border: nil, corner: .full))
        XCTAssertEqual(edge("#D8612F", ground: "#F4EFE6"), 3.23, accuracy: 0.01)

        let subtle = try XCTUnwrap(LookChipColors.resolve(.subtle, look: light))
        XCTAssertEqual(subtle, LookChipColors(fill: nil, ink: "#151515F2", border: "#151515A6", corner: .full))
        XCTAssertEqual(subtle.textContrast(on: "#F4EFE6"), 14.20, accuracy: 0.01)
        XCTAssertEqual(subtle.textContrast(on: "#E8E2D6"), 12.71, accuracy: 0.01)
    }

    func testNoComposerTokensDrawEveryToneInTheDerivedInksAndLine() throws {
        let plain = try look(withoutComposer)
        XCTAssertEqual(LookChipColors.resolve(.neutral, look: plain),
                       LookChipColors(fill: nil, ink: "#FFFFFFFF", border: "#FFFFFFA6"))
        XCTAssertEqual(LookChipColors.resolve(.accent, look: plain),
                       LookChipColors(fill: nil, ink: "#FFFFFFFF", border: "#FFFFFFA6"))
        XCTAssertEqual(LookChipColors.resolve(.subtle, look: plain),
                       LookChipColors(fill: nil, ink: "#FFFFFFF2", border: "#FFFFFFA6"))
        for tone in [AppBotChatChipTone.neutral, .accent, .subtle] {
            let colors = try XCTUnwrap(LookChipColors.resolve(tone, look: plain))
            XCTAssertGreaterThanOrEqual(colors.textContrast(on: "#0E1D60"), 4.5)
            XCTAssertGreaterThanOrEqual(colors.textContrast(on: "#606A96"), 4.5)
        }
    }

    func testAccentLabelPicksTheHigherContrastEndAndAMissingAccentIsNeutral() throws {
        let navyAccent = try look { raw in raw["accent"] = ["light": "#0E1D60", "dark": NSNull()] }
        let accent = try XCTUnwrap(LookChipColors.resolve(.accent, look: navyAccent))
        XCTAssertEqual(accent.ink, "#FFFFFF")
        XCTAssertGreaterThanOrEqual(accent.textContrast(on: "#0E1D60"), 4.5)

        let noAccent = try look { raw in raw["accent"] = NSNull() }
        XCTAssertNil(noAccent.accent)
        XCTAssertEqual(LookChipColors.resolve(.accent, look: noAccent),
                       LookChipColors.resolve(.neutral, look: noAccent))
    }

    // MARK: Ink on the ground (bar title, bar controls, column links)

    func testDeclaredForegroundDrawsOnTheGroundItReadsOn() throws {
        // Navy ground: the declared white keeps 4.5:1 on the base and on the ramp's worst region.
        let moon = try look()
        XCTAssertEqual(moon.foreground, "#FFFFFF")
        XCTAssertEqual(LookGroundInk.resolve(moon), "#FFFFFF")
    }

    func testALightGroundTurnsDownADeclaredLightForegroundForItsRampInk() throws {
        // The same declared white on a cream ground (a chosen background,
        // or the light appearance) would be near-white on light: the ramp's ink draws.
        let light = try lightLook()
        XCTAssertEqual(light.foreground, "#FFFFFF")
        XCTAssertEqual(LookGroundInk.resolve(light), "#151515FF")
        let ground = try XCTUnwrap(light.ground)
        XCTAssertFalse(LookGroundInk.reads("#FFFFFF", on: ground))
        XCTAssertTrue(LookGroundInk.reads("#151515FF", on: ground))
    }

    func testAChosenGalleryGroundIsMeasuredTooAndAWrongRampFallsBackToTheTonesInk() throws {
        // Moon's identity over another pack's light ground whose ramp was
        // derived for a dark ground: neither white reads, so the tone's ink draws.
        var raw = try LookFixtures.object()
        raw["pack_id"] = "00000000-0000-4000-8000-0000000000b2"
        raw["publisher"] = ["kind": "atum"]
        raw["chat"] = ["background": LookFixtures.backgrounds(
            light: LookFixtures.ground(base: "#F4EFE6", tone: "light", layers: []))]
        let gallery = try LookFixtures.decode(LookPack.self, raw)
        let chosen = LookResolver.conversation(selection: .pack(gallery.id), identity: try LookFixtures.decode(LookPack.self, LookFixtures.object()),
                                               available: [gallery], appearance: .light)
        XCTAssertEqual(chosen.ground?.base, "#F4EFE6")
        XCTAssertEqual(LookGroundInk.resolve(chosen), "#151515FF")
        let ink = try XCTUnwrap(LookGroundInk.resolve(chosen))
        XCTAssertGreaterThanOrEqual(LookChipColors(fill: nil, ink: ink, border: nil).textContrast(on: "#F4EFE6"), 4.5)
    }

    func testNoLookGroundKeepsAtumsOwnInk() throws {
        XCTAssertNil(LookGroundInk.resolve(try look(selection: .none)))
    }

    func testNoLookGroundKeepsTheKitChip() throws {
        for tone in [AppBotChatChipTone.neutral, .accent, .subtle] {
            XCTAssertNil(LookChipColors.resolve(tone, look: try look(selection: .none)))
        }
    }
}
