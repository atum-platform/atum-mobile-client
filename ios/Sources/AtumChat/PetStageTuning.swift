import Foundation

/// Desktop's engine numbers as the design export carries them
/// (`pet-engine.json`, wave 4s, read from `shared/pet-engine/{behaviour,lane,
/// decide,profile}.ts` exports by the producer). The phone ports the engine's
/// logic (`PetStageEngine`) and reads every tuning number from here, so a
/// desktop retune is a repin, not a code change.
public struct PetStageTuning: Equatable, Sendable {
    public enum Locomotion: String, Sendable, CaseIterable { case walk, hop, float, fly }

    public struct Stroll: Equatable, Sendable {
        /// A stroll covers at least this share of the line, or `minPoints` (`behaviour.ts:92`).
        public var minFraction: Double
        public var minPoints: Double
        /// Chance she leans toward the roomier side.
        public var towardRoom: Double

        public init(minFraction: Double, minPoints: Double, towardRoom: Double) {
            self.minFraction = minFraction
            self.minPoints = minPoints
            self.towardRoom = towardRoom
        }
    }

    /// `roamSize` (`lane.ts:72`) and the walk pace (`lane.ts:201`).
    public struct Roam: Equatable, Sendable {
        public var defaultHeight: Double
        public var maxHeight: Double
        public var referenceHeight: Double
        public var sizeExponent: Double
        /// Body widths per sprite loop.
        public var stridePerLoop: Double
    }

    /// `stageSize` (`profile.ts:58`): the chat stage is the `window` surface.
    public struct Stage: Equatable, Sendable {
        public var windowMaxHeight: Double
        public var referenceOpaqueRatio: Double
    }

    public var profiles: [Locomotion: PetStageEngine.Profile]
    public var stroll: Stroll
    public var roam: Roam
    public var stage: Stage
    public var sleepAfterMs: Double
    /// The binding's scale when the account has none (`MATRIX_PET_DEFAULT_SCALE`),
    /// and the draw scale for a sprite without one (`PET_DRAW_SCALE_DEFAULT`).
    public var defaultScale: Double
    public var drawDefaultScale: Double
    public var aliases: [PetStageEngine.Pose: [String]]
    public var fallbacks: [PetStageEngine.Pose: PetStageEngine.Pose]

    public func profile(_ locomotion: Locomotion?) -> PetStageEngine.Profile {
        profiles[locomotion ?? .walk] ?? profiles[.walk]!
    }

    public enum TuningError: Error, Equatable { case invalid(String) }

    public static func decode(_ data: Data) throws -> Self {
        try JSONDecoder().decode(Wire.self, from: data).tuning()
    }
}

// MARK: Wire

private struct Wire: Decodable {
    struct Dwell: Decodable { let minMs, meanMs, maxMs: Double }
    struct Weight: Decodable { let pose: String, weight: Double }
    struct Step: Decodable { let kind: String, to: String?, pose: String?, ms: Double? }
    struct Routine: Decodable { let name: String, steps: [Step] }
    struct Profile: Decodable {
        let restChance, hopChance, gestureChance, routineChance, speedPxPerSecond: Double
        let dwell: Dwell
        let gestureWeights: [Weight]
        let routines: [Routine]
    }
    struct Stroll: Decodable { let minFraction, minPx, towardRoom: Double }
    struct Roam: Decodable { let defaultHeightPx, maxHeightPx, referencePx, sizeExponent, stridePerLoop: Double }
    struct MaxHeight: Decodable { let window: Double }
    struct Stage: Decodable { let maxHeight: MaxHeight, referenceOpaqueRatio: Double }
    struct Scale: Decodable { let `default`: Double, drawDefault: Double }
    struct Poses: Decodable { let aliases: [String: [String]], fallbacks: [String: String] }

    let schemaVersion: Int
    let profiles: [String: Profile]
    let stroll: Stroll
    let roam: Roam
    let stage: Stage
    let sleepAfterMs: Double
    let scale: Scale
    let poses: Poses

    typealias Pose = PetStageEngine.Pose

    private func pose(_ name: String?) throws -> Pose {
        guard let name, let value = Pose(rawValue: name) else { throw PetStageTuning.TuningError.invalid("pose") }
        return value
    }

    private func profile(_ wire: Profile) throws -> PetStageEngine.Profile {
        let routines = try wire.routines.map { routine in
            PetStageEngine.Routine(name: routine.name, steps: try routine.steps.map { step in
                switch step.kind {
                case "hop": return .hop
                case "pose":
                    guard let ms = step.ms, ms > 0 else { throw PetStageTuning.TuningError.invalid("step") }
                    return .pose(try pose(step.pose), ms: ms)
                case "walk":
                    guard let to = step.to.flatMap(PetStageEngine.Step.WalkTo.init(rawValue:)) else {
                        throw PetStageTuning.TuningError.invalid("walk")
                    }
                    return .walk(to)
                default: throw PetStageTuning.TuningError.invalid("step")
                }
            })
        }
        let dwell = PetStageEngine.Dwell(meanMs: wire.dwell.meanMs, minMs: wire.dwell.minMs, maxMs: wire.dwell.maxMs)
        guard dwell.minMs > 0, dwell.minMs <= dwell.maxMs, dwell.meanMs > 0, wire.speedPxPerSecond > 0 else {
            throw PetStageTuning.TuningError.invalid("profile")
        }
        return PetStageEngine.Profile(
            restChance: wire.restChance, hopChance: wire.hopChance, dwell: dwell,
            gestureChance: wire.gestureChance,
            gestureWeights: try wire.gestureWeights.map { (try pose($0.pose), $0.weight) },
            routineChance: wire.routineChance, routines: routines,
            speedPointsPerSecond: wire.speedPxPerSecond)
    }

    func tuning() throws -> PetStageTuning {
        guard schemaVersion == 1 else { throw PetStageTuning.TuningError.invalid("schema") }
        var profiles = [PetStageTuning.Locomotion: PetStageEngine.Profile]()
        for (name, value) in self.profiles {
            guard let locomotion = PetStageTuning.Locomotion(rawValue: name) else { continue }
            profiles[locomotion] = try profile(value)
        }
        guard profiles[.walk] != nil, sleepAfterMs > 0, roam.stridePerLoop > 0, roam.referencePx > 0,
              stage.maxHeight.window > 0 else {
            throw PetStageTuning.TuningError.invalid("tuning")
        }
        var aliases = [Pose: [String]]()
        for (name, rows) in poses.aliases { aliases[try pose(name)] = rows }
        var fallbacks = [Pose: Pose]()
        for (name, standIn) in poses.fallbacks { fallbacks[try pose(name)] = try pose(standIn) }
        return PetStageTuning(
            profiles: profiles,
            stroll: .init(minFraction: stroll.minFraction, minPoints: stroll.minPx, towardRoom: stroll.towardRoom),
            roam: .init(defaultHeight: roam.defaultHeightPx, maxHeight: roam.maxHeightPx,
                        referenceHeight: roam.referencePx, sizeExponent: roam.sizeExponent,
                        stridePerLoop: roam.stridePerLoop),
            stage: .init(windowMaxHeight: stage.maxHeight.window, referenceOpaqueRatio: stage.referenceOpaqueRatio),
            sleepAfterMs: sleepAfterMs, defaultScale: scale.default, drawDefaultScale: scale.drawDefault,
            aliases: aliases, fallbacks: fallbacks)
    }
}
