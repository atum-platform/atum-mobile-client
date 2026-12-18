import Foundation

// P-4b: Team Space › Marketplace, strictly read-only browse of the company
// Store profile `atum.company-store/1` (Platform `spec/company-store/v1`).
//
//   GET /api/matrix/v1/companies/{companyId}/store/catalog   (X-Atum-Company-Store: 1)
//   GET /api/matrix/v1/companies/{companyId}/agents          (X-Atum-Company-Store: 1)
//
// The phone reads only. It never sends a hire, cancel or renewal, never reads
// receipts or inventory, and never draws an offer: offers are validated by the
// shared Store item decoder and then left undrawn. Each top-level object is
// closed; anything unexpected fails the whole read, which hides the page.

public enum CompanyStoreContract {
    public static let headerName = "X-Atum-Company-Store"
    public static let headerValue = "1"
    public static let profile = "atum.company-store/1"
    public static let maximumItems = 1_000
    public static let maximumAgents = 500
    public static let maximumCatalogBodyBytes = 2_097_152
    public static let maximumAgentsBodyBytes = 524_288

    /// Store credential keys plus the company profile's own bearer, refused at every depth.
    static let forbiddenFields: Set<String> = StoreWire.forbiddenFields.union(["humanBearer"])

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try NativeAPI.decode(type, from: data, forbidden: forbiddenFields)
    }

    // This profile requires UTC. Round-trip whole seconds to reject normalized
    // calendar dates, retaining the original fractional precision on the model.
    static func validateUTC(_ timestamp: NativeTimestamp?) throws {
        guard let timestamp else { return }
        let seconds = String(timestamp.rawValue.prefix(19)) + "Z"
        guard timestamp.rawValue.hasSuffix("Z"),
              let date = try? Date(seconds, strategy: .iso8601),
              date.formatted(.iso8601) == seconds else { throw ContractViolation.invalidValue }
    }
}

/// One company Store item: the shared Store item plus the company profile's
/// required `deliverable` and `ownership`, and its accent already parsed.
public struct CompanyStoreCatalogItem: Decodable, Equatable, Identifiable, Sendable {
    public let item: StoreCatalogItem
    public let deliverable: Bool
    public let ownership: StoreOwnership
    /// The item's `#RRGGBB` accent as typed RGB; views never see hex.
    public let accent: CompanyWorkspaceThemeColor

    public var id: String { item.itemID }

    /// Owned and visiting items always show; an available one only when the
    /// company can actually receive it.
    public var isVisible: Bool { ownership.state != .available || deliverable }

    public init(from decoder: Decoder) throws {
        // The public Store validator treats an explicit null install as absent.
        item = try StoreCatalogItem(from: decoder, allowsNullInstall: true)
        if let install = item.install, item.itemID != "skill/" + install.id {
            throw ContractViolation.invariant
        }
        guard let deliverable = item.deliverable, let ownership = item.ownership,
              let accent = CompanyWorkspaceThemeColor(hex: item.accent) else {
            throw ContractViolation.missingField
        }
        try CompanyStoreContract.validateUTC(ownership.until)
        self.deliverable = deliverable
        self.ownership = ownership
        self.accent = accent
    }
}

public struct CompanyStoreViewer: Decodable, Equatable, Sendable {
    public let canAct: Bool

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        try c.closed(["canAct"])
        canAct = try c.value("canAct")
    }
}

/// `GET /companies/{companyId}/store/catalog` answer.
public struct CompanyStoreCatalog: Decodable, Equatable, Sendable {
    public let viewer: CompanyStoreViewer
    public let items: [CompanyStoreCatalogItem]

    /// The cards the page draws: featured first, then `sortOrder`, then item ID.
    public var visibleItems: [CompanyStoreCatalogItem] {
        items.filter(\.isVisible).sorted { lhs, rhs in
            if lhs.item.featured != rhs.item.featured { return lhs.item.featured }
            if lhs.item.sortOrder != rhs.item.sortOrder { return lhs.item.sortOrder < rhs.item.sortOrder }
            return lhs.item.itemID < rhs.item.itemID
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        try c.closed(["profile", "viewer", "items"])
        guard try c.value("profile", as: String.self) == CompanyStoreContract.profile else {
            throw ContractViolation.invalidValue
        }
        viewer = try c.value("viewer")
        items = try c.value("items")
        guard items.count <= CompanyStoreContract.maximumItems else { throw ContractViolation.invalidValue }
        guard Set(items.map(\.item.itemID)).count == items.count else { throw ContractViolation.invariant }
    }

    public static func decode(_ data: Data) throws -> Self {
        try CompanyStoreContract.decode(Self.self, from: data)
    }
}

/// One agent on the company's team.
public struct CompanyStoreAgent: Decodable, Equatable, Identifiable, Sendable {
    public enum State: String, Decodable, Sendable { case preparing, ready, paused, ending }

