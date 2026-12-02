import Foundation

/// The "Runs on" section of the model sheet (`atum.work-route/1.5`, design
/// `mac-choice-1203` §1.3): Automatic, then each of the saved plan's Macs in
/// the platform's one Automatic order. Drawn only when that plan ranks two or
/// more Macs; with one Mac there is no choice, so there is no section.
extension PhoneModelPickerProjection {
    public struct WorkRunsOn: Equatable, Sendable {
        public struct Mac: Equatable, Sendable, Identifiable {
            public let id: NativeID
            /// The owner-visible name; nil draws "a Mac".
            public let name: String?
            public let machine: AgentPlaceProjection.MachineKind
            /// Asleep or offline: still selectable, marked "Asleep".
            public let asleep: Bool
        }

        public let plan: AccountPlan
        public let macs: [Mac]
        public let chosen: WorkMacChoice
        /// Automatic's choice right now: the best-ranked Mac that is awake
        /// (the agent applies liveness the same way at turn time).
        public var now: Mac? { macs.first { !$0.asleep } }

        public func isChosen(_ mac: Mac) -> Bool { chosen == .mac(mac.id) }
    }

    /// Nil hides the section: no saved Work selection, a Shell that sends no
    /// ranked `machines`, or fewer than two Macs. A ranked Mac the facts read
    /// does not describe (or a failed facts read) is drawn unnamed and asleep
    /// rather than hidden, so the list always matches the platform's order.
    public static func workRunsOn(state: PhoneModelPickerWorkSelectionState?) -> WorkRunsOn? {
        guard let state, let snapshot = state.readySnapshot, let selection = snapshot.selection,
              let ranked = state.planEligibility?.plans.first(where: { $0.plan == selection.plan.rawValue })?.machines,
              ranked.count >= 2 else { return nil }
        let facts = Dictionary((state.planMachines ?? []).filter { $0.plan == selection.plan }.map { ($0.id, $0) },
                               uniquingKeysWith: { first, _ in first })
        let macs = ranked.map { id -> WorkRunsOn.Mac in
            let fact = facts[id]
            let name = fact?.name.flatMap { $0.isEmpty ? nil : $0 }
            return .init(id: id, name: name, machine: .init(name: name), asleep: !(fact?.online ?? false))
        }
        // The server clears a choice that can no longer serve; a stale one reads as Automatic.
        let chosen: WorkMacChoice = snapshot.deviceServiceID.flatMap { id in ranked.contains(id) ? .mac(id) : nil }
            ?? .automatic
        return .init(plan: selection.plan, macs: macs, chosen: chosen)
    }
}
