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
            pushHydrationWindow: Duration = .seconds(3)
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

    public enum Trigger: Equatable, Sendable {
        case launch
        case foregroundReturn
        case authRecovery
        case explicitRefresh
    }

    public struct Tier0Plan: Equatable, Sendable {
        public let pipelines: Set<Pipeline>
        public let shouldScheduleTier1: Bool
        public let fence: Fence

        public init(pipelines: Set<Pipeline>, shouldScheduleTier1: Bool, fence: Fence) {
            self.pipelines = pipelines
            self.shouldScheduleTier1 = shouldScheduleTier1
            self.fence = fence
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

    public struct LazyPlan: Equatable, Sendable {
        public let pipelines: Set<Pipeline>
        public let fence: Fence

        public init(pipelines: Set<Pipeline>, fence: Fence) {
            self.pipelines = pipelines
            self.fence = fence
        }
    }

    public let policy: Policy
    public private(set) var fence: Fence
    private var lastCompletedAt: [Pipeline: ContinuousClock.Instant] = [:]
    private var inFlight: Set<Pipeline> = []
    private var tier1AnchorAt: ContinuousClock.Instant?
    private var pushHydrationDeadline: ContinuousClock.Instant?
    private var pushTapActive = false

    public init(policy: Policy = .default,
                fence: Fence = Fence(accountGeneration: 0, sessionEpoch: 0)) {
        self.policy = policy
        self.fence = fence
    }

    /// Activates a fence for the current account/session.
    /// - A change in `accountGeneration` (account switch, sign-in after sign-out)
    ///   wipes all freshness timestamps, in-flight state, and push-hydration state.
    /// - A change in `sessionEpoch` alone (same account after runtime renewal)
    ///   clears in-flight markers and resets any pending Tier 1 timer anchor while
    ///   preserving still-fresh TTLs so renewals do not trigger a redundant herd.
    public mutating func activate(fence next: Fence) {
        if next.accountGeneration != fence.accountGeneration {
            reset(nextFence: next)
            return
        }
        guard next.sessionEpoch != fence.sessionEpoch else { return }
        fence = next
        inFlight.removeAll()
        tier1AnchorAt = nil
    }

    /// Resets all scheduled state, TTLs, and push-hydration markers (sign-out,
    /// account switch, account deletion, or forced session recovery).
    public mutating func reset(nextFence: Fence? = nil) {
        lastCompletedAt.removeAll()
        inFlight.removeAll()
        tier1AnchorAt = nil
        pushHydrationDeadline = nil
        pushTapActive = false
        if let nextFence {
            fence = nextFence
        } else {
            fence = Fence(accountGeneration: fence.accountGeneration &+ 1, sessionEpoch: 0)
        }
    }

    /// Cancels pending deferral anchor and in-flight tracking without clearing
    /// fresh TTL timestamps (e.g. when entering background).
    public mutating func cancelPendingWork() {
        inFlight.removeAll()
        tier1AnchorAt = nil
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

    public func stalePipelines(in candidates: Set<Pipeline>,
                               at now: ContinuousClock.Instant,
                               force: Bool = false) -> Set<Pipeline> {
        candidates.filter { pipeline in
            guard !inFlight.contains(pipeline) else { return false }
            return force || !isFresh(pipeline, at: now)
        }
    }

    // MARK: - Push-Tap Hydration Priority

    public mutating func beginPushHydration(at now: ContinuousClock.Instant) {
        pushTapActive = true
        let deadline = now.advanced(by: policy.pushHydrationWindow)
        if let existing = pushHydrationDeadline {
            pushHydrationDeadline = max(existing, deadline)
        } else {
            pushHydrationDeadline = deadline
        }
    }

    public mutating func endPushHydration() {
        pushTapActive = false
        pushHydrationDeadline = nil
    }

    public func isPushHydrationActive(pendingDeepLink: Bool,
                                      at now: ContinuousClock.Instant) -> Bool {
        if pendingDeepLink { return true }
        guard pushTapActive, let deadline = pushHydrationDeadline else { return false }
        return now < deadline
    }

    // MARK: - Tier 0 / Tier 1 / Tier 2 Scheduling

    /// Plans the immediate Tier 0 critical path (`agentRoster` + `apps`) and
    /// determines whether a deferred Tier 1 task should be scheduled.
    /// Never schedules Tier 2 pipelines on launch or foreground return.
    public mutating func planTier0(trigger: Trigger,
                                   at now: ContinuousClock.Instant) -> Tier0Plan {
        let forceTier1 = trigger == .explicitRefresh
        let staleTier1 = stalePipelines(in: Pipeline.tier1, at: now, force: forceTier1)
        let shouldScheduleTier1 = !staleTier1.isEmpty
        if shouldScheduleTier1, tier1AnchorAt == nil {
            tier1AnchorAt = now
        }
        return Tier0Plan(
            pipelines: Pipeline.tier0,
            shouldScheduleTier1: shouldScheduleTier1,
            fence: fence
        )
    }

    /// Evaluates whether Tier 1 should skip (all fresh/in-flight), defer (initial
    /// launch/foreground delay or active push-tap hydration, capped by `pushDeferralCap`),
    /// or run immediately.
    public mutating func evaluateTier1(pendingDeepLink: Bool,
                                       at now: ContinuousClock.Instant,
                                       force: Bool = false) -> Tier1Decision {
        let stale = stalePipelines(in: Pipeline.tier1, at: now, force: force)
        guard !stale.isEmpty else {
            tier1AnchorAt = nil
            return .skipAllFresh
        }

        let anchor: ContinuousClock.Instant
        if let existing = tier1AnchorAt {
            anchor = existing
        } else {
            anchor = now
            tier1AnchorAt = now
        }

        if !force {
            let elapsed = anchor.duration(to: now)
            if elapsed < policy.tier1Delay {
                return .deferFor(policy.tier1Delay - elapsed, reason: .initialDelay)
            }
        }

        if !force, isPushHydrationActive(pendingDeepLink: pendingDeepLink, at: now) {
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

    /// Plans a lazy Tier 2 on-demand fetch. Returns `nil` when every requested
    /// pipeline is already fresh within its TTL or currently in flight (unless `force` is true).
    public mutating func beginLazy(_ requested: Set<Pipeline>,
                                   at now: ContinuousClock.Instant,
                                   force: Bool = false) -> LazyPlan? {
        let lazyOnly = requested.filter { $0.tier == .lazy }
        let toRun = stalePipelines(in: lazyOnly, at: now, force: force)
        guard !toRun.isEmpty else { return nil }
        inFlight.formUnion(toRun)
        return LazyPlan(pipelines: toRun, fence: fence)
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
        if succeeded {
            lastCompletedAt[pipeline] = now
        }
    }

    /// Marks an externally refreshed pipeline (e.g. Apple IAP wallet refresh) as fresh
    /// under the active fence so an immediate tab switch avoids redundant HTTP work.
    public mutating func recordExternalSuccess(_ pipeline: Pipeline,
                                               at now: ContinuousClock.Instant) {
        inFlight.remove(pipeline)
        lastCompletedAt[pipeline] = now
    }

    /// Releases in-flight markers when a task is cancelled before completion.
    public mutating func abandonInFlight(_ pipelines: Set<Pipeline>,
                                         fence candidate: Fence) {
        guard candidate == fence else { return }
        inFlight.subtract(pipelines)
    }

    /// Invalidates freshness for specific pipelines (e.g. wallet after purchase,
    /// model bootstrap on consent change).
    public mutating func invalidate(_ pipelines: Set<Pipeline>) {
        for pipeline in pipelines {
            lastCompletedAt.removeValue(forKey: pipeline)
        }
    }

    /// Invalidates all cached freshness timestamps while keeping the active fence.
    public mutating func invalidateAll() {
        lastCompletedAt.removeAll()
        tier1AnchorAt = nil
    }
}
