import AtumChat
import Foundation

/// The owner's saved Mac order for assistants on their AI plan
/// (`work_relay_priority_read` / `work_relay_priority_set`). A preference,
/// never a grant: the platform still decides which Macs may answer.
///
/// `deviceOrder == []` is Automatic, and only a verified answer can say so.
public struct WorkRelayPriority: Equatable, Sendable, Decodable {
    public static let maximumDevices = 16

    /// 0: the owner never saved an order. A cleared order keeps its revision.
    public let revision: Int64
    public let deviceOrder: [NativeID]

    public var isAutomatic: Bool { deviceOrder.isEmpty }

    public init(revision: Int64, deviceOrder: [NativeID]) throws {
        guard (0...NativeAPI.maximumInteger).contains(revision), Self.isValid(deviceOrder),
              revision > 0 || deviceOrder.isEmpty else { throw ContractViolation.invalidValue }
        self.revision = revision
        self.deviceOrder = deviceOrder
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.openFields()
        try fields.closed(["revision", "deviceOrder"])
        try self.init(revision: fields.integer("revision"), deviceOrder: fields.value("deviceOrder"))
    }

    /// 0 to 16 different Macs. `NativeID` already holds only canonical UUIDs.
    static func isValid(_ order: [NativeID]) -> Bool {
        order.count <= maximumDevices && Set(order).count == order.count
    }
}

public enum WorkRelayPriorityWriteResult: Equatable, Sendable {
    case saved(WorkRelayPriority)
    /// Another device saved first. Nothing was written; read the latest order.
    case conflict
}

/// Why the priority could not be read or written. No case is an order: a
/// failure is never Automatic.
public enum WorkRelayPriorityFailure: Error, Equatable, Sendable {
    /// 400: the platform refused the request itself. Nothing was written.
    case invalid
    /// 401 after the one refresh.
    case unauthenticated
    /// 403: not available for this account.
    case denied
    /// 503, no connection, or an answer outside the contract. After a write
    /// it is not known whether the order was saved.
    case unavailable
    case cancelled

    init(status: Int) {
        switch status {
        case 400: self = .invalid
        case 401: self = .unauthenticated
        case 403: self = .denied
        default: self = .unavailable
        }
    }
}

struct WorkRelayPriorityReadRequest: Encodable {
    let operation = "work_relay_priority_read"
}

struct WorkRelayPrioritySetRequest: Encodable {
    let operation = "work_relay_priority_set"
    let expectedRevision: Int64
    let deviceOrder: [NativeID]
}

/// One of the owner's own active Macs, from the account's device registry.
public struct WorkMac: Equatable, Hashable, Sendable, Identifiable {
    public let id: NativeID
    /// The Mac's own name, cleaned; nil when it has no readable one.
    public let name: String?

    public init(id: NativeID, name: String?) {
        self.id = id
        self.name = MacDisplayName.sanitized(name)
    }
}

/// The Macs in a device-registry list. Phones and revoked Macs are left out;
/// a row this build cannot read is skipped, but a list with no readable row
/// at all is a failed read, never "no Macs".
struct WorkMacDirectory: Decodable {
    private struct Row: Decodable {
        let deviceServiceId: NativeID
        let displayName: String?
        /// Absent from an older server's list, which holds only Macs.
        let platform: String?
        let state: String?
    }

    let macs: [WorkMac]

    init(from decoder: Decoder) throws {
        let rows = try decoder.openFields().value("deviceServices", as: LossyDecodableArray<Row>.self)
        guard rows.sourceCount == 0 || !rows.elements.isEmpty else { throw ContractViolation.invalidValue }
        var seen: Set<NativeID> = []
        macs = rows.elements
            .filter { ($0.platform ?? "macos") == "macos" && ($0.state ?? "active") == "active" }
            .filter { seen.insert($0.deviceServiceId).inserted }
            .map { WorkMac(id: $0.deviceServiceId, name: $0.displayName) }
    }
}

struct WorkFloorReadRequest: Encodable {
    let operation = "work_floor_read"
    let deviceServiceId: NativeID
}

/// The one positive statement that a Mac is company-only.
struct WorkFloorCompanyFact: Decodable {
    let deviceServiceId: NativeID
    let companyHost: Bool

    init(from decoder: Decoder) throws {
        let fields = try decoder.openFields()
        deviceServiceId = try fields.value("deviceServiceId")
        companyHost = try fields.value("companyHost")
    }
}

/// The single Mac an assistant is pinned to, when it is.
struct WorkSelectionPinSnapshot: Decodable {
    static let deviceHeader = "x-atum-work-selection-device"

    private struct Selection: Decodable { let deviceServiceId: NativeID? }

    let deviceServiceID: NativeID?

    init(from decoder: Decoder) throws {
        let selection: Selection? = try decoder.openFields().nullable("selection")
        deviceServiceID = selection?.deviceServiceId
    }
}

/// What the priority store needs from the platform. `NativeDomainClient` is
/// the only shipping implementation.
@MainActor public protocol WorkRelayPriorityAPI: AnyObject, Sendable {
    func workRelayPriority(isCurrent: @escaping NativeDispatchGate) async throws -> WorkRelayPriority
    func setWorkRelayPriority(_ order: [NativeID], expectedRevision: Int64,
                              isCurrent: @escaping NativeDispatchGate) async throws -> WorkRelayPriorityWriteResult
    func workMacs(isCurrent: @escaping NativeDispatchGate) async throws -> [WorkMac]
    /// Each Mac's reported state; a Mac with none is missing.
    func workMacLiveness(isCurrent: @escaping NativeDispatchGate) async throws -> [NativeID: WorkMobileSyncLivenessState]
    func workMacIsCompanyOnly(_ id: NativeID, isCurrent: @escaping NativeDispatchGate) async throws -> Bool
    func workSelectionPin(agentPrincipal: NativeID, isCurrent: @escaping NativeDispatchGate) async throws -> NativeID?
}

extension NativeDomainClient: WorkRelayPriorityAPI {
    public func workMacLiveness(
        isCurrent: @escaping NativeDispatchGate = { true }
    ) async throws -> [NativeID: WorkMobileSyncLivenessState] {
        let hosts = try await fetchWorkMobileSyncHosts(dispatchGate: isCurrent).hosts
        return hosts.reduce(into: [:]) { states, host in
            if let id = try? NativeID(host.deviceServiceId) { states[id] = host.livenessState }
        }
    }
}
