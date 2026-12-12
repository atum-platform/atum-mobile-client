import AtumChat
import Foundation

/// Pure phone presentation derived only from decoded model-choice contracts.
/// It creates no provider account or remote route identity.
public enum PhoneModelPickerProjection {
    public struct WorkPlanHandoff: Equatable, Sendable, Identifiable {
        public enum Reason: Equatable, Sendable { case openOnMac }

        public let plan: AccountPlan
        public let models: [AccountConnectionModel]
        public var id: AccountPlan { plan }
        public var reason: Reason { .openOnMac }

        public init(plan: AccountPlan, models: [AccountConnectionModel]) {
            self.plan = plan
            self.models = models
        }
    }

    /// Why a plan Work reports on a Mac is listed read-only, in desktop's
    /// words (`model-picker.tsx` :458 `planReadReason`, drawn on every relay
    /// pick's row while the agent's plans are not read): `.loading` ("Loading
    /// models…") while this picker's Work read is pending; `.notReady`
    /// ("Couldn't reach this assistant's connections. Check Connections and
    /// try again.") on a picker with no Work read at all, as desktop says
    /// without `readAgentPlans`; nil once the read settled, a value or a
    /// failure (desktop `agentPlans` `null`), when `workRelayGreyed` speaks.
    public static func workPlanReadReason(readsWork: Bool,
                                          eligibility: PhoneModelPickerReadState?) -> Row.Unavailable? {
        guard readsWork else { return .notReady }
        switch eligibility {
        case .ready?, .failed?: return nil
        case .loading?, .unavailable?, nil: return .loading
        }
    }

    /// Why a plan's rows are greyed once the Work read settled (desktop
    /// `relay-view.ts` `WorkRelayGreyed`). Only the two a phone can reach:
    /// `allow`, `google` and `encrypted` are not drawn by desktop for a relay
    /// pick (`workRelayPickerView` never returns them).
    public enum WorkRelayGreyed: String, CaseIterable, Equatable, Sendable {
        /// "Plan unavailable. Connect this Mac to Atum Work."
        case unavailable
        /// "Not connected on any of your Macs", with Connect.
        case connect
    }

    /// Desktop `workRelayPickerView` (`relay-view.ts`): `unavailable` when the
    /// plans are not published (`agentPlans` `null`, here a cold failed read with
    /// no prior verified eligibility, or the read's own `unavailable`), `connect`
    /// when the plan is not connected (the read's `connect`, or the plan absent
    /// from it), nil when it can be picked or while the read has not settled
    /// (`planReadReason` speaks then).
    ///
    /// SWR reliability rule (`REQ-MOBILE-RELAY-10X-FULL-01`): when a background
    /// refresh fails transiently over a previously verified `planEligibility`
    /// snapshot (`isEligibilityStale`), evaluate the verified snapshot instead
    /// of collapsing a working selectable plan into `.unavailable`.
    public static func workRelayGreyed(_ plan: AccountPlan,
                                       state: PhoneModelPickerWorkSelectionState?) -> WorkRelayGreyed? {
        guard let state else { return nil }
        switch state.eligibilityState {
        case .failed:
            guard let cached = state.planEligibility else { return .unavailable }
            return evaluatedRelayGreyed(plan, in: cached)
        case .ready:
            guard let read = state.planEligibility else { return .unavailable }
            return evaluatedRelayGreyed(plan, in: read)
        case .loading, .unavailable:
            return nil
        }
    }

    private static func evaluatedRelayGreyed(_ plan: AccountPlan,
                                             in read: WorkPlanEligibilitySnapshot) -> WorkRelayGreyed? {
        guard let row = read.plans.first(where: { $0.plan == plan.rawValue }) else { return .connect }
        switch row.status {
        case .selectable: return nil
        case .connect: return .connect
        case .unavailable: return .unavailable
        }
    }

    /// Composer-chip counterpart of `workRelayGreyed`: never flashes a danger
    /// warning glyph over a valid cached/active Work model during a transient
    /// eligibility refresh failure (including cold-launch SWR hydration before
    /// the first live eligibility read succeeds). Genuine server `.ready`
    /// responses (`.connect` / `.unavailable`) and turn fallbacks still warn.
    public static func chipWorkRelayGreyed(_ plan: AccountPlan,
                                           state: PhoneModelPickerWorkSelectionState?,
                                           hasCachedModel: Bool = false) -> WorkRelayGreyed? {
        guard let state else { return nil }
        if state.eligibilityState == .failed {
            if let cached = state.planEligibility {
                return evaluatedRelayGreyed(plan, in: cached)
            }
            return hasCachedModel ? nil : .unavailable
        }
        return workRelayGreyed(plan, state: state)
    }

    /// `workRelayGreyed` for every plan this read greys.
    public static func workRelayGreyed(state: PhoneModelPickerWorkSelectionState?)
        -> [AccountPlan: WorkRelayGreyed] {
        var greyed: [AccountPlan: WorkRelayGreyed] = [:]
        for plan in AccountPlan.allCases {
            if let reason = workRelayGreyed(plan, state: state) { greyed[plan] = reason }
        }
        return greyed
    }

    public struct WorkRow: Equatable, Sendable, Identifiable {
        public let id: WorkModelSelection
        public let displayName: String
        public let selected: Bool
        public let selectable: Bool
        /// The Macs that list this model (a Mac that lists no models serves
        /// the whole plan), as desktop's plan rows carry them (`bf9d4732`).
        public var machines: [WorkPlanMachine] = []
        public var connectionID: String { id.plan == .codex ? "chatgpt_plan" : id.plan.pickerID }
        /// Desktop `macsOff`: Macs are known and every one is off, so nothing
        /// could answer with this model now. The row waits.
        public var macsOff: Bool { !machines.isEmpty && machines.allSatisfy { !$0.online } }
    }

