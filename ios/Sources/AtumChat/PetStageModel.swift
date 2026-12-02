import Foundation

/// The host half of desktop's `MatrixPetStage` (`apps/desktop/src/matrix/pet/stage.tsx:191-443`)
/// and its resting place (`pet/rest.ts`), without the DOM: where she lands,
/// how a changed width settles her, and one beat at a time through
/// `PetStageEngine.decide`. The view owns the clock, the timer and drawing.
public struct PetStageModel: Equatable, Sendable {
    public typealias Engine = PetStageEngine

    /// Desktop's default landing: 18 % of the free width in from the leading edge (`rest.ts:110`).
    public static let landingFraction = 0.18

    public let petWidth: Double
    public let stateRows: [String]
    public let tuning: PetStageTuning
    public let locomotion: PetStageTuning.Locomotion?
    /// The sheet's loop (`pet-sprites.json` `loopMs`), which sets a walker's pace.
    public let loopMs: Double
    public let roaming: Bool
    public private(set) var state: Engine.State?

    public init(petWidth: Double, stateRows: [String], tuning: PetStageTuning,
                locomotion: PetStageTuning.Locomotion? = .walk, loopMs: Double = 1_100, roaming: Bool = true) {
        self.petWidth = max(1, petWidth)
        self.stateRows = stateRows
        self.tuning = tuning
        self.locomotion = locomotion
        self.loopMs = loopMs
        self.roaming = roaming
    }

    /// Desktop's stage profile (`stage.tsx:180-189`): the locomotion's
    /// personality, docked when roaming is off, and a walker's pace from its
    /// own width and loop (`roamSpeed`) instead of the profile's fixed speed.
    public var profile: Engine.Profile {
        var profile = tuning.profile(locomotion)
        if !roaming { profile = profile.docked }
        if (locomotion ?? .walk) == .walk {
            profile.speedPointsPerSecond = Engine.speed(width: petWidth, loopMs: loopMs,
                                                        stride: tuning.roam.stridePerLoop)
        }
        return profile
    }

    /// One walk line across the stage, keeping her whole body `inset` in from both edges.
    public static func world(width: Double, petWidth: Double, inset: Double = 0) -> Engine.World {
        let left = max(0, inset)
        let right = width - max(0, inset) - petWidth
        return Engine.World(width: max(0, width), free: right >= left ? [Engine.Span(left: left, right: right)] : [])
    }

    public static func defaultLanding(_ world: Engine.World, petWidth: Double) -> Double {
        let preferred = max(0, (world.width - petWidth) * landingFraction)
        return Engine.nearestFree(preferred, world.free) ?? preferred
    }

    /// Where she rests as a share of the free line, so a rotation or a
    /// narrower window puts her back at the same place along it. Desktop
    /// keeps stage pixels (`rest.ts:42`); a phone's width changes with every turn.
    public static func restFraction(_ x: Double, world: Engine.World) -> Double? {
        guard let span = world.free.first else { return nil }
        let width = span.right - span.left
        guard width > 0 else { return 0 }
        return min(1, max(0, (x - span.left) / width))
    }

    public static func x(restFraction: Double, world: Engine.World) -> Double? {
        guard let span = world.free.first, restFraction.isFinite else { return nil }
        return span.left + (span.right - span.left) * min(1, max(0, restFraction))
    }

    /// Where she stands now: a walk's current point, or her resting spot.
    public func position(at now: Double) -> Double? {
        state.map { Engine.position($0, at: now).x }
    }

    /// Where a remount should put her back (`rest.ts:55`): a walk's current point.
    public func restingFraction(at now: Double, world: Engine.World) -> Double? {
        guard let state, state.visible, let x = position(at: now) else { return nil }
        return Self.restFraction(x, world: world)
    }

    /// One beat (`stage.tsx:317`). The first beat lands her at `restored`
    /// or the default landing; a standing pet is settled onto the current
    /// line first; a walking one is carried to where she is now.
    @discardableResult
    public mutating func beat(now: Double, world: Engine.World, signals: Engine.Signals,
                              commands: Engine.Commands? = nil, restored: Double? = nil,
                              rng: Engine.Rng) -> Engine.State {
        let profile = self.profile
        var current: Engine.State
        if let state {
            current = state
            current.profile = profile
            if current.motion != nil {
                current.x = Engine.position(current, at: now).x
            } else if let settled = Engine.nearestFree(current.x, world.free), settled != current.x {
                current.x = settled
                current.routine = nil
                current.intent = Engine.Intent(pose: .idle, mirror: current.facing > 0)
            }
        } else {
            let x = restored.flatMap { Self.x(restFraction: $0, world: world) }
                ?? Self.defaultLanding(world, petWidth: petWidth)
            current = Engine.State(now: now, x: x, tuning: tuning, profile: profile, stateRows: stateRows)
        }
        current.now = now
        let next = Engine.decide(current, world: world, signals: signals, commands: commands, rng: rng)
        state = next
        return next
    }

    /// Desktop's pointer-up after a carry (`stage.tsx:547-602`, `rest.ts:75`):
    /// she lands on the floor nearest `x` (her only surface on the phone),
    /// stands idle facing the way she was carried, and the next beat comes
    /// a second later. Out of sight when the line has no room. Nil before
    /// the first beat placed her.
    public static let settleMs = 1_000.0

    @discardableResult
    public mutating func land(at x: Double, now: Double, world: Engine.World, facingRight: Bool) -> Engine.State? {
        guard var current = state else { return nil }
        current.now = now
        current.x = Engine.nearestFree(x, world.free) ?? x
        current.visible = !world.free.isEmpty
        current.facing = facingRight ? 1 : -1
        current.motion = nil
        current.routine = nil
        current.intent = Engine.Intent(pose: .idle, mirror: facingRight)
        current.wakeAt = now + Self.settleMs
        state = current
        return current
    }

    /// When the host should beat next: at the end of a walk or a dwell, or
    /// never (asleep, still, away) until something changes.
    public var nextBeat: Double? {
        guard let state else { return nil }
        if let motion = state.motion { return motion.startedAt + motion.durationMs }
        return state.wakeAt
    }
}
