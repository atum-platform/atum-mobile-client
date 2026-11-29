import Foundation

/// The identity of one model in a native Work plan.
public struct WorkModelSelection: Hashable, Sendable, Codable {
    public let plan: AccountPlan
    public let model: String
    public let effort: ManagedModelEffort?

    public init?(plan: AccountPlan, model: String, effort: ManagedModelEffort? = nil) {
        // The Shell Work relay schema bounds the JavaScript string length.
        guard (1...200).contains(model.utf16.count), effort?.isDestinationWriteEffort != false else { return nil }
        self.plan = plan
        self.model = model
        self.effort = effort
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.effort == rhs.effort && lhs.matchesModel(rhs)
    }

    public func matchesModel(_ other: Self) -> Bool {
        // The platform compares opaque model identifiers literally.
        plan == other.plan && model.utf8.elementsEqual(other.model.utf8)
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(plan)
        for byte in model.utf8 { hasher.combine(byte) }
        hasher.combine(effort)
    }

    private enum CodingKeys: String, CodingKey { case provider, plan, model, effort }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        guard try fields.decode(String.self, forKey: .provider) == "atum-work",
              let plan = AccountPlan(rawValue: try fields.decode(String.self, forKey: .plan)),
              let selection = Self(plan: plan, model: try fields.decode(String.self, forKey: .model),
                                   effort: try fields.decodeIfPresent(ManagedModelEffort.self, forKey: .effort))
        else { throw ContractViolation.invalidValue }
        self = selection
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode("atum-work", forKey: .provider)
        try fields.encode(plan.rawValue, forKey: .plan)
        try fields.encode(model, forKey: .model)
        try fields.encodeIfPresent(effort, forKey: .effort)
    }
}

/// Readback of the revision used by work_selection_set, including when the
/// selection was cleared or the assistant has never had a selection.
public struct WorkModelSelectionSnapshot: Equatable, Sendable, Decodable {
    static let effortHeader = "x-atum-work-selection-effort"
    public let revision: Int64
    public let selection: WorkModelSelection?
    public let efforts: [ManagedModelEffort]

    public init(revision: Int64, selection: WorkModelSelection?, efforts: [ManagedModelEffort] = []) {
        self.revision = revision
        self.selection = selection
        self.efforts = efforts
    }

    public func permitsCloudEffortWrite(at managedRevision: Int64) -> Bool {
        // Revision zero has no row to lock. The two server writers use
        // different advisory locks, and the managed insert can upsert over Work.
        selection == nil && revision > 0 && revision == managedRevision
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Field.self)
        revision = try fields.integer("revision")
        selection = try fields.nullable("selection")
        let advertised = (try fields.decodeIfPresent([String].self, forKey: Field("efforts"))) ?? []
        efforts = [.low, .medium, .high].filter { advertised.contains($0.rawValue) }
    }
}

public enum WorkModelSelectionWriteResult: Equatable, Sendable {
    case saved(WorkModelSelectionSnapshot)
    case conflict
}

struct WorkModelSelectionReadRequest: Encodable {
    let operation = "work_selection_read"
    let agentPrincipal: NativeID
}

struct WorkModelSelectionWriteRequest: Encodable {
    let operation = "work_selection_set"
    let agentPrincipal: NativeID
    let expectedRevision: Int64
    let selection: WorkModelSelection
}

struct WorkModelSelectionWriteReply: Decodable {
    let snapshot: WorkModelSelectionSnapshot

    init(from decoder: Decoder) throws {
        let revision = try decoder.container(keyedBy: Field.self).integer("revision", minimum: 1)
        snapshot = .init(revision: revision, selection: try WorkModelSelection(from: decoder))
    }
}
