import Foundation

/// Minimal near-top backwards pagination trigger & backoff policy for `UICollectionView`.
public struct PaginationPolicy: Equatable, Sendable {
    public static let pageSize: UInt16 = 20
    public static let triggerScreens: Double = 2
    public static let throttleSeconds: TimeInterval = 0.1
    public static let cachedOpenSettleSeconds: TimeInterval = 0.35
    public static let failureRetrySeconds: [TimeInterval] = [1, 4, 15]

    public enum Decision: Equatable, Hashable, Sendable {
        case none
        case request
        case retry(at: TimeInterval)
    }

    public private(set) var status: PaginationState = .idle(hitTimelineStart: false)
    private var requestInFlight = false
    private var lastRequestAt: TimeInterval?
    private var distanceFromTop: Double?
    private var viewportHeight: Double = 0
    private var initialPlacementUntil: TimeInterval?
    private var failures = 0
    private var notBefore: TimeInterval?
    private var suspended = false

    public init() {}

    public var hitTimelineStart: Bool { status == .idle(hitTimelineStart: true) }
    public var showsLoadingRow: Bool { requestInFlight || status == .paginating }

    public mutating func deferForInitialPlacement(now: TimeInterval) {
        initialPlacementUntil = now + Self.cachedOpenSettleSeconds
    }

    public mutating func statusChanged(_ newStatus: PaginationState, now: TimeInterval) -> Decision {
        status = newStatus
        return decide(now: now)
    }

    public mutating func geometry(distanceFromTop: Double, viewportHeight: Double, userScrolling: Bool = false,
                                  now: TimeInterval) -> Decision {
        if userScrolling { initialPlacementUntil = nil }
        var changed = false
        if distanceFromTop.isFinite, distanceFromTop != self.distanceFromTop {
            self.distanceFromTop = distanceFromTop
            changed = true
        }
        if viewportHeight.isFinite, viewportHeight != self.viewportHeight {
            self.viewportHeight = viewportHeight
            changed = true
        }
        if changed, suspended { clearFailures() }
        return decide(now: now)
    }

    public mutating func resume(now: TimeInterval) -> Decision {
        clearFailures()
        return decide(now: now)
    }

    public mutating func decide(now: TimeInterval) -> Decision {
        guard !requestInFlight, status != .paginating, !hitTimelineStart, !suspended,
              viewportHeight > 0, let distanceFromTop,
              distanceFromTop <= Self.triggerScreens * viewportHeight else { return .none }
        var earliest = initialPlacementUntil ?? -.infinity
        if let lastRequestAt { earliest = lastRequestAt + Self.throttleSeconds }
        if let notBefore { earliest = max(earliest, notBefore) }
        if now < earliest { return .retry(at: earliest) }
        requestInFlight = true
        lastRequestAt = now
        return .request
    }

    public mutating func requestFinished(hitTimelineStart: Bool, now: TimeInterval) -> Decision {
        requestInFlight = false
        clearFailures()
        if hitTimelineStart { status = .idle(hitTimelineStart: true) }
        return decide(now: now)
    }

    public mutating func requestFailed(now: TimeInterval) -> Decision {
        requestInFlight = false
        failures += 1
        guard failures <= Self.failureRetrySeconds.count else {
            notBefore = nil
            suspended = true
            return .none
        }
        notBefore = now + Self.failureRetrySeconds[failures - 1]
        return decide(now: now)
    }

    private mutating func clearFailures() {
        failures = 0
        notBefore = nil
        suspended = false
    }
}
