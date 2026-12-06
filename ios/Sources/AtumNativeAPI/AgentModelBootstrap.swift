import AtumChat
import Foundation

/// Frozen `REQ-SUBSCRIPTION-RELAY-10X-01` Slice 1 / Slice 3B contract constants
/// mirroring Platform's `work-liveness-bootstrap.ts`.
public enum AgentModelBootstrapContract {
    public static let bootstrapProfile = "atum.agent-model-bootstrap/1"
    public static let accountSnapshotProfile = "atum.work-account-snapshot/1"
    public static let maxAgents = 64
    public static let maxPlanFacts = 64
    public static let maxPlanModels = 64
    public static let maxResponseBytes = 1_048_576
    static let catalogueOrder16 = ["codex", "claude", "antigravity", "opencode-go"]
}

/// Summary of an agent's authoritative home placement returned inside
/// `GET /api/matrix/v1/agents/model-bootstrap` (`AgentHomePlacementSummarySchema`).
public struct AgentHomePlacementSummary: Decodable, Equatable, Sendable {
    public enum LocationKind: String, Decodable, Equatable, Sendable {
        case cloud, mac
    }

    public let locationKind: LocationKind
    public let deviceServiceID: NativeID?
    public let homeEpoch: Int64
    public let placementRevision: Int64
    public let moveInProgress: Bool

    public init(locationKind: LocationKind,
                deviceServiceID: NativeID?,
                homeEpoch: Int64,
                placementRevision: Int64,
                moveInProgress: Bool) {
        self.locationKind = locationKind
        self.deviceServiceID = deviceServiceID
        self.homeEpoch = homeEpoch
        self.placementRevision = placementRevision
        self.moveInProgress = moveInProgress
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["locationKind", "deviceServiceId", "homeEpoch", "placementRevision", "moveInProgress"])
        locationKind = try c.value("locationKind")
        deviceServiceID = try c.nullable("deviceServiceId")
        homeEpoch = try c.integer("homeEpoch", minimum: 1)
        placementRevision = try c.integer("placementRevision", minimum: 1)
        moveInProgress = try c.value("moveInProgress")
        guard (locationKind == .cloud) == (deviceServiceID == nil) else {
            throw ContractViolation.invariant
        }
    }
}

/// Wire decoder for `GET /api/matrix/v1/agents/model-bootstrap` (`AgentModelBootstrapSchema`).
/// Enforces the exact frozen Zod contract from `work-liveness-bootstrap.ts`, including
/// recursive `withoutSecrets` rejection of credentials, tokens, and raw URLs.
public struct AgentModelBootstrapWire: Decodable, Equatable, Sendable {
    public let issuedAt: Int64
    public let snapshotRevision: Int64
    public let agents: [Entry]
    public let accountSnapshot: AccountSnapshot?