    /// The Work identity includes the plan even when two catalogs report the
    /// same model ID. A saved model stays visible if its catalog omits it.
    /// A model whose Macs are all off is listed but cannot be chosen
    /// (desktop `ready = selectable && !macsOff`).
    public static func workRows(state: PhoneModelPickerWorkSelectionState?) -> [WorkRow] {
        guard let state else { return [] }
        let current = state.readySnapshot?.selection
        var rows = state.selectableModels.filter {
            SubscriptionModelListing.isListed($0.choice.model, plan: $0.choice.plan)
        }.map { model in
            let name = ModelDisplayName.name(model: model.choice.model, displayName: model.name)
            let machines = (state.planMachines[model.choice.plan] ?? []).filter {
                $0.models.map { listed in listed.contains(model.choice.model) } ?? true
            }
            let machineState = state.planMachineStates[model.choice.plan]
            let machinesVisible = machineState == nil || machineState == .ready
            let machinesConfirmed = machinesVisible && !state.degradedMachinePlans.contains(model.choice.plan)
            let macsOff = machinesConfirmed && !machines.isEmpty && machines.allSatisfy { !$0.online }
            let canSelect = state.eligibilityState == .ready && !state.isEligibilityDegraded && !macsOff
            return WorkRow(id: model.choice, displayName: name,
                           selected: current?.matchesModel(model.choice) == true, selectable: canSelect,
                           machines: machinesVisible ? machines : [])
        }
        if let saved = state.snapshot?.selection, SubscriptionModelListing.isListed(saved.model, plan: saved.plan),
           !rows.contains(where: { $0.id.matchesModel(saved) }),
           let identity = WorkModelSelection(plan: saved.plan, model: saved.model) {
            let modelName = ModelDisplayName.destinationLabel(model: saved.model)
            rows.append(.init(id: identity, displayName: "\(saved.plan.productName) · \(modelName)",
                              selected: saved == current, selectable: false))
        }
        return rows
    }

    /// The Work model that answers, as the composer chip and the card's
    /// Model row name it (desktop #143 `relayCurrentName`): the eligible
    /// catalog's display name, the account catalog's label for a saved model
    /// outside eligibility, or readable words for the id.
    public struct WorkFace: Equatable, Sendable {
        public let selection: WorkModelSelection
        public let name: String
        public var plan: AccountPlan { selection.plan }
    }

    public static func workFace(_ selection: WorkModelSelection?, reported: [WorkPlanHandoff],
                                state: PhoneModelPickerWorkSelectionState? = nil) -> WorkFace? {
        guard let selection else { return nil }
        let model = selection.plan == .codex ? SubscriptionModelListing.baseModel(selection.model) : selection.model
        let eligible = state?.selectableModels.first { $0.choice.plan == selection.plan && $0.choice.model == model }
        let listed = reported.first { $0.plan == selection.plan }?.models
            .first { $0.id.utf8.elementsEqual(model.utf8) }
        let label = ModelDisplayName.showable(eligible?.name) ?? ModelDisplayName.showable(listed?.displayName)
        guard let name = ModelDisplayName.resolved(model: model, displayName: label) else { return nil }
        return WorkFace(selection: selection, name: name)
    }

    /// The Work selection the phone last read for this assistant. A cached
    /// one still names the model during a refresh or after a failed read, as
    /// the W4-Y1 contract allows; only `readySnapshot` makes a row Current.
    public static func answeringWork(_ state: PhoneModelPickerWorkSelectionState?) -> WorkModelSelection? {
        state?.snapshot?.selection
    }

    /// The destination ledger cannot confirm the state of the Work record.
    public static func cloudSelectionConfirmed(work: PhoneModelPickerWorkSelectionState?,
                                               expectsWork: Bool) -> Bool {
        guard expectsWork else { return true }
        guard let work, let snapshot = work.readySnapshot else { return false }
        if case .saving = work.saveState { return false }
        return snapshot.selection == nil
    }

    /// Display-only SWR variant of `cloudSelectionConfirmed` for the composer chip
    /// and assistant card (never used for writes): when a verified nil Work snapshot
    /// was already read and a background refresh is merely loading or transiently
    /// failed/stale, keep showing the valid cloud model instead of blanking or flashing error.
    public static func cloudFaceConfirmedForDisplay(work: PhoneModelPickerWorkSelectionState?,
                                                    expectsWork: Bool) -> Bool {
        guard expectsWork else { return true }
        if cloudSelectionConfirmed(work: work, expectsWork: true) { return true }
        guard let work, let snapshot = work.snapshot, snapshot.selection == nil else { return false }
        if case .saving = work.saveState { return false }
        return work.readState == .loading || work.readState == .failed || work.isSelectionStale
    }

    /// True ONLY when the composer chip has no cached, remembered, or active model
    /// at all, no bounded silent retry is still in flight, and a cold read settled
    /// as failed. Never flashes an error indicator over a valid cached/active model.
    public static func shouldShowChipColdError(
        shown: ChipShown?,
        destinationReadState: PhoneModelPickerReadState,
        workReadState: PhoneModelPickerReadState?,
        workHasSnapshot: Bool,
        expectsWork: Bool,
        aiConsentAllowed: Bool,
        retryingSilently: Bool
    ) -> Bool {
        guard shown == nil, !retryingSilently else { return false }
        if destinationReadState == .loading { return false }
        if expectsWork, aiConsentAllowed, workReadState == .loading { return false }
        let coldWorkFailed = expectsWork && aiConsentAllowed && workReadState == .failed && !workHasSnapshot
        return destinationReadState == .failed || coldWorkFailed
    }

    /// While a Work model answers, no cloud row is Current (desktop
    /// `!relayCurrent`), so tapping Atum's or a subscription's row is a real,
    /// explicit switch. Nothing here writes: the server clears the Work choice
    /// only when the owner picks a cloud row (work-route v1.3 §151-153).
    public static func yieldingToWork(_ rows: [Row], answering work: WorkModelSelection?) -> [Row] {
        guard work != nil else { return rows }
        return rows.map { $0.selected ? $0.selecting(false) : $0 }
    }

    public struct Row: Equatable, Sendable {
        /// A small status word drawn beside a model's name. Only data a
        /// phone-visible contract carries is ever drawn: Atum names its default
        /// model. No contract carries a "legacy" flag, so there is no such badge;
        /// the day one does, it is one more case here and one more word in the view.
        public enum Badge: Equatable, Sendable {
            case `default`
        }

        /// Why a subscription's model is listed but cannot be chosen now.
        public enum Unavailable: Equatable, Sendable {
            case loading
            case failed
            case notReady
            case signedOut
        }

