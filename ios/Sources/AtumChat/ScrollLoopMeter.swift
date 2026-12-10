/// Counts the transcript's own scroll callbacks in one-second windows and
/// reports a window whose rate looks like a layout feedback loop rather than
/// scrolling (v1.0.14 watchdog diagnosis,
/// `docs/session-log/2026-12-10-v1014-scroll-update-loop.md`).
///
/// A person's drag or fling yields at most one scroll-geometry callback per
/// display frame (120 a second on ProMotion), and the view's own automatic
/// scroll commands (follow, hold, retry, deferred bottom) are rare. Twice the
/// frame rate of geometry callbacks, or one automatic command per frame at
/// 60 Hz, sustained for a whole second, means the scroll view is re-laying
/// itself out from its own callbacks. Pure value: the clock is passed in, so
/// tests drive it without waiting.
public struct ScrollLoopMeter: Equatable, Sendable {
    public enum Event: Equatable, Sendable {
        /// `onScrollGeometryChange` fired.
        case geometry
        /// A geometry callback whose content height changed.
        case contentChange
        /// A row's top moved in the content (`onGeometryChange` on a row).
        case rowMove
        /// The view wrote an automatic scroll command to its position.
        case scrollCommand
    }

    public struct Counts: Equatable, Sendable {
        public var geometry = 0
        public var contentChange = 0
        public var rowMove = 0
        public var scrollCommand = 0

        public init() {}

        mutating func add(_ event: Event) {
            switch event {
            case .geometry: geometry += 1
            case .contentChange: contentChange += 1
            case .rowMove: rowMove += 1
            case .scrollCommand: scrollCommand += 1
            }
        }
    }

    /// One closed window that crossed a threshold.
    public struct Report: Equatable, Sendable {
        public let counts: Counts
        /// The window's length in seconds (at least `window`).
        public let seconds: Double
        /// Consecutive windows, this one included, that crossed a threshold.
        public let streak: Int
    }

    public static let window: Double = 1
    /// Geometry callbacks in one window: two per frame at 120 Hz.
    public static let geometryThreshold = 240
    /// Automatic scroll commands in one window: one per frame at 60 Hz.
    public static let scrollCommandThreshold = 60

    private var start: Double?
    private var counts = Counts()
    private var streak = 0

    public init() {}

    /// Records one event at `now` (monotonic seconds). Returns the previous
    /// window's report when this event closes a window that crossed a
    /// threshold, so a caller logs at most once a second.
    public mutating func record(_ event: Event, at now: Double) -> Report? {
        guard now.isFinite else { return nil }
        var report: Report?
        if let start, now - start >= Self.window {
            report = close(seconds: now - start)
            self.start = now
        } else if start == nil {
            start = now
        }
        counts.add(event)
        return report
    }

    private mutating func close(seconds: Double) -> Report? {
        let closed = counts
        counts = Counts()
        // Rates, not counts: a window that spans an idle gap closes late and
        // its events are spread over all of it, which also ends a streak.
        let crossed = Double(closed.geometry) / seconds >= Double(Self.geometryThreshold) / Self.window
            || Double(closed.scrollCommand) / seconds >= Double(Self.scrollCommandThreshold) / Self.window
        guard crossed else {
            streak = 0
            return nil
        }
        streak += 1
        return Report(counts: closed, seconds: seconds, streak: streak)
    }
}
