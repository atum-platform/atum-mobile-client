import AtumChat
import Foundation

/// Full verified composer-chip snapshot persisted per `(accountID, agentPrincipal)`
/// for 0 ms stale-while-revalidate (SWR) rendering on cold launch and agent switches.
///
/// Presentation-only: live reads and server write fences remain the sole authority
/// for model writes, `0605` Work consent, and `0604` unattended policy.
public struct AgentModelChipSnapshot: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    /// Cloud provider source mirrored from `ManagedModelDestinationSource` for durable Codable persistence.
    public enum CloudSource: Codable, Equatable, Sendable {
        case atum
        case chatGPTPlan
        case opencodeGo
        case ownKey(String)

        public init(_ source: ManagedModelDestinationSource) {
            switch source {
            case .atum: self = .atum
            case .chatGPTPlan: self = .chatGPTPlan
            case .opencodeGo: self = .opencodeGo
            case let .ownKey(provider): self = .ownKey(provider)
            }
        }

        public var destinationSource: ManagedModelDestinationSource {
            switch self {
            case .atum: .atum
            case .chatGPTPlan: .chatGPTPlan
            case .opencodeGo: .opencodeGo
            case let .ownKey(provider): .ownKey(provider)
            }
        }

        public var providerMark: String {
            switch self {
            case .atum: "cloud:atum"
            case .chatGPTPlan: "cloud:chatgpt_plan"
            case .opencodeGo: "cloud:opencode_go"
            case let .ownKey(provider): "cloud:own_key:\(provider)"
            }
        }
    }

    public enum Route: Codable, Equatable, Sendable {
        case work(plan: AccountPlan)
        case cloud(source: CloudSource)
        /// Legacy `ModelNameMemory` entry (name + model ID only, pre-Slice-3A upgrade).
        case rememberedOnly

        public var providerMark: String {
            switch self {
            case let .work(plan): "work:\(plan.rawValue)"
            case let .cloud(source): source.providerMark
            case .rememberedOnly: "none"
            }
        }
    }

    /// Compact, sanitized summary of Macs serving the active Work plan.
    public struct MachinesSummary: Codable, Equatable, Sendable {
        public let total: Int
        public let online: Int
        public let names: [String]

        public init(total: Int, online: Int, names: [String]) {
            self.total = max(0, total)
            self.online = max(0, min(online, max(0, total)))
            self.names = Array(names.prefix(8))
        }

        public init?(machines: [WorkPlanMachine]) {
            guard !machines.isEmpty else { return nil }
            var seen = Set<String>()
            var cleaned: [String] = []
            for machine in machines {
                guard let raw = machine.name?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !raw.isEmpty, raw.count <= 128, seen.insert(raw).inserted else { continue }
                cleaned.append(raw)
                if cleaned.count == 8 { break }
            }
            self.init(total: machines.count, online: machines.filter(\.online).count, names: cleaned)
        }
    }

    public let schemaVersion: Int
    public let displayName: String
    public let route: Route
    public let model: String
    public let effort: ManagedModelEffort?
    public let connectionLabel: String?
    public let providerMark: String
    public let machinesSummary: MachinesSummary?
    public let selectionRevision: Int64?
    public let savedAt: Date

    public init(displayName: String,
                route: Route,
                model: String,
                effort: ManagedModelEffort? = nil,
                connectionLabel: String? = nil,
                providerMark: String? = nil,
                machinesSummary: MachinesSummary? = nil,
                selectionRevision: Int64? = nil,
                savedAt: Date = Date()) {
        self.schemaVersion = Self.currentSchemaVersion
        self.displayName = displayName
        self.route = route
        self.model = model
        self.effort = effort
        self.connectionLabel = connectionLabel
        self.providerMark = providerMark ?? route.providerMark
        self.machinesSummary = machinesSummary
        self.selectionRevision = selectionRevision
        self.savedAt = savedAt
    }

    /// Reconstructs the full `ChipShown` (including provider/plan mark and reasoning effort)
    /// for frame-0 rendering before live network reads settle.
    public var chipShown: PhoneModelPickerProjection.ChipShown? {
        guard schemaVersion == Self.currentSchemaVersion,
              PhoneModelPickerProjection.isKnownChipName(displayName) else { return nil }
        switch route {
        case let .work(plan):
            guard let selection = WorkModelSelection(plan: plan, model: model, effort: effort)
                ?? WorkModelSelection(plan: plan, model: model) else { return nil }
            return .work(.init(selection: selection, name: displayName))
        case let .cloud(source):
            return .cloud(.init(name: displayName, source: source.destinationSource, model: model,
                                connectionLabel: connectionLabel, effort: effort))
        case .rememberedOnly:
            return .remembered(displayName)
        }
    }

    /// True when this entry has full route/mark metadata (not just a legacy name-only migration).
    public var isRichFace: Bool {
        switch route {
        case .work, .cloud: true
        case .rememberedOnly: false
        }
    }

    fileprivate var isValid: Bool {
        schemaVersion == Self.currentSchemaVersion
            && PhoneModelPickerProjection.isKnownChipName(displayName)
            && Self.validIdentifier(model)
            && Self.validIdentifier(providerMark)
            && (connectionLabel.map(Self.validIdentifier) ?? true)
    }

    private static func validIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 512
            && value == value.trimmingCharacters(in: .whitespacesAndNewlines)
            && value.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }
}

