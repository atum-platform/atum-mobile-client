import AtumChat
import XCTest

/// The phone companion's stage: desktop's engine rules (`shared/pet-engine/decide.ts`)
/// and its host's landing and settling (`src/matrix/pet/stage.tsx`, `rest.ts`).
final class PetStageModelTests: XCTestCase {
    typealias Engine = PetStageEngine

    private let world = PetStageModel.world(width: 400, petWidth: 40, inset: 16)

    private func rng(_ values: [Double]) -> Engine.Rng {
        var index = 0
        return {
            defer { index += 1 }
            return values.isEmpty ? 0.5 : values[index % values.count]
        }
    }

    func testWorldKeepsTheWholeBodyInsideTheInsetAndVanishesWhenTooNarrow() {
        XCTAssertEqual(world.free, [Engine.Span(left: 16, right: 344)])
        XCTAssertEqual(PetStageModel.world(width: 60, petWidth: 40, inset: 16).free, [])
    }

    func testFirstBeatLandsAtDesktopsEighteenPercentAndRestoresAKeptSpot() {
        var model = PetStageModel(petWidth: 40, stateRows: Engine.allRows)
        let still = Engine.Signals(reducedMotion: true)
        let state = model.beat(now: 0, world: world, signals: still, rng: rng([]))
        XCTAssertEqual(state.x, (400 - 40) * 0.18, accuracy: 0.001)
        XCTAssertTrue(state.visible)

        var restored = PetStageModel(petWidth: 40, stateRows: Engine.allRows)
        XCTAssertEqual(restored.beat(now: 0, world: world, signals: still, restored: 0.5, rng: rng([])).x, 180)
        XCTAssertEqual(PetStageModel.restFraction(180, world: world), 0.5)
    }

    func testReduceMotionHoldsHerStillAndDropsCommands() {
        var model = PetStageModel(petWidth: 40, stateRows: Engine.allRows)
        let still = Engine.Signals(reducedMotion: true)
        model.beat(now: 0, world: world, signals: still, rng: rng([0.99]))
        let state = model.beat(now: 10, world: world, signals: still,
                               commands: .init(id: 1, actions: [.wave]), rng: rng([0.99]))
        XCTAssertNil(state.motion)
        XCTAssertEqual(state.intent.pose, .idle)
        XCTAssertNil(state.wakeAt)
        XCTAssertEqual(state.pendingActions, [])
        XCTAssertNil(model.nextBeat)
    }

    func testAwayFreezesWhereSheIsAndHidesHerOnlyWhenTheSpotIsGone() {
        var model = PetStageModel(petWidth: 40, stateRows: Engine.allRows)
        model.beat(now: 0, world: world, signals: .init(), rng: rng([0.1]))
        let away = model.beat(now: 5, world: world, signals: .init(away: true), rng: rng([0.1]))
        XCTAssertTrue(away.visible)
        XCTAssertNil(away.motion)
        let gone = model.beat(now: 6, world: .init(width: 0, free: []), signals: .init(away: true), rng: rng([]))
        XCTAssertFalse(gone.visible)
    }

    func testAStrollWalksAtDesktopsPaceTowardTheRoomierSideThenArrives() throws {
        var model = PetStageModel(petWidth: 40, stateRows: Engine.allRows)
        // routine roll misses (0.9 ≥ 0.1), move roll strolls (0.9 ≥ 0.62), then the target rolls.
        let walk = model.beat(now: 0, world: world, signals: .init(), rng: rng([0.9, 0.9, 0.1, 0.5]))
        let motion = try XCTUnwrap(walk.motion)
        XCTAssertEqual(walk.intent.pose, .run)
        XCTAssertGreaterThan(motion.toX, motion.fromX, "room is on the trailing side of the landing")
        XCTAssertTrue(walk.intent.mirror)
        let speed = Engine.speed(width: 40)
        XCTAssertEqual(motion.durationMs, abs(motion.toX - motion.fromX) / speed * 1_000, accuracy: 0.001)
        XCTAssertEqual(model.nextBeat, motion.durationMs)

        let midway = try XCTUnwrap(model.position(at: motion.durationMs / 2))
        XCTAssertEqual(midway, (motion.fromX + motion.toX) / 2, accuracy: 0.001)

        // A rest roll at the end: she stands where the walk ended.
        let rested = model.beat(now: motion.durationMs, world: world, signals: .init(), rng: rng([0.9, 0.1, 0.9]))
        XCTAssertNil(rested.motion)
        XCTAssertEqual(rested.x, motion.toX, accuracy: 0.001)
        XCTAssertEqual(rested.facing, 1)
        XCTAssertNotNil(rested.wakeAt)
    }