    public struct Entry: Decodable, Equatable, Sendable {
        public let agentPrincipal: NativeID
        public let cloudOffer: ManagedModelSnapshot
        public let destinations: ManagedModelDestinationSnapshot
        public let workSelection: WorkModelSelectionSnapshot
        public let planEligibility: PlanEligibilityWithMachines
        public let homePlacementSummary: AgentHomePlacementSummary?

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed([
                "agentPrincipal", "cloudOffer", "destinations",
                "workSelection", "planEligibility", "homePlacementSummary",
            ])
            agentPrincipal = try c.value("agentPrincipal")
            cloudOffer = try c.value("cloudOffer")
            destinations = try c.value("destinations")
            let workWire: WorkSelectionWire = try c.value("workSelection")
            workSelection = workWire.snapshot
            planEligibility = try c.value("planEligibility")
            homePlacementSummary = try c.nullable("homePlacementSummary")
            guard cloudOffer.agentPrincipal == agentPrincipal,
                  destinations.agentPrincipal == agentPrincipal else {
                throw ContractViolation.invariant
            }
        }
    }

    struct WorkSelectionWire: Decodable {
        let snapshot: WorkModelSelectionSnapshot

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["revision", "selection", "efforts"])
            let revision = try c.integer("revision")
            let selection: WorkModelSelection? = try c.nullable("selection")
            let rawEfforts: [String] = try c.value("efforts")
            guard !rawEfforts.isEmpty, rawEfforts.count <= 3 else {
                throw ContractViolation.invalidValue
            }
            var seen = Set<ManagedModelEffort>()
            var efforts: [ManagedModelEffort] = []
            for raw in rawEfforts {
                guard let level = ManagedModelEffort(wireID: raw),
                      level.isDestinationWriteEffort,
                      seen.insert(level).inserted else {
                    throw ContractViolation.invalidValue
                }
                efforts.append(level)
            }
            snapshot = WorkModelSelectionSnapshot(revision: revision, selection: selection, efforts: efforts)
        }
    }

    /// Wire representation of one element inside `WorkRelayMachinesSchema`.
    /// Accepts either a ranked machine object (carrying `deviceServiceId` and optional
    /// metadata / `0606` liveness fields) or a ranked `deviceServiceId` UUID string
    /// cross-referenced against `accountSnapshot.plans[plan].facts`.
    public struct MachineWire: Decodable, Equatable, Sendable {
        public let deviceServiceID: NativeID
        public let displayName: String?
        public let online: Bool?
        public let status: String?
        public let observedAt: Int64?
        public let liveness: WorkLivenessState?
        public let livenessSource: WorkLivenessSource?
        public let lastHeartbeatAt: Int64?
        public let avgRttMs: Int64?
        public let models: Set<String>?

        public init(from decoder: Decoder) throws {
            if let single = try? decoder.singleValueContainer(),
               let uuid = try? single.decode(NativeID.self) {
                deviceServiceID = uuid
                displayName = nil
                online = nil
                status = nil
                observedAt = nil
                liveness = nil
                livenessSource = nil
                lastHeartbeatAt = nil
                avgRttMs = nil
                models = nil
                return
            }
            let c = try decoder.container(keyedBy: Field.self)
            deviceServiceID = try c.value("deviceServiceId")
            let primaryName: String? = try c.optional("displayName", as: String.self)
            displayName = try primaryName ?? c.optional("name", as: String.self)
            online = try c.optional("online", as: Bool.self)
            status = try c.optional("status", as: String.self)
            if c.contains(Field("observedAt")) {
                observedAt = try c.integer("observedAt")
            } else {
                observedAt = nil
            }
            liveness = try c.optional("liveness", as: WorkLivenessState.self)
            livenessSource = try c.optional("livenessSource", as: WorkLivenessSource.self)
            if c.contains(Field("lastHeartbeatAt")) {
                lastHeartbeatAt = try c.integer("lastHeartbeatAt")
            } else {
                lastHeartbeatAt = nil
            }
            if c.contains(Field("avgRttMs")) {
                let rtt = try c.integer("avgRttMs")
                guard rtt <= WorkHeartbeatThresholds.maxRttMs else {
                    throw ContractViolation.invalidValue
                }
                avgRttMs = rtt
            } else {
                avgRttMs = nil
            }
            if let source = livenessSource {
                switch source {
                case .heartbeat:
                    guard lastHeartbeatAt != nil else { throw ContractViolation.invariant }
                case .legacyFact:
                    guard lastHeartbeatAt == nil, avgRttMs == nil else {
                        throw ContractViolation.invariant
                    }
                }
            }
            if c.contains(Field("models")) {
                if let ids = try? c.value("models", as: [String].self) {
                    models = Set(ids)
                } else {
                    let objs: [ModelIDWire] = try c.value("models")
                    models = Set(objs.map(\.id))
                }
            } else {
                models = nil
            }
        }

        private struct ModelIDWire: Decodable {
            let id: String
        }

        func toMachine(plan: AccountPlan, factByID: [NativeID: WorkPlanMachine], now: Date) throws -> WorkPlanMachine {
            let factMachine = factByID[deviceServiceID]
            let resolvedOnline: Bool
            let resolvedLiveness: WorkLivenessState?
            if let liveness {
                resolvedOnline = liveness.isReachable
                resolvedLiveness = liveness
            } else if let factMachine, online == nil, status == nil {
                resolvedOnline = factMachine.online
                resolvedLiveness = factMachine.liveness
            } else if let online {
                resolvedOnline = online
                resolvedLiveness = factMachine?.liveness
            } else if let statusRaw = status,
                      let parsedStatus = WorkPlanMachinesSnapshot.Fact.Status(rawValue: statusRaw) {
                let resolved = try WorkPlanMachinesSnapshot.resolveLiveness(
                    status: parsedStatus,
                    observedAt: observedAt,
                    liveness: nil,
                    livenessSource: livenessSource,
                    lastHeartbeatAt: lastHeartbeatAt,
                    avgRttMs: avgRttMs,
                    now: now
                )
                resolvedOnline = resolved.online
                resolvedLiveness = resolved.liveness
            } else if let heartbeatAt = lastHeartbeatAt {
                let resolved = try WorkPlanMachinesSnapshot.resolveLiveness(
                    status: .connected,
                    observedAt: observedAt,
                    liveness: nil,
                    livenessSource: livenessSource,
                    lastHeartbeatAt: heartbeatAt,
                    avgRttMs: avgRttMs,
                    now: now
                )
                resolvedOnline = resolved.online
                resolvedLiveness = resolved.liveness
            } else {
                resolvedOnline = factMachine?.online ?? false
                resolvedLiveness = factMachine?.liveness
            }
            return WorkPlanMachine(
                id: deviceServiceID,
                plan: plan,
                name: displayName ?? factMachine?.name,
                online: resolvedOnline,
                models: models ?? factMachine?.models,
                liveness: resolvedLiveness,
                livenessSource: livenessSource ?? factMachine?.livenessSource,
                lastHeartbeatAt: lastHeartbeatAt ?? factMachine?.lastHeartbeatAt,
                avgRttMs: avgRttMs ?? factMachine?.avgRttMs
            )
        }
    }

    public struct PlanEligibilityWithMachines: Decodable, Equatable, Sendable {
        public struct Row: Decodable, Equatable, Sendable {
            public let plan: String
            public let status: WorkPlanEligibilitySnapshot.Plan.Status
            public let models: [WorkPlanEligibilitySnapshot.Model]
            public let machines: [MachineWire]

            public init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: Field.self)
                try c.closed(["plan", "status", "models", "machines"])
                plan = try c.string("plan", minimum: 1, maximum: 200)
                status = try c.value("status")
                models = try c.value("models")
                machines = try c.value("machines")
                guard AgentModelBootstrapContract.catalogueOrder16.contains(plan),
                      (status == .selectable) == !models.isEmpty,
                      Set(models.map(\.id)).count == models.count else {
                    throw ContractViolation.invariant
                }
            }
        }

        public let plans: [Row]

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["plans"])
            plans = try c.value("plans")
            guard plans.count == AgentModelBootstrapContract.catalogueOrder16.count,
                  zip(plans, AgentModelBootstrapContract.catalogueOrder16).allSatisfy({ $0.plan == $1 }) else {
                throw ContractViolation.invariant
            }
        }

        public var eligibilitySnapshot: WorkPlanEligibilitySnapshot {
            WorkPlanEligibilitySnapshot(plans: plans.map {
                WorkPlanEligibilitySnapshot.Plan(plan: $0.plan, status: $0.status, models: $0.models)
            })
        }
    }

    /// `WorkAccountSnapshotSchema` (`atum.work-account-snapshot/1`).
    public struct AccountSnapshot: Decodable, Equatable, Sendable {
        public struct PlanEntry: Decodable, Equatable, Sendable {
            public struct Consent: Decodable, Equatable, Sendable {
                public let provider: String
                public let state: WorkAccountConsentRecord.State
                public let alsoWhenScheduled: Bool?
                public let devices: Set<NativeID>

                public init(from decoder: Decoder) throws {
                    let c = try decoder.container(keyedBy: Field.self)
                    provider = try c.string("provider", minimum: 1, maximum: 64)
                    state = try c.value("state")
                    alsoWhenScheduled = try c.optional("alsoWhenScheduled", as: Bool.self)
                    let deviceList: [NativeID] = (try c.optional("devices", as: [NativeID].self)) ?? []
                    guard deviceList.count <= 32 else { throw ContractViolation.invalidValue }
                    devices = Set(deviceList)
                }
            }

            public struct Fact: Decodable, Equatable, Sendable {
                public struct SnapshotModel: Decodable, Equatable, Sendable {
                    public let id: String
                    public let displayName: String
                    public let efforts: [ManagedModelEffort]?
                    public let defaultEffort: ManagedModelEffort?

                    public init(from decoder: Decoder) throws {
                        let c = try decoder.container(keyedBy: Field.self)
                        try c.closed(["id", "displayName", "efforts", "defaultEffort"])
                        id = try c.string("id", minimum: 1, maximum: 200,
                                          pattern: "[A-Za-z0-9][A-Za-z0-9._/-]{0,199}")
                        displayName = try AccountConnections.label(c.value("displayName"), maximum: 200)
                        if let rawEfforts = try c.optional("efforts", as: [String].self) {
                            guard !rawEfforts.isEmpty, rawEfforts.count <= 3 else {
                                throw ContractViolation.invalidValue
                            }
                            var seen = Set<ManagedModelEffort>()
                            var parsed: [ManagedModelEffort] = []
                            for raw in rawEfforts {
                                guard let level = ManagedModelEffort(wireID: raw),
                                      level.isDestinationWriteEffort,
                                      seen.insert(level).inserted else {
                                    throw ContractViolation.invalidValue
                                }
                                parsed.append(level)
                            }
                            efforts = parsed
                        } else {
                            efforts = nil
                        }
                        if let rawDefault = try c.optional("defaultEffort", as: String.self) {
                            guard let level = ManagedModelEffort(wireID: rawDefault),
                                  level.isDestinationWriteEffort,
                                  efforts?.contains(level) == true else {
                                throw ContractViolation.invariant
                            }
                            defaultEffort = level
                        } else {
                            defaultEffort = nil
                        }
                    }
                }

                public let deviceServiceID: NativeID
                public let provider: String
                public let status: String
                public let observedAt: Int64?
                public let displayName: String?
                public let liveness: WorkLivenessState
                public let livenessSource: WorkLivenessSource
                public let lastHeartbeatAt: Int64?
                public let avgRttMs: Int64?
                public let models: [SnapshotModel]?

                public init(from decoder: Decoder) throws {
                    let c = try decoder.container(keyedBy: Field.self)
                    try c.closed([
                        "deviceServiceId", "provider", "status", "observedAt", "displayName",
                        "liveness", "livenessSource", "lastHeartbeatAt", "avgRttMs", "models",
                    ])
                    deviceServiceID = try c.value("deviceServiceId")
                    provider = try c.string("provider", minimum: 1, maximum: 64)
                    status = try c.value("status")
                    guard WorkPlanMachinesSnapshot.Fact.Status(rawValue: status) != nil else {
                        throw ContractViolation.invalidValue
                    }
                    if c.contains(Field("observedAt")) {
                        observedAt = try c.integer("observedAt")
                    } else {
                        observedAt = nil
                    }
                    if let name = try c.optional("displayName", as: String.self) {
                        guard (1...64).contains(name.utf16.count) else { throw ContractViolation.invalidValue }
                        displayName = name
                    } else {
                        displayName = nil
                    }
                    liveness = try c.value("liveness")
                    livenessSource = try c.value("livenessSource")
                    if c.contains(Field("lastHeartbeatAt")) {
                        lastHeartbeatAt = try c.integer("lastHeartbeatAt")
                    } else {
                        lastHeartbeatAt = nil
                    }
                    if c.contains(Field("avgRttMs")) {
                        let rtt = try c.integer("avgRttMs")
                        guard rtt <= WorkHeartbeatThresholds.maxRttMs else {
                            throw ContractViolation.invalidValue
                        }
                        avgRttMs = rtt
                    } else {
                        avgRttMs = nil
                    }
                    switch livenessSource {
                    case .heartbeat:
                        guard lastHeartbeatAt != nil else { throw ContractViolation.invariant }
                    case .legacyFact:
                        guard lastHeartbeatAt == nil, avgRttMs == nil else {
                            throw ContractViolation.invariant
                        }
                    }
                    if let parsedModels = try c.optional("models", as: [SnapshotModel].self) {
                        guard parsedModels.count <= AgentModelBootstrapContract.maxPlanModels,
                              Set(parsedModels.map(\.id)).count == parsedModels.count else {
                            throw ContractViolation.invariant
                        }
                        models = parsedModels
                    } else {
                        models = nil
                    }
                }
            }

            public let consent: Consent
            public let facts: [Fact]
            public let rankedMachines: [MachineWire]

            public init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: Field.self)
                try c.closed(["consent", "facts", "rankedMachines"])
                consent = try c.value("consent")
                facts = try c.value("facts")
                rankedMachines = try c.value("rankedMachines")
                guard facts.count <= AgentModelBootstrapContract.maxPlanFacts,
                      Set(facts.map(\.deviceServiceID)).count == facts.count else {
                    throw ContractViolation.invariant
                }
            }

            func validate(expectedPlan: String) throws {
                guard consent.provider == expectedPlan,
                      facts.allSatisfy({ $0.provider == expectedPlan }) else {
                    throw ContractViolation.invariant
                }
                if expectedPlan == "opencode-go", consent.alsoWhenScheduled == true {
                    throw ContractViolation.invariant
                }
            }

            func machines(for plan: AccountPlan, now: Date) throws -> [WorkPlanMachine] {
                let restrictDevices = consent.state == .on && !consent.devices.isEmpty
                var factMachinesByID: [NativeID: WorkPlanMachine] = [:]
                var orderedFromFacts: [WorkPlanMachine] = []
                for fact in facts where !restrictDevices || consent.devices.contains(fact.deviceServiceID) {
                    let parsedStatus = WorkPlanMachinesSnapshot.Fact.Status(rawValue: fact.status) ?? .disconnected
                    let resolved = try WorkPlanMachinesSnapshot.resolveLiveness(
                        status: parsedStatus,
                        observedAt: fact.observedAt,
                        liveness: fact.liveness,
                        livenessSource: fact.livenessSource,
                        lastHeartbeatAt: fact.lastHeartbeatAt,
                        avgRttMs: fact.avgRttMs,
                        now: now
                    )
                    let machine = WorkPlanMachine(
                        id: fact.deviceServiceID,
                        plan: plan,
                        name: fact.displayName,
                        online: resolved.online,
                        models: fact.models.map { Set($0.map(\.id)) },
                        liveness: resolved.liveness,
                        livenessSource: fact.livenessSource,
                        lastHeartbeatAt: fact.lastHeartbeatAt,
                        avgRttMs: fact.avgRttMs
                    )
                    factMachinesByID[machine.id] = machine
                    orderedFromFacts.append(machine)
                }
                guard !rankedMachines.isEmpty else { return orderedFromFacts }
                var seen = Set<NativeID>()
                var ranked: [WorkPlanMachine] = []
                for item in rankedMachines where seen.insert(item.deviceServiceID).inserted {
                    if restrictDevices, !consent.devices.contains(item.deviceServiceID) { continue }
                    ranked.append(try item.toMachine(plan: plan, factByID: factMachinesByID, now: now))
                }
                for machine in orderedFromFacts where seen.insert(machine.id).inserted {
                    ranked.append(machine)
                }
                return ranked
            }
        }

        public struct Subscriptions: Decodable, Equatable, Sendable {
            public let chatGptRelay: ChatGPTRelayStatus
            public let openCodeGo: ProviderConnectionsStatus

            public init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: Field.self)
                try c.closed(["chatGptRelay", "openCodeGo"])
                chatGptRelay = try c.value("chatGptRelay")
                openCodeGo = try c.value("openCodeGo")
            }
        }

        public let issuedAt: Int64
        public let snapshotRevision: Int64
        public let accountConsent: WorkAccountConsentRecord
        public let codex: PlanEntry
        public let claude: PlanEntry
        public let antigravity: PlanEntry
        public let openCodeGo: PlanEntry
        public let accountConnections: AccountConnections
        public let subscriptions: Subscriptions

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed([
                "profile", "issuedAt", "snapshotRevision", "accountConsent",
                "plans", "accountConnections", "subscriptions",
            ])
            guard try c.value("profile", as: String.self) == AgentModelBootstrapContract.accountSnapshotProfile else {
                throw ContractViolation.invalidValue
            }
            issuedAt = try c.integer("issuedAt")
            snapshotRevision = try c.integer("snapshotRevision")
            accountConsent = try c.value("accountConsent")
            let plansContainer = try c.nestedContainer(keyedBy: Field.self, forKey: Field("plans"))
            try plansContainer.closed(Set(AgentModelBootstrapContract.catalogueOrder16))
            codex = try plansContainer.value("codex")
            claude = try plansContainer.value("claude")
            antigravity = try plansContainer.value("antigravity")
            openCodeGo = try plansContainer.value("opencode-go")
            try codex.validate(expectedPlan: "codex")
            try claude.validate(expectedPlan: "claude")
            try antigravity.validate(expectedPlan: "antigravity")
            try openCodeGo.validate(expectedPlan: "opencode-go")
            let rawConnections: AccountConnections = try c.value("accountConnections")
            try Self.validateWorkSnapshotAccountConnections(rawConnections)
            accountConnections = rawConnections
            subscriptions = try c.value("subscriptions")
        }

        /// Enforces `WorkSnapshotAccountConnectionsSchema`: strictly Work/model providers
        /// (`codex`, `claude`, `antigravity`, `opencode_go`) with unique IDs and ≤ 64 devices
        /// per plan — zero Google or non-model integrations permitted.
        private static func validateWorkSnapshotAccountConnections(_ value: AccountConnections) throws {
            var seenIDs = Set<String>()
            for row in value.connections {
                guard seenIDs.insert(row.id).inserted else {
                    throw ContractViolation.invariant
                }
                switch row.kind {
                case .plan:
                    guard row.plan != nil,
                          ["codex", "claude", "antigravity"].contains(row.id),
                          row.devices.count <= AgentModelBootstrapContract.maxPlanFacts else {
                        throw ContractViolation.invalidValue
                    }
                case .apiKey:
                    guard row.id == "opencode_go" else {
                        throw ContractViolation.invalidValue
                    }
                case .integration, .tools, .app:
                    throw ContractViolation.invalidValue
                }
            }
        }

        func planEntry(for plan: AccountPlan) -> PlanEntry {
            switch plan {
            case .codex: codex
            case .claude: claude
            case .antigravity: antigravity
            }
        }

        public var subscriptionAccount: PhoneSubscriptionAccount {
            PhoneSubscriptionAccount(
                chatGPT: subscriptions.chatGptRelay,
                openCodeGo: subscriptions.openCodeGo,
                accountConnections: accountConnections
            )
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["profile", "issuedAt", "snapshotRevision", "agents", "accountSnapshot"])
        guard try c.value("profile", as: String.self) == AgentModelBootstrapContract.bootstrapProfile else {
            throw ContractViolation.invalidValue
        }
        issuedAt = try c.integer("issuedAt")
        snapshotRevision = try c.integer("snapshotRevision")
        agents = try c.value("agents")
        guard agents.count <= AgentModelBootstrapContract.maxAgents,
              Set(agents.map(\.agentPrincipal)).count == agents.count else {
            throw ContractViolation.invariant
        }
        accountSnapshot = try c.optional("accountSnapshot")
    }

    /// Decodes a raw JSON bootstrap payload, enforcing `withoutSecrets` defense-in-depth
    /// (rejecting any key matching `/secret|token|api_key|authorization|password|credential/i`
    /// or exact `"baseUrl"`, `"endpoint"`, `"url"` anywhere in the JSON tree).
    public static func decode(from data: Data) throws -> AgentModelBootstrapWire {
        let json = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
        try rejectForbiddenBootstrapFields(json)
        return try NativeAPI.decode(AgentModelBootstrapWire.self, from: data)
    }

    /// Converts the validated wire payload into the store's `ModelBootstrapBatchResponse`.
    public func toBatchResponse(etag: String? = nil, now: Date = .now) throws -> ModelBootstrapBatchResponse {
        var accountPlanMachines: [AccountPlan: [WorkPlanMachine]] = [:]
        var accountPlanMachineStates: [AccountPlan: PhoneModelPickerReadState] = [:]
        var factMachinesByPlan: [AccountPlan: [NativeID: WorkPlanMachine]] = [:]

        if let accountSnapshot {
            for plan in AccountPlan.allCases {
                let machines = try accountSnapshot.planEntry(for: plan).machines(for: plan, now: now)
                accountPlanMachines[plan] = machines
                accountPlanMachineStates[plan] = .ready
                factMachinesByPlan[plan] = Dictionary(uniqueKeysWithValues: machines.map { ($0.id, $0) })
            }
        }

        let records: [AgentModelBootstrapRecord] = try agents.map { entry in
            var rowMachines: [AccountPlan: [WorkPlanMachine]] = [:]
            var rowMachineStates: [AccountPlan: PhoneModelPickerReadState] = [:]
            for row in entry.planEligibility.plans {
                guard let plan = AccountPlan(rawValue: row.plan), row.status == .selectable else { continue }
                let factLookup = factMachinesByPlan[plan] ?? [:]
                if !row.machines.isEmpty {
                    rowMachines[plan] = try row.machines.map {
                        try $0.toMachine(plan: plan, factByID: factLookup, now: now)
                    }
                    rowMachineStates[plan] = .ready
                } else if let accountMachines = accountPlanMachines[plan] {
                    rowMachines[plan] = accountMachines
                    rowMachineStates[plan] = .ready
                } else {
                    rowMachines[plan] = []
                    rowMachineStates[plan] = .ready
                }
            }
            return AgentModelBootstrapRecord(
                agentPrincipal: entry.agentPrincipal,
                offer: .value(entry.cloudOffer),
                destination: .value(entry.destinations),
                workSelection: entry.workSelection,
                workSelectionState: .ready,
                planEligibility: entry.planEligibility.eligibilitySnapshot,
                planEligibilityState: .ready,
                planMachines: rowMachines,
                planMachineStates: rowMachineStates,
                homePlacementSummary: entry.homePlacementSummary,
                revision: snapshotRevision
            )
        }

        return ModelBootstrapBatchResponse(
            agents: records,
            account: accountSnapshot?.subscriptionAccount,
            planMachines: accountPlanMachines,
            planMachineStates: accountPlanMachineStates,
            snapshotRevision: snapshotRevision,
            etag: etag
        )
    }

    private static let forbiddenExactKeys: Set<String> = ["baseUrl", "endpoint", "url"]
    private static let forbiddenSubstrings = ["secret", "token", "api_key", "authorization", "password", "credential"]

    private static func rejectForbiddenBootstrapFields(_ value: Any) throws {
        if let object = value as? [String: Any] {
            for (key, child) in object {
                if forbiddenExactKeys.contains(key) {
                    throw ContractViolation.forbiddenField
                }
                let lowered = key.lowercased()
                if forbiddenSubstrings.contains(where: { lowered.contains($0) }) {
                    throw ContractViolation.forbiddenField
                }
                try rejectForbiddenBootstrapFields(child)
            }
        } else if let array = value as? [Any] {
            for child in array {
                try rejectForbiddenBootstrapFields(child)
            }
        }
    }
}
