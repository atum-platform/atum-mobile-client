import AtumChat
import XCTest

/// PET-SEAT (owner 1 Dec 2026, r17): the companion stands on
/// the composer's glass, at the phone's whole-pixel size, and a hold carries
/// her as desktop's pick-up does (`stage.tsx:481-602`, `rest.ts:75`).
final class PetSeatTests: XCTestCase {
    private var tuning: PetStageTuning { PetStageModelTests.tuning }

    private func gigi() throws -> PetSprite {
        try XCTUnwrap(PetSpriteTests.catalog.items["pet/gigi"])
    }

    // MARK: Seat

    /// The regression: r17 hung the cell from the lane's top through a
    /// flexible frame that grew to the cell, so her feet sank `cell − lane`
    /// below the composer's top. Against a measured composer (its top at
    /// 700, its glass at 706), her feet land on the glass exactly.
    func testFeetStandOnTheMeasuredGlassNotInsideIt() throws {
        let sprite = try gigi()
        let cell = PetPhoneSize.cell(frameWidth: sprite.frameWidth, frameHeight: sprite.frameHeight,
                                     scale: 1, displayScale: 3, tuning: tuning)
        let foot = sprite.footY(height: cell.height)
        let lane = sprite.standingHeight(height: cell.height)
        XCTAssertLessThan(lane, cell.height, "a sheet stands shorter than its cell")

        let composerTop = 700.0, glassTop = 706.0
        let laneTop = composerTop - lane
        let drop = PetSeat.floorDrop(composerTop: composerTop, surfaceTop: glassTop)
        XCTAssertEqual(drop, 6)
        let cellTop = laneTop + PetSeat.cellTop(laneHeight: lane, floorDrop: drop, footY: foot)
        XCTAssertEqual(cellTop + foot, glassTop, accuracy: 0.001, "her feet are on the glass")
        XCTAssertEqual(laneTop + PetSeat.floorY(laneHeight: lane, floorDrop: drop), glassTop, accuracy: 0.001)

        // r17's placement: the cell's top at the lane's top, offset by the margin under her feet.
        let r17Feet = laneTop + (cell.height - foot) + foot
        XCTAssertGreaterThan(r17Feet - glassTop, 10, "r17 sank her into the composer")
    }

    /// The floor follows whatever the composer draws above its glass (the
    /// typing line, a refusal, the @ picker) and a carry lifts the cell.
    func testFloorFollowsTheComposerAndALiftRaisesOnlyTheCell() {
        XCTAssertEqual(PetSeat.floorDrop(composerTop: 600, surfaceTop: 640), 40)
        XCTAssertEqual(PetSeat.floorDrop(composerTop: 600, surfaceTop: 590), 0, "the floor is never above the lane")
        XCTAssertEqual(PetSeat.floorDrop(composerTop: .nan, surfaceTop: 640), 0)
        XCTAssertEqual(PetSeat.cellTop(laneHeight: 40, floorDrop: 6, footY: 60), -14)
        XCTAssertEqual(PetSeat.cellTop(laneHeight: 40, floorDrop: 6, footY: 60, lift: 100), -114)
        XCTAssertEqual(PetSeat.cellTop(laneHeight: 40, floorDrop: 6, footY: 60, lift: -5), -14)
        // A still (cell = lane, nothing below her feet) stands on the glass too.
        XCTAssertEqual(PetSeat.cellTop(laneHeight: 44, floorDrop: 6, footY: 44) + 44, 50)
    }

    // MARK: Size

    /// Desktop's default pet is 96 px of a 620 px lane; on a 361 pt phone
    /// lane that is ~56 pt, drawn at the nearest whole-pixel step.
    func testPhoneCellIsAWholePixelStepNearDesktopsShareOfTheLane() throws {
        XCTAssertEqual(PetPhoneSize.nominalHeight(tuning: tuning), 96 * 361 / 620, accuracy: 0.001)
        let sprite = try gigi()
        let three = PetPhoneSize.cell(frameWidth: 192, frameHeight: 208, scale: 1, displayScale: 3, tuning: tuning)
        XCTAssertEqual(three.height, 208.0 / 3, accuracy: 0.001, "one device pixel per sheet pixel")
        XCTAssertEqual(three.width, 64, accuracy: 0.001)
        let two = PetPhoneSize.cell(frameWidth: 192, frameHeight: 208, scale: 1, displayScale: 2, tuning: tuning)
        XCTAssertEqual(two.height, 52, accuracy: 0.001, "two sheet pixels per device pixel")
        XCTAssertEqual(two.width, 48, accuracy: 0.001)
        for display in [2.0, 3.0] {
            for scale in [0.1, 0.5, 1, 2, 3] {
                let cell = PetPhoneSize.cell(frameWidth: 192, frameHeight: 208, scale: scale, displayScale: display,
                                             tuning: tuning)
                XCTAssertTrue(PetPhoneSize.cellRange.contains(cell.height), "\(display)x scale \(scale): \(cell)")
                let devicePixels = cell.height * display
                let whole = devicePixels >= 208 ? devicePixels / 208 : 208 / devicePixels
                XCTAssertEqual(whole, whole.rounded(), accuracy: 0.0001, "\(display)x scale \(scale): not a whole step")
            }
        }
        // Every bundled pet is far smaller than desktop's window size (96–214 pt) was.
        XCTAssertLessThan(three.height, sprite.stageSize(scale: 1, tuning: tuning).height * 0.75)
        XCTAssertEqual(PetPhoneSize.cell(frameWidth: 192, frameHeight: 208, scale: 0.2, displayScale: 3,
                                         tuning: tuning).height, 208.0 / 6, accuracy: 0.001)
    }

