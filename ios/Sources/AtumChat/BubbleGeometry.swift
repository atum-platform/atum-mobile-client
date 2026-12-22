import Foundation

/// Bubble width geometry on plain numbers so it is tested without a screen.
/// A bubble hugs its content up to `maxWidth` (leaving `farSideGap` from the
/// screen's far edge, capped at `widest` on wide displays, and narrowed on the
/// near side by any group face gutter).
public enum BubbleGeometry {
    /// Gap between the widest bubble's far edge and the screen's edge (48 pt).
    public static let farSideGap: Double = 48
    /// Desktop's 36rem cap: binds in landscape and on iPad.
    public static let widest: Double = 576
    /// Never narrower than the 96 pt minimum image box.
    public static let minimumMaxWidth: Double = 96

    /// Widest bubble in a row `row` points wide with side `margin` and near-side `gutter`.
    public static func maxWidth(row: Double, gutter: Double = 0, margin: Double = 16) -> Double {
        let far = max(0, farSideGap - margin)
        let width = min(widest, row - gutter - far).rounded(.down)
        return max(minimumMaxWidth, width)
    }
}
