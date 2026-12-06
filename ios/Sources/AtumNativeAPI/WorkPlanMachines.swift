import Foundation

/// Server-owned `0606` Mac heartbeat liveness state (`WORK_LIVENESS_STATES`).
public enum WorkLivenessState: String, Codable, Equatable, Hashable, Sendable {
    case online
    case degraded
    case sleeping
    case offline

    /// Whether a Mac in this state can currently answer a relayed Work turn.
    /// `online` (≤ 90 s heartbeat) and `degraded` (90–300 s) remain reachable;
    /// `sleeping` and `offline` cannot answer.
    public var isReachable: Bool {
        switch self {
        case .online, .degraded: true
        case .sleeping, .offline: false
        }
    }
}

/// Server-owned provenance of `WorkLivenessState` (`WORK_LIVENESS_SOURCES`).
public enum WorkLivenessSource: String, Codable, Equatable, Hashable, Sendable {
    case heartbeat
    case legacyFact = "legacy_fact"
}

/// Frozen `0606` heartbeat and legacy-fact freshness windows (`work-liveness-bootstrap.ts`).
public enum WorkHeartbeatThresholds {
    public static let intervalSeconds: TimeInterval = 30
    public static let onlineWindowSeconds: TimeInterval = 90
    public static let degradedWindowSeconds: TimeInterval = 300
    public static let legacyFactOnlineWindowSeconds: TimeInterval = 5_400
    public static let maxRttMs: Int64 = 600_000
}

/// Owner-visible facts for one plan reporting from a Mac. A missing model
/// list means the Mac reported the plan without restricting its model list.
public struct WorkPlanMachine: Equatable, Sendable {
    public let id: NativeID
    public let plan: AccountPlan
    public let name: String?
    public let online: Bool
    public let models: Set<String>?
    /// Server-owned `0606` liveness state when reported by the platform; `nil` for legacy facts.
    public let liveness: WorkLivenessState?
    public let livenessSource: WorkLivenessSource?
    public let lastHeartbeatAt: Int64?
    public let avgRttMs: Int64?

    public init(id: NativeID, plan: AccountPlan, name: String?, online: Bool, models: Set<String>?,
                liveness: WorkLivenessState? = nil,
                livenessSource: WorkLivenessSource? = nil,
                lastHeartbeatAt: Int64? = nil,
                avgRttMs: Int64? = nil) {
        self.id = id
        self.plan = plan
        self.name = name
        self.online = online
        self.models = models
        self.liveness = liveness
        self.livenessSource = livenessSource
        self.lastHeartbeatAt = lastHeartbeatAt
        self.avgRttMs = avgRttMs
    }
}

struct WorkPlanMachinesReadRequest: Encodable {
    let operation = "work_subscription_read"
    let provider: String
}

/// The subset of the Work subscription read needed to match desktop's relay
/// projection and its Settings "in use" line. The remaining consent fields
/// (named assistants, scheduled use) never leave the wire.
struct WorkPlanMachinesSnapshot: Decodable {
    struct Consent: Decodable {
        let provider: AccountPlan
        let state: WorkAccountConsentRecord.State
        let devices: Set<NativeID>
    }

    struct Fact: Decodable {
        enum Status: String, Decodable { case connected, disconnected, stale }
        struct Model: Decodable { let id: String }

        let deviceServiceId: NativeID
        let provider: AccountPlan
        let status: Status
        let observedAt: Int64?
        let displayName: String?
        let models: [Model]?
        let liveness: WorkLivenessState?
        let livenessSource: WorkLivenessSource?
        let lastHeartbeatAt: Int64?
        let avgRttMs: Int64?
    }

    let consent: Consent
    let facts: [Fact]

    /// Desktop `usePlansInUse`: the owner's account consent for this plan is on.
    func consentOn(for plan: AccountPlan) throws -> Bool {
        guard consent.provider == plan, facts.allSatisfy({ $0.provider == plan }) else {
            throw NativeDomainClientFailure.invalidResponse
        }
        return consent.state == .on
    }

