import Foundation

/// The three typing dots' wave, as desktop animates them (`styles.css`
/// `@keyframes atum-typing-dot`, `.atum-typing-dot`): a 1.2 s ease-in-out
/// loop, each dot 160 ms behind the one before it. A dot rests (opacity
/// 0.34, scale 0.92) for most of the cycle and peaks at 30 % (opacity 0.95,
/// 2 pt up, full size). Reduce Motion holds every dot still at 0.68.
///
/// Pure values only; the app's `TypingDots` view draws them.
public enum TypingDotsMotion {
    public struct Frame: Equatable, Sendable {
        public let opacity: Double
        /// Points; negative is up.
        public let offsetY: Double
        public let scale: Double

        public static let resting = Frame(opacity: 0.34, offsetY: 0, scale: 0.92)
        public static let peak = Frame(opacity: 0.95, offsetY: -2, scale: 1)
        /// `prefers-reduced-motion`: no animation and no transform.
        public static let reducedMotion = Frame(opacity: 0.68, offsetY: 0, scale: 1)
    }

    public static let period: TimeInterval = 1.2
    public static let stagger: TimeInterval = 0.16
    public static let dotCount = 3

    /// The dot at `index` (0, 1, 2) at `time` seconds on any steady clock.
    public static func frame(index: Int, at time: TimeInterval) -> Frame {
        let local = time - Double(index) * stagger
        let fraction = local.truncatingRemainder(dividingBy: period) / period
        let cycle = fraction < 0 ? fraction + 1 : fraction
        let rise: Double
        switch cycle {
        case ..<0.3: rise = easeInOut(cycle / 0.3)
        case ..<0.6: rise = easeInOut(1 - (cycle - 0.3) / 0.3)
        default: rise = 0
        }
        return interpolate(rise)
    }

    static func interpolate(_ rise: Double) -> Frame {
        let from = Frame.resting, to = Frame.peak
        return Frame(opacity: from.opacity + (to.opacity - from.opacity) * rise,
                     offsetY: from.offsetY + (to.offsetY - from.offsetY) * rise,
                     scale: from.scale + (to.scale - from.scale) * rise)
    }

    /// A symmetric cubic ease-in-out, close to CSS `ease-in-out`.
    static func easeInOut(_ value: Double) -> Double {
        let x = min(max(value, 0), 1)
        return x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
    }
}
