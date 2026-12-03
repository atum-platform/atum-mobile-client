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
    /// `automatic`: Automatic chose this Mac among two or more (its label says so).
    case mac(name: String?, machine: MachineKind, online: Bool, automatic: Bool = false)
    case macs(online: Bool)
    /// The Mac the owner named was asleep, so the latest turn was answered
    /// from the cloud (agent-turns/1.7 `place: "cloud"`).
    case cloudInstead(ofMac: String?)

    /// The pinned words. The Mac-choice refinements (Automatic, the cloud
    /// answer for an asleep named Mac) are the app's pending keys on top.
    public var labelKey: LabelKey {
        switch self {
        case .cloud, .cloudInstead: .cloud
        case let .mac(_, _, online, _): online ? .mac : .macOff
        case let .macs(online): online ? .macs : .macsOff
        }
    }

    public var isDimmed: Bool {
        switch self {
        case .cloud, .cloudInstead: false
        case let .mac(_, _, online, _), let .macs(online): !online
        }
    }

    /// A missing snapshot is an unsettled or failed read. A present snapshot with
    /// no selection means that a cloud assistant is working in the cloud.
    ///
    /// Mac choice (design `mac-choice-1203` §1.2): for a Work selection the
    /// latest `served` receipt wins; else a named Mac is shown (dimmed when
    /// asleep); else Automatic predicts the first awake Mac in the platform's
    /// `ranked` order. Without a ranked order (an older Shell) several awake
    /// Macs read "your Macs", never the Mac the phone guesses.
    public static func resolve(home: AgentHomeSnapshot?, answering: AgentsResponse.Agent.Answering?,
                               work: WorkModelSelectionSnapshot?, macs: [WorkPlanMachine],
                               ranked: [NativeID]? = nil, served: AgentServedPlace? = nil) -> Self? {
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
        let planMacs = macs.filter { $0.plan == selection.plan }
        let serving = planMacs.filter { $0.models?.contains(selection.model) ?? true }
        let online = serving.filter(\.online)
        if let named = work.deviceServiceID {
            // A named Mac is never replaced by another Mac; a cloud answer means it was asleep.
            let fact = planMacs.first { $0.id == named }
            if served == .cloud { return .cloudInstead(ofMac: fact?.name.flatMap { $0.isEmpty ? nil : $0 }) }
            return Self.mac(name: fact?.name, online: fact?.online ?? false)
        }
        switch served {
        case let .mac(id)?:
            if let fact = planMacs.first(where: { $0.id == id }) {
                return Self.mac(name: fact.name, online: fact.online, automatic: serving.count >= 2)
            }
        case .cloud?:
            return .cloud
        case nil:
            break
        }
        if online.count == 1, let mac = online.first { return Self.mac(name: mac.name, online: true) }
        if online.count >= 2, let ranked,
           let first = ranked.lazy.compactMap({ id in online.first { $0.id == id } }).first {
            return Self.mac(name: first.name, online: true, automatic: true)
        }
        if serving.count == 1, let mac = serving.first { return Self.mac(name: mac.name, online: false) }
        return .macs(online: !online.isEmpty || serving.isEmpty)
    }

    private static func mac(name: String?, online: Bool, automatic: Bool = false) -> Self {
        let name = name.flatMap { $0.isEmpty ? nil : $0 }
        return .mac(name: name, machine: MachineKind(name: name), online: online, automatic: automatic)
    }
}

/// The place an `atum.agent-turns/1.7` `io.atum.served` receipt names, as the
/// place icon reads it (the chat layer parses the marker).
public enum AgentServedPlace: Hashable, Sendable {
    case mac(NativeID)
    case cloud
}
