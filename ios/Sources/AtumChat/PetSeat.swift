import Foundation

/// Where the chat companion stands, how big the phone draws her, and how a
/// person carries her (PET-SEAT, owner 1 Dec 2026). Pure numbers; the view
/// (`AgentPetStage.swift`) measures and draws.
///
/// Her lane sits directly above the composer in the chat's bottom bar. The
/// floor she stands on is the composer's glass surface (the pill, or the
/// voice-note ledge in its place), which starts below the composer's own top
/// by whatever the composer draws above it (its top padding, the typing line,
/// a refusal, the @ picker). The view measures that drop every layout pass,
/// so the floor follows the composer through a chip row, a new line, the
/// keyboard and a recording.
public enum PetSeat {
    /// The drop from the composer's top to its glass surface, from the two
    /// measured edges in one coordinate space. Never negative: the floor is
    /// never above her lane.
    public static func floorDrop(composerTop: Double, surfaceTop: Double) -> Double {
        guard composerTop.isFinite, surfaceTop.isFinite else { return 0 }
        return max(0, surfaceTop - composerTop)
    }

    /// The floor's y in her lane's coordinates: the lane's bottom (the
    /// composer's top) plus the drop to the glass.
    public static func floorY(laneHeight: Double, floorDrop: Double) -> Double {
        max(0, laneHeight) + max(0, floorDrop)
    }

    /// Where her cell's top goes in the lane so her feet (`footY` below the
    /// cell's top) stand on the floor, raised by `lift` while she is carried.
    public static func cellTop(laneHeight: Double, floorDrop: Double, footY: Double, lift: Double = 0) -> Double {
        floorY(laneHeight: laneHeight, floorDrop: floorDrop) - footY - max(0, lift)
    }
}

/// The phone's size for a desktop sprite sheet. Desktop's default chat pet is
/// its 96 px roam cell (`pet-engine.json` `roam.defaultHeightPx`) in the
/// 620 px chat lane (`agent-pet.tsx:117`, `max-w-[700px] px-10`): 15.5 % of
/// the lane. The same share of a 393 pt iPhone's 361 pt lane is about 56 pt.
/// The pixel art is drawn nearest-neighbour at whole steps only (one device
/// pixel per n sheet pixels, or n device pixels per sheet pixel), so the cell
/// is the whole step nearest that share: 69⅓ pt on a 3x phone (each sheet
/// pixel one device pixel) and 52 pt on a 2x phone (two sheet pixels per
/// device pixel). Desktop's window sizes (96–214 pt) were a third to two
/// thirds of the phone's whole chat column.
public enum PetPhoneSize {
    public static let desktopLaneWidth = 620.0
    public static let phoneLaneWidth = 361.0
    /// The smallest cell that still reads as her, and the most a phone lane gives her.
    public static let cellRange: ClosedRange<Double> = 32...72

    /// The share of the lane desktop's default pet takes, on the phone's lane.
    public static func nominalHeight(tuning: PetStageTuning) -> Double {
        tuning.roam.defaultHeight * phoneLaneWidth / desktopLaneWidth
    }

    /// Device pixels per sheet pixel the phone may draw at: 1/8 … 1/2, 1, 2, 3.
    static let steps: [Double] = (2...8).reversed().map { 1 / Double($0) } + [1, 2, 3]

    /// The cell (points) for a sheet's frame at the binding's `scale`
    /// (desktop's `scale ** 0.4`) on a screen of `displayScale`.
    public static func cell(frameWidth: Int, frameHeight: Int, scale: Double?, displayScale: Double,
                            tuning: PetStageTuning) -> (width: Double, height: Double) {
        let display = displayScale > 0 ? displayScale : 3
        let personal = max(0.1, scale ?? tuning.drawDefaultScale)
        let target = min(cellRange.upperBound, max(cellRange.lowerBound,
                                                   nominalHeight(tuning: tuning) * pow(personal, 0.4)))
        let h = Double(frameHeight), w = Double(frameWidth)
        let candidates = steps.map { h * $0 / display }
        let inRange = candidates.filter { cellRange.contains($0) }
        let pool = inRange.isEmpty ? candidates : inRange
        guard let best = pool.min(by: { abs($0 - target) < abs($1 - target) }), h > 0 else { return (0, 0) }
        return (w * best / h, best)
    }
}

/// Desktop's pick-up (`stage.tsx:481-602`) on a touch screen. A hold on her
/// body picks her up (desktop's pointer-down on the hit box): she takes the
/// `carried` row and follows the finger within the chat column. Letting go
/// within 4 pt of where she was picked up is desktop's click and opens her
/// actions; anywhere else she falls back onto the composer at that point
/// (desktop `settlePet`: the floor is her only surface on the phone) and
/// rests a second before she roams again.
///
/// A drag that starts on her before the hold is recognised is not hers: the
/// hold fails past `holdSlop` and the touch is left alone (TOUCH1).
public struct PetCarry: Equatable, Sendable {
    /// How long a still finger takes to pick her up.
    public static let holdSeconds = 0.3
    /// A finger moving further than this before the hold is a swipe, not a pick-up.
    public static let holdSlop = 10.0
    /// Desktop's click: a release this close to the pick-up point (`stage.tsx:553`).
    public static let clickSlop = 4.0
    /// The fall back to the composer, per point of height, and its limits (seconds).
    public static func fallSeconds(lift: Double) -> Double {
        min(0.35, max(0.12, 0.12 + max(0, lift) / 1_200))
    }

    public enum Drop: Equatable, Sendable {
        /// Released where she was picked up: desktop's click opens her actions.
        case click(x: Double)
        /// Released elsewhere: she lands on the floor at `x`.
        case settle(x: Double)
    }

    public let originX: Double
    /// Her leading edge's free span along the lane (the chat column less its margins).
    public let span: PetStageEngine.Span
    /// How high she may be lifted before her cell reaches the chat's header.
    public let maxLift: Double
    public private(set) var x: Double
    public private(set) var lift: Double = 0
    public private(set) var facingRight: Bool

    public init(x: Double, span: PetStageEngine.Span, maxLift: Double, facingRight: Bool) {
        self.span = span
        self.maxLift = max(0, maxLift)
        originX = Self.clamp(x, span)
        self.x = originX
        self.facingRight = facingRight
    }

    /// The finger's translation since the pick-up (`dx` along the lane's
    /// reading direction, `dy` down the screen).
    public mutating func move(dx: Double, dy: Double) {
        guard dx.isFinite, dy.isFinite else { return }
        let next = Self.clamp(originX + dx, span)
        if next != x { facingRight = next > x }
        x = next
        lift = min(maxLift, max(0, -dy))
    }

    public var drop: Drop {
        hypot(x - originX, lift) < Self.clickSlop ? .click(x: originX) : .settle(x: x)
    }

    /// The highest lift that keeps her cell below `ceiling` (global points),
    /// from the lane's global top and her resting cell top within the lane.
    public static func maxLift(laneTop: Double, restingCellTop: Double, ceiling: Double) -> Double {
        guard laneTop.isFinite, restingCellTop.isFinite, ceiling.isFinite else { return 0 }
        return max(0, laneTop + restingCellTop - ceiling)
    }

    static func clamp(_ x: Double, _ span: PetStageEngine.Span) -> Double {
        guard span.right >= span.left else { return span.left }
        return min(span.right, max(span.left, x.isFinite ? x : span.left))
    }
}
