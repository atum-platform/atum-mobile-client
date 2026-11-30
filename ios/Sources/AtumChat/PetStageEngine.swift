import Foundation

/// Desktop's companion engine (`apps/desktop/shared/pet-engine/decide.ts`,
/// `behaviour.ts`, `motion.ts`, `profile.ts`) on the phone, for one walk line.
///
/// Pure: the host supplies time (milliseconds on a monotonic clock), the
/// world, the signals and the random source, and gets back the next state.
/// Desktop's world also has perches (the composer rim) and leaps between
/// them; the phone stage has one line, so hops and the routine that needs one
/// never run (`chooseRoutine(canHop: false)`, `decide.ts:536`).
public enum PetStageEngine {
    public typealias Rng = () -> Double

    public enum Pose: String, Equatable, Sendable, CaseIterable {
        case idle, wave, jump, run, failed, review, waiting, lounging, sleep, carried
    }

    public enum Work: Equatable, Sendable { case idle, working, waiting, failed }

    public enum Bubble: Equatable, Sendable { case yourTurn, failed }

    public enum Action: Equatable, Sendable {
        case go(Place), wave, jump, sit, lounge, sleep
        public enum Place: Equatable, Sendable { case left, right, center }
    }

    /// One input batch (`types.ts:102`): accepted once, by its id.
    public struct Commands: Equatable, Sendable {
        public let id: Int
        public let actions: [Action]
        public init(id: Int, actions: [Action]) {
            self.id = id
            self.actions = actions
        }
    }

    public struct Signals: Equatable, Sendable {
        public var work: Work
        public var idleMs: Double
        /// Backgrounded or covered: she holds still where she is.
        public var away: Bool
        /// Reduce Motion, or a menu open on her (`stage.tsx:334,412`).
        public var reducedMotion: Bool
        public init(work: Work = .idle, idleMs: Double = 0, away: Bool = false, reducedMotion: Bool = false) {
            self.work = work
            self.idleMs = idleMs
            self.away = away
            self.reducedMotion = reducedMotion
        }
    }

    /// Positions for her leading edge, inclusive, in stage points.
    public struct Span: Equatable, Sendable {
        public var left: Double
        public var right: Double
        public init(left: Double, right: Double) {
            self.left = left
            self.right = right
        }
    }

    public struct World: Equatable, Sendable {
        public var width: Double
        public var free: [Span]
        public init(width: Double, free: [Span]) {
            self.width = width
            self.free = free
        }
    }

    public struct Dwell: Equatable, Sendable {
        public var meanMs, minMs, maxMs: Double
        public init(meanMs: Double, minMs: Double, maxMs: Double) {
            self.meanMs = meanMs
            self.minMs = minMs
            self.maxMs = maxMs
        }
    }

    public enum Step: Equatable, Sendable {
        public enum WalkTo: String, Equatable, Sendable { case end, far, back }
        case walk(WalkTo), hop, pose(Pose, ms: Double)
    }

    public struct Routine: Equatable, Sendable {
        public let name: String
        public let steps: [Step]
    }

    /// One locomotion's personality (`profile.ts:7-34`), from `PetStageTuning`.
    public struct Profile: Equatable, Sendable {
        public var restChance: Double
        public var hopChance: Double
        public var dwell: Dwell
        public var gestureChance: Double
        /// Read cumulatively (`behaviour.ts:152`).
        public var gestureWeights: [(Pose, Double)]
        public var routineChance: Double
        public var routines: [Routine]
        public var speedPointsPerSecond: Double

        public init(restChance: Double, hopChance: Double, dwell: Dwell, gestureChance: Double,
                    gestureWeights: [(Pose, Double)], routineChance: Double, routines: [Routine],
                    speedPointsPerSecond: Double) {
            self.restChance = restChance
            self.hopChance = hopChance
            self.dwell = dwell
            self.gestureChance = gestureChance
            self.gestureWeights = gestureWeights
            self.routineChance = routineChance
            self.routines = routines
            self.speedPointsPerSecond = speedPointsPerSecond
        }

