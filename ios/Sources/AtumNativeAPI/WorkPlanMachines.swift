import Foundation

/// Owner-visible facts for one plan reporting from a Mac. A missing model
/// list means the Mac reported the plan without restricting its model list.
public struct WorkPlanMachine: Equatable, Sendable {
    public let id: NativeID
    public let plan: AccountPlan
    public let name: String?
    public let online: Bool
    public let models: Set<String>?

    public init(id: NativeID, plan: AccountPlan, name: String?, online: Bool, models: Set<String>?) {
        self.id = id
        self.plan = plan
        self.name = name
        self.online = online
        self.models = models
    }
}

struct WorkPlanMachinesReadRequest: Encodable {
    let operation = "work_subscription_read"
    let provider: String
}

/// The subset of the Work subscription read needed to match desktop's relay
/// projection. The remaining fields describe owner consent and never leave the wire.
struct WorkPlanMachinesSnapshot: Decodable {
    struct Consent: Decodable {
        enum State: String, Decodable { case on, off }
        let provider: AccountPlan
        let state: State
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
    }

    let consent: Consent
    let facts: [Fact]

    func machines(for plan: AccountPlan, now: Date) throws -> [WorkPlanMachine] {
        guard consent.provider == plan, consent.devices.count <= 32, facts.count <= 64,
              facts.allSatisfy({ $0.provider == plan }),
              Set(facts.map(\.deviceServiceId)).count == facts.count else {
            throw NativeDomainClientFailure.invalidResponse
        }
        let restrictDevices = consent.state == .on && !consent.devices.isEmpty
        // Work sends a fact hourly. Desktop allows a 90-minute window.
        let freshAfter = now.addingTimeInterval(-90 * 60).timeIntervalSince1970 * 1_000
        return facts.filter { !restrictDevices || consent.devices.contains($0.deviceServiceId) }.map { fact in
            let fresh = fact.observedAt.map { Double($0) >= freshAfter } ?? true
            return WorkPlanMachine(id: fact.deviceServiceId, plan: plan, name: fact.displayName,
                                   online: fact.status == .connected && fresh,
                                   models: fact.models.map { Set($0.map(\.id)) })
        }
    }
}