    public let agentID: NativeID
    public let matrixUserID: String?
    public let name: String
    public let avatar: String?
    public let itemID: String
    public let state: State
    /// Validated, never drawn.
    public let renewAt: NativeTimestamp?

    public var id: NativeID { agentID }

    /// An authenticated Matrix media URI, the only avatar the phone loads.
    public var avatarMatrixURI: String? {
        guard let avatar, avatar.hasPrefix("mxc://") else { return nil }
        return avatar
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        try c.closed(["agentId", "matrixUserId", "name", "avatar", "itemId", "state", "renewAt"])
        agentID = try c.storeID("agentId")
        matrixUserID = try c.nullable("matrixUserId")
        if let matrixUserID { try storeText(matrixUserID, maximum: 255) }
        name = try c.value("name")
        try storeText(name, maximum: 256)
        avatar = try c.nullable("avatar")
        if let avatar { try storeText(avatar, maximum: 2_048) }
        itemID = try c.string("itemId", minimum: 1, maximum: 128)
        try storeText(itemID, maximum: 128)
        state = try c.value("state")
        renewAt = try c.nullableStoreTimestamp("renewAt")
        try CompanyStoreContract.validateUTC(renewAt)
    }
}

/// `GET /companies/{companyId}/agents` answer.
public struct CompanyStoreAgents: Decodable, Equatable, Sendable {
    public let agents: [CompanyStoreAgent]

    public init(agents: [CompanyStoreAgent]) { self.agents = agents }

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        try c.closed(["agents"])
        agents = try c.value("agents")
        guard agents.count <= CompanyStoreContract.maximumAgents else { throw ContractViolation.invalidValue }
        guard Set(agents.map(\.agentID)).count == agents.count else { throw ContractViolation.invariant }
    }

    public static func decode(_ data: Data) throws -> Self {
        try CompanyStoreContract.decode(Self.self, from: data)
    }
}

/// What one company's Marketplace page draws.
public struct CompanyMarketplaceSnapshot: Equatable, Sendable {
    public let visibleItems: [CompanyStoreCatalogItem]
    /// Team agents by name, then ID.
    public let agents: [CompanyStoreAgent]
    /// A later refresh failed in transport; the last good answer stays on screen.
    public internal(set) var refreshFailed = false
    private let titles: [String: StoreLocalizedCopy]

    public init(catalog: CompanyStoreCatalog, agents: [CompanyStoreAgent]) {
        visibleItems = catalog.visibleItems
        self.agents = agents.sorted { lhs, rhs in
            let order = lhs.name.localizedStandardCompare(rhs.name)
            return order == .orderedSame ? lhs.agentID.rawValue < rhs.agentID.rawValue : order == .orderedAscending
        }
        titles = Dictionary(uniqueKeysWithValues: catalog.items.map { ($0.item.itemID, $0.item.title) })
    }

    /// Never a dead page: something to show or nothing at all.
    public var hasContent: Bool { !visibleItems.isEmpty || !agents.isEmpty }

    /// The catalog title of the item an agent came from, if the catalog lists it.
    public func catalogTitle(for agent: CompanyStoreAgent) -> StoreLocalizedCopy? { titles[agent.itemID] }
}

/// Either route answered something other than a usable 200 (403, 404, malformed,
/// foreign). It hides the page; only a transport failure keeps a prior answer.
public struct CompanyMarketplaceRefused: Error, Equatable {}

@MainActor public protocol CompanyMarketplaceAPI: AnyObject {
    func companyStoreCatalog(companyID: NativeID,
                             isCurrent: @escaping NativeDispatchGate) async throws -> CompanyStoreCatalog
    func companyStoreAgents(companyID: NativeID,
                            isCurrent: @escaping NativeDispatchGate) async throws -> CompanyStoreAgents
}

extension NativeDomainClient: CompanyMarketplaceAPI {
    public func companyStoreCatalog(companyID: NativeID,
                                    isCurrent: @escaping NativeDispatchGate) async throws -> CompanyStoreCatalog {
        let result = try await companyStoreHTTP(companyID: companyID, suffix: "store/catalog",
                                                maximumResponseBodyBytes: CompanyStoreContract.maximumCatalogBodyBytes,
                                                isCurrent: isCurrent)
        guard result.status == 200, let catalog = try? CompanyStoreCatalog.decode(result.body) else {
            throw CompanyMarketplaceRefused()
        }
        return catalog
    }

    public func companyStoreAgents(companyID: NativeID,
                                   isCurrent: @escaping NativeDispatchGate) async throws -> CompanyStoreAgents {
        let result = try await companyStoreHTTP(companyID: companyID, suffix: "agents",
                                                maximumResponseBodyBytes: CompanyStoreContract.maximumAgentsBodyBytes,
                                                isCurrent: isCurrent)
        guard result.status == 200, let agents = try? CompanyStoreAgents.decode(result.body) else {
            throw CompanyMarketplaceRefused()
        }
        return agents
    }
}