        public static func == (lhs: Profile, rhs: Profile) -> Bool {
            lhs.restChance == rhs.restChance && lhs.hopChance == rhs.hopChance && lhs.dwell == rhs.dwell
                && lhs.gestureChance == rhs.gestureChance && lhs.routineChance == rhs.routineChance
                && lhs.routines == rhs.routines && lhs.speedPointsPerSecond == rhs.speedPointsPerSecond
                && lhs.gestureWeights.map(\.0) == rhs.gestureWeights.map(\.0)
                && lhs.gestureWeights.map(\.1) == rhs.gestureWeights.map(\.1)
        }

        /// A docked pet (desktop roaming off, `stage.tsx:351`): she stays put.
        public var docked: Profile {
            var value = self
            value.restChance = 1
            value.hopChance = 0
            value.routineChance = 0
            value.gestureChance = 0
            return value
        }
    }

    public struct Intent: Equatable, Sendable {
        public var pose: Pose
        /// Desktop's sprites face left; walking right mirrors them.
        public var mirror: Bool
        public var targetX: Double?
        public var bubble: Bubble?
        public init(pose: Pose, mirror: Bool, targetX: Double? = nil, bubble: Bubble? = nil) {
            self.pose = pose
            self.mirror = mirror
            self.targetX = targetX
            self.bubble = bubble
        }
    }

    public struct Motion: Equatable, Sendable {
        public var fromX, toX, startedAt, durationMs: Double
    }

    public struct RoutineProgress: Equatable, Sendable {
        public var routine: Routine
        public var step: Int
        public var originX: Double
    }

    public struct State: Equatable, Sendable {
        public var now: Double
        public var x: Double
        public var facing: Int
        public var visible: Bool
        public var intent: Intent
        public var wakeAt: Double?
        public var profile: Profile
        public var tuning: PetStageTuning
        /// The art's rows; a pose it cannot draw falls back (`behaviour.ts:316`).
        public var stateRows: [String]
        public var motion: Motion?
        public var routine: RoutineProgress?
        public var pendingActions: [Action]
        public var lastCommands: Int?

        public init(now: Double, x: Double = 0, tuning: PetStageTuning, profile: Profile? = nil,
                    stateRows: [String] = PetStageEngine.allRows) {
            self.now = now
            self.x = x
            self.tuning = tuning
            self.profile = profile ?? tuning.profile(.walk)
            self.stateRows = stateRows
            facing = -1
            visible = true
            intent = Intent(pose: .idle, mirror: false)
            wakeAt = nil
            motion = nil
            routine = nil
            pendingActions = []
            lastCommands = nil
        }
    }

    // MARK: Behaviour (`behaviour.ts`)

    /// Desktop's default sheet rows (`pet-sprite-canvas.tsx:13`, Codex taxonomy) plus `lounging`.
    public static let allRows = ["idle", "waving", "jumping", "running", "waiting", "failed", "review", "lounging"]

    public static func dwellMs(_ range: Dwell, rng: Rng) -> Double {
        let u = 1 - rng()
        return min(range.maxMs, max(range.minMs, -log(u) * range.meanMs))
    }

    static func strollTarget(_ span: Span, from x: Double, stroll: PetStageTuning.Stroll, rng: Rng) -> Double {
        let width = span.right - span.left
        guard width > 4 else { return span.left }
        let roomLeft = x - span.left
        let roomRight = span.right - x
        let goRight = (rng() < stroll.towardRoom) == (roomRight >= roomLeft)
        let room = max(0, goRight ? roomRight : roomLeft)
        let minimum = min(room, max(width * stroll.minFraction, stroll.minPoints))
        let distance = minimum + rng() * max(0, room - minimum)
        return goRight ? x + distance : x - distance
    }

    static func gesture(_ profile: Profile, rng: Rng) -> Pose? {
        guard rng() < profile.gestureChance else { return nil }
        var roll = rng()
        for (pose, weight) in profile.gestureWeights {
            if roll < weight { return pose }
            roll -= weight
        }
        return .waiting
    }