/// Durable account-scoped SWR chip cache stored in `UserDefaults`, upgrading
/// `ModelNameMemory` / `ModelPickerPreferencesStore.ResolvedModel` with full
/// provider mark, plan/source, reasoning effort, machine summary, and revision.
///
/// Strictly isolated per Matrix account ID and wiped cleanly on sign-out or account switch.
/// Legacy `ModelPickerPreferencesStore` resolved-model keys are read seamlessly as a
/// backwards-compatible migration fallback until the first rich write upgrades them.
public final class AgentModelBootstrapCache: @unchecked Sendable {
    public static let shared = AgentModelBootstrapCache()

    private static let keyPrefix = "atum.model-bootstrap-cache.v1."
    private static let maximumEntryBytes = 16_384
    private static let maximumAgentsPerAccount = 256

    private let lock = NSLock()
    private let defaults: UserDefaults
    private let legacyPreferences: ModelPickerPreferencesStore
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.legacyPreferences = ModelPickerPreferencesStore(defaults: defaults)
    }

    /// Reads the durable chip snapshot for `(accountID, principal)`, falling back safely to
    /// legacy `ModelPickerPreferencesStore` when a full `AgentScope` is supplied.
    public func snapshot(accountID: String, principal: String,
                         legacyScope: ModelPickerPreferencesStore.AgentScope? = nil) -> AgentModelChipSnapshot? {
        lock.withLock {
            guard let accountKey = Self.accountStorageKey(accountID),
                  let agentKey = Self.agentStorageKey(principal) else { return nil }
            if let bucket = defaults.dictionary(forKey: accountKey),
               let data = bucket[agentKey] as? Data,
               data.count <= Self.maximumEntryBytes,
               let decoded = try? decoder.decode(AgentModelChipSnapshot.self, from: data),
               decoded.isValid {
                return decoded
            }
            // Safe backwards-compatible migration from legacy `ModelNameMemory` / `ModelPickerPreferencesStore`.
            if let legacyScope,
               legacyScope.accountID == accountID,
               legacyScope.principal == principal,
               let legacy = legacyPreferences.resolvedModel(for: legacyScope),
               PhoneModelPickerProjection.isKnownChipName(legacy.name) {
                return AgentModelChipSnapshot(
                    displayName: legacy.name,
                    route: .rememberedOnly,
                    model: legacy.model,
                    effort: nil,
                    connectionLabel: nil,
                    providerMark: "none",
                    machinesSummary: nil,
                    selectionRevision: nil,
                    savedAt: Date(timeIntervalSince1970: 0)
                )
            }
            return nil
        }
    }

    public func snapshot(for scope: ModelPickerPreferencesStore.AgentScope) -> AgentModelChipSnapshot? {
        snapshot(accountID: scope.accountID, principal: scope.principal, legacyScope: scope)
    }

    /// Convenience for frame-0 chip rendering: returns the full `ChipShown` (including provider
    /// mark and reasoning effort) immediately and synchronously.
    public func chipFace(accountID: String, principal: String,
                         legacyScope: ModelPickerPreferencesStore.AgentScope? = nil)
        -> PhoneModelPickerProjection.ChipShown? {
        snapshot(accountID: accountID, principal: principal, legacyScope: legacyScope)?.chipShown
    }

    public func chipFace(for scope: ModelPickerPreferencesStore.AgentScope) -> PhoneModelPickerProjection.ChipShown? {
        snapshot(for: scope)?.chipShown
    }

    /// Persists a verified `AgentModelChipSnapshot` for `(accountID, principal)`.
    /// Never overwrites a rich snapshot with a degraded `.rememberedOnly` fallback.
    public func save(_ snapshot: AgentModelChipSnapshot, accountID: String, principal: String) {
        lock.withLock {
            guard snapshot.isValid,
                  let accountKey = Self.accountStorageKey(accountID),
                  let agentKey = Self.agentStorageKey(principal) else { return }
            var bucket = defaults.dictionary(forKey: accountKey) ?? [:]
            if let existingData = bucket[agentKey] as? Data,
               let existing = try? decoder.decode(AgentModelChipSnapshot.self, from: existingData),
               existing.isValid {
                if !snapshot.isRichFace && existing.isRichFace { return }
                if existing.displayName == snapshot.displayName,
                   existing.route == snapshot.route,
                   existing.model == snapshot.model,
                   existing.effort == snapshot.effort,
                   existing.connectionLabel == snapshot.connectionLabel,
                   existing.providerMark == snapshot.providerMark,
                   existing.machinesSummary == snapshot.machinesSummary,
                   existing.selectionRevision == snapshot.selectionRevision {
                    return
                }
            }
            guard let encoded = try? encoder.encode(snapshot),
                  encoded.count <= Self.maximumEntryBytes else { return }
            if bucket[agentKey] == nil, bucket.count >= Self.maximumAgentsPerAccount {
                // Evict the oldest saved entry to keep UserDefaults strictly bounded.
                if let oldestKey = bucket.compactMap({ key, value -> (String, Date)? in
                    guard let data = value as? Data,
                          let item = try? decoder.decode(AgentModelChipSnapshot.self, from: data) else {
                        return (key, .distantPast)
                    }
                    return (key, item.savedAt)
                }).min(by: { $0.1 < $1.1 })?.0 {
                    bucket.removeValue(forKey: oldestKey)
                }
            }
            bucket[agentKey] = encoded
            defaults.set(bucket, forKey: accountKey)
        }
    }

    /// Persists a live verified `ChipShown` together with effort, machine summary, and revision.
    public func remember(_ shown: PhoneModelPickerProjection.ChipShown,
                         effort: ManagedModelEffort? = nil,
                         machines: [WorkPlanMachine]? = nil,
                         selectionRevision: Int64? = nil,
                         accountID: String,
                         principal: String,
                         now: Date = Date()) {
        guard PhoneModelPickerProjection.isKnownChipName(shown.name) else { return }
        let entry: AgentModelChipSnapshot
        switch shown {
        case let .work(face):
            entry = AgentModelChipSnapshot(
                displayName: face.name,
                route: .work(plan: face.plan),
                model: face.selection.model,
                effort: face.selection.effort ?? effort,
                connectionLabel: nil,
                machinesSummary: machines.flatMap(AgentModelChipSnapshot.MachinesSummary.init(machines:)),
                selectionRevision: selectionRevision,
                savedAt: now
            )
        case let .cloud(face):
            guard let model = face.model else { return }
            entry = AgentModelChipSnapshot(
                displayName: face.name,
                route: .cloud(source: .init(face.source)),
                model: model,
                effort: effort ?? face.effort,
                connectionLabel: face.connectionLabel,
                machinesSummary: nil,
                selectionRevision: selectionRevision,
                savedAt: now
            )
        case .remembered:
            return
        }
        save(entry, accountID: accountID, principal: principal)
    }

    /// Removes rich `.work` snapshots for one account (e.g. when Work consent is revoked)
    /// while preserving `.cloud` snapshots.
    public func clearWorkSnapshots(accountID: String) {
        lock.withLock {
            guard let accountKey = Self.accountStorageKey(accountID),
                  var bucket = defaults.dictionary(forKey: accountKey) else { return }
            var changed = false
            for (agentKey, rawValue) in bucket {
                guard let data = rawValue as? Data,
                      let decoded = try? decoder.decode(AgentModelChipSnapshot.self, from: data) else {
                    continue
                }
                if case .work = decoded.route {
                    bucket.removeValue(forKey: agentKey)
                    changed = true
                }
            }
            if changed {
                if bucket.isEmpty {
                    defaults.removeObject(forKey: accountKey)
                } else {
                    defaults.set(bucket, forKey: accountKey)
                }
            }
        }
    }

    /// Wipes cached snapshots for one account (or all accounts when `accountID == nil`),
    /// along with legacy `ModelPickerPreferencesStore` resolved models.
    public func clear(accountID: String?) {
        lock.withLock {
            if let accountID {
                if let accountKey = Self.accountStorageKey(accountID) {
                    defaults.removeObject(forKey: accountKey)
                }
            } else {
                for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(Self.keyPrefix) {
                    defaults.removeObject(forKey: key)
                }
            }
            legacyPreferences.clearResolvedModels(accountID: accountID)
        }
    }

    private static func accountStorageKey(_ accountID: String) -> String? {
        guard accountID.first == "@", accountID.count <= 1_024,
              accountID.unicodeScalars.allSatisfy({
                  !CharacterSet.controlCharacters.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0)
              }) else { return nil }
        return keyPrefix + Data(accountID.utf8).base64EncodedString()
    }

    private static func agentStorageKey(_ principal: String) -> String? {
        guard !principal.isEmpty, principal.count <= 512,
              principal == principal.trimmingCharacters(in: .whitespacesAndNewlines),
              principal.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            return nil
        }
        return Data(principal.utf8).base64EncodedString()
    }
}
