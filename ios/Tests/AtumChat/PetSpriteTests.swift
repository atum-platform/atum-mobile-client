import AtumChat
import XCTest

/// The pinned wave 4s sheets' geometry and desktop's drawing rules for them
/// (`stage.tsx:129-130,272,676-709`, `pet-sprite-canvas.tsx`, `hit-box.ts`).
final class PetSpriteTests: XCTestCase {
    private var tuning: PetStageTuning { PetStageModelTests.tuning }

    static let catalog: PetSpriteCatalog = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Vendor/AtumDesign/pet-sprites.json")
        return try! PetSpriteCatalog.decode(Data(contentsOf: url))
    }()

    private func sprite(_ slug: String) throws -> PetSprite {
        try XCTUnwrap(Self.catalog.items["pet/\(slug)"])
    }

    func testEveryBundledPetHasASheetOfEightByFourteenCells() throws {
        XCTAssertEqual(Set(Self.catalog.items.keys), ["pet/gigi", "pet/cookie", "pet/bailey", "pet/mochi"])
        for slug in ["gigi", "cookie", "bailey", "mochi"] {
            let sprite = try sprite(slug)
            XCTAssertEqual(sprite.resource, "pets/\(slug)/spritesheet.webp")
            XCTAssertEqual([sprite.frameWidth, sprite.frameHeight, sprite.sheetWidth, sprite.sheetHeight],
                           [192, 208, 1536, 2912])
            XCTAssertEqual(sprite.stateRows.count, 14)
            XCTAssertEqual(sprite.loopMs, 1_100)
            XCTAssertEqual(sprite.footY, 195)
            XCTAssertEqual(sprite.locomotion, .walk)
        }
    }

    /// Desktop's chat-stage sizes at scale 1 (wave 4s table, `stageSize(…, 'window')`).
    func testStageSizesMatchDesktopsTableAndFollowTheBindingScale() throws {
        let expected: [String: (Double, Double)] = [
            "gigi": (89, 96), "cookie": (83, 90), "bailey": (197, 214), "mochi": (85, 92),
        ]
        for (slug, size) in expected {
            let drawn = try sprite(slug).stageSize(scale: 1, tuning: tuning)
            XCTAssertEqual(drawn.width, size.0, "\(slug)")
            XCTAssertEqual(drawn.height, size.1, "\(slug)")
        }
        let gigi = try sprite("gigi")
        XCTAssertGreaterThan(gigi.stageSize(scale: 2, tuning: tuning).height, 96)
        XCTAssertLessThan(gigi.stageSize(scale: 0.5, tuning: tuning).height, 96)
        XCTAssertLessThanOrEqual(gigi.stageSize(scale: 3, tuning: tuning).height, tuning.roam.maxHeight)
        XCTAssertLessThanOrEqual(try sprite("bailey").stageSize(scale: 3, tuning: tuning).height,
                                 tuning.stage.windowMaxHeight)
        XCTAssertEqual(gigi.footY(height: 208), 195)
        XCTAssertEqual(gigi.standingHeight(height: 208), 195 - 66, "the running row stands tallest")
    }

    func testAWalkDrawsItsOwnDirectionsRowAtItsFrameCountNeverMirrored() throws {
        let gigi = try sprite("gigi")
        let right = gigi.paint(pose: .run, direction: 1, mirror: true, tuning: tuning)
        XCTAssertEqual(right, .init(row: 1, frames: 8, mirrored: false))
        XCTAssertEqual(gigi.paint(pose: .run, direction: -1, mirror: false, tuning: tuning),
                       .init(row: 2, frames: 8, mirrored: false))
        XCTAssertEqual(gigi.stepMs(frames: 8), 137.5)
    }

    func testStandingPosesDrawTheirRowsAtTheStatesFrameCountAndMirrorFacingRight() throws {
        let gigi = try sprite("gigi")
        let rows = gigi.stateRows
        let cases: [(PetStageEngine.Pose, String, Int)] = [
            (.idle, "idle", 6), (.wave, "waving", 4), (.jump, "jumping", 5), (.failed, "failed", 6),
            (.waiting, "waiting", 6), (.review, "review", 6), (.lounging, "lounging", 6), (.sleep, "sleep", 6),
            (.run, "running", 6), (.carried, "carried", 4),
        ]
        for (pose, row, frames) in cases {
            let paint = gigi.paint(pose: pose, direction: 0, mirror: true, tuning: tuning)
            XCTAssertEqual(paint, .init(row: rows.firstIndex(of: row)!, frames: frames, mirrored: true), "\(pose)")
        }
        XCTAssertEqual(gigi.paint(pose: .idle, direction: 0, mirror: false, tuning: tuning).mirrored, false)
    }

    func testTheHitBoxIsThePaintedPosesOpaqueBoxMirroredWithHer() throws {
        let gigi = try sprite("gigi")
        XCTAssertEqual(gigi.hitBox(pose: .idle, mirrored: false), .init(x: 26, y: 76, width: 139, height: 119))
        XCTAssertEqual(gigi.hitBox(pose: .idle, mirrored: true), .init(x: 192 - 26 - 139, y: 76, width: 139, height: 119))
        XCTAssertEqual(gigi.hitBox(pose: .wave, mirrored: false).y, 71, "wave reads the waving row's box")
    }

    func testTheCellHoldsItsFirstFrameWhenNothingMoves() {
        var state = PetStageEngine.State(now: 0, tuning: tuning)
        state.wakeAt = 100
        XCTAssertTrue(PetSprite.paused(state, signals: .init()), "resting idle")
        state.intent.pose = .wave
        XCTAssertFalse(PetSprite.paused(state, signals: .init()))
        XCTAssertTrue(PetSprite.paused(state, signals: .init(away: true)))
        XCTAssertTrue(PetSprite.paused(state, signals: .init(reducedMotion: true)))
        state.wakeAt = nil
        state.intent.pose = .sleep
        XCTAssertTrue(PetSprite.paused(state, signals: .init()), "asleep")
        state.intent.pose = .run
        XCTAssertFalse(PetSprite.paused(state, signals: .init(work: .working)), "working runs in place")
    }

    func testACatalogWithABadItemIsRefused() {
        let bad = #"{"schemaVersion":1,"items":{"pet/x":{"slug":"y"}}}"#
        XCTAssertThrowsError(try PetSpriteCatalog.decode(Data(bad.utf8)))
        XCTAssertThrowsError(try PetSpriteCatalog.decode(Data(#"{"schemaVersion":1,"items":{}}"#.utf8)))
    }
}