        public let favoriteID: String?
        public let source: ManagedModelDestinationSource
        public let model: String
        public let displayName: String
        public let selected: Bool
        /// The saved destination route, even while the checkmark is withheld.
        public let isSavedChoice: Bool
        public let selectable: Bool
        public let badges: [Badge]
        /// 2.4 uses the opaque connection ref so two same-kind connections do
        /// not collapse. Older model-choice rows keep deriving this from source.
        public let explicitConnectionID: String?
        /// A closed, sanitized provider label from the Mac catalog. It never
        /// contains an account name or credential-derived identifier.
        public let connectionLabel: String?
        /// Atum's own one-line description of the model. Nil for a connection's model.
        public let tagline: ManagedModelLineup.Tagline?
        /// An Atum row whose offer has not named its model yet. The view draws a
        /// neutral word for it; no built-in name ever stands in (owner, 2026-11-29).
        public let namePending: Bool
        /// A model that answers through an account subscription. It is drawn
        /// in the Subscriptions group, not in a connection's section.
        public let isSubscription: Bool
        /// The level a pick of this subscription model writes. Nil for every
        /// row the phone cannot write as a subscription.
        public let subscriptionEffort: ManagedModelEffort?
        /// Set when a subscription's model is drawn but cannot be chosen now.
        public let unavailable: Unavailable?

        public init(favoriteID: String?,
                    source: ManagedModelDestinationSource,
                    model: String,
                    displayName: String,
                    selected: Bool,
                    selectable: Bool,
                    isSavedChoice: Bool = false,
                    badges: [Badge] = [],
                    connectionID: String? = nil,
                    connectionLabel: String? = nil,
                    tagline: ManagedModelLineup.Tagline? = nil,
                    namePending: Bool = false,
                    isSubscription: Bool = false,
                    subscriptionEffort: ManagedModelEffort? = nil,
                    unavailable: Unavailable? = nil) {
            self.favoriteID = favoriteID
            self.source = source
            self.model = model
            self.displayName = displayName
            self.selected = selected
            self.isSavedChoice = isSavedChoice
            self.selectable = selectable
            self.badges = badges
            explicitConnectionID = connectionID
            self.connectionLabel = connectionLabel
            self.tagline = tagline
            self.namePending = namePending
            self.isSubscription = isSubscription
            self.subscriptionEffort = subscriptionEffort
            self.unavailable = unavailable
        }

        /// The connection this row answers through. A section, the filter and a
        /// row's list identity all use it; it names no account, route or credential.
        public var connectionID: String {
            if let explicitConnectionID { return explicitConnectionID }
            return switch source {
            case .atum: "atum"
            case .chatGPTPlan: "chatgpt_plan"
            case .opencodeGo: "opencode_go"
            case let .ownKey(provider): "own_key:" + provider
            }
        }

        /// A list identity that two connections' same-named models never share.
        public var stableID: String { connectionID + "\u{0}" + model }

        /// Preserve the established model-only UI-test identifier for legacy
        /// rows. Catalog rows add their opaque connection ref, without a NUL.
        public var accessibilityID: String {
            guard explicitConnectionID != nil else { return model }
            return connectionID + "." + model.replacingOccurrences(of: "/", with: "_")
        }

        /// The same row drawn read-only: not current, not choosable and with no
        /// Default word, as while the destination readback is not ready (W4-X2).
        public func readOnly() -> Row {
            Row(favoriteID: favoriteID, source: source, model: model,
                displayName: displayName, selected: false, selectable: false, isSavedChoice: isSavedChoice,
                badges: [], connectionID: explicitConnectionID,
                connectionLabel: connectionLabel, tagline: tagline, namePending: namePending,
                isSubscription: isSubscription, subscriptionEffort: nil,
                unavailable: unavailable)
        }

        /// The same row with the current mark moved by a pick in flight.
        public func selecting(_ selected: Bool) -> Row {
            Row(favoriteID: favoriteID, source: source, model: model,
                displayName: displayName, selected: selected, selectable: selectable, isSavedChoice: isSavedChoice,
                badges: badges, connectionID: explicitConnectionID,
                connectionLabel: connectionLabel, tagline: tagline, namePending: namePending,
                isSubscription: isSubscription, subscriptionEffort: subscriptionEffort,
                unavailable: unavailable)
        }
    }

    /// The lineup's selectable rows come from the 1.1 offer.
    public static func cloud(_ snapshot: ManagedModelSnapshot, names cached: ManagedModelNames = .init(),
                             selectedAtumModel: String? = nil) -> [Row] {
        let offers = Dictionary(uniqueKeysWithValues: snapshot.models.map { ($0.alias, $0) })
        let names = ManagedModelNames(offer: snapshot, cached: cached.all)
        let selected = names.pickerAlias(for: selectedAtumModel ?? snapshot.choice.model)
        return lineupRows(names: names, selected: selected) { alias in
            let ready = offers[alias]?.eligibility == .ready && offers[alias]?.selectionEffort != nil
            return (selectable: ready, badges: ready && alias == ManagedModelLineup.defaultAlias ? [.default] : [])
        }
    }

    /// A Mac's 1.3 choice may name Atum, ChatGPT Plan, or one of that Mac's
    /// own-key providers. Only Atum aliases are selectable without a separate
    /// controller-backed catalog. A saved external choice remains visible by
    /// its actual source and model and is never relabelled as the recommendation.
    public static func mac(_ snapshot: ManagedModelDestinationSnapshot,
                           destination: ManagedModelDestinationID,
                           names: ManagedModelNames = .init()) -> [Row] {
        guard !destination.isCloud,
              let saved = snapshot.choice(for: destination) else { return [] }
        var rows: [Row] = []

        if saved.source != .atum, SubscriptionModelListing.isListed(saved.model, source: saved.source) {
            rows.append(Row(
                favoriteID: nil,
                source: saved.source,
                model: saved.model,
                // The desktop card's words for a saved external model
                // (`matrixModelDestinationsView` `external.modelLabel`).
                displayName: ModelDisplayName.destinationLabel(model: saved.model),
                selected: true,
                selectable: false,
                isSavedChoice: true,
                isSubscription: saved.source.isSubscription
            ))
        }

        let selected = saved.source == .atum ? names.pickerAlias(for: saved.model) : nil
        rows.append(contentsOf: lineupRows(names: names, selected: selected) { alias in
            let canWrite = ManagedModelLineup.servedAliases.contains(alias)
                && snapshot.atumWriteEffort(for: destination, model: alias) != nil
            return (selectable: canWrite,
                    badges: canWrite && alias == snapshot.recommended.model ? [.default] : [])
        })
        return rows
    }

