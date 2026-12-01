import AtumChat
import XCTest

/// The phone companion's stage: desktop's engine rules (`shared/pet-engine/decide.ts`)
/// and its host's landing and settling (`src/matrix/pet/stage.tsx`, `rest.ts`).
final class PetStageModelTests: XCTestCase {
    typealias Engine = PetStageEngine

    private let world = PetStageModel.world(width: 400, petWidth: 40, inset: 16)

    /// The pinned export's engine numbers (wave 4s `pet-engine.json`): the only source.
    static let tuning: PetStageTuning = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Vendor/AtumDesign/pet-engine.json")
        return try! PetStageTuning.decode(Data(contentsOf: url))
    }()

    private var tuning: PetStageTuning { Self.tuning }

    private func model(rows: [String] = Engine.allRows, roaming: Bool = true) -> PetStageModel {
        PetStageModel(petWidth: 40, stateRows: rows, tuning: tuning, roaming: roaming)
    }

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
        var model = self.model()
        let still = Engine.Signals(reducedMotion: true)
        let state = model.beat(now: 0, world: world, signals: still, rng: rng([]))
        XCTAssertEqual(state.x, (400 - 40) * 0.18, accuracy: 0.001)
        XCTAssertTrue(state.visible)

        var restored = self.model()
        XCTAssertEqual(restored.beat(now: 0, world: world, signals: still, restored: 0.5, rng: rng([])).x, 180)
        XCTAssertEqual(PetStageModel.restFraction(180, world: world), 0.5)
    }

    func testReduceMotionHoldsHerStillAndDropsCommands() {
        var model = self.model()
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
        var model = self.model()
        model.beat(now: 0, world: world, signals: .init(), rng: rng([0.1]))
        let away = model.beat(now: 5, world: world, signals: .init(away: true), rng: rng([0.1]))
        XCTAssertTrue(away.visible)
        XCTAssertNil(away.motion)
        let gone = model.beat(now: 6, world: .init(width: 0, free: []), signals: .init(away: true), rng: rng([]))
        XCTAssertFalse(gone.visible)
    }

    func testAStrollWalksAtDesktopsPaceTowardTheRoomierSideThenArrives() throws {
        var model = self.model()
        // routine roll misses (0.9 ≥ 0.1), move roll strolls (0.9 ≥ 0.62), then the target rolls.
        let walk = model.beat(now: 0, world: world, signals: .init(), rng: rng([0.9, 0.9, 0.1, 0.5]))
        let motion = try XCTUnwrap(walk.motion)
        XCTAssertEqual(walk.intent.pose, .run)
        XCTAssertGreaterThan(motion.toX, motion.fromX, "room is on the trailing side of the landing")
        XCTAssertTrue(walk.intent.mirror)
        let speed = Engine.speed(width: 40, loopMs: 1_100, stride: tuning.roam.stridePerLoop)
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
        var model = self.model()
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
            var model = self.model()
            model.beat(now: 0, world: world, signals: .init(), rng: rng([0.99, 0.1, 0.99]))
            XCTAssertEqual(model.beat(now: 1, world: world, signals: .init(), commands: .init(id: 1, actions: [action]),
                                      rng: rng([])).intent.pose, pose)
        }
        XCTAssertEqual(Engine.resolve(.sleep, rows: ["idle", "lounging"], tuning: tuning), .lounging)
        XCTAssertEqual(Engine.resolve(.sleep, rows: ["idle"], tuning: tuning), .idle)
        XCTAssertEqual(Engine.resolve(.sleep, rows: ["idle", "waiting"], tuning: tuning), .waiting)
        XCTAssertEqual(Engine.resolve(.wave, rows: ["waving"], tuning: tuning), .wave)
    }

    func testWorkOwnsThePoseAndIdleSleepsAfterThreeMinutes() {
        var model = self.model(rows: Engine.allRows + ["sleep"])
        XCTAssertEqual(model.beat(now: 0, world: world, signals: .init(work: .working), rng: rng([])).intent.pose, .run)
        let waiting = model.beat(now: 1, world: world, signals: .init(work: .waiting), rng: rng([]))
        XCTAssertEqual(waiting.intent.pose, .waiting)
        XCTAssertEqual(waiting.intent.bubble, .yourTurn)
        XCTAssertEqual(model.beat(now: 2, world: world, signals: .init(work: .failed), rng: rng([])).intent.bubble, .failed)
        let asleep = model.beat(now: 3, world: world, signals: .init(idleMs: tuning.sleepAfterMs), rng: rng([]))
        XCTAssertEqual(asleep.intent.pose, .sleep)
        XCTAssertNil(model.nextBeat, "asleep, no timer runs until something changes")
    }

    func testANarrowerStageSettlesAStandingPetOntoTheLine() {
        var model = self.model()
        let still = Engine.Signals(reducedMotion: true)
        model.beat(now: 0, world: world, signals: still, restored: 1, rng: rng([]))
        XCTAssertEqual(model.state?.x, 344)
        let narrow = PetStageModel.world(width: 200, petWidth: 40, inset: 16)
        XCTAssertEqual(model.beat(now: 1, world: narrow, signals: still, rng: rng([])).x, 144)
    }

    func testDockedPetNeverWandersOrPerforms() {
        var model = self.model(roaming: false)
        for now in stride(from: 0.0, to: 60_000, by: 5_000) {
            let state = model.beat(now: now, world: world, signals: .init(), rng: rng([0.0]))
            XCTAssertNil(state.motion)
            XCTAssertEqual(state.intent.pose, .idle)
        }
    }

    func testRoutinesNeverPickTheOneThatNeedsALedge() {
        var profile = tuning.profile(.walk)
        profile.routineChance = 1
        var picked = Set<String>()
        for roll in stride(from: 0.0, to: 1, by: 0.05) {
            var state = Engine.State(now: 0, x: 100, tuning: tuning, profile: profile)
            state = Engine.decide(state, world: world, signals: .init(), commands: nil, rng: rng([0, roll]))
            picked.insert(state.routine?.routine.name ?? "none")
        }
        XCTAssertEqual(picked, ["settle", "stretch", "patrol"])
    }

    func testDwellIsClampedExponential() {
        let dwell = tuning.profile(.walk).dwell
        XCTAssertEqual(Engine.dwellMs(dwell, rng: { 0 }), 1_500)
        XCTAssertEqual(Engine.dwellMs(dwell, rng: { 0.999_999 }), 13_000)
        XCTAssertEqual(Engine.dwellMs(dwell, rng: { 0.5 }), -log(0.5) * 4_200, accuracy: 0.001)
    }

    func testTheExportedTuningIsDesktopsEngine() {
        let walk = tuning.profile(.walk)
        XCTAssertEqual(walk.restChance, 0.62)
        XCTAssertEqual(walk.gestureChance, 0.18)
        XCTAssertEqual(walk.routineChance, 0.1)
        XCTAssertEqual(walk.dwell, Engine.Dwell(meanMs: 4_200, minMs: 1_500, maxMs: 13_000))
        XCTAssertEqual(walk.gestureWeights.map(\.0), [.waiting, .review, .wave, .lounging, .jump])
        XCTAssertEqual(walk.routines.map(\.name), ["settle", "stretch", "patrol", "lookout"])
        XCTAssertEqual(walk.routines[0].steps.first, .walk(.end))
        XCTAssertEqual(tuning.profile(.float).restChance, 0.75)
        XCTAssertEqual(tuning.profile(nil), walk)
        XCTAssertEqual(tuning.stroll, .init(minFraction: 0.45, minPoints: 110, towardRoom: 0.85))
        XCTAssertEqual(tuning.roam.stridePerLoop, 0.8)
        XCTAssertEqual(tuning.sleepAfterMs, 180_000)
        XCTAssertEqual(tuning.fallbacks, [.sleep: .lounging, .lounging: .waiting, .carried: .idle])
        XCTAssertEqual(tuning.aliases[.wave], ["wave", "waving"])
        XCTAssertThrowsError(try PetStageTuning.decode(Data(#"{"schemaVersion":2}"#.utf8)))
    }

    func testAWalkerPacesByItsOwnWidthAndLoopAndADockedOneKeepsItsRhythmOff() {
        let model = PetStageModel(petWidth: 89, stateRows: Engine.allRows, tuning: tuning, loopMs: 1_100)
        // Desktop's table: Gigi is 89 wide at scale 1 and walks 64.7 px/s.
        XCTAssertEqual(model.profile.speedPointsPerSecond, 64.7, accuracy: 0.05)
        let floater = PetStageModel(petWidth: 89, stateRows: Engine.allRows, tuning: tuning, locomotion: .float)
        XCTAssertEqual(floater.profile.speedPointsPerSecond, 32)
        let docked = PetStageModel(petWidth: 89, stateRows: Engine.allRows, tuning: tuning, roaming: false).profile
        XCTAssertEqual([docked.restChance, docked.hopChance, docked.routineChance, docked.gestureChance], [1, 0, 0, 0])
    }
}
