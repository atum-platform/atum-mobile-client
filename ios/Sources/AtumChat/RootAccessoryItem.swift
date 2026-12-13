import Foundation

/// One line the root bar's bottom accessory may show (redesign plan RD-4).
///
/// Pure value: a provider builds it from its own state with wording it has
/// already localised, and the shell draws at most one, the most urgent. With
/// nothing to report no provider returns an item and the shell draws no
/// accessory at all (never an empty capsule).
///
/// Another lane adds a provider in its own file (conform to
/// `RootAccessoryProvider`, add a `Route` with `extension
/// RootAccessoryItem.Route { static let … }`); it does not edit this one.
public struct RootAccessoryItem: Identifiable, Equatable, Sendable {
    /// Most urgent first. Ties keep the order the providers were given in.
    public enum Priority: Int, Comparable, Sendable, CaseIterable {
        /// A short-lived report: a delivery, or a result a service reported.
        case report = 0
        /// Saved and waiting on a condition (network, a retry).
        case pending = 1
        /// Work in flight right now.
        case active = 2
        /// Something only the person can resolve.
        case attention = 3

        public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// Where a tap goes. The shell maps each route to a real destination.
    public struct Route: RawRepresentable, Hashable, Sendable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        /// Settings › Voice capture, the Recordings list.
        public static let recordings = Route(rawValue: "recordings")
    }

    /// Stable per kind of message, for identity and the accessibility identifier.
    public let id: String
    public let priority: Priority
    /// The design symbol alias (`LiveDesign.symbol(_:)`), never an SF Symbol name.
    public let glyph: String
    public let title: String
    public let detail: String?
    public let route: Route
    /// A measured fraction in 0...1 for the one transfer being measured right
    /// now; nil when nothing is measured. A non-finite or out-of-range value
    /// is dropped, never clamped into a plausible-looking bar.
    public let fraction: Double?
    /// When the message stops being true enough to show (a brief report);
    /// nil while the provider's state holds.
    public let expiresAt: Date?

    public init(id: String, priority: Priority, glyph: String, title: String, detail: String? = nil,
                route: Route, fraction: Double? = nil, expiresAt: Date? = nil) {
        self.id = id
        self.priority = priority
        self.glyph = glyph
        self.title = title
        self.detail = detail
        self.route = route
        self.fraction = fraction.flatMap { $0.isFinite && (0...1).contains($0) ? $0 : nil }
        self.expiresAt = expiresAt
    }

    /// Whether the item may be drawn at `now`.
    public func isShown(at now: Date) -> Bool {
        expiresAt.map { now < $0 } ?? true
    }

    /// The one item to draw at `now`: the most urgent unexpired item, the
    /// earlier provider on a tie; nil when nobody has anything to say.
    public static func choose(_ items: [RootAccessoryItem?], now: Date) -> RootAccessoryItem? {
        var best: RootAccessoryItem?
        for case let item? in items where item.isShown(at: now) {
            if best.map({ item.priority > $0.priority }) ?? true { best = item }
        }
        return best
    }

    /// The next moment an item in `items` expires after `now`, so the shell
    /// can re-choose then (`TimelineView(.explicit(…))`); nil when none will.
    public static func nextExpiry(_ items: [RootAccessoryItem?], after now: Date) -> Date? {
        items.compactMap { $0?.expiresAt }.filter { $0 > now }.min()
    }
}

/// A source of one accessory line. Providers read observed state on the main
/// actor, so the shell re-chooses whenever that state changes.
@MainActor
public protocol RootAccessoryProvider {
    func accessoryItem(now: Date) -> RootAccessoryItem?
}

/// Measured byte progress for a single upload attempt of a recording
/// (redesign plan A7, RD-4).
///
/// Keyed by `(recordingID, attemptID)` so a fraction from a stale, finished,
/// or mismatched attempt can never be shown for another transfer.
public struct UploadTransferProgress: Equatable, Sendable {
    public let recordingID: UUID
    public let attemptID: UUID
    public let bytesSent: Int64
    public let totalBytes: Int64
    public let isFinished: Bool

    public init(recordingID: UUID, attemptID: UUID, bytesSent: Int64, totalBytes: Int64,
                isFinished: Bool = false) {
        self.recordingID = recordingID
        self.attemptID = attemptID
        self.bytesSent = bytesSent
        self.totalBytes = totalBytes
        self.isFinished = isFinished
    }

    /// Validated progress fraction clamped to `0...1` for a live attempt with
    /// a known positive byte total; `nil` when `totalBytes <= 0`, `bytesSent < 0`,
    /// or the attempt is finished.
    public var fraction: Double? {
        guard !isFinished, totalBytes > 0, bytesSent >= 0 else { return nil }
        let raw = Double(bytesSent) / Double(totalBytes)
        guard raw.isFinite else { return nil }
        return min(max(raw, 0), 1)
    }

    /// Validated fraction only when this progress matches the currently live
    /// `(recordingID, attemptID)` pair; `nil` for any stale, finished, or
    /// mismatched attempt (Decision A7).
    public func fraction(forActiveRecordingID activeRecordingID: UUID?,
                         activeAttemptID: UUID?) -> Double? {
        guard let activeRecordingID, let activeAttemptID,
              recordingID == activeRecordingID, attemptID == activeAttemptID else { return nil }
        return fraction
    }

    /// Returns a finished copy whose `fraction` is `nil`.
    public func finished() -> UploadTransferProgress {
        UploadTransferProgress(recordingID: recordingID, attemptID: attemptID,
                               bytesSent: bytesSent, totalBytes: totalBytes, isFinished: true)
    }
}

/// Tracks the single live upload attempt and its latest validated progress
/// (redesign plan A7, RD-4). Rejects updates for any stale, finished, or
/// mismatched `(recordingID, attemptID)` and clears cleanly on finish/reset.
public struct UploadTransferTracker: Equatable, Sendable {
    public private(set) var activeRecordingID: UUID?
    public private(set) var activeAttemptID: UUID?
    public private(set) var activeAttemptNumber: Int?
    public private(set) var latestProgress: UploadTransferProgress?

    public init() {}

    @discardableResult
    public mutating func begin(recordingID: UUID, attemptNumber: Int, attemptID: UUID = UUID()) -> UUID {
        activeRecordingID = recordingID
        activeAttemptID = attemptID
        activeAttemptNumber = attemptNumber
        latestProgress = nil
        return attemptID
    }

    @discardableResult
    public mutating func record(_ progress: UploadTransferProgress) -> Bool {
        guard progress.fraction(forActiveRecordingID: activeRecordingID, activeAttemptID: activeAttemptID) != nil else {
            return false
        }
        latestProgress = progress
        return true
    }

    public mutating func finish(attemptID: UUID) {
        guard activeAttemptID == attemptID else { return }
        reset()
    }

    public mutating func reset() {
        activeRecordingID = nil
        activeAttemptID = nil
        activeAttemptNumber = nil
        latestProgress = nil
    }

    public var fraction: Double? {
        latestProgress?.fraction(forActiveRecordingID: activeRecordingID, activeAttemptID: activeAttemptID)
    }
}