    /// One 1.3 destination. Cloud remains Atum-only and uses the separately
    /// decoded 1.1 eligibility set; Mac behavior retains truthful external
    /// readback while exposing only Atum aliases for selection.
    /// `destinationReady` false (a readback still loading or failed, so the
    /// snapshot may be stale) draws every row read-only and unchecked (W4-X2).
    public static func destination(_ snapshot: ManagedModelDestinationSnapshot,
                                   destination: ManagedModelDestinationID,
                                   cloudEligibleAliases: Set<String>,
                                   selectedAtumModel: String? = nil,
                                   destinationReady: Bool = true,
                                   names: ManagedModelNames = .init()) -> [Row] {
        let rows = destination.isCloud
            ? cloudDestinationRows(snapshot, destination: destination, selectedAtumModel: selectedAtumModel,
                                   names: names) {
                ManagedModelLineup.servedAliases.contains($0) && cloudEligibleAliases.contains($0)
                    && snapshot.atumWriteEffort(for: destination, model: $0) != nil
            }
            : mac(snapshot, destination: destination, names: names)
        return destinationReady ? rows : rows.map { $0.readOnly() }
    }

    private static func cloudDestinationRows(_ snapshot: ManagedModelDestinationSnapshot,
                                             destination: ManagedModelDestinationID,
                                             selectedAtumModel: String?,
                                             names: ManagedModelNames,
                                             canSelect: (String) -> Bool) -> [Row] {
        let saved = snapshot.choice(for: destination)
        // A saved subscription is the current row in its own group; no Atum
        // row is checked for it. With no saved choice the recommendation is.
        let selected: String?
        if let selectedAtumModel {
            selected = selectedAtumModel
        } else if let saved {
            selected = saved.source == .atum ? saved.model : nil
        } else {
            selected = snapshot.recommended.model
        }
        return lineupRows(names: names, selected: selected.map(names.pickerAlias)) { alias in
            let eligible = canSelect(alias)
            return (selectable: eligible, badges: eligible && alias == snapshot.recommended.model ? [.default] : [])
        }
    }

    /// The composer's conversation picker. The 1.3/1.4 snapshot is the
    /// authority for the cloud destination's saved choice and subscriptions;
    /// the 1.1 offer is only eligibility and thinking levels. Either one alone
    /// still yields the full Atum line-up, so a missing older read never
    /// removes the picker. With neither read there is nothing to draw.
    /// `destinationReady` false (the destination readback is loading or has
    /// failed) keeps the line-up visible but read-only and unchecked: neither
    /// the 1.1 offer nor a cached 1.3 snapshot may stand in for it (W4-X2).
    public static func conversation(offer: ManagedModelSnapshot?,
                                    destination: ManagedModelDestinationSnapshot?,
                                    destinationID: ManagedModelDestinationID,
                                    cloudEligibleAliases: Set<String>? = nil,
                                    selectedAtumModel: String? = nil,
                                    destinationReady: Bool = true,
                                    names cached: ManagedModelNames = .init()) -> [Row] {
        let rows = conversationRows(offer: offer, destination: destination, destinationID: destinationID,
                                    cloudEligibleAliases: cloudEligibleAliases,
                                    selectedAtumModel: selectedAtumModel,
                                    names: ManagedModelNames(offer: offer, cached: cached.all))
        return destinationReady ? rows : rows.map { $0.readOnly() }
    }

    private static func conversationRows(offer: ManagedModelSnapshot?,
                                         destination: ManagedModelDestinationSnapshot?,
                                         destinationID: ManagedModelDestinationID,
                                         cloudEligibleAliases: Set<String>?,
                                         selectedAtumModel: String?,
                                         names: ManagedModelNames) -> [Row] {
        guard let destination else {
            guard let offer else { return [] }
            return cloud(offer, names: names, selectedAtumModel: selectedAtumModel)
        }
        guard destinationID.isCloud else { return mac(destination, destination: destinationID, names: names) }
        var fallbackAliases = cloudEligibleAliases ?? []
        if offer == nil, fallbackAliases.isEmpty { fallbackAliases.insert(ManagedModelLineup.defaultAlias) }
        return cloudDestinationRows(destination, destination: destinationID, selectedAtumModel: selectedAtumModel,
                                    names: names) { alias in
            if let model = offer?.models.first(where: { $0.alias == alias }) {
                return model.eligibility == .ready && model.selectionEffort != nil
            }
            return fallbackAliases.contains(alias) && destination.atumWriteEffort(for: destinationID, model: alias) != nil
        }
    }

    /// Cloud subscription rows come from independent plan catalogs. A saved
    /// choice can still name a read-only row during a failed or incomplete read.
    /// The destination readback, current catalog and settled Work route
    /// agree before the cloud gets a checkmark.
    public static func subscriptions(_ snapshot: ManagedModelDestinationSnapshot?,
                                     destination: ManagedModelDestinationID,
                                     account: PhoneSubscriptionAccount? = nil,
                                     destinationReady: Bool = true,
                                     cloudSelectionConfirmed: Bool = true) -> [Row] {
        let saved = snapshot?.choices.first { $0.destination == destination && $0.source.isSubscription
            && SubscriptionModelListing.isListed($0.model, source: $0.source) }
        guard destination.isCloud else {
            return saved.map { [savedRow($0, selected: destinationReady, unavailable: nil)] } ?? []
        }

        func planRows(_ source: ManagedModelDestinationSource,
                      models: [SubscriptionModelDescriptor], state: PhoneModelPickerReadState?,
                      unavailable: Row.Unavailable?) -> [Row] {
            let savedModel = saved?.source == source ? saved : nil
            let ready = state == .ready && snapshot != nil && destinationReady
            let reason: Row.Unavailable? = switch state {
            case .loading?: .loading
            case .failed?: .failed
            default: unavailable
            }
            let listed = models.filter { SubscriptionModelListing.isListed($0.id, source: source) }
            var rows = listed.map { model in
                let matchesSaved = savedModel?.model == model.id
                let effort = ready ? model.writeEffort : nil
                let selected = ready && cloudSelectionConfirmed && matchesSaved
                return Row(favoriteID: nil, source: source, model: model.id,
                           displayName: ModelDisplayName.name(model: model.id, displayName: model.displayName),
                           selected: selected, selectable: !selected && effort != nil, isSavedChoice: matchesSaved,
                           isSubscription: true, subscriptionEffort: effort,
                           unavailable: matchesSaved ? reason : nil)
            }
            if let savedModel, !rows.contains(where: { $0.model == savedModel.model }) {
                rows.append(savedRow(savedModel, selected: false, unavailable: reason))
            }
            return rows
        }

        let relay = account?.chatGPT
        let go = account?.openCodeGo
        return planRows(.chatGPTPlan, models: relay?.models ?? [], state: account?.chatGPTState,
                        unavailable: relay?.state == .disabled ? .notReady : nil)
            + planRows(.opencodeGo, models: go?.state == .connected ? go?.models ?? [] : [],
                       state: account?.openCodeGoState,
                       unavailable: go?.state == .disconnected ? .signedOut : nil)
    }

