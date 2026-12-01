import Foundation

/// The pet one assistant has, as the platform's `GET /agents/{id}/pet` returns
/// it (desktop `MatrixPetSnapshot`, `apps/desktop/shared/matrix-pet.ts`).
public struct AgentPetSelection: Decodable, Equatable, Sendable {
    public enum Reference: Equatable, Sendable {
        case bundled(slug: String)
        case personal(petID: String)
        /// A catalog or petdex pet, or a kind this build does not know. Desktop
        /// draws no sprite for these, so the row says "Choose".
        case other
    }

    public struct Binding: Decodable, Equatable, Sendable {
        public let ref: Reference?
        public let enabled: Bool
        public let scale: Double

        public init(ref: Reference?, enabled: Bool, scale: Double = 1) {
            self.ref = ref
            self.enabled = enabled
            self.scale = scale
        }

        private enum CodingKeys: String, CodingKey { case ref, enabled, scale }
        private enum RefKeys: String, CodingKey { case kind, slug, pet_id }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            enabled = try container.decode(Bool.self, forKey: .enabled)
            scale = try container.decodeIfPresent(Double.self, forKey: .scale) ?? 1
            guard (0.1...3).contains(scale) else { throw ContractViolation.invalidValue }
            guard container.contains(.ref), try !container.decodeNil(forKey: .ref) else {
                ref = nil
                return
            }
            let value = try container.nestedContainer(keyedBy: RefKeys.self, forKey: .ref)
            switch try value.decode(String.self, forKey: .kind) {
            case "bundled": ref = .bundled(slug: try value.decode(String.self, forKey: .slug))
            case "personal": ref = .personal(petID: try value.decode(String.self, forKey: .pet_id))
            default: ref = .other
            }
        }
    }

    public let agent: String
    public let revision: Int64
    /// Nil when nothing is saved (never chosen, or the chosen pet is no
    /// longer accessible). An explicit "no companion" is a binding.
    public let pet: Binding?
    public let access: AgentPetCatalog.Access?
    public let visitEndsAt: String?
    public let serverTime: String?

    public init(agent: String, revision: Int64, pet: Binding?, access: AgentPetCatalog.Access? = nil,
                visitEndsAt: String? = nil, serverTime: String? = nil) {
        self.agent = agent
        self.revision = revision
        self.pet = pet
        self.access = access
        self.visitEndsAt = visitEndsAt
        self.serverTime = serverTime
    }
}

/// Desktop's pet write (`requestMatrixAgentPet`, `electron/matrix/agent-definition.ts:703`):
/// `PUT /agents/{id}/pet` with `{expected_revision, pet}`. The account keeps
/// the binding, so a pet hidden on one device is hidden on every device.
public struct AgentPetWrite: Encodable, Equatable, Sendable {
    public let expectedRevision: Int64
    public let pet: AgentPetSelection.Binding

    /// Desktop's `MATRIX_PET_DEFAULT_SCALE` (`shared/matrix-pet.ts:17`).
    public static let defaultScale = 1.0

    /// A catalog or petdex ref (`.other`) is one this build cannot write back.
    public init(expectedRevision: Int64, pet: AgentPetSelection.Binding) throws {
        guard expectedRevision >= 0, (0.1...3).contains(pet.scale), pet.ref != .other else {
            throw ContractViolation.invalidValue
        }
        self.expectedRevision = expectedRevision
        self.pet = pet
    }

    private enum CodingKeys: String, CodingKey { case expectedRevision = "expected_revision", pet }
    private enum PetKeys: String, CodingKey { case ref, enabled, scale }
    private enum RefKeys: String, CodingKey { case kind, slug, pet_id }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(expectedRevision, forKey: .expectedRevision)
        var pet = container.nestedContainer(keyedBy: PetKeys.self, forKey: .pet)
        switch self.pet.ref {
        case nil:
            try pet.encodeNil(forKey: .ref)
        case let .bundled(slug)?:
            var ref = pet.nestedContainer(keyedBy: RefKeys.self, forKey: .ref)
            try ref.encode("bundled", forKey: .kind)
            try ref.encode(slug, forKey: .slug)
        case let .personal(petID)?:
            var ref = pet.nestedContainer(keyedBy: RefKeys.self, forKey: .ref)
            try ref.encode("personal", forKey: .kind)
            try ref.encode(petID, forKey: .pet_id)
        case .other?:
            throw ContractViolation.invalidValue
        }
        try pet.encode(self.pet.enabled, forKey: .enabled)
        try pet.encode(self.pet.scale, forKey: .scale)
    }

    /// Desktop's acknowledgement check: the saved binding is the one sent, at
    /// the expected revision or the one after it.
    public func isAcknowledged(by saved: AgentPetSelection, agent: String) -> Bool {
        saved.agent == agent && saved.pet == pet
            && saved.revision >= expectedRevision && saved.revision <= expectedRevision + 1
    }
}

