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

/// `atum.work-route/1.5`: the Mac that serves a plan's Work turns. Absent on
/// the wire means Automatic (the platform's ranked, online-first choice).
public enum WorkMacChoice: Hashable, Sendable {
    case automatic
    case mac(NativeID)

    public var deviceServiceID: NativeID? {
        if case let .mac(id) = self { id } else { nil }
    }

    init(_ deviceServiceID: NativeID?) {
        self = deviceServiceID.map(Self.mac) ?? .automatic
    }
}

/// Readback of the revision used by work_selection_set, including when the
/// selection was cleared or the assistant has never had a selection.
public struct WorkModelSelectionSnapshot: Equatable, Sendable, Decodable {
    static let effortHeader = "x-atum-work-selection-effort"
    /// `atum.work-route/1.5`: this client reads and writes `deviceServiceId`
    /// on the selection and reads `machines` on the plan eligibility read.
    static let deviceHeader = "x-atum-work-selection-device"
    public let revision: Int64
    public let selection: WorkModelSelection?
    public let efforts: [ManagedModelEffort]
    /// The Mac the owner named for this selection; nil is Automatic (also
    /// what an older Shell that strips the field reports).
    public let deviceServiceID: NativeID?

    public var mac: WorkMacChoice { .init(deviceServiceID) }

    public init(revision: Int64, selection: WorkModelSelection?, efforts: [ManagedModelEffort] = [],
                deviceServiceID: NativeID? = nil) {
        self.revision = revision
        self.selection = selection
        self.efforts = efforts
        self.deviceServiceID = selection == nil ? nil : deviceServiceID
    }

    public func permitsCloudEffortWrite(at managedRevision: Int64) -> Bool {
        // Revision zero has no row to lock. The two server writers use
        // different advisory locks, and the managed insert can upsert over Work.
        selection == nil && revision > 0 && revision == managedRevision
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Field.self)
        revision = try fields.integer("revision")
        let stored = try fields.nullable("selection", as: StoredWorkSelection.self)
        selection = stored?.selection
        deviceServiceID = stored?.deviceServiceID
        let advertised = (try fields.decodeIfPresent([String].self, forKey: Field("efforts"))) ?? []
        efforts = [.low, .medium, .high].filter { advertised.contains($0.rawValue) }
    }
}

/// A stored selection object: the model identity plus the optional Mac
/// (`atum.work-route/1.5` `deviceServiceId`, absent for Automatic).
struct StoredWorkSelection: Decodable {
    let selection: WorkModelSelection
    let deviceServiceID: NativeID?

    init(from decoder: Decoder) throws {
        selection = try WorkModelSelection(from: decoder)
        // JSON null is never stored; a client treats anything but a UUID as malformed.
        deviceServiceID = try decoder.container(keyedBy: Field.self).optional("deviceServiceId", as: NativeID.self)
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

/// `work_selection_set`. `mac` nil omits `deviceServiceId`, which keeps the
/// stored Mac (a model or effort pick never changes it); `.automatic` sends
/// JSON null and `.mac` that Mac's id (`atum.work-route/1.5`).
struct WorkModelSelectionWriteRequest: Encodable {
    let operation = "work_selection_set"
    let agentPrincipal: NativeID
    let expectedRevision: Int64
    let selection: WorkModelSelection
    var mac: WorkMacChoice? = nil

    private enum CodingKeys: String, CodingKey { case operation, agentPrincipal, expectedRevision, selection }

    /// The selection object in one container: the model fields as
    /// `WorkModelSelection` writes them, then the Mac.
    private struct Body: Encodable {
        let selection: WorkModelSelection
        let mac: WorkMacChoice?

        private enum Keys: String, CodingKey { case provider, plan, model, effort, deviceServiceId }

        func encode(to encoder: Encoder) throws {
            var fields = encoder.container(keyedBy: Keys.self)
            try fields.encode("atum-work", forKey: .provider)
            try fields.encode(selection.plan.rawValue, forKey: .plan)
            try fields.encode(selection.model, forKey: .model)
            try fields.encodeIfPresent(selection.effort, forKey: .effort)
            switch mac {
            case nil: break
            case .automatic?: try fields.encodeNil(forKey: .deviceServiceId)
            case let .mac(id)?: try fields.encode(id, forKey: .deviceServiceId)
            }
        }
    }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(operation, forKey: .operation)
        try fields.encode(agentPrincipal, forKey: .agentPrincipal)
        try fields.encode(expectedRevision, forKey: .expectedRevision)
        try fields.encode(Body(selection: selection, mac: mac), forKey: .selection)
    }
}

struct WorkModelSelectionWriteReply: Decodable {
    let snapshot: WorkModelSelectionSnapshot

    init(from decoder: Decoder) throws {
        let revision = try decoder.container(keyedBy: Field.self).integer("revision", minimum: 1)
        let stored = try StoredWorkSelection(from: decoder)
        snapshot = .init(revision: revision, selection: stored.selection, deviceServiceID: stored.deviceServiceID)
    }

    /// The reply answers this write: the same model, and the Mac the write
    /// named (a write that kept the Mac accepts whatever the server kept).
    func answers(_ request: WorkModelSelectionWriteRequest) -> Bool {
        guard snapshot.revision >= request.expectedRevision, snapshot.selection == request.selection else { return false }
        guard let mac = request.mac else { return true }
        return snapshot.mac == mac
    }
}