    private static func savedRow(_ choice: ManagedModelDestinationChoice, selected: Bool,
                                 unavailable: Row.Unavailable?) -> Row {
        Row(favoriteID: nil, source: choice.source, model: choice.model,
            displayName: ModelDisplayName.name(model: choice.model),
            selected: selected, selectable: false, isSavedChoice: true, isSubscription: true, unavailable: unavailable)
    }

    /// The write boundary for a subscription pick, as `canSelectAtumModel` is
    /// for Atum's: the latest snapshot and account status still list the
    /// model as choosable on the cloud.
    public static func canSelectSubscription(_ row: Row,
                                             snapshot: ManagedModelDestinationSnapshot,
                                             account: PhoneSubscriptionAccount?,
                                             cloudSelectionConfirmed: Bool = true) -> ManagedModelEffort? {
        let destination = try! ManagedModelDestinationID("cloud")
        return subscriptions(snapshot, destination: destination, account: account,
                             cloudSelectionConfirmed: cloudSelectionConfirmed).first {
            $0.source == row.source && $0.model == row.model && $0.selectable && !$0.selected
        }?.subscriptionEffort
    }

    /// The two served aliases and any separately named saved alias. The row
    /// keeps the alias the writer will use. ASC 2.5.19 / 2.1 (1.0.12): the
    /// picker carries no announced, not-yet-served model, so nothing in it can
    /// read "Coming soon".
    private static func lineupRows(
        names: ManagedModelNames,
        selected: String?,
        _ state: (String) -> (selectable: Bool, badges: [Row.Badge])
    ) -> [Row] {
        var aliases = ManagedModelLineup.servedAliases
        if let selected, !aliases.contains(selected) {
            aliases.append(selected)
        }
        return aliases.map { alias in
            let value = state(alias)
            let name = names[alias].flatMap { isKnownChipName($0) ? $0 : nil }
            return Row(favoriteID: alias, source: .atum, model: alias,
                       displayName: name ?? "", selected: alias == selected,
                       selectable: value.selectable && name != nil, badges: name == nil ? [] : value.badges,
                       tagline: ManagedModelLineup.tagline(for: alias), namePending: name == nil)
        }
    }

    /// The write boundary used by the phone UI. A Mac remains selectable only
    /// while the latest decoded 1.3 snapshot still contains that exact active
    /// destination; a conflict readback that removes it closes the boundary.
    public static func canSelectAtumModel(_ model: String,
                                          snapshot: ManagedModelDestinationSnapshot,
                                          destination: ManagedModelDestinationID,
                                          cloudEligibleAliases: Set<String>,
                                          names: ManagedModelNames = .init()) -> Bool {
        PhoneModelPickerProjection.destination(
            snapshot,
            destination: destination,
            cloudEligibleAliases: cloudEligibleAliases,
            names: names
        ).contains {
            $0.source == .atum && $0.model == model && $0.selectable && !$0.selected
        }
    }

    // MARK: - The composer chip

    /// What the composer chip draws: its name, provider mark and any known
    /// reason the named plan cannot answer right now (desktop `chipDown`).
    public struct ChipFace: Equatable, Sendable {
        public enum PlanUnavailable: Equatable, Sendable {
            case noMac
            case reconnect
        }

        public let name: String
        public let source: ManagedModelDestinationSource
        public let model: String?
        public let connectionLabel: String?
        public let planUnavailable: PlanUnavailable?
        /// Optional reasoning effort carried by a durable cached chip face so
        /// frame 0 renders provider mark + model name + reasoning effort before
        /// the live offer read lands.
        public let effort: ManagedModelEffort?

        public init(name: String, source: ManagedModelDestinationSource, model: String? = nil,
                    connectionLabel: String? = nil,
                    planUnavailable: PlanUnavailable? = nil,
                    effort: ManagedModelEffort? = nil) {
            self.name = name
            self.source = source
            self.model = model
            self.connectionLabel = connectionLabel
            self.planUnavailable = planUnavailable
            self.effort = effort
        }

        fileprivate init(subscription row: Row) {
            let reason: PlanUnavailable? = switch row.unavailable {
            case .notReady: .noMac
            case .signedOut: .reconnect
            default: nil
            }
            self.init(name: row.displayName, source: row.source, model: row.model, connectionLabel: row.connectionLabel,
                      planUnavailable: reason)
        }
    }

    /// A replay can return a snapshot ahead of the write receipt. Keep the
    /// tapped row's catalog metadata only if the returned cloud choice names it.
    public static func settledDestinationPick(_ row: Row, destination: ManagedModelDestinationSnapshot) -> Row? {
        guard let saved = destination.choice(for: cloudID),
              saved.source == row.source, saved.model == row.model else { return nil }
        return row.selecting(true)
    }