    static func routine(_ profile: Profile, canHop: Bool, rng: Rng) -> Routine? {
        guard rng() < profile.routineChance else { return nil }
        let feasible = profile.routines.filter { routine in
            canHop || !routine.steps.contains { if case .hop = $0 { true } else { false } }
        }
        guard !feasible.isEmpty else { return nil }
        return feasible[min(feasible.count - 1, Int(rng() * Double(feasible.count)))]
    }

    /// The pose the art draws for `pose`: its own rows, else desktop's
    /// stand-in chain (`behaviour.ts:296-322`), else idle.
    public static func resolve(_ pose: Pose, rows: [String], tuning: PetStageTuning) -> Pose {
        if tuning.aliases[pose, default: [pose.rawValue]].contains(where: rows.contains) { return pose }
        return tuning.fallbacks[pose].map { resolve($0, rows: rows, tuning: tuning) } ?? .idle
    }

    // MARK: Lane (`lane.ts`)

    public static func isFree(_ x: Double, _ spans: [Span]) -> Bool {
        spans.contains { x >= $0.left && x <= $0.right }
    }

    public static func nearestFree(_ x: Double, _ spans: [Span]) -> Double? {
        spans.map { max($0.left, min($0.right, x)) }.min { abs($0 - x) < abs($1 - x) }
    }

    /// Desktop's walk pace (`roamSpeed`, `lane.ts:201`): `stride` body widths per sprite loop.
    public static func speed(width: Double, loopMs: Double, stride: Double) -> Double {
        width * stride / (max(200, loopMs) / 1_000)
    }

    // MARK: Motion (`motion.ts`)

    /// Where she is `now` along a walk, and whether she has arrived.
    public static func position(_ state: State, at now: Double) -> (x: Double, arrived: Bool) {
        guard let motion = state.motion, state.intent.targetX == motion.toX else { return (state.x, true) }
        let progress = min(1, max(0, now - motion.startedAt) / max(1, motion.durationMs))
        guard progress < 1 else { return (motion.toX, true) }
        return (motion.fromX + (motion.toX - motion.fromX) * progress, false)
    }

    // MARK: Decide (`decide.ts`)

    private static func finish(_ state: State, _ intent: Intent, delay: Double?) -> State {
        var next = state
        next.intent = intent
        next.wakeAt = delay.map { max(state.wakeAt ?? state.now, state.now + max(1, $0)) }
        return next
    }

    private static func pose(_ state: State, _ value: Pose, delay: Double?, bubble: Bubble? = nil) -> State {
        var next = state
        next.motion = nil
        return finish(next, Intent(pose: resolve(value, rows: state.stateRows, tuning: state.tuning),
                                   mirror: state.facing > 0,
                                   bubble: bubble), delay: delay)
    }

    private static func spans(_ world: World) -> [Span] {
        world.free
            .filter { $0.left.isFinite && $0.right.isFinite }
            .map { Span(left: max(0, $0.left), right: min(world.width, $0.right)) }
            .filter { $0.left <= $0.right }
    }

    private static func travel(_ state: State, to x: Double) -> State {
        guard x != state.x else { return pose(state, .idle, delay: 1_800) }
        let duration = max(200, abs(x - state.x) / state.profile.speedPointsPerSecond * 1_000)
        var next = state
        next.motion = Motion(fromX: state.x, toX: x, startedAt: state.now, durationMs: duration)
        return finish(next, Intent(pose: resolve(.run, rows: state.stateRows, tuning: state.tuning),
                                   mirror: x > state.x, targetX: x),
                      delay: duration)
    }

    private static func command(_ state: State, _ action: Action, world: World, here: Span) -> State {
        switch action {
        case let .go(place):
            let desired = switch place {
            case .left: 0.0
            case .right: world.width
            case .center: world.width / 2
            }
            return travel(state, to: min(here.right, max(here.left, desired)))
        case .wave: return pose(state, .wave, delay: 1_800)
        case .jump: return pose(state, .jump, delay: 1_800)
        case .sit: return pose(state, .waiting, delay: 1_800)
        case .lounge: return pose(state, .lounging, delay: 1_800)
        case .sleep: return pose(state, .sleep, delay: 1_800)
        }
    }

