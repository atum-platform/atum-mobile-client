import Foundation

public enum AgentPlaceProjection: Equatable, Sendable {
    public enum MachineKind: Equatable, Sendable {
        case laptop, macMini, macStudio, desktop

        init(name: String?) {
            let name = name ?? ""
            let options: String.CompareOptions = [.regularExpression, .caseInsensitive]
            if name.range(of: #"\bMacBook\b"#, options: options) != nil { self = .laptop }
            else if name.range(of: #"\bMac\s?mini\b"#, options: options) != nil { self = .macMini }
            else if name.range(of: #"\bMac\s?(?:Studio|Pro)\b"#, options: options) != nil { self = .macStudio }
            else { self = .desktop }
        }
    }

    public enum LabelKey: String, Sendable {
        case cloud = "src.matrix.agent-place-copy.COPY.cloud"
        case mac = "src.matrix.agent-place-copy.COPY.mac"
        case macOff = "src.matrix.agent-place-copy.COPY.macOff"
        case aMac = "src.matrix.agent-place-copy.COPY.aMac"
        case macs = "src.matrix.agent-place-copy.COPY.macs"
        case macsOff = "src.matrix.agent-place-copy.COPY.macsOff"
    }

    case cloud
    /// A disk glyph knows its kind but has no live reachability signal.
    case mac(name: String?, machine: MachineKind, online: Bool?)
    case macs(online: Bool?)

    public var labelKey: LabelKey {
        switch self {
        case .cloud: .cloud
        case let .mac(_, _, online): online == false ? .macOff : .mac
        case let .macs(online): online == false ? .macsOff : .macs
        }
    }

    public var isDimmed: Bool {
        switch self {
        case .cloud: false
        case let .mac(_, _, online), let .macs(online): online == false
        }
    }

    /// A missing snapshot is an unsettled or failed read. A present snapshot with
    /// no selection means that a cloud assistant is working in the cloud.
    public static func resolve(home: AgentHomeSnapshot?, answering: AgentsResponse.Agent.Answering?,
                               work: WorkModelSelectionSnapshot?, macs: [WorkPlanMachine]) -> Self? {
        if let home, let deviceID = home.placement.location.deviceID {
            let online: Bool
            switch home.currentHomeReachability {
            case .reachable: online = true
            case .asleep, .offline: online = false
            }
            return mac(name: home.device(deviceID)?.displayName, online: online)
        }
        guard answering == .cloud, let work else { return nil }
        guard let selection = work.selection else { return .cloud }
        let serving = macs.filter { $0.plan == selection.plan && ($0.models?.contains(selection.model) ?? true) }
        let online = serving.filter(\.online)
        if online.count == 1, let mac = online.first { return Self.mac(name: mac.name, online: true) }
        if serving.count == 1, let mac = serving.first { return Self.mac(name: mac.name, online: false) }
        return .macs(online: !online.isEmpty || serving.isEmpty)
    }

    private static func mac(name: String?, online: Bool) -> Self {
        let name = name.flatMap { $0.isEmpty ? nil : $0 }
        return .mac(name: name, machine: MachineKind(name: name), online: online)
    }
}

/// Fenced Work readback ledger for assistant place projections (`LiveAssistantProjections`).
/// Ensures Work readbacks are NEVER recorded before network reads settle and NEVER enter
/// projection state once the live sheet, room, account, or AI consent fence fails.
@MainActor
public final class AgentPlaceWorkReadbackLedger<Key: Hashable> {
    public private(set) var workReadbacks: [Key: WorkModelSelectionSnapshot] = [:]
    public private(set) var places: [Key: AgentPlaceProjection] = [:]

    public init() {}

    /// Checks whether a `.work(snapshot)` update may start without mutating `workReadbacks`.
    public func canAcceptWorkUpdate(_ snapshot: WorkModelSelectionSnapshot, for key: Key,
                                    isCurrent: NativeDispatchGate) -> Bool {
        guard isCurrent() else { return false }
        if let previous = workReadbacks[key], snapshot.revision < previous.revision {
            return false
        }
        return true
    }

    /// Returns the newer of a read Work snapshot and the last adopted readback,
    /// without recording it until the final fenced adoption point succeeds.
    public func effectiveWorkSnapshot(_ read: WorkModelSelectionSnapshot, for key: Key) -> WorkModelSelectionSnapshot {
        if let previous = workReadbacks[key], previous.revision > read.revision {
            return previous
        }
        return read
    }

    /// Atomically adopts a resolved place projection and optional Work readback only if
    /// the live scope/sheet/consent fence still passes at adoption time.
    @discardableResult
    public func adopt(place: AgentPlaceProjection, work: WorkModelSelectionSnapshot?,
                      for key: Key, isCurrent: NativeDispatchGate) -> Bool {
        guard isCurrent() else { return false }
        if let work {
            if let previous = workReadbacks[key], work.revision < previous.revision {
                // Keep strictly newer already-adopted Work readback.
            } else {
                workReadbacks[key] = work
            }
        }
        places[key] = place
        return true
    }

    public func clearPlace(for key: Key) {
        places[key] = nil
    }

    public func remove(_ key: Key) {
        workReadbacks[key] = nil
        places[key] = nil
    }

    public func revokeWorkAccess() {
        workReadbacks.removeAll()
    }

    public func removeAll() {
        workReadbacks.removeAll()
        places.removeAll()
    }
}