    /// A row a pick wrote, with the readbacks it was made over. The chip names
    /// it at once, before the server's next read, and only until a newer
    /// authoritative read says something else is saved.
    public struct ChipPick: Equatable, Sendable {
        public let row: Row
        /// The 1.3+ destination revision the composer held when the pick
        /// landed; nil when it held none.
        public let destinationRevision: Int64?
        /// The 1.1 offer revision the composer held when the pick landed.
        public let offerRevision: Int64?

        public init(row: Row, destinationRevision: Int64?, offerRevision: Int64?) {
            self.row = row
            self.destinationRevision = destinationRevision
            self.offerRevision = offerRevision
        }
    }

    /// The pick, unless a readback newer than it names another saved choice.
    /// The 1.3+ destination is the authority for the cloud's choice (a
    /// subscription or an Atum model); the 1.1 offer also answers for an Atum
    /// pick. A readback no newer than the pick (the same revision, or a 1.1
    /// write the destination read has not caught up with) never drops it.
    public static func reconciled(_ pick: ChipPick?,
                                  destination: ManagedModelDestinationSnapshot?,
                                  offer: ManagedModelSnapshot?) -> ChipPick? {
        guard let pick else { return nil }
        if let destination, destination.revision > pick.destinationRevision ?? .min {
            let saved = destination.choice(for: cloudID)
            let agrees = saved.map { $0.source == pick.row.source && $0.model == pick.row.model }
                ?? (pick.row.source == .atum && pick.row.model == destination.recommended.model)
            if !agrees { return nil }
        }
        if pick.row.source == .atum, let offer, offer.revision > pick.offerRevision ?? .min,
           offer.choice.model != pick.row.model {
            return nil
        }
        return pick
    }

    /// The chip's face for the cloud conversation (desktop `chipLabel` and
    /// `chipRoute`). A pick still current wins; Atum's line-up is named by the
    /// offer. A subscription model is named by the row the list draws
    /// for it (`subscriptions`): the account's catalog name when that status is
    /// loaded (desktop `relayCurrentName`), else the desktop's words for an
    /// id-only entry, never its raw id. Its mark is matched from that same row.
    /// Nil while nothing names the choice.
    public static func chip(pick: ChipPick?,
                            destination: ManagedModelDestinationSnapshot?,
                            offer: ManagedModelSnapshot?,
                            account: PhoneSubscriptionAccount? = nil,
                            names cached: ManagedModelNames = .init()) -> ChipFace? {
        let names = ManagedModelNames(offer: offer, cached: cached.all)
        if let row = reconciled(pick, destination: destination, offer: offer)?.row {
            if row.source == .atum {
                guard let name = names[row.model] else { return nil }
                return ChipFace(name: name, source: .atum, model: row.model, connectionLabel: row.connectionLabel)
            }
            if let listed = listedSubscription(row.source, model: row.model, destination: destination, account: account) {
                return ChipFace(subscription: listed)
            }
            guard let name = ModelDisplayName.resolved(model: row.model, displayName: row.displayName) else { return nil }
            return ChipFace(name: name, source: row.source, model: row.model, connectionLabel: row.connectionLabel)
        }
        if let saved = destination?.choice(for: cloudID) {
            if saved.source == .atum {
                guard let name = names[saved.model] else { return nil }
                return ChipFace(name: name, source: .atum, model: saved.model)
            }
            if let listed = listedSubscription(saved.source, model: saved.model,
                                               destination: destination, account: account) {
                return ChipFace(subscription: listed)
            }
            let model = saved.source == .chatGPTPlan ? SubscriptionModelListing.baseModel(saved.model) : saved.model
            guard let name = ModelDisplayName.resolved(model: model) else { return nil }
            return ChipFace(name: name, source: saved.source, model: saved.model)
        }
        // A destination with no saved choice carries only a recommendation.
        guard let offer, let name = names[offer.choice.model] else { return nil }
        return ChipFace(name: name, source: .atum, model: offer.choice.model)
    }

    /// The subscription row the conversation picker lists for this model once
    /// the account's status is loaded, so the chip and the list never name one
    /// model two ways. Nil before that read: a pick keeps its own row's name.
    private static func listedSubscription(_ source: ManagedModelDestinationSource, model: String,
                                           destination: ManagedModelDestinationSnapshot?,
                                           account: PhoneSubscriptionAccount?) -> Row? {
        guard source.isSubscription, let destination, let account,
              !ModelDisplayName.isRetiredMoniker(model) else { return nil }
        return subscriptions(destination, destination: cloudID, account: account).first {
            $0.source == source && $0.model == model
        }
    }

    private static var cloudID: ManagedModelDestinationID { try! ManagedModelDestinationID("cloud") }

    // MARK: - Thinking level and the way back to Atum

    /// The thinking levels the server offers for the model that answers now, for
    /// the conversation picker: what the 1.1 offer lists that model accepts, in
    /// quick-to-thorough order, and the level it runs at (the saved one, else the
    /// offer's default).
    public struct Thinking: Equatable, Sendable {
        public let model: String
        public let levels: [ManagedModelEffort]
        public let current: ManagedModelEffort?

        public init(model: String, levels: [ManagedModelEffort], current: ManagedModelEffort?) {
            self.model = model
            self.levels = levels
            self.current = current
        }

        public func canChange(to level: ManagedModelEffort) -> Bool {
            levels.contains(level) && level != current
        }
    }

    public static func workThinking(_ state: PhoneModelPickerWorkSelectionState?) -> Thinking? {
        guard let state, let snapshot = state.readySnapshot, let selection = snapshot.selection,
              // The pinned Work ACP adapter applies Antigravity's model only.
              selection.plan != .antigravity,
              snapshot.efforts.count > 1,
              state.eligibility.allows(selection) else { return nil }
        return Thinking(model: selection.model, levels: snapshot.efforts, current: selection.effort)
    }

    /// The levels a staged (not yet saved) Work model offers, so the Options
    /// follow the model in focus across providers, as T3 nitro's do
    /// (`ModelPicker.tsx:669-677, 727`: the picked model's descriptors, even
    /// when the applied model is another provider's). Same rules and data as
    /// `workThinking`: the levels the Work selection read advertises, never
    /// Antigravity (the pinned Work ACP adapter applies its model only), and
    /// only a model this account may pick. Starts with no level checked: the
    /// read carries no per-model default, so Save writes no level unless one
    /// is chosen. The write stays the existing assistant-level
    /// `work_selection_set`.
    public static func stagedWorkThinking(_ state: PhoneModelPickerWorkSelectionState?,
                                          choice: WorkModelSelection) -> Thinking? {
        guard let state, let snapshot = state.readySnapshot,
              choice.plan != .antigravity,
              snapshot.efforts.count > 1,
              state.eligibility.allows(choice) else { return nil }
        return Thinking(model: choice.model, levels: snapshot.efforts, current: nil)
    }

