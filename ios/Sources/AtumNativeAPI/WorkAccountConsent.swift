import AtumChat
import Foundation

/// The owner's account-wide Work consent, including individual plan pauses.
public struct WorkAccountConsentRecord: Decodable, Equatable, Sendable {
    public typealias Plan = ChatSubscriptionFallback.Plan

    public enum State: String, Decodable, Equatable, Sendable {
        case on, off
    }

    public let state: State
    public let alsoWhenScheduled: Bool
    public let revision: Int64
    public let grantedAt: Int64?
    public let revokedAt: Int64?
    public let pausedPlans: [Plan]

    /// A record built in the app (previews, tests, a host's last known
    /// state). The decoder below is the only path that admits wire data.
    public init(state: State, alsoWhenScheduled: Bool, revision: Int64, grantedAt: Int64? = nil,
                revokedAt: Int64? = nil, pausedPlans: [Plan] = []) {
        self.state = state
        self.alsoWhenScheduled = alsoWhenScheduled
        self.revision = revision
        self.grantedAt = grantedAt
        self.revokedAt = revokedAt
        self.pausedPlans = pausedPlans
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Field.self)
        try fields.closed(["state", "alsoWhenScheduled", "revision", "grantedAt", "revokedAt", "pausedPlans"])
        state = try fields.value("state")
        alsoWhenScheduled = try fields.value("alsoWhenScheduled")
        revision = try fields.value("revision")
        grantedAt = try fields.optional("grantedAt")
        revokedAt = try fields.optional("revokedAt")
        let planIDs = try fields.value("pausedPlans", as: [String].self)
        let plans = planIDs.compactMap(Plan.init(workRelayID:))
        let counter = 0...NativeAPI.maximumInteger
        guard counter.contains(revision), grantedAt.map(counter.contains) ?? true,
              revokedAt.map(counter.contains) ?? true,
              planIDs.count <= Plan.allCases.count, plans.count == planIDs.count,
              Set(plans).count == plans.count else {
            throw ContractViolation.invalidValue
        }
        switch state {
        case .off:
            guard !alsoWhenScheduled, plans.isEmpty else { throw ContractViolation.invariant }
        case .on:
            guard grantedAt != nil, revision >= 1, revokedAt == nil else { throw ContractViolation.invariant }
        }
        pausedPlans = plans
    }
}

public extension WorkAccountConsentRecord {
    /// The owner's assistants may use `plan` interactively: consent is on
    /// and the plan is not individually paused.
    func allows(_ plan: Plan) -> Bool { state == .on && !pausedPlans.contains(plan) }

    /// The prompt no longer needs an answer: its plan is allowed, and scheduled
    /// use is on when the prompt is about scheduled use (its scope or a
    /// routine that asked). Anything less keeps the card.
    func satisfies(_ prompt: WorkConsentPrompt) -> Bool {
        guard allows(prompt.plan) else { return false }
        return prompt.scope == .scheduled || prompt.trigger == .routine ? alsoWhenScheduled : true
    }
}

public extension ChatSubscriptionFallback.Plan {
    /// The Work relay 1.6 plan ID used by the account consent endpoint.
    var workRelayID: String {
        switch self {
        case .chatGPT: AccountPlan.codex.rawValue
        case .claude: AccountPlan.claude.rawValue
        case .antigravity: AccountPlan.antigravity.rawValue
        case .openCodeGo: "opencode-go"
        }
    }

    init?(workRelayID: String) {
        guard let plan = Self.allCases.first(where: { $0.workRelayID == workRelayID }) else { return nil }
        self = plan
    }
}

struct WorkAccountConsentReadRequest: Encodable {
    let operation = "work_account_consent_read"
}

struct WorkAccountConsentSetRequest: Encodable {
    let operation = "work_account_consent_set"
    let alsoWhenScheduled: Bool
    let resumePlan: String?
}

struct WorkAccountConsentRevokeRequest: Encodable {
    let operation = "work_account_consent_revoke"
}
