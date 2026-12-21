import Foundation

/// Pure tiering, TTL, push-hydration deferral, and generation-fencing policy
/// for startup and foreground domain reads (`REQ-MOBILE-10X-LEANDOWN-01` Slice 4).
///
/// - **Tier 0 (Immediate critical path on sign-in / foreground):**
///   `agentRoster`, `apps` (required to classify Home roster and chat rows cleanly;
///   no automatic N-app workspace prefetch).
/// - **Tier 1 (Deferred ~1.5 s after launch/foreground, TTL-gated e.g. 60 s,
///   deferred while a push-tap navigation is hydrating up to a bounded cap so
///   Tier 1 is never permanently starved):**
///   `officialAccounts`, `assistantLifecycle`, `chatMemory`, `modelBootstrapWarm`.
/// - **Tier 2 (Strictly lazy on-demand when the user navigates to Store,
///   Wallet/Billing/Top-Up, Look gallery, or an App workspace, or explicitly
///   refreshes — TTL-gated so repeated tab switches do not spam HTTP):**
///   `storeCatalog`, `wallet`, `lookGallery`, `appWorkspaces`.
public struct DomainReadScheduler: Sendable, Equatable {
    public enum Tier: Int, Hashable, Sendable, CaseIterable {
        case immediate = 0
        case deferred = 1
        case lazy = 2
    }

    public enum Pipeline: String, Hashable, Sendable, CaseIterable {
        // Tier 0 — Immediate critical path
        case agentRoster
        case apps

        // Tier 1 — Deferred background, TTL-gated
        case officialAccounts
        case assistantLifecycle
        case chatMemory
        case modelBootstrapWarm

        // Tier 2 — Strictly lazy on-demand, TTL-gated
        case storeCatalog
        case wallet
        case lookGallery
        case appWorkspaces

        public var tier: Tier {
            switch self {
            case .agentRoster, .apps:
                return .immediate
            case .officialAccounts, .assistantLifecycle, .chatMemory, .modelBootstrapWarm:
                return .deferred
            case .storeCatalog, .wallet, .lookGallery, .appWorkspaces:
                return .lazy
            }
        }

        public static let tier0: Set<Pipeline> = [.agentRoster, .apps]
        public static let tier1: Set<Pipeline> = [
            .officialAccounts, .assistantLifecycle, .chatMemory, .modelBootstrapWarm
        ]
        public static let tier2: Set<Pipeline> = [
            .storeCatalog, .wallet, .lookGallery, .appWorkspaces
        ]
    }

    public struct Policy: Sendable, Equatable {
        /// Deferral before firing Tier 1 background reads after launch or foreground return.
        public var tier1Delay: Duration
        /// Freshness TTL for Tier 1 background pipelines.
        public var tier1TTL: Duration
        /// Freshness TTL for Tier 2 lazy pipelines.
        public var tier2TTL: Duration
        /// Re-evaluation interval while push-tap hydration is active.
        public var pushDeferralPollInterval: Duration
        /// Maximum total delay before Tier 1 runs even if push hydration stays active,
        /// guaranteeing Tier 1 is never permanently starved.
        public var pushDeferralCap: Duration
        /// Bounded hydration window after a push tap (`prepareForPushRoomIntent(fromTap: true)`)
        /// to let the target chat attach and render before Tier 1 starts.
        public var pushHydrationWindow: Duration

        public init(
            tier1Delay: Duration = .milliseconds(1500),
            tier1TTL: Duration = .seconds(60),
            tier2TTL: Duration = .seconds(60),
            pushDeferralPollInterval: Duration = .milliseconds(400),
            pushDeferralCap: Duration = .seconds(6),
            pushHydrationWindow: Duration = .seconds(6)
        ) {
            self.tier1Delay = max(.zero, tier1Delay)
            self.tier1TTL = max(.zero, tier1TTL)
            self.tier2TTL = max(.zero, tier2TTL)
            self.pushDeferralPollInterval = max(.milliseconds(50), pushDeferralPollInterval)
            self.pushDeferralCap = max(self.tier1Delay, pushDeferralCap)
            self.pushHydrationWindow = max(.zero, pushHydrationWindow)
        }

        public static let `default` = Policy()

        public func ttl(for pipeline: Pipeline) -> Duration {
            switch pipeline.tier {
            case .immediate:
                return .zero
            case .deferred:
                return tier1TTL
            case .lazy:
                return tier2TTL
            }
        }
    }

    /// Account + session generation fence guarding every scheduled and in-flight read.
    public struct Fence: Equatable, Sendable {
        public let accountGeneration: UInt64
        public let sessionEpoch: UInt64

        public init(accountGeneration: UInt64, sessionEpoch: UInt64) {
            self.accountGeneration = accountGeneration
            self.sessionEpoch = sessionEpoch
        }
    }

    public enum DeferralReason: Equatable, Sendable {
        case initialDelay
        case pushHydration
    }

    public enum Tier1Decision: Equatable, Sendable {
        case skipAllFresh
        case deferFor(Duration, reason: DeferralReason)
        case runNow(Set<Pipeline>, fence: Fence)
    }

