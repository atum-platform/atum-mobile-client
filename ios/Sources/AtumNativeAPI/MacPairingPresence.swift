import Foundation

/// Whether the signed-in account has a Mac linked, as the live account reads
/// say (`REQ-NF4B-COMPANION-BRIDGES-01`). The iPhone's Mac companion bridges
/// (model picker, routines, a Mac action in chat, the post-first-win card)
/// draw only on `.confirmedNone`; anything the phone cannot verify is
/// `.unknown`, so a cold start, an offline phone or a degraded refresh never
/// asks someone who already has a Mac to install one.
public enum MacPairingPresence: Equatable, Sendable {
    /// Loading, offline, degraded, partly read or signed out. No bridge shows.
    case unknown
    /// A verified, non-degraded account read with no Mac anywhere. Contextual
    /// bridges may show.
    case confirmedNone
    /// At least one Mac is linked (online, sleeping, offline or stale). Every
    /// bridge leaves for good.
    case paired

    /// The facts the resolver reads, so the rule is testable without a live
    /// store. Built from `LiveModelBootstrapStore` by `macPairingPresence`.
    public struct Inputs: Equatable, Sendable {
        public var scopeCurrent: Bool
        public var accountConnections: AccountConnections?
        public var accountConnectionsState: PhoneModelPickerReadState?
        public var accountConnectionsDegraded: Bool
        public var chatGPTEnabled: Bool
        public var chatGPTState: PhoneModelPickerReadState?
        public var planMachines: [AccountPlan: [WorkPlanMachine]]
        public var planMachineStates: [AccountPlan: PhoneModelPickerReadState]
        /// Some assistant's home or plan machines name a Mac.
        public var agentOnMac: Bool

        public init(scopeCurrent: Bool,
                    accountConnections: AccountConnections? = nil,
                    accountConnectionsState: PhoneModelPickerReadState? = nil,
                    accountConnectionsDegraded: Bool = false,
                    chatGPTEnabled: Bool = false,
                    chatGPTState: PhoneModelPickerReadState? = nil,
                    planMachines: [AccountPlan: [WorkPlanMachine]] = [:],
                    planMachineStates: [AccountPlan: PhoneModelPickerReadState] = [:],
                    agentOnMac: Bool = false) {
            self.scopeCurrent = scopeCurrent
            self.accountConnections = accountConnections
            self.accountConnectionsState = accountConnectionsState
            self.accountConnectionsDegraded = accountConnectionsDegraded
            self.chatGPTEnabled = chatGPTEnabled
            self.chatGPTState = chatGPTState
            self.planMachines = planMachines
            self.planMachineStates = planMachineStates
            self.agentOnMac = agentOnMac
        }
    }

    /// Any verified Mac wins at once; zero Macs counts only from a complete,
    /// ready, non-degraded read; everything else is `.unknown`.
    public static func resolve(_ inputs: Inputs) -> Self {
        guard inputs.scopeCurrent else { return .unknown }
        let planOnMac = inputs.accountConnections?.connections
            .contains { $0.kind == .plan && !$0.devices.isEmpty } == true
        if planOnMac || inputs.chatGPTEnabled || inputs.planMachines.values.contains(where: { !$0.isEmpty })
            || inputs.agentOnMac {
            return .paired
        }
        let unsettled: (PhoneModelPickerReadState) -> Bool = { $0 == .loading || $0 == .failed }
        guard inputs.accountConnectionsState == .ready, inputs.accountConnections != nil,
              !inputs.accountConnectionsDegraded,
              let chatGPTState = inputs.chatGPTState, !unsettled(chatGPTState),
              !inputs.planMachineStates.values.contains(where: unsettled)
        else { return .unknown }
        return .confirmedNone
    }
}

@available(macOS 14.0, *)
public extension LiveModelBootstrapStore {
    /// The resolver's facts from this store's live, account-scoped state.
    var macPairingInputs: MacPairingPresence.Inputs {
        guard accountID != nil, isBoundScopeCurrent else { return .init(scopeCurrent: false) }
        let account = accountState.value
        let agentOnMac = entries.values.contains { entry in
            entry.homePlacementSummary?.deviceServiceID != nil
                || entry.planMachines.values.contains { !$0.isEmpty }
        }
        return .init(scopeCurrent: true,
                     accountConnections: account?.accountConnections,
                     accountConnectionsState: account?.accountConnectionsState,
                     accountConnectionsDegraded: accountState.degradedSources.contains(.accountConnections),
                     chatGPTEnabled: account?.chatGPT?.state == .enabled,
                     chatGPTState: account?.chatGPTState,
                     planMachines: accountPlanMachines,
                     planMachineStates: accountPlanMachineStates,
                     agentOnMac: agentOnMac)
    }

    /// Observable: reading it in a view body redraws when a Mac pairs, the
    /// account read settles or the account changes.
    var macPairingPresence: MacPairingPresence { MacPairingPresence.resolve(macPairingInputs) }

    /// A routine can run without a Mac: a Mac is linked, or OpenCode Go is
    /// connected in the cloud. The routines bridge shows only when this is
    /// false and presence is `.confirmedNone`.
    var hasRoutineSubscription: Bool {
        Self.hasRoutineSubscription(presence: macPairingPresence, account: accountState.value)
    }

    static func hasRoutineSubscription(presence: MacPairingPresence, account: PhoneSubscriptionAccount?) -> Bool {
        presence == .paired
            || AccountConnectionsView.openCodeGoConnected(account?.accountConnections)
            || account?.openCodeGo?.state == .connected
    }
}