/// The pet shelf and the account's own hatched pets (`GET /agents/{id}/pets`).
public struct AgentPetCatalog: Decodable, Equatable, Sendable {
    public enum Access: String, Decodable, Sendable { case owned, visiting, available }

    public struct Item: Decodable, Equatable, Sendable {
        public let ref: AgentPetSelection.Reference
        public let name: String
        public let access: Access?
        public let visitEndsAt: String?

        public init(ref: AgentPetSelection.Reference, name: String, access: Access?, visitEndsAt: String? = nil) {
            self.ref = ref
            self.name = name
            self.access = access
            self.visitEndsAt = visitEndsAt
        }

        private enum CodingKeys: String, CodingKey { case ref, name, access, visitEndsAt }
        private enum RefKeys: String, CodingKey { case kind, slug, pet_id }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            access = try? container.decode(Access.self, forKey: .access)
            visitEndsAt = try container.decodeIfPresent(String.self, forKey: .visitEndsAt)
            let value = try container.nestedContainer(keyedBy: RefKeys.self, forKey: .ref)
            switch try value.decode(String.self, forKey: .kind) {
            case "bundled": ref = .bundled(slug: try value.decode(String.self, forKey: .slug))
            case "personal": ref = .personal(petID: try value.decode(String.self, forKey: .pet_id))
            default: ref = .other
            }
        }
    }

    public struct PersonalPet: Decodable, Equatable, Sendable {
        public let petID: String
        public let displayName: String
        public let deletedAt: String?
        public let contentSHA256: String?
        public let byteSize: Int?

        public init(petID: String, displayName: String, deletedAt: String? = nil,
                    contentSHA256: String? = nil, byteSize: Int? = nil) {
            self.petID = petID
            self.displayName = displayName
            self.deletedAt = deletedAt
            self.contentSHA256 = contentSHA256
            self.byteSize = byteSize
        }

        private enum CodingKeys: String, CodingKey {
            case petID = "pet_id", displayName = "display_name", deletedAt = "deleted_at"
            case contentSHA256 = "content_sha256", byteSize = "byte_size"
        }
    }

    public let agent: String
    public let items: [Item]
    public let personal: [PersonalPet]
    public let serverTime: String?

    public init(agent: String, items: [Item], personal: [PersonalPet], serverTime: String? = nil) {
        self.agent = agent
        self.items = items
        self.personal = personal
        self.serverTime = serverTime
    }

    var primaryStandIn: Item? {
        items.first { $0.ref == .bundled(slug: "gigi") && ($0.access == .owned || $0.access == .visiting) }
    }

    func activePersonalPet(_ petID: String) -> PersonalPet? {
        personal.first { $0.petID == petID && $0.deletedAt == nil }
    }
}

/// The name the card's Pet row shows, decided the way desktop's
/// `useAgentPetName` + `MatrixPets.read` decide whether a sprite is drawn.
public enum AgentPetName {
    /// Desktop's bundled pets, with the `displayName` of each
    /// `apps/desktop/assets/pets/<slug>/pet.json`. These are proper names, the
    /// same in every language, and desktop reads them from the asset, not the
    /// catalog.
    public static let bundled: [String: String] = [
        "gigi": "Gigi", "cookie": "Cookie", "bailey": "Bailey", "mochi": "Mochi",
    ]

    /// Whether the catalog is needed to name this selection: a personal pet
    /// is named by the account's library, and the primary's unsaved stand-in
    /// (Gigi) only shows while the catalog grants her.
    public static func needsCatalog(_ selection: AgentPetSelection, isPrimary: Bool) -> Bool {
        guard let pet = selection.pet else { return isPrimary }
        guard pet.enabled, case .personal? = pet.ref else { return false }
        return true
    }

    /// The pet's name, or nil for "Choose".
    public static func resolve(_ selection: AgentPetSelection, catalog: AgentPetCatalog?,
                               isPrimary: Bool) -> String? {
        guard let pet = selection.pet else {
            // Nothing saved: the primary shows Gigi while the platform says the
            // account owns her or is visiting her. Display only.
            guard isPrimary, catalog?.primaryStandIn != nil else { return nil }
            return bundled["gigi"]
        }
        guard pet.enabled, let ref = pet.ref else { return nil }
        switch ref {
        case let .bundled(slug):
            return bundled[slug]
        case let .personal(petID):
            // A personal pet is shown only while the fresh library still has it.
            guard let record = catalog?.activePersonalPet(petID) else { return nil }
            let name = record.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? nil : name
        case .other:
            return nil
        }
    }
}