    // MARK: Carry

    private let span = PetStageEngine.Span(left: 16, right: 280)

    func testAHoldReleasedInPlaceIsDesktopsClick() {
        var carry = PetCarry(x: 100, span: span, maxLift: 300, facingRight: false)
        XCTAssertEqual(carry.drop, .click(x: 100))
        carry.move(dx: 2, dy: -2)
        XCTAssertEqual(carry.drop, .click(x: 100), "under 4 pt is still a click (`stage.tsx:553`)")
        XCTAssertEqual(carry.x, 102, "she follows the finger even within the slop")
        XCTAssertEqual(carry.lift, 2)
    }

    func testCarryFollowsTheFingerWithinTheColumnAndNeverBelowTheFloor() {
        var carry = PetCarry(x: 100, span: span, maxLift: 300, facingRight: false)
        carry.move(dx: 40, dy: -120)
        XCTAssertEqual(carry.x, 140)
        XCTAssertEqual(carry.lift, 120)
        XCTAssertTrue(carry.facingRight)
        XCTAssertEqual(carry.drop, .settle(x: 140))

        carry.move(dx: 1_000, dy: -1_000)
        XCTAssertEqual(carry.x, 280, "the column's trailing margin")
        XCTAssertEqual(carry.lift, 300, "under the chat's title bar")
        carry.move(dx: -1_000, dy: 80)
        XCTAssertEqual(carry.x, 16, "the column's leading margin")
        XCTAssertEqual(carry.lift, 0, "a finger below the floor leaves her on it")
        XCTAssertFalse(carry.facingRight)
        XCTAssertEqual(carry.drop, .settle(x: 16))

        carry.move(dx: .nan, dy: 0)
        XCTAssertEqual(carry.x, 16, "a broken translation changes nothing")
    }

    func testPickUpClampsAnOutOfLanePointAndLiftLimits() {
        XCTAssertEqual(PetCarry(x: -50, span: span, maxLift: 10, facingRight: true).originX, 16)
        XCTAssertEqual(PetCarry(x: 900, span: span, maxLift: 10, facingRight: true).originX, 280)
        XCTAssertEqual(PetCarry(x: 50, span: span, maxLift: -10, facingRight: true).maxLift, 0)
        XCTAssertEqual(PetCarry.maxLift(laneTop: 700, restingCellTop: -20, ceiling: 111), 569)
        XCTAssertEqual(PetCarry.maxLift(laneTop: 100, restingCellTop: -20, ceiling: 111), 0)
        XCTAssertEqual(PetCarry.fallSeconds(lift: 0), 0.12, accuracy: 0.0001)
        XCTAssertEqual(PetCarry.fallSeconds(lift: 10_000), 0.35, accuracy: 0.0001)
        XCTAssertGreaterThan(PetCarry.holdSlop, PetCarry.clickSlop)
    }

    /// Desktop's pointer-up (`stage.tsx:568-596`): she lands on the floor at
    /// the drop, idle, facing the way she was carried, and wakes a second later.
    func testLandingSettlesHerOnTheFloorIdleAndWakesASecondLater() {
        let world = PetStageModel.world(width: 400, petWidth: 40, inset: 16)
        var model = PetStageModel(petWidth: 40, stateRows: PetStageEngine.allRows, tuning: tuning)
        XCTAssertNil(model.land(at: 100, now: 0, world: world, facingRight: true), "nothing before she is placed")
        model.beat(now: 0, world: world, signals: .init(), rng: { 0.5 })
        let landed = model.land(at: 1_000, now: 5_000, world: world, facingRight: true)
        XCTAssertEqual(landed?.x, 344, "clamped onto the line")
        XCTAssertEqual(landed?.intent, PetStageEngine.Intent(pose: .idle, mirror: true))
        XCTAssertEqual(landed?.facing, 1)
        XCTAssertNil(landed?.motion)
        XCTAssertNil(landed?.routine)
        XCTAssertEqual(landed?.wakeAt, 5_000 + PetStageModel.settleMs)
        XCTAssertEqual(landed?.visible, true)
        XCTAssertEqual(model.nextBeat, 6_000)

        let none = PetStageModel.world(width: 50, petWidth: 40, inset: 16)
        XCTAssertEqual(model.land(at: 10, now: 7_000, world: none, facingRight: false)?.visible, false,
                       "no room on the line: out of sight")
    }
}