    func machines(for plan: AccountPlan, now: Date) throws -> [WorkPlanMachine] {
        guard consent.provider == plan, consent.devices.count <= 32, facts.count <= 64,
              facts.allSatisfy({ $0.provider == plan }),
              Set(facts.map(\.deviceServiceId)).count == facts.count else {
            throw NativeDomainClientFailure.invalidResponse
        }
        let restrictDevices = consent.state == .on && !consent.devices.isEmpty
        return try facts
            .filter { !restrictDevices || consent.devices.contains($0.deviceServiceId) }
            .map { fact in
                let resolved = try Self.resolveLiveness(
                    status: fact.status,
                    observedAt: fact.observedAt,
                    liveness: fact.liveness,
                    livenessSource: fact.livenessSource,
                    lastHeartbeatAt: fact.lastHeartbeatAt,
                    avgRttMs: fact.avgRttMs,
                    now: now
                )
                return WorkPlanMachine(
                    id: fact.deviceServiceId,
                    plan: plan,
                    name: fact.displayName,
                    online: resolved.online,
                    models: fact.models.map { Set($0.map(\.id)) },
                    liveness: resolved.liveness,
                    livenessSource: fact.livenessSource,
                    lastHeartbeatAt: fact.lastHeartbeatAt,
                    avgRttMs: fact.avgRttMs
                )
            }
    }

    /// Validates `0606` heartbeat invariants and resolves `(online, liveness)`.
    /// Honors server-owned `liveness` directly when present; falls back cleanly to
    /// the 90-minute (`5,400 s`) `observedAt` window only for legacy facts without
    /// heartbeat telemetry.
    static func resolveLiveness(
        status: Fact.Status,
        observedAt: Int64?,
        liveness: WorkLivenessState?,
        livenessSource: WorkLivenessSource?,
        lastHeartbeatAt: Int64?,
        avgRttMs: Int64?,
        now: Date
    ) throws -> (online: Bool, liveness: WorkLivenessState?) {
        let safeRange = Int64(0)...NativeAPI.maximumInteger
        if let observedAt, !safeRange.contains(observedAt) {
            throw NativeDomainClientFailure.invalidResponse
        }
        if let lastHeartbeatAt, !safeRange.contains(lastHeartbeatAt) {
            throw NativeDomainClientFailure.invalidResponse
        }
        if let avgRttMs, !(0...WorkHeartbeatThresholds.maxRttMs).contains(avgRttMs) {
            throw NativeDomainClientFailure.invalidResponse
        }
        if let source = livenessSource {
            switch source {
            case .heartbeat:
                guard lastHeartbeatAt != nil else { throw NativeDomainClientFailure.invalidResponse }
            case .legacyFact:
                guard lastHeartbeatAt == nil, avgRttMs == nil else {
                    throw NativeDomainClientFailure.invalidResponse
                }
            }
        }
        // Honor server-owned `0606` liveness directly when present.
        if let serverLiveness = liveness {
            return (serverLiveness.isReachable, serverLiveness)
        }
        // Defensive fallback if `lastHeartbeatAt` is present without an explicit `liveness` field.
        if let heartbeatAt = lastHeartbeatAt {
            guard status == .connected else { return (false, .offline) }
            let ageSeconds = now.timeIntervalSince1970 - (Double(heartbeatAt) / 1_000.0)
            if ageSeconds <= WorkHeartbeatThresholds.onlineWindowSeconds {
                return (true, .online)
            }
            if ageSeconds <= WorkHeartbeatThresholds.degradedWindowSeconds {
                return (true, .degraded)
            }
            return (false, .offline)
        }
        // Legacy fact without heartbeat fields: 90-minute (5,400 s) observedAt window.
        let freshAfter = now.addingTimeInterval(-WorkHeartbeatThresholds.legacyFactOnlineWindowSeconds)
            .timeIntervalSince1970 * 1_000
        let fresh = observedAt.map { Double($0) >= freshAfter } ?? true
        return (status == .connected && fresh, nil)
    }
}

/// Settings › Connections › AI plans' Stop using (desktop `revokePlanConsent`,
/// gate 4b-2): the owner's account consent for one plan, revoked on every Mac.
struct WorkPlanConsentRevokeRequest: Encodable {
    let operation = "work_consent_revoke"
    let provider: String
}

/// The `work.consent.record` reply to a revoke. Only an `off` record for the
/// plan that was named counts as revoked.
struct WorkPlanConsentRecord: Decodable {
    let provider: AccountPlan
    let state: WorkAccountConsentRecord.State
}