    /// Show recognized levels the model can accept. A single option remains
    /// actionable when a future effort is currently selected.
    public static func thinking(_ snapshot: ManagedModelSnapshot) -> Thinking? {
        guard let offer = snapshot.models.first(where: { $0.alias == snapshot.choice.model }),
              offer.eligibility == .ready else { return nil }
        let levels = offer.efforts
        guard !levels.isEmpty, levels.count > 1 || snapshot.currentEffort == nil else { return nil }
        return Thinking(model: offer.alias, levels: levels, current: snapshot.currentEffort)
    }

    /// The levels a staged (not yet saved) Atum model offers, for T3's Options
    /// section, which shows the staged model's own options
    /// (`ThreadSettingsSheet.tsx:526-531`). It starts at the level a pick of
    /// that model writes today (`selectionEffort`). Nil when the offer does not
    /// list the model as ready, or it has one level only.
    ///
    /// `destinationWrite` is set when Save will go through the destination
    /// contract (the saved choice is a subscription's): that contract writes
    /// `destinationEfforts` only, so only those levels are offered, and the
    /// start shows no check when a pick would not write one of them.
    public static func stagedThinking(_ snapshot: ManagedModelSnapshot, model: String,
                                      destinationWrite: Bool = false) -> Thinking? {
        guard let offer = snapshot.models.first(where: { $0.alias == model }),
              offer.eligibility == .ready,
              let start = offer.selectionEffort else { return nil }
        let levels = destinationWrite ? offer.efforts.filter(destinationEfforts.contains) : offer.efforts
        guard levels.count > 1 else { return nil }
        return Thinking(model: offer.alias, levels: levels, current: levels.contains(start) ? start : nil)
    }

    /// The levels the destination contract (`destination_choice_set`) writes.
    public static let destinationEfforts: [ManagedModelEffort] = [.low, .medium, .high]

    /// The offer can drive thinking only when its choice agrees with the
    /// selected Atum row. The offer and destination have separate revisions.
    public static func conversationThinking(offer: ManagedModelSnapshot,
                                            rows: [Row], work: WorkModelSelectionSnapshot?) -> Thinking? {
        guard work?.permitsCloudEffortWrite(at: offer.revision) == true,
              rows.contains(where: { $0.selected && !$0.namePending && $0.source == .atum
                  && $0.model == offer.choice.model })
        else { return nil }
        return thinking(offer)
    }

    /// The write boundary for a thinking change, as `canSelectAtumModel` is for a
    /// model: the same model, a level it offers, and not the level already saved.
    public static func canChangeThinking(to level: ManagedModelEffort,
                                         snapshot: ManagedModelSnapshot) -> Bool {
        thinking(snapshot)?.canChange(to: level) == true
    }

    /// The Atum model a Mac returns to when its saved choice is a connection's
    /// (a ChatGPT plan or its own key): the server's recommendation if the phone
    /// can pick it, else the line-up default. Nil when this Mac already answers
    /// with Atum's model, is not a Mac, or is not in the latest snapshot.
    public static func switchBackModel(_ snapshot: ManagedModelDestinationSnapshot,
                                       destination: ManagedModelDestinationID,
                                       names: ManagedModelNames = .init()) -> String? {
        guard !destination.isCloud, let saved = snapshot.choice(for: destination),
              saved.source != .atum else { return nil }
        return [snapshot.recommended.model, ManagedModelLineup.defaultAlias].first {
            canSelectAtumModel($0, snapshot: snapshot, destination: destination, cloudEligibleAliases: [], names: names)
        }
    }
}

/// Which catalog models a picker lists. A ChatGPT catalog can carry the Mac
/// runtime's long-context aliases (`gpt-6-sol-900k`): an execution detail, not
/// a model choice. Desktop drops them from every ChatGPT list
/// (`atumChatGptModelVisible`, `electron/matrix/subscriptions.ts`); the phone
/// does too, including aliases saved by older clients.
public enum SubscriptionModelListing {
    public static func isListed(_ model: String, source: ManagedModelDestinationSource) -> Bool {
        source != .chatGPTPlan || !isContextAlias(model)
    }

    public static func isListed(_ model: String, plan: AccountPlan) -> Bool {
        plan != .codex || !isContextAlias(model)
    }

    static func isContextAlias(_ model: String) -> Bool {
        model.lowercased().hasSuffix("-900k")
    }

    static func baseModel(_ model: String) -> String {
        isContextAlias(model) ? String(model.dropLast("-900k".count)) : model
    }
}

extension PhoneModelPickerProjection {
    /// Choose one ChatGPT catalog before browsing or cutting either shortlist.
    /// Prefer Work when it answers or offers picks. Keep a currently saved
    /// cloud route visible while it answers, and retain any in-flight write.
    public static func pickerCatalog(rows: [Row], work: [WorkRow], answering: WorkModelSelection? = nil,
                                     savingRow: Row? = nil) -> (rows: [Row], work: [WorkRow]) {
        var rows = rows
        if let savingRow, !rows.contains(where: { $0.stableID == savingRow.stableID }) {
            rows.append(savingRow.readOnly())
        }
        var rowIDs = Set<String>()
        var workIDs = Set<WorkModelSelection>()
        rows = rows.filter { SubscriptionModelListing.isListed($0.model, source: $0.source)
            && rowIDs.insert($0.stableID).inserted }
        let work = work.filter { SubscriptionModelListing.isListed($0.id.model, plan: $0.id.plan)
            && workIDs.insert($0.id).inserted }
        let relay = rows.filter { $0.isSubscription && $0.source == .chatGPTPlan }
        let keepRelay = relay.contains { $0.stableID == savingRow?.stableID || (answering == nil && $0.isSavedChoice) }
        let hasWork = work.contains { $0.id.plan == .codex && ($0.selectable || $0.selected || answering?.plan == .codex) }
        if !keepRelay && hasWork {
            return (rows.filter { !$0.isSubscription || $0.source != .chatGPTPlan }, work)
        }
        return (rows, relay.isEmpty ? work : work.filter { $0.id.plan != .codex })
    }
}