    func testAMenuCommandInterruptsAWalkWhereSheIsAndPlaysOnce() throws {
        var model = PetStageModel(petWidth: 40, stateRows: Engine.allRows)
        let walk = model.beat(now: 0, world: world, signals: .init(), rng: rng([0.9, 0.9, 0.1, 0.5]))
        let motion = try XCTUnwrap(walk.motion)
        let now = motion.durationMs / 4
        let waving = model.beat(now: now, world: world, signals: .init(),
                                commands: .init(id: 7, actions: [.wave]), rng: rng([0.9]))
        XCTAssertEqual(waving.intent.pose, .wave)
        XCTAssertNil(waving.motion)
        XCTAssertEqual(waving.x, motion.fromX + (motion.toX - motion.fromX) / 4, accuracy: 0.001)
        XCTAssertEqual(waving.wakeAt ?? 0, max(motion.durationMs, now + 1_800), accuracy: 0.001)

        // The same batch is never replayed.
        let again = model.beat(now: now + 1, world: world, signals: .init(),
                               commands: .init(id: 7, actions: [.wave]), rng: rng([0.9]))
        XCTAssertEqual(again.pendingActions, [])
        XCTAssertEqual(again.intent.pose, .wave)
    }

    func testMenuGesturesMapToDesktopPosesAndFallBackForArtWithoutTheRow() {
        for (action, pose) in [(Engine.Action.sit, Engine.Pose.waiting), (.lounge, .lounging), (.wave, .wave)] {
            var model = PetStageModel(petWidth: 40, stateRows: Engine.allRows)
            model.beat(now: 0, world: world, signals: .init(), rng: rng([0.99, 0.1, 0.99]))
            XCTAssertEqual(model.beat(now: 1, world: world, signals: .init(), commands: .init(id: 1, actions: [action]),
                                      rng: rng([])).intent.pose, pose)
        }
        XCTAssertEqual(Engine.resolve(.sleep, rows: ["idle", "lounging"]), .lounging)
        XCTAssertEqual(Engine.resolve(.sleep, rows: ["idle"]), .idle)
        XCTAssertEqual(Engine.resolve(.wave, rows: ["waving"]), .wave)
    }

    func testWorkOwnsThePoseAndIdleSleepsAfterThreeMinutes() {
        var model = PetStageModel(petWidth: 40, stateRows: Engine.allRows + ["sleep"])
        XCTAssertEqual(model.beat(now: 0, world: world, signals: .init(work: .working), rng: rng([])).intent.pose, .run)
        let waiting = model.beat(now: 1, world: world, signals: .init(work: .waiting), rng: rng([]))
        XCTAssertEqual(waiting.intent.pose, .waiting)
        XCTAssertEqual(waiting.intent.bubble, .yourTurn)
        XCTAssertEqual(model.beat(now: 2, world: world, signals: .init(work: .failed), rng: rng([])).intent.bubble, .failed)
        let asleep = model.beat(now: 3, world: world, signals: .init(idleMs: Engine.sleepAfterMs), rng: rng([]))
        XCTAssertEqual(asleep.intent.pose, .sleep)
        XCTAssertNil(model.nextBeat, "asleep, no timer runs until something changes")
    }

    func testANarrowerStageSettlesAStandingPetOntoTheLine() {
        var model = PetStageModel(petWidth: 40, stateRows: Engine.allRows)
        let still = Engine.Signals(reducedMotion: true)
        model.beat(now: 0, world: world, signals: still, restored: 1, rng: rng([]))
        XCTAssertEqual(model.state?.x, 344)
        let narrow = PetStageModel.world(width: 200, petWidth: 40, inset: 16)
        XCTAssertEqual(model.beat(now: 1, world: narrow, signals: still, rng: rng([])).x, 144)
    }

    func testDockedPetNeverWandersOrPerforms() {
        var model = PetStageModel(petWidth: 40, stateRows: Engine.allRows, roaming: false)
        for now in stride(from: 0.0, to: 60_000, by: 5_000) {
            let state = model.beat(now: now, world: world, signals: .init(), rng: rng([0.0]))
            XCTAssertNil(state.motion)
            XCTAssertEqual(state.intent.pose, .idle)
        }
    }

    func testRoutinesNeverPickTheOneThatNeedsALedge() {
        var profile = Engine.Profile()
        profile.routineChance = 1
        var picked = Set<String>()
        for roll in stride(from: 0.0, to: 1, by: 0.05) {
            var state = Engine.State(now: 0, x: 100, profile: profile)
            state = Engine.decide(state, world: world, signals: .init(), commands: nil, rng: rng([0, roll]))
            picked.insert(state.routine?.routine.name ?? "none")
        }
        XCTAssertEqual(picked, ["settle", "stretch", "patrol"])
    }

    func testDwellIsClampedExponential() {
        let dwell = Engine.Profile().dwell
        XCTAssertEqual(Engine.dwellMs(dwell, rng: { 0 }), 1_500)
        XCTAssertEqual(Engine.dwellMs(dwell, rng: { 0.999_999 }), 13_000)
        XCTAssertEqual(Engine.dwellMs(dwell, rng: { 0.5 }), -log(0.5) * 4_200, accuracy: 0.001)
    }
}