    public let policy: Policy
    public private(set) var fence: Fence
    private var lastCompletedAt: [Pipeline: ContinuousClock.Instant] = [:]
    private var inFlight: Set<Pipeline> = []
    private var tier1AnchorAt: ContinuousClock.Instant?
    private var pushRoomID: String?
    private var pushHydrationDeadline: ContinuousClock.Instant?

    public init(policy: Policy = .default,
                fence: Fence = Fence(accountGeneration: 0, sessionEpoch: 0)) {
        self.policy = policy
        self.fence = fence
    }

    /// Each cancellation retires its own generation. A late completion must
    /// never release a replacement flight, even on a rapid background bounce.
    public mutating func cancelPendingWork() {
        fence = Fence(accountGeneration: fence.accountGeneration, sessionEpoch: fence.sessionEpoch &+ 1)
        inFlight.removeAll()
        tier1AnchorAt = nil
        pushRoomID = nil
        pushHydrationDeadline = nil
    }

    public mutating func reset() {
        self = Self(policy: policy, fence: Fence(accountGeneration: fence.accountGeneration &+ 1,
                                                sessionEpoch: 0))
    }

    public func isCurrent(_ candidate: Fence) -> Bool {
        candidate == fence
    }

    public func isFresh(_ pipeline: Pipeline, at now: ContinuousClock.Instant) -> Bool {
        guard let completedAt = lastCompletedAt[pipeline] else { return false }
        let ttl = policy.ttl(for: pipeline)
        guard ttl > .zero else { return false }
        let elapsed = completedAt.duration(to: now)
        return elapsed >= .zero && elapsed < ttl
    }

    // MARK: - Push-Tap Hydration Priority

    public mutating func beginPushHydration(roomID: String, at now: ContinuousClock.Instant) {
        pushRoomID = roomID
        pushHydrationDeadline = now.advanced(by: policy.pushHydrationWindow)
    }

    public mutating func endPushHydration(roomID: String) {
        guard roomID == pushRoomID else { return }
        pushRoomID = nil
        pushHydrationDeadline = nil
    }

    public func isPushHydrationActive(pendingDeepLink: Bool,
                                      at now: ContinuousClock.Instant) -> Bool {
        if pendingDeepLink { return true }
        guard let deadline = pushHydrationDeadline else { return false }
        return now < deadline
    }

    // MARK: - Tier 0 / Tier 1 / Tier 2 Scheduling

    /// Evaluates whether Tier 1 should skip (all fresh/in-flight), defer (initial
    /// launch/foreground delay or active push-tap hydration, capped by `pushDeferralCap`),
    /// or run immediately.
    public mutating func evaluateTier1(pendingDeepLink: Bool,
                                       at now: ContinuousClock.Instant) -> Tier1Decision {
        let stale = Pipeline.tier1.filter { !inFlight.contains($0) && !isFresh($0, at: now) }
        guard !stale.isEmpty else {
            tier1AnchorAt = nil
            return .skipAllFresh
        }

        let anchor = tier1AnchorAt ?? now
        tier1AnchorAt = anchor
        let elapsed = anchor.duration(to: now)
        if elapsed < policy.tier1Delay {
            return .deferFor(policy.tier1Delay - elapsed, reason: .initialDelay)
        }
        if isPushHydrationActive(pendingDeepLink: pendingDeepLink, at: now) {
            let capDeadline = anchor.advanced(by: policy.pushDeferralCap)
            let remainingCap = now.duration(to: capDeadline)
            if remainingCap > .zero {
                let wait = min(policy.pushDeferralPollInterval, remainingCap)
                return .deferFor(wait, reason: .pushHydration)
            }
        }

        tier1AnchorAt = nil
        inFlight.formUnion(stale)
        return .runNow(stale, fence: fence)
    }

    /// Force bypasses the TTL, but still joins a concurrent request.
    public mutating func beginLazy(_ pipeline: Pipeline, at now: ContinuousClock.Instant,
                                   force: Bool = false) -> Bool {
        guard pipeline.tier == .lazy, !inFlight.contains(pipeline),
              force || !isFresh(pipeline, at: now) else { return false }
        inFlight.insert(pipeline)
        return true
    }

    /// Records completion of a pipeline under its captured `fence`.
    /// Stale fences are ignored. Failed runs clear `inFlight` without recording
    /// a freshness timestamp so the next trigger or navigation retries cleanly.
    public mutating func complete(_ pipeline: Pipeline,
                                  succeeded: Bool,
                                  fence candidate: Fence,
                                  at now: ContinuousClock.Instant) {
        guard candidate == fence else { return }
        inFlight.remove(pipeline)
        lastCompletedAt[pipeline] = succeeded ? now : nil
    }

    /// A purchase supersedes the displayed balance, not the owner of a lazy flight.
    public mutating func recordExternalSuccess(_ pipeline: Pipeline, at now: ContinuousClock.Instant) {
        lastCompletedAt[pipeline] = now
    }

    /// Invalidates freshness for specific pipelines (e.g. wallet after purchase,
    /// model bootstrap on consent change).
    public mutating func invalidate(_ pipelines: Set<Pipeline>) {
        for pipeline in pipelines {
            lastCompletedAt.removeValue(forKey: pipeline)
        }
    }
}