    /// One beat. Hosts re-decide on world, signal or input changes and at
    /// `wakeAt`; between beats only an active walk moves her.
    public static func decide(_ input: State, world: World, signals: Signals, commands: Commands?,
                              rng: Rng) -> State {
        let fresh = commands.map { !$0.actions.isEmpty && $0.id != input.lastCommands } ?? false
        var state = input
        if fresh { state.lastCommands = commands?.id }
        let free = spans(world)
        var here = free.first { isFree(state.x, [$0]) }

        // An inactive host never moves her; an unsafe spot hides her.
        if signals.away || signals.reducedMotion {
            state.visible = here != nil
            state.pendingActions = []
            state.routine = nil
            return pose(state, .idle, delay: nil)
        }

        if here == nil {
            guard let nearest = nearestFree(state.x, free) else {
                state.visible = false
                state.pendingActions = []
                state.routine = nil
                return pose(state, .idle, delay: nil)
            }
            state.x = nearest
            state.motion = nil
            state.intent = Intent(pose: .idle, mirror: state.facing > 0)
            here = free.first { isFree(nearest, [$0]) }
        }
        guard var here else { return state }
        state.visible = true

        // Work owns the standing pose and consumes commands.
        if signals.work != .idle {
            state.pendingActions = []
            state.routine = nil
            return switch signals.work {
            case .working: pose(state, .run, delay: nil)
            case .waiting: pose(state, .waiting, delay: nil, bubble: .yourTurn)
            case .failed, .idle: pose(state, .failed, delay: nil, bubble: .failed)
            }
        }

        if fresh, let commands {
            state.pendingActions = commands.actions
            state.routine = nil
            state.motion = nil
        } else if state.pendingActions.isEmpty, signals.idleMs >= state.tuning.sleepAfterMs {
            state.routine = nil
            return pose(state, .sleep, delay: nil)
        }

        if let motion = state.motion {
            if !isFree(motion.toX, [here]) {
                state.motion = nil
                state.routine = nil
                state.intent = Intent(pose: .idle, mirror: state.facing > 0)
            } else if state.now >= motion.startedAt + motion.durationMs {
                state.facing = motion.toX == motion.fromX ? state.facing : (motion.toX > motion.fromX ? 1 : -1)
                state.x = motion.toX
                state.motion = nil
                state.intent = Intent(pose: .idle, mirror: state.facing > 0)
                here = free.first { isFree(state.x, [$0]) } ?? here
            }
        }

        if !fresh, let wakeAt = state.wakeAt, state.now < wakeAt { return state }

        if let next = state.pendingActions.first {
            state.pendingActions.removeFirst()
            return command(state, next, world: world, here: here)
        }

        if state.routine == nil, let routine = routine(state.profile, canHop: false, rng: rng) {
            state.routine = RoutineProgress(routine: routine, step: 0, originX: state.x)
        }

        while let progress = state.routine {
            var next = state
            next.routine?.step += 1
            guard progress.step < progress.routine.steps.count else {
                state.routine = nil
                break
            }
            switch progress.routine.steps[progress.step] {
            case let .pose(value, ms):
                return pose(next, value, delay: ms)
            case .hop:
                state = next
            case let .walk(to):
                let near = abs(state.x - here.left) <= abs(here.right - state.x) ? here.left : here.right
                let desired = switch to {
                case .back: progress.originX
                case .end: near
                case .far: near == here.left ? here.right : here.left
                }
                return travel(next, to: max(here.left, min(here.right, desired)))
            }
        }

        // `chooseMove(canHop: false)`: rest, or a stroll.
        if rng() >= state.profile.restChance, here.right - here.left > 4 {
            return travel(state, to: strollTarget(here, from: state.x, stroll: state.tuning.stroll, rng: rng))
        }
        return pose(state, gesture(state.profile, rng: rng) ?? .idle, delay: dwellMs(state.profile.dwell, rng: rng))
    }
}
