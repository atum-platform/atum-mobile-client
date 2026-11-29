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
        XCTAssertEqual(session, LookSelectionSession())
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