extension PhoneModelPickerProjection {
    /// What the composer chip and the card's Model row show.
    public enum ChipShown: Equatable, Sendable {
        case work(WorkFace)
        case cloud(ChipFace)
        /// A name kept from an earlier launch: drawn without a mark until a read answers.
        case remembered(String)

        public var name: String {
            switch self {
            case let .work(face): face.name
            case let .cloud(face): face.name
            case let .remembered(name): name
            }
        }

        public var model: String? {
            switch self {
            case let .work(face): face.selection.model
            case let .cloud(face): face.model
            case .remembered: nil
            }
        }
    }

    /// The chip never guesses (owner, 2026-11-29: no default or placeholder
    /// model name, not even while reads are in flight). A Work model that
    /// answers is real as soon as it is read; a pick names itself at once; a
    /// cloud face waits until every read has settled, because the Work
    /// selection read after it may answer instead. Until then the chip shows
    /// the last real face this assistant had, else no model name.
    public static func shownChip(settled: Bool, picked: Bool, work: WorkFace?, cloud: ChipFace?,
                                 remembered: ChipShown?, destinationIsRemembered: Bool = false) -> ChipShown? {
        if let work, isKnownChipName(work.name) { return .work(work) }
        let last = remembered.flatMap { isKnownChipName($0.name) ? $0 : nil }
        guard let cloud, isKnownChipName(cloud.name) else { return last }
        if destinationIsRemembered { return last ?? .remembered(cloud.name) }
        return picked || settled ? .cloud(cloud) : last
    }

    /// The reasoning level the chip summarises after the name (T3 Code
    /// `ComposerModelControl.tsx:27-43`): the Work selection's own level, or
    /// the offer's level for the Atum model it names. Nil for a subscription,
    /// a remembered face, or an offer that names another model.
    public static func chipEffort(_ shown: ChipShown?, offer: ManagedModelSnapshot?) -> ManagedModelEffort? {
        switch shown {
        case let .work(face)?:
            return face.selection.effort
        case let .cloud(face)?:
            if face.source == .atum, let offer, offer.choice.model == face.model {
                return offer.currentEffort
            }
            return face.effort
        case .remembered?, nil:
            return nil
        }
    }

    public static func isKnownChipName(_ name: String) -> Bool {
        guard let label = ModelDisplayName.showable(name) else { return false }
        return label != ModelDisplayName.pending && label != "Model" && label != "Loading model…"
    }
}

// MARK: - The composer chip's warning (relay-honest r2)

extension PhoneModelPickerProjection {
    /// The composer chip's one warning (desktop `model-picker.tsx` :2736
    /// `chipWarning`): the red glyph, and these words in the label. Never a
    /// cost, a price, the model a fallback named (`servedBy`) or a retired
    /// moniker.
    public enum ChipWarning: Equatable, Sendable {
        /// Desktop `relayChip` `greyed`: `relay.chipGreyed[greyed](plan)`.
        case relayGreyed(WorkRelayGreyed, plan: AccountPlan)
        /// Desktop `relayChip` `fallback`: `relay.fallback(model,
        /// relay.fallbackWhy[reason](plan))`, `model` being the everyday
        /// model's plain name (`workRelayServedByName()`, no argument).
        case relayFallback(RelayTurnChrome.FallbackReason, plan: AccountPlan, model: String)
        /// Desktop `chipDown`: `planUnavailable[reason](provider)`.
        case planUnavailable(ChipFace.PlanUnavailable)
        /// Desktop `fellBack`: `COPY.fallbackWhy[MATRIX_FALLBACK_WHY[reason]](provider)`.
        case fellBack(ChatSubscriptionFallback.Why, provider: String)
    }

    /// Desktop `chipWarning` = `relayChip ?? (chipDown ? planUnavailable :
    /// fellBack ? fallbackWhy : nil)`. A Work plan that answers warns when its
    /// settled read greys it, else when the agent's latest answer fell back
    /// from that plan (`matrixLatestAnswerFallback`); a later answer from the
    /// plan clears it. The phone has no gate, so desktop's `limit` chip has no
    /// counterpart. A saved cloud plan (ChatGPT or OpenCode Go) warns when it
    /// cannot answer, else when the latest answer fell back from it.
    public static func chipWarning(_ shown: ChipShown?, greyed: WorkRelayGreyed?,
                                   lastFallback: ChatSubscriptionFallback?,
                                   names: ManagedModelNames) -> ChipWarning? {
        switch shown {
        case let .work(face)?:
            if let greyed { return .relayGreyed(greyed, plan: face.plan) }
            guard let lastFallback, lastFallback.workPlan == face.plan else { return nil }
            return .relayFallback(lastFallback.relayReason, plan: face.plan, model: fallbackModelName(names))
        case let .cloud(face)?:
            if let down = face.planUnavailable { return .planUnavailable(down) }
            guard let lastFallback else { return nil }
            switch (face.source, lastFallback.plan) {
            case (.chatGPTPlan, .chatGPT), (.opencodeGo, .openCodeGo):
                return .fellBack(lastFallback.why, provider: lastFallback.plan.productName)
            default:
                return nil
            }
        case .remembered?, nil:
            return nil
        }
    }

    /// Desktop `workRelayServedByName()`: the everyday model's plain name as
    /// this session knows it, else the neutral word. Never the alias that
    /// answered, and never a retired moniker.
    static func fallbackModelName(_ names: ManagedModelNames) -> String {
        ModelDisplayName.showable(names[ManagedModelLineup.defaultAlias]) ?? ModelDisplayName.pending
    }
}

extension ChatSubscriptionFallback {
    /// Desktop `workRelayNoticePlan`: the Work plan a notice names; nil for
    /// OpenCode Go, which is not a Mac plan.
    public var workPlan: AccountPlan? {
        switch plan {
        case .chatGPT: .codex
        case .claude: .claude
        case .antigravity: .antigravity
        case .openCodeGo: nil
        }
    }
}
