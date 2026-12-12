import AtumChat
import AtumDesign
import AtumNativeAPI
import SwiftUI

extension View {
    func onModelPickerRefresh(isVisible: Bool = true,
                              perform: @escaping @MainActor () async -> Void) -> some View {
        modifier(ModelPickerRefreshModifier(isVisible: isVisible, refresh: perform))
    }
}

private struct ModelPickerRefreshModifier: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    let isVisible: Bool
    let refresh: @MainActor () async -> Void

    func body(content: Content) -> some View {
        let visibility = PhoneModelPickerRefresh(isActive: scenePhase == .active, isVisible: isVisible)
        content.onChange(of: visibility) { previous, current in
            if current.shouldRead(after: previous) { Task { await refresh() } }
        }
    }
}

/// Local presentation memory for plain offer names and the last resolved
/// choice. Backed by the durable account-scoped `AgentModelBootstrapCache` so
/// the composer and card render the full SWR chip (provider mark + model name +
/// reasoning effort) synchronously on frame 0 (`< 50 ms`).
@MainActor
enum ModelNameMemory {
    typealias Scope = ModelPickerPreferencesStore.AgentScope
    private static let aliasKey = "atum.model-picker.model-names.v3"
    private static let legacyFaceKey = "atum.model-picker.assistant-model-labels.v1"
    private static var store: UserDefaults { .standard }
    private static var aliases = store.dictionary(forKey: aliasKey) as? [String: [String: String]] ?? [:]
    private static let preferences = ModelPickerPreferencesStore()
    private static let bootstrapCache = AgentModelBootstrapCache.shared

    static func names(accountID: String, principal: String) -> ManagedModelNames {
        ManagedModelNames(cached: aliases[accountID + "\u{0}" + principal] ?? [:])
    }

    static func names(for scope: Scope?) -> ManagedModelNames {
        guard let scope else { return .init() }
        return names(accountID: scope.accountID, principal: scope.principal)
    }

    static func remember(_ offer: ManagedModelSnapshot, for scope: Scope?) {
        guard let scope, offer.agentPrincipal.rawValue == scope.principal else { return }
        let key = scope.accountID + "\u{0}" + scope.principal
        let cached = aliases[key] ?? [:]
        let next = ManagedModelNames(offer: offer, cached: cached).all
        guard next != cached else { return }
        aliases[key] = next
        store.set(aliases, forKey: aliasKey)
    }

    /// Returns the full durable SWR chip face (provider mark + model name + effort)
    /// when cached, with safe backwards-compatible fallback to legacy name-only entries.
    static func face(for scope: Scope?) -> PhoneModelPickerProjection.ChipShown? {
        guard let scope else { return nil }
        return bootstrapCache.chipFace(for: scope)
    }

    static func remember(_ face: PhoneModelPickerProjection.ChipShown,
                         effort: ManagedModelEffort? = nil,
                         machines: [WorkPlanMachine]? = nil,
                         selectionRevision: Int64? = nil,
                         for scope: Scope?) {
        guard let scope, PhoneModelPickerProjection.isKnownChipName(face.name) else { return }
        bootstrapCache.remember(face, effort: effort, machines: machines,
                                selectionRevision: selectionRevision,
                                accountID: scope.accountID, principal: scope.principal)
        if let model = face.model {
            preferences.remember(.init(model: model, name: face.name), for: scope)
        }
    }

    static func rememberCloudChoice(destination: ManagedModelDestinationSnapshot?, offer: ManagedModelSnapshot?,
                                    account: PhoneSubscriptionAccount?, for scope: Scope?) {
        guard let scope, destination == nil || destination?.choices.contains(where: { $0.destination.isCloud }) == true
        else { return }
        if let face = PhoneModelPickerProjection.chip(pick: nil, destination: destination, offer: offer,
                                                       account: account, names: names(for: scope)) {
            let effort = PhoneModelPickerProjection.chipEffort(.cloud(face), offer: offer)
            remember(.cloud(face), effort: effort, selectionRevision: destination?.revision ?? offer?.revision, for: scope)
        }
    }

    static func rememberWorkChoice(_ state: PhoneModelPickerWorkSelectionState?,
                                   account: PhoneSubscriptionAccount?, for scope: Scope?) {
        if let selection = state?.readySnapshot?.selection,
           let face = PhoneModelPickerProjection.workFace(selection,
                                                         reported: account?.workPlanHandoffs ?? [], state: state) {
            remember(.work(face), effort: selection.effort, machines: state?.planMachines[selection.plan],
                     selectionRevision: state?.readySnapshot?.revision, for: scope)
        }
    }

    static func clear(accountID: String?) {
        bootstrapCache.clear(accountID: accountID)
        preferences.clearResolvedModels(accountID: accountID)
        if let accountID {
            let prefix = accountID + "\u{0}"
            aliases = aliases.filter { !$0.key.hasPrefix(prefix) }
        } else {
            aliases.removeAll()
        }
        store.set(aliases, forKey: aliasKey)
        // Legacy labels lacked room and model identity.
        store.removeObject(forKey: legacyFaceKey)
    }
}

/// The cloud's subscription models: the account status the desktop reads for a
/// cloud assistant (relay and provider connections) and the 1.4 / 1.5 write
/// it sends (`chooseRoute`, `model-picker.tsx`). No credential, device name or
/// sign-in crosses: connecting a plan stays where the desktop does it.
struct AssistantSubscriptionActions {
    let read: PhoneSubscriptionAccountReads
    /// The consent decision is what a ChatGPT write is made
    /// under (nil for any other plan); the save re-checks it before an
    /// automatic retry and after a refusal. The selection must remain live for each send.
    let save: @MainActor (ManagedModelDestinationSnapshot, ManagedModelDestinationSource, String, ManagedModelEffort,
                          NativeID, ChatGPTTrainingConsent?, @escaping NativeDispatchGate) async
        -> AssistantModelDestinationSaveResult
    /// The one-time training-off confirmation a ChatGPT pick needs first.
    /// Without it a ChatGPT pick is never written (`ChatGPTTrainingGate`).
    var training: ChatGPTTrainingActions?
    /// The connect sheet's readiness poll, made when the sheet opens and bound
    /// to that account session; it never rotates the grant. Nil: the sheet
    /// does not follow the read.
    var makeConnectionsPoll: AccountPlanPollFactory?
}

/// One subscription pick, for an idempotent retry of the same write.
private struct SubscriptionWrite: Hashable, Sendable {
    let connection: String
    let model: String
    let revision: Int64
}

/// The composer's model picker and the assistant card's destination picker.
/// Each loads its decoded model-choice snapshot, projects it to rows
/// and saves a pick; `PhoneModelPickerList` draws the rows (T3-style layout).
/// Rows come only from decoded model-choice contracts; these views own no
/// provider discovery, account identity, credential, or remote Mac route.
struct PhoneConversationModelPicker: View {
    let design: LiveDesign
    /// The 1.1 offer: eligibility and thinking levels. Optional so the picker
    /// survives an unavailable legacy read.
    let actions: AssistantModelActions?
    /// The 1.3/1.4 destination defaults and the connected subscription choice.
    let destinations: AssistantModelDestinationActions?
    var initialSnapshot: ManagedModelSnapshot?
    var initialDestination: ManagedModelDestinationSnapshot?
    var onSnapshot: (ManagedModelSnapshot) -> Void = { _ in }
    var onDestination: (ManagedModelDestinationSnapshot) -> Void = { _ in }
    /// The row a successful write made current. Nil clears the chip's
    /// cached pick so it follows the returned destination.
    var onPick: (PhoneModelPickerProjection.Row?) -> Void = { _ in }
    var onClose: (() -> Void)?
    var onWorkSelection: (WorkModelSelectionSnapshot) -> Void
    /// A Work pick the server saved (W4-Y2): the chip names it at once.

    @State private var snapshot: ManagedModelSnapshot?
    @State private var offerReadState: PhoneModelPickerReadState
    @State private var destinationRead: PhoneModelPickerDestinationRead
    private var destination: ManagedModelDestinationSnapshot? { destinationRead.snapshot }
    private var destinationReadState: PhoneModelPickerReadState { destinationRead.state }
    /// Selection and load lifetime (desktop `beginSelection`): closing the
    /// picker retires every pending pick and load.
    @State private var lifetime = ModelPickerLifetime()
    @State private var unavailable = false
    @State private var loadFailed = false
    @State private var savingRow: PhoneModelPickerProjection.Row?
    private var savingRowID: String? { savingRow?.stableID }
    /// The Atum row a successful 1.1 pick wrote, so the check follows the
    /// write even before a new 1.3 read returns.
    @State private var pickedAtum: PhoneModelPickerProjection.ChipPick?
    private var pickedAtumModel: String? { pickedAtum?.row.model }
    @State private var savingEffort: ManagedModelEffort?
    @State private var saveFailed = false
    /// The idempotency key of the write whose outcome may be unknown, kept with
    /// the payload it belongs to.
    @State private var writes = ModelWriteRequests<ConversationModelWrite>()
    @State private var destinationWrites = ModelWriteRequests<ConversationDestinationWrite>()
    /// What the account's subscriptions can run in the cloud now; nil until read.
    @State private var accountState: PhoneModelPickerAccount
    private var account: PhoneSubscriptionAccount? { accountState.value }
    /// Plans Work reports on a Mac, drawn read-only with their hand-off (W4-X2).
    private var handoffs: [PhoneModelPickerProjection.WorkPlanHandoff] { account?.workPlanHandoffs ?? [] }
    @State private var subscriptionWrites = ModelWriteRequests<SubscriptionWrite>()
    /// A ChatGPT pick held on the training-off card; nothing is written meanwhile.
    @State private var confirming: PendingChatGPTTraining?
    /// W4-Y2: this picker's Work selection. Reuses the shared store's instance
    /// when hydrated from `LiveModelBootstrapStore` so opening the sheet never
    /// blanks or re-fires 10 HTTP calls; falls back to a private instance in scripted hosts.
    @State private var work: PhoneModelPickerWorkSelection?
    @State private var workWriteTask: Task<Void, Never>?
    @State private var retryInterestToken: UUID?
    @State private var retryInterestPrincipal: NativeID?
    @State private var activeForcedLoadToken: ModelPickerLifetime.Token?
    private let ownsWorkSelection: Bool
    /// Closes the sheet once a training card's confirmed write lands.
    @Environment(\.dismiss) private var dismiss

    private struct ConversationModelWrite: Hashable, Sendable {
        let model: String
        let effort: ManagedModelEffort
        /// The fence the write was made against.
        let revision: Int64
    }

    /// A pick made when only the 1.3/1.4 destination read is available.
    private struct ConversationDestinationWrite: Hashable, Sendable {
        let model: String
        let effort: ManagedModelEffort?
        let revision: Int64
    }

    init(design: LiveDesign,
         actions: AssistantModelActions?,
         destinations: AssistantModelDestinationActions?,
         initialSnapshot: ManagedModelSnapshot? = nil,
         initialDestination: ManagedModelDestinationSnapshot? = nil,
         onSnapshot: @escaping (ManagedModelSnapshot) -> Void = { _ in },
         onDestination: @escaping (ManagedModelDestinationSnapshot) -> Void = { _ in },
         accountState: PhoneModelPickerAccount? = nil,
         sharedWork: PhoneModelPickerWorkSelection? = nil,
         onPick: @escaping (PhoneModelPickerProjection.Row?) -> Void = { _ in },
         onWorkSelection: @escaping (WorkModelSelectionSnapshot) -> Void = { _ in },
         onClose: (() -> Void)? = nil) {
        self.design = design
        self.actions = actions
        self.destinations = destinations
        self.initialSnapshot = initialSnapshot
        self.initialDestination = initialDestination
        self.onSnapshot = onSnapshot
        self.onDestination = onDestination
        self.onPick = onPick
        self.onWorkSelection = onWorkSelection
        self.onClose = onClose

        let store = destinations?.bootstrapStore
        let principal = destinations?.agentPrincipal
        let cachedEntry = principal.flatMap { store?.entry(for: $0) }
        let hydratedOffer = initialSnapshot ?? cachedEntry?.offer
        let hydratedDestination = initialDestination ?? cachedEntry?.destination
        let hydratedDestReady = cachedEntry?.isDestinationAuthoritativeForWrite == true && hydratedDestination != nil
        _snapshot = State(initialValue: hydratedOffer)
        if let cachedEntry {
            if cachedEntry.isOfferAuthoritativeForWrite {
                _offerReadState = State(initialValue: .ready)
            } else if cachedEntry.degradedDomains.contains(.offer) || cachedEntry.offerState == .failed {
                _offerReadState = State(initialValue: .failed)
            } else {
                _offerReadState = State(initialValue: cachedEntry.offerState)
            }
        } else if actions != nil {
            _offerReadState = State(initialValue: hydratedOffer != nil ? .ready : .loading)
        } else {
            _offerReadState = State(initialValue: hydratedOffer != nil ? .ready : .unavailable)
        }
        if hydratedDestReady {
            _destinationRead = State(initialValue: PhoneModelPickerDestinationRead(
                snapshot: hydratedDestination, state: .ready
            ))
        } else if cachedEntry?.degradedDomains.contains(.destination) == true
                    || cachedEntry?.destinationState == .failed {
            _destinationRead = State(initialValue: PhoneModelPickerDestinationRead(
                snapshot: hydratedDestination, state: .failed
            ))
        } else {
            _destinationRead = State(initialValue: PhoneModelPickerDestinationRead(
                cached: hydratedDestination, canRead: destinations != nil
            ))
        }
        _accountState = State(initialValue: accountState ?? store?.accountState ?? PhoneModelPickerAccount())
        let resolvedWork: PhoneModelPickerWorkSelection? = sharedWork
            ?? (store != nil && principal != nil
                ? store?.sharedWorkSelection(for: principal!)
                : nil)
        _work = State(initialValue: resolvedWork)
        ownsWorkSelection = resolvedWork == nil && store == nil
    }

    /// Whether an Atum row may be current and chosen (W4-X2 r2 + Sol r2 P1 #1).
    /// Requires fresh, non-degraded destination authority AND fresh, non-degraded
    /// offer authority (`isOfferAuthoritativeForWrite`) whenever an offer is
    /// expected or cached, so a failed offer refresh keeps cached rows visible
    /// read-only without enabling Atum writes.
    private var atumWritable: Bool {
        if let entry = bootstrapEntry {
            guard offerReadState != .loading else { return false }
            if entry.offer == nil, snapshot != nil {
                let destinationOK = entry.isDestinationAuthoritativeForWrite
                    || (entry.destinationState == .unavailable && entry.destination == nil && destination == nil)
                guard destinationOK,
                      offerReadState == .ready,
                      !entry.degradedDomains.contains(.offer),
                      entry.offerState != .failed else { return false }
            } else if !entry.isAtumWritable {
                return false
            }
        } else {
            let offerOK = snapshot != nil
                ? offerReadState == .ready
                : (actions == nil || offerReadState == .unavailable)
            guard offerOK else { return false }
        }
        guard destinations != nil else { return true }
        return destinationReadState == .ready || (destinationReadState == .unavailable && destination == nil)
    }

    private var rows: [PhoneModelPickerProjection.Row] {
        let atum = PhoneModelPickerProjection.conversation(
            offer: snapshot, destination: destination, destinationID: cloudDestination,
            selectedAtumModel: pickedAtumModel, destinationReady: atumWritable,
            names: ModelNameMemory.names(for: modelFaceKey)
        )
        let subscriptions = PhoneModelPickerProjection.subscriptions(
            destination, destination: cloudDestination, account: account,
            destinationReady: destinationReadState == .ready,
            cloudSelectionConfirmed: subscriptionSelectionConfirmed
        )
        let rows = atum + subscriptions
        return cloudSelectionConfirmed ? rows : rows.map { $0.selected ? $0.selecting(false) : $0 }
    }

    private var modelFaceKey: ModelNameMemory.Scope? { destinations?.faceKey ?? actions?.faceKey }

    private var cloudSelectionConfirmed: Bool {
        PhoneModelPickerProjection.cloudSelectionConfirmed(
            work: work?.value, expectsWork: destinations?.makeWorkSelection != nil
        )
    }

    private var subscriptionSelectionConfirmed: Bool { pickedAtumModel == nil && cloudSelectionConfirmed }

    /// The Work model that answers now, unless a cloud pick replaced it.
    private var answeringWork: WorkModelSelection? {
        PhoneModelPickerProjection.answeringWork(work?.value)
    }

    private var workSaving: WorkModelSelection? {
        if case let .saving(choice)? = work?.value?.saveState { return choice }
        return nil
    }

    private var workSaveFailed: Bool {
        if case .failed? = work?.value?.saveState { return true }
        return false
    }

    private var workRows: PhoneModelPickerList.WorkRows? {
        guard let work else { return nil }
        return .init(rows: work.rows, answering: answeringWork, saving: workSaving, select: chooseWork,
                     planReadReason: PhoneModelPickerProjection.workPlanReadReason(
                         readsWork: true, eligibility: work.value?.eligibilityState),
                     relayGreyed: PhoneModelPickerProjection.workRelayGreyed(state: work.value),
                     stagedThinking: { PhoneModelPickerProjection.stagedWorkThinking(work.value, choice: $0) })
    }

    private var workForThinking: WorkModelSelectionSnapshot? {
        guard let work, work.agentPrincipal == snapshot?.agentPrincipal,
              let state = work.value else { return nil }
        if case .saving = state.saveState { return nil }
        return state.readySnapshot
    }

    private func thinking(in rows: [PhoneModelPickerProjection.Row]) -> PhoneModelPickerProjection.Thinking? {
        PhoneModelPickerProjection.workThinking(work?.value)
            ?? snapshot.flatMap { PhoneModelPickerProjection.conversationThinking(offer: $0, rows: rows, work: workForThinking) }
    }

    private var saving: Bool { savingRowID != nil || savingEffort != nil || workSaving != nil }

    /// An Atum pick replaces an explicitly saved cloud subscription through
    /// the destination write, which carries low, medium or high only.
    private var savesThroughDestination: Bool {
        destinationRead.readySnapshot?.choice(for: cloudDestination)?.source.isSubscription == true
    }

    private var bootstrapEntry: LiveModelBootstrapStore.AgentEntry? {
        guard let store = destinations?.bootstrapStore,
              let principal = destinations?.agentPrincipal else { return nil }
        return store.entry(for: principal)
    }

    private var hasRenderableContent: Bool {
        !rows.isEmpty || savingRow != nil || !handoffs.isEmpty || work?.rows.isEmpty == false
    }

    var body: some View {
        // One stable container: its disappearance is the picker closing, not
        // the list giving way to the training card.
        ZStack { content }
            .task { await load() }
            .onChange(of: bootstrapEntry) { _, entry in
                guard let entry, destinations?.isCurrent() == true, activeForcedLoadToken == nil else { return }
                adoptBootstrapEntry(entry)
                if hasRenderableContent {
                    unavailable = false
                    loadFailed = false
                }
            }
            .onModelPickerRefresh { await loadWork() }
            .onDisappear(perform: retire)
    }

    private var content: some View {
        let rows = self.rows
        let thinking = self.thinking(in: rows)
        return Group {
            if let confirming, let training = destinations?.subscriptions?.training {
                ChatGPTTrainingConfirmView(design: design, actions: training, status: confirming.status,
                                           isSelectionCurrent: { lifetime.isCurrent(confirming.selection) },
                                           onConfirmed: { confirmed(confirming, status: $0) },
                                           onKeep: { self.confirming = nil })
            } else if hasRenderableContent {
                PhoneModelPickerList(
                    design: design,
                    matrixAccountID: actions?.matrixAccountID ?? destinations?.matrixAccountID ?? "",
                    destinationID: cloudDestination.rawValue,
                    rows: rows,
                    context: .conversation,
                    savingRowID: savingRowID,
                    savingRow: savingRow,
                    saveFailed: saveFailed || workSaveFailed,
                    thinking: thinking,
                    stagedThinking: { row in
                        guard atumWritable, row.source == .atum, !row.isSubscription, let snapshot else { return nil }
                        // Save of this row goes through the destination write while a
                        // subscription is the saved choice: offer only the levels it writes.
                        return PhoneModelPickerProjection.stagedThinking(snapshot, model: row.model,
                                                                         destinationWrite: savesThroughDestination)
                    },
                    savingEffort: savingEffort ?? workSaving?.effort,
                    showsEffortCost: answeringWork == nil,
                    selectEffort: { level in
                        if let model = thinking?.model { chooseEffort(level, shownModel: model) }
                    },
                    planConnects: PhoneModelPickerList.planConnects(account),
                    planSignInAgain: PhoneModelPickerList.planSignInAgain(account),
                    makeConnectionsPoll: destinations?.subscriptions?.makeConnectionsPoll,
                    macPresence: destinations?.bootstrapStore?.macPairingPresence ?? .unknown,
                    onConnectionsChanged: { registry in
                        if destinations?.subscriptions?.read.isCurrent() == true {
                            if let store = destinations?.bootstrapStore {
                                store.recordAccountConnectionsLanded(registry)
                            } else {
                                accountState.landed(registry)
                            }
                        }
                    },
                    destinationStatus: PhoneModelPickerStatus.destination(destinationReadState),
                    providerStatuses: PhoneModelPickerStatus.providers(account),
                    handoffs: handoffs,
                    work: workRows,
                    // Every picker load refreshes the destination, offer and
                    // account sources together under one bounded budget.
                    retry: { _ in Task { await load(force: true) } },
                    select: { row, effort in choose(row, effort: effort) }
                )
            } else if unavailable {
                ContentUnavailableView(copy(.modelsUnavailable), image: symbol(.globe))
            } else if loadFailed {
                ContentUnavailableView {
                    Label(copy(.modelsFailed), image: symbol(.alertCircle))
                } actions: {
                    Button(copy(.modelsRetry)) { Task { await load(force: true) } }
                }
            } else {
                ProgressView().accessibilityIdentifier("assistant.model.loading")
            }
        }
        .phoneScreenName(phoneCopy(.title))
        .interactiveDismissDisabled(saving)
        .toolbar {
            if let onClose {
                // T3 Code puts the sheet's close at the leading edge and its
                // Save / Done check at the trailing one (`AppBar.tsx:219-226`).
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: onClose) { AtumVisualSystem(design: design).barIcon(.close) }
                        .disabled(saving)
                        .accessibilityLabel(ChatCopy.text(design, .dismiss))
                        .accessibilityIdentifier("composer.model.close")
                }
            }
        }
    }

    @MainActor private func load(force: Bool = false) async {
        // Hydrate immediately from the shared account-scoped `LiveModelBootstrapStore`
        // when available so opening the picker sheet never blanks or re-fires 10 calls;
        // reconcile in the background when stale or explicitly retried.
        guard let token = lifetime.beginLoad() else { return }
        defer { lifetime.endLoad(token) }
        let budget = PhoneModelPickerRead()
        unavailable = false
        loadFailed = false

        if let store = destinations?.bootstrapStore, let principal = destinations?.agentPrincipal,
           let destinations {
            ensureRetryInterest(store: store, principal: principal)
            if work?.value == nil {
                work = store.sharedWorkSelection(for: principal)
            }
            if force {
                activeForcedLoadToken = token
                destinationRead.begin()
                offerReadState = .loading
            } else if let cached = store.entry(for: principal) {
                adoptBootstrapEntry(cached)
            }
            defer {
                if activeForcedLoadToken == token {
                    activeForcedLoadToken = nil
                }
            }
            var entry = await store.bootstrap(for: principal, force: force, budget: budget)
            guard lifetime.isCurrentLoad(token) else { return }
            if activeForcedLoadToken == token {
                activeForcedLoadToken = nil
            }
            guard destinations.isCurrent() else {
                destinationRead = PhoneModelPickerDestinationRead(canRead: false)
                offerReadState = .unavailable
                snapshot = nil
                pickedAtum = nil
                unavailable = true
                return
            }
            if work?.value == nil {
                work = store.sharedWorkSelection(for: principal)
            }
            adoptBootstrapEntry(entry)
            if hasRenderableContent { return }
            if !force, entry.isRetrying || store.isRetrying(principal) {
                await store.waitForPendingRetry(for: principal)
                guard lifetime.isCurrentLoad(token) else { return }
                guard destinations.isCurrent() else {
                    destinationRead = PhoneModelPickerDestinationRead(canRead: false)
                    offerReadState = .unavailable
                    snapshot = nil
                    pickedAtum = nil
                    unavailable = true
                    return
                }
                if let healed = store.entry(for: principal) {
                    entry = healed
                    adoptBootstrapEntry(healed)
                    if hasRenderableContent { return }
                }
            }
            let hasFailure = entry.offerState == .failed
                || entry.destinationState == .failed
                || entry.workSelectionState == .failed
                || entry.planEligibilityState == .failed
            unavailable = Task.isCancelled
                || (!hasFailure && (entry.offerState == .unavailable || entry.destinationState == .unavailable))
            loadFailed = !unavailable
            return
        }

        if work?.value == nil { work = destinations?.makeWorkSelection?() }
        async let accountLoad: Void = loadAccount(within: budget)
        async let workLoad: Void = loadWork(within: budget)
        async let offerRead = loadOffer(within: budget, token: token)
        async let defaultsRead = loadDestination(within: budget, token: token)
        let (offer, defaults, _, _) = await (offerRead, defaultsRead, accountLoad, workLoad)
        guard lifetime.isCurrentLoad(token) else { return }
        if case .value? = offer { return }
        if case .value? = defaults { return }
        unavailable = Task.isCancelled || offer?.state == .unavailable || defaults?.state == .unavailable
        loadFailed = !unavailable
    }

    @MainActor private func adoptBootstrapEntry(_ entry: LiveModelBootstrapStore.AgentEntry) {
        if let offer = entry.offer, entry.isOfferAuthoritativeForWrite {
            if offer.revision >= snapshot?.revision ?? .min {
                apply(offer)
            } else {
                offerReadState = .ready
            }
        } else {
            if let offer = entry.offer, offer.revision >= snapshot?.revision ?? .min {
                // Keep cached offer visible read-only for SWR display without granting write authority.
                ModelNameMemory.remember(offer, for: modelFaceKey)
                snapshot = offer
                pickedAtum = PhoneModelPickerProjection.reconciled(pickedAtum, destination: destination, offer: offer)
                onSnapshot(offer)
            }
            if entry.degradedDomains.contains(.offer) || entry.offerState == .failed {
                offerReadState = .failed
            } else {
                offerReadState = entry.offerState
            }
        }
        if let dest = entry.destination, entry.isDestinationAuthoritativeForWrite {
            applyDestination(dest)
        } else {
            if let dest = entry.destination {
                destinationRead.retainCached(dest)
            }
            if entry.degradedDomains.contains(.destination) || entry.destinationState == .failed {
                destinationRead.settle(.failed)
            } else {
                switch entry.destinationState {
                case .failed: destinationRead.settle(.failed)
                case .unavailable: destinationRead.settle(.unavailable)
                case .loading: destinationRead.begin()
                case .ready:
                    if let dest = entry.destination { applyDestination(dest) }
                }
            }
        }
        if let confirmed = work?.value?.readySnapshot
            ?? (entry.isWorkSelectionAuthoritativeForWrite ? entry.workSelection : nil) {
            onWorkSelection(confirmed)
        }
    }

    @MainActor private func ensureRetryInterest(store: LiveModelBootstrapStore, principal: NativeID) {
        if retryInterestPrincipal == principal, retryInterestToken != nil { return }
        if let existingToken = retryInterestToken, let existingPrincipal = retryInterestPrincipal {
            store.releaseRetryInterest(existingToken, for: existingPrincipal)
        }
        retryInterestToken = store.acquireRetryInterest(for: principal)
        retryInterestPrincipal = principal
    }

    private func loadAccount(within budget: PhoneModelPickerRead) async {
        if let read = destinations?.subscriptions?.read { await accountState.reload(read, within: budget) }
    }

    /// A read only: opening the picker never writes a Work or cloud choice.
    private func loadWork(within budget: PhoneModelPickerRead = PhoneModelPickerRead()) async {
        await work?.reload(within: budget)
        if let confirmed = work?.value?.readySnapshot { onWorkSelection(confirmed) }
    }

    /// A Work row's tap: `work_selection_set` for that plan and model, and
    /// nothing else. The cloud choice is left as it is.
    private func chooseWork(_ choice: WorkModelSelection) {
        guard let work, savingRowID == nil, savingEffort == nil, workSaving == nil,
              // A staged Save can carry the level chosen for it; the row is the model.
              let row = work.rows.first(where: { $0.id.matchesModel(choice) }), row.selectable,
              !row.selected else { return }
        let selection = lifetime.beginSelection()
        let scopeCurrent = destinations?.isCurrent
        let writeCurrent: NativeDispatchGate = {
            (scopeCurrent?() ?? true) && lifetime.isCurrent(selection)
        }
        saveFailed = false
        workWriteTask?.cancel()
        workWriteTask = Task { @MainActor in
            await work.save(choice, isWriteCurrent: writeCurrent)
            guard !Task.isCancelled, writeCurrent() else { return }
            guard let saved = work.value?.readySnapshot, saved.selection == choice else {
                await loadWork()
                return
            }
            ModelNameMemory.rememberWorkChoice(work.value, account: account, for: modelFaceKey)
            pickedAtum = nil
            onWorkSelection(saved)
        }
    }

    private func loadOffer(within budget: PhoneModelPickerRead, token: ModelPickerLifetime.Token) async
        -> AssistantModelLoadResult? {
        await loadOffer(within: budget, isCurrent: { lifetime.isCurrentLoad(token) })
    }

    private func loadOffer(within budget: PhoneModelPickerRead, isCurrent: @escaping @MainActor () -> Bool) async
        -> AssistantModelLoadResult? {
        guard let actions else { return nil }
        offerReadState = .loading
        let result = await budget.scoped(isCurrent: { isCurrent() && destinations?.isCurrent() != false }) {
            await actions.read()
        }
        guard isCurrent() else { return nil }
        switch result {
        case let .value(value):
            if value.revision >= snapshot?.revision ?? .min { apply(value) }
            else { offerReadState = .ready }
        case .unavailable:
            offerReadState = .unavailable
        case .failed:
            offerReadState = .failed
        }
        return result
    }

    private func loadDestination(within budget: PhoneModelPickerRead, token: ModelPickerLifetime.Token) async
        -> AssistantModelDestinationLoadResult? {
        guard let destinations else { return nil }
        destinationRead.begin()
        let result = await budget.scoped(isCurrent: destinations.isCurrent) { await destinations.read() }
        guard lifetime.isCurrentLoad(token) else { return nil }
        guard destinations.isCurrent() else {
            destinationRead = PhoneModelPickerDestinationRead(canRead: false)
            snapshot = nil
            pickedAtum = nil
            unavailable = true
            return .unavailable
        }
        if case let .value(value) = result { applyDestination(value) }
        else { destinationRead.settle(result) }
        return result
    }

    /// A staged row's Save. `chosen` is the reasoning level picked for it
    /// before saving (T3 stages a model's options with it); nil, or a level
    /// the offer does not list for that model, writes the level a pick of it
    /// always wrote. The write itself is unchanged.
    private func choose(_ row: PhoneModelPickerProjection.Row, effort chosen: ManagedModelEffort? = nil) {
        guard workSaving == nil else { return }
        if row.isSubscription { return chooseSubscription(row) }
        let model = row.model
        guard savingRowID == nil, savingEffort == nil, atumWritable, !row.namePending, row.source == .atum,
              rows.contains(where: { $0.stableID == row.stableID && $0.selectable && !$0.selected }) else { return }
        let offered = snapshot?.models.first(where: { $0.alias == model })
        let staged = chosen.flatMap { offered?.efforts.contains($0) == true ? $0 : nil }
        // The destination write replaces an explicitly saved cloud subscription.
        if let destination = destinationRead.readySnapshot, savesThroughDestination {
            // The destination contract writes low, medium or high only; the
            // staged choices offer no other level (`stagedThinking`).
            let destinationLevel = staged.flatMap {
                PhoneModelPickerProjection.destinationEfforts.contains($0) ? $0 : nil
            }
            let effort = destinationLevel ?? offered?.selectionEffort
            savingRow = row
            saveDestination(destination, model: model, effort: effort)
            return
        }
        if let snapshot, let offer = offered {
            guard offer.eligibility == .ready, let effort = staged ?? offer.selectionEffort else { return }
            savingRow = row
            save(snapshot, model: model, effort: effort)
            return
        }
        guard let destination = destinationRead.readySnapshot else { return }
        savingRow = row
        saveDestination(destination, model: model)
    }

    /// A thinking-level change writes the model that answers now with the new
    /// level: the same fenced save a model pick makes.
    private func chooseEffort(_ level: ManagedModelEffort, shownModel: String) {
        guard !saving else { return }
        if let work, let thinking = PhoneModelPickerProjection.workThinking(work.value),
           thinking.model == shownModel, thinking.canChange(to: level) {
            let selection = lifetime.beginSelection()
            let scopeCurrent = destinations?.isCurrent
            let writeCurrent: NativeDispatchGate = {
                (scopeCurrent?() ?? true) && lifetime.isCurrent(selection)
            }
            workWriteTask?.cancel()
            workWriteTask = Task { @MainActor in
                await work.changeEffort(to: level, isWriteCurrent: writeCurrent)
                guard !Task.isCancelled, writeCurrent() else { return }
                if let confirmed = work.value?.readySnapshot {
                    ModelNameMemory.rememberWorkChoice(work.value, account: account, for: modelFaceKey)
                    onWorkSelection(confirmed)
                }
            }
            return
        }
        guard atumWritable, let snapshot, let work = workForThinking,
              let thinking = thinking(in: rows), thinking.model == shownModel,
              thinking.canChange(to: level) else { return }
        savingEffort = level
        save(snapshot, model: thinking.model, effort: level, work: work)
    }

    private func save(_ snapshot: ManagedModelSnapshot, model: String, effort: ManagedModelEffort,
                      work workFence: WorkModelSelectionSnapshot? = nil) {
        guard let actions else { return }
        saveFailed = false
        // The same ID only for an identical retry; a different pick gets its own.
        let operation = writes.begin(ConversationModelWrite(model: model, effort: effort,
                                                            revision: snapshot.revision))
        Task { @MainActor in
            let result = await actions.save(snapshot, model, effort, operation, workFence) {
                workFence == nil || workFence == workForThinking
            }
            guard !Task.isCancelled, work?.value != nil || workFence == nil else { return }
            defer {
                savingRow = nil
                savingEffort = nil
            }
            switch result {
            case let .saved(value):
                apply(value)
                work?.recordSavedSelection(.init(revision: value.revision, selection: nil))
                if actions.isCurrent() {
                    ModelNameMemory.rememberCloudChoice(destination: nil, offer: value, account: nil, for: modelFaceKey)
                }
                reportAtumPick(value.choice.model, revision: value.revision)
                writes.settled()
                await loadWork()
                return
            case let .conflict(latest):
                if let latest { apply(latest) }
                saveFailed = true
                writes.settled()
            case .failed:
                // The provider may have received it. Keep the key with its
                // payload so an identical explicit retry is an idempotent replay.
                saveFailed = true
            }
            if workFence != nil { await loadWork() }
        }
    }

    private func saveDestination(_ snapshot: ManagedModelDestinationSnapshot, model: String,
                                 effort: ManagedModelEffort? = nil) {
        guard let destinations else { return }
        let selection = lifetime.beginSelection()
        saveFailed = false
        let operation = destinationWrites.begin(ConversationDestinationWrite(
            model: model, effort: effort, revision: snapshot.revision
        ))
        Task { @MainActor in
            let result = await destinations.save(snapshot, cloudDestination, model, effort, operation)
            guard !Task.isCancelled, lifetime.isCurrent(selection) else { return }
            defer { savingRow = nil }
            switch result {
            case let .saved(value):
                pickedAtum = nil
                applyDestination(value)
                work?.invalidateSelectionRead()
                onPick(nil)
                destinationWrites.settled()
                // The initial offer may have been read before this write.
                // Read again to recover thinking levels for the saved model.
                let budget = PhoneModelPickerRead()
                async let workLoad: Void = loadWork(within: budget)
                _ = await loadOffer(within: budget, isCurrent: { lifetime.isCurrent(selection) })
                await workLoad
                if cloudSelectionConfirmed { rememberCloudChoice(value) }
            case .cancelled: break
            case let .refused(latest), let .consentRequired(_, latest):
                if let latest { applyDestination(latest) }
                saveFailed = true
                destinationWrites.settled()
            }
        }
    }

    /// A subscription pick writes the cloud destination (1.4 / 1.5), as the
    /// desktop's cloud picker does. Only the server's answer moves the check.
    /// A ChatGPT pick first passes the training-off gate.
    private func chooseSubscription(_ row: PhoneModelPickerProjection.Row) {
        guard savingRowID == nil, savingEffort == nil, let destination = destinationRead.readySnapshot,
              destinations?.subscriptions?.save != nil,
              PhoneModelPickerProjection.canSelectSubscription(
                  row, snapshot: destination, account: account,
                  cloudSelectionConfirmed: subscriptionSelectionConfirmed) != nil else { return }
        let selection = lifetime.beginSelection()
        guard row.source == .chatGPTPlan else {
            return writeSubscription(row, consent: nil, selection: selection)
        }
        savingRow = row
        saveFailed = false
        Task { @MainActor in
            let decision = await ChatGPTTrainingGate.decide(source: row.source,
                                                            training: destinations?.subscriptions?.training)
            // A closed picker or a newer pick: this read decides nothing.
            guard !Task.isCancelled, lifetime.isCurrent(selection) else { return }
            switch decision {
            case let .write(consent):
                writeSubscription(row, consent: consent, selection: selection)
            case let .ask(status):
                savingRow = nil
                confirming = PendingChatGPTTraining(row: row, status: status, selection: selection)
            case .failed:
                savingRow = nil
                saveFailed = true
            }
        }
    }

    /// The card's confirmation starts the held pick's write only while that
    /// pick is still the picker's current selection.
    private func confirmed(_ pending: PendingChatGPTTraining, status: ChatGPTTrainingStatus) {
        guard lifetime.isCurrent(pending.selection) else { return }
        confirming = nil
        guard let consent = status.consent else {
            saveFailed = true
            return
        }
        // The card stood in for the list's Save: once its write lands the
        // sheet closes, as a Save from the list does.
        writeSubscription(pending.row, consent: consent, selection: pending.selection, closesOnSave: true)
    }

    /// The picker closed: no pending pick may start a read result, a POST
    /// follow-up or a write after this. Shared store instances stay alive for
    /// the composer chip and card.
    private func retire() {
        lifetime.retire()
        activeForcedLoadToken = nil
        if let token = retryInterestToken, let principal = retryInterestPrincipal {
            destinations?.bootstrapStore?.releaseRetryInterest(token, for: principal)
        }
        retryInterestToken = nil
        retryInterestPrincipal = nil
        workWriteTask?.cancel()
        workWriteTask = nil
        if ownsWorkSelection {
            work?.retire()
            work = nil
        }
        if destinationReadState == .loading { destinationRead.settle(.unavailable) }
        if destinations?.bootstrapStore == nil {
            accountState.retire(keepingSettled: true)
        }
        confirming = nil
        savingRow = nil
        savingEffort = nil
    }

    /// The write itself, against the snapshot the picker holds now, under the
    /// consent decision the gate or card read (ChatGPT only).
    private func writeSubscription(_ row: PhoneModelPickerProjection.Row, consent: ChatGPTTrainingConsent?,
                                   selection: ModelPickerLifetime.Token, closesOnSave: Bool = false) {
        guard lifetime.isCurrent(selection), let destination = destinationRead.readySnapshot,
              let save = destinations?.subscriptions?.save,
              row.source != .chatGPTPlan || consent != nil,
              let effort = PhoneModelPickerProjection.canSelectSubscription(
                  row, snapshot: destination, account: account,
                  cloudSelectionConfirmed: subscriptionSelectionConfirmed) else {
            savingRow = nil
            saveFailed = true
            return
        }
        savingRow = row
        saveFailed = false
        let operation = subscriptionWrites.begin(SubscriptionWrite(
            connection: row.connectionID, model: row.model, revision: destination.revision))
        Task { @MainActor in
            let result = await save(destination, row.source, row.model, effort, operation, consent) {
                lifetime.isCurrent(selection)
            }
            guard !Task.isCancelled, lifetime.isCurrent(selection) else { return }
            defer { savingRow = nil }
            switch result {
            case let .saved(value):
                pickedAtum = nil
                applyDestination(value)
                work?.invalidateSelectionRead()
                onPick(PhoneModelPickerProjection.settledDestinationPick(row, destination: value))
                subscriptionWrites.settled()
                await loadWork()
                if cloudSelectionConfirmed { rememberCloudChoice(value) }
                if closesOnSave { dismiss() }
            case .cancelled: break
            case let .consentRequired(status, latest):
                // The consent changed under the write: nothing was retried.
                // Back to the card for the connection the platform names now.
                if let latest { applyDestination(latest) }
                subscriptionWrites.settled()
                confirming = PendingChatGPTTraining(row: row, status: status, selection: selection)
            case let .refused(latest):
                if let latest {
                    applyDestination(latest)
                    subscriptionWrites.settled()
                }
                saveFailed = true
                // A relay that went down or a disconnected plan shows as such now.
                if let read = destinations?.subscriptions?.read { await accountState.reload(read) }
            }
        }
    }

    /// The chip's row for an Atum write: the line-up row the list now checks.
    private func reportAtumPick(_ model: String, revision: Int64) {
        let selected = rows.first { $0.source == .atum && $0.model == model }?.selecting(true)
        pickedAtum = selected.map { .init(row: $0, destinationRevision: destination?.revision,
                                         offerRevision: revision) }
        onPick(selected)
    }

    private func rememberCloudChoice(_ value: ManagedModelDestinationSnapshot) {
        guard destinations?.isCurrent() == true else { return }
        ModelNameMemory.rememberCloudChoice(destination: value, offer: snapshot, account: account, for: modelFaceKey)
    }

    private func apply(_ value: ManagedModelSnapshot) {
        ModelNameMemory.remember(value, for: modelFaceKey)
        snapshot = value
        offerReadState = .ready
        pickedAtum = PhoneModelPickerProjection.reconciled(pickedAtum, destination: destination, offer: value)
        unavailable = false
        loadFailed = false
        saveFailed = false
        onSnapshot(value)
    }

    private func applyDestination(_ value: ManagedModelDestinationSnapshot) {
        destinationRead.settle(.value(value))
        pickedAtum = PhoneModelPickerProjection.reconciled(pickedAtum, destination: value, offer: snapshot)
        unavailable = false
        loadFailed = false
        saveFailed = false
        onDestination(value)
    }

    private var cloudDestination: ManagedModelDestinationID {
        try! ManagedModelDestinationID("cloud")
    }

    private func copy(_ key: PhonePickerCopyKey) -> String { design.text(key.rawValue) }
    private func phoneCopy(_ key: PhoneModelPickerStateCopyKey) -> String { design.text(key.rawValue) }
    private func symbol(_ glyph: AtumGlyph) -> String { AtumVisualSystem(design: design).symbol(glyph) }
}

extension ManagedModelDestinationSnapshot {
    /// The card edits the cloud, as desktop's cardModelChoice does. A Mac
    /// home's model is edited from the Lives on sheet.
    var cardDestination: ManagedModelDestinationID { try! ManagedModelDestinationID("cloud") }
}

/// The card's Model page when only the 1.3/1.4 destination read is available:
/// the one picker for the destination that answers now.
struct PhoneModelDestinationsPicker: View {
    let design: LiveDesign
    let actions: AssistantModelDestinationActions
    @State private var snapshot: ManagedModelDestinationSnapshot?
    private var destination: ManagedModelDestinationID {
        snapshot?.cardDestination ?? (try! ManagedModelDestinationID("cloud"))
    }
    @State private var destinationReadState: PhoneModelPickerReadState = .loading
    @State private var offer: AssistantModelLoadResult?
    @State private var savingRow: PhoneModelPickerProjection.Row?
    private var savingRowID: String? { savingRow?.stableID }
    @State private var saveFailed = false
    @State private var writes = ModelWriteRequests<DestinationModelWrite>()
    @State private var accountState = PhoneModelPickerAccount()
    private var account: PhoneSubscriptionAccount? { accountState.value }
    /// Plans Work reports on a Mac, drawn read-only with their hand-off (W4-X2).
    private var handoffs: [PhoneModelPickerProjection.WorkPlanHandoff] { account?.workPlanHandoffs ?? [] }
    @State private var subscriptionWrites = ModelWriteRequests<SubscriptionWrite>()
    /// A ChatGPT pick held on the training-off card; nothing is written meanwhile.
    @State private var confirming: PendingChatGPTTraining?
    /// Selection lifetime (desktop `beginSelection`): closing retires every pending pick.
    @State private var lifetime = ModelPickerLifetime()
    /// W4-Y2: the same Work selection as the composer's picker.
    @State private var work: PhoneModelPickerWorkSelection?
    @State private var workWriteTask: Task<Void, Never>?
    @State private var retryInterestToken: UUID?
    @State private var retryInterestPrincipal: NativeID?
    @State private var activeForcedLoadToken: ModelPickerLifetime.Token?
    @State private var explicitRetrySettledFailure = false
    /// Goes back to the card once a training card's confirmed write lands.
    @Environment(\.dismiss) private var dismiss

    private struct DestinationModelWrite: Hashable, Sendable {
        let destination: String
        let model: String
    }

    private var bootstrapEntry: LiveModelBootstrapStore.AgentEntry? {
        guard let store = actions.bootstrapStore,
              let principal = actions.agentPrincipal else { return nil }
        return store.entry(for: principal)
    }

    private var destinationAuthoritativeForWrite: Bool {
        guard destinationReadState == .ready else { return false }
        if let entry = bootstrapEntry {
            return entry.isDestinationAuthoritativeForWrite
        }
        return true
    }

    var body: some View {
        // One stable container: its disappearance is the picker closing, not
        // the list giving way to the training card.
        ZStack { content }
            .onDisappear(perform: retire)
            .phoneScreenName(design.text("desktop.atum.settings.model"))
            .task { await load() }
            .onChange(of: bootstrapEntry) { _, entry in
                guard let entry, actions.isCurrent(), activeForcedLoadToken == nil else { return }
                adoptDestinationsEntry(entry, allowSilentRetryLoading: !explicitRetrySettledFailure)
                if hasRenderableContent {
                    explicitRetrySettledFailure = false
                }
            }
            .onModelPickerRefresh { await loadWork() }
    }

    private var hasRenderableContent: Bool {
        !rows.isEmpty || savingRow != nil || !handoffs.isEmpty || work?.rows.isEmpty == false
    }

    private var content: some View {
        Group {
            if let confirming, let training = actions.subscriptions?.training {
                ChatGPTTrainingConfirmView(design: design, actions: training, status: confirming.status,
                                           isSelectionCurrent: { lifetime.isCurrent(confirming.selection) },
                                           onConfirmed: { confirmed(confirming, status: $0) },
                                           onKeep: { self.confirming = nil })
            } else if hasRenderableContent {
                PhoneModelPickerList(
                    design: design,
                    matrixAccountID: actions.matrixAccountID,
                    destinationID: destination.rawValue,
                    rows: rows,
                    context: .cloudAssistant,
                    savingRowID: savingRowID,
                    savingRow: savingRow,
                    saveFailed: saveFailed || workSaveFailed,
                    planConnects: PhoneModelPickerList.planConnects(account),
                    planSignInAgain: PhoneModelPickerList.planSignInAgain(account),
                    makeConnectionsPoll: actions.subscriptions?.makeConnectionsPoll,
                    macPresence: actions.bootstrapStore?.macPairingPresence ?? .unknown,
                    onConnectionsChanged: { registry in
                        if actions.subscriptions?.read.isCurrent() == true {
                            if let store = actions.bootstrapStore {
                                store.recordAccountConnectionsLanded(registry)
                            } else {
                                accountState.landed(registry)
                            }
                        }
                    },
                    destinationStatus: PhoneModelPickerStatus.destination(destinationReadState),
                    providerStatuses: PhoneModelPickerStatus.providers(account),
                    handoffs: handoffs,
                    work: workRows,
                    retry: { _ in Task { await load(force: true) } },
                    select: { row, _ in choose(row) }
                )
            } else if destinationReadState == .unavailable {
                ContentUnavailableView(copy(.modelsUnavailable), image: symbol(.globe))
            } else if destinationReadState == .failed {
                ContentUnavailableView {
                    Label(copy(.modelsFailed), image: symbol(.alertCircle))
                } actions: {
                    Button(copy(.modelsRetry)) { Task { await load(force: true) } }
                }
            } else {
                ProgressView().accessibilityIdentifier("assistant.model.destinations.loading")
            }
        }
    }

    @MainActor private func load(force: Bool = false) async {
        guard let token = lifetime.beginLoad() else { return }
        defer { lifetime.endLoad(token) }
        let budget = PhoneModelPickerRead()
        if let store = actions.bootstrapStore, let principal = actions.agentPrincipal {
            ensureRetryInterest(store: store, principal: principal)
            accountState = store.accountState
            if work?.value == nil {
                work = store.sharedWorkSelection(for: principal)
            }
            if force {
                explicitRetrySettledFailure = false
                activeForcedLoadToken = token
                destinationReadState = .loading
                offer = nil
            } else if let cached = store.entry(for: principal) {
                adoptDestinationsEntry(cached, allowSilentRetryLoading: true)
            }
            defer {
                if activeForcedLoadToken == token {
                    activeForcedLoadToken = nil
                }
            }
            var entry = await store.bootstrap(for: principal, force: force, budget: budget)
            guard lifetime.isCurrentLoad(token) else { return }
            if activeForcedLoadToken == token {
                activeForcedLoadToken = nil
            }
            if actions.isCurrent() {
                adoptDestinationsEntry(entry, allowSilentRetryLoading: !force)
                if force, !hasRenderableContent, destinationReadState == .failed {
                    explicitRetrySettledFailure = true
                } else if hasRenderableContent {
                    explicitRetrySettledFailure = false
                }
                if !hasRenderableContent, !force, entry.isRetrying || store.isRetrying(principal) {
                    destinationReadState = .loading
                    await store.waitForPendingRetry(for: principal)
                    guard lifetime.isCurrentLoad(token) else { return }
                    guard actions.isCurrent() else {
                        destinationReadState = .unavailable
                        snapshot = nil
                        return
                    }
                    if let healed = store.entry(for: principal) { entry = healed }
                    adoptDestinationsEntry(entry, allowSilentRetryLoading: false)
                }
            } else {
                destinationReadState = .unavailable
                snapshot = nil
            }
            return
        }
        destinationReadState = .loading
        offer = nil
        if work?.value == nil { work = actions.makeWorkSelection?() }
        async let accountLoad: Void = loadAccount(within: budget)
        async let workLoad: Void = loadWork(within: budget)
        async let offerLoad: Void = loadOffer(within: budget, token: token)
        let result = await budget.scoped(isCurrent: actions.isCurrent) { await actions.read() }
        if lifetime.isCurrentLoad(token) {
            if actions.isCurrent() {
                destinationReadState = result.state
                if case let .value(next) = result { snapshot = next }
            } else {
                destinationReadState = .unavailable
                snapshot = nil
            }
        }
        _ = await (accountLoad, offerLoad, workLoad)
    }

    @MainActor private func adoptDestinationsEntry(_ entry: LiveModelBootstrapStore.AgentEntry,
                                                   allowSilentRetryLoading: Bool) {
        if let dest = entry.destination, dest.revision >= snapshot?.revision ?? .min {
            snapshot = dest
        }
        if let loadedOffer = entry.offer {
            ModelNameMemory.remember(loadedOffer, for: actions.faceKey)
            if entry.isOfferAuthoritativeForWrite {
                offer = .value(loadedOffer)
            } else if entry.degradedDomains.contains(.offer) || entry.offerState == .failed {
                offer = .failed
            } else {
                offer = nil
            }
        } else if entry.degradedDomains.contains(.offer) || entry.offerState == .failed {
            offer = .failed
        } else if entry.offerState == .unavailable {
            offer = .unavailable
        }
        destinationReadState = entry.cardDestinationReadState(
            hasRenderableContent: hasRenderableContent,
            allowSilentRetryLoading: allowSilentRetryLoading
        )
    }

    @MainActor private func ensureRetryInterest(store: LiveModelBootstrapStore, principal: NativeID) {
        if retryInterestPrincipal == principal, retryInterestToken != nil { return }
        if let existingToken = retryInterestToken, let existingPrincipal = retryInterestPrincipal {
            store.releaseRetryInterest(existingToken, for: existingPrincipal)
        }
        retryInterestToken = store.acquireRetryInterest(for: principal)
        retryInterestPrincipal = principal
    }

    private func loadWork(within budget: PhoneModelPickerRead = PhoneModelPickerRead()) async {
        await work?.reload(within: budget)
    }

    private var answeringWork: WorkModelSelection? {
        PhoneModelPickerProjection.answeringWork(work?.value)
    }

    private var workSaving: WorkModelSelection? {
        if case let .saving(choice)? = work?.value?.saveState { return choice }
        return nil
    }

    private var workSaveFailed: Bool {
        if case .failed? = work?.value?.saveState { return true }
        return false
    }

    private var workRows: PhoneModelPickerList.WorkRows? {
        guard let work else { return nil }
        return .init(rows: work.rows, answering: answeringWork, saving: workSaving, select: chooseWork,
                     planReadReason: PhoneModelPickerProjection.workPlanReadReason(
                         readsWork: true, eligibility: work.value?.eligibilityState),
                     relayGreyed: PhoneModelPickerProjection.workRelayGreyed(state: work.value))
    }

    private func chooseWork(_ choice: WorkModelSelection) {
        guard let work, savingRowID == nil, workSaving == nil,
              let row = work.rows.first(where: { $0.id == choice }), row.selectable,
              !row.selected else { return }
        let selection = lifetime.beginSelection()
        let scopeCurrent = actions.isCurrent
        let writeCurrent: NativeDispatchGate = {
            scopeCurrent() && lifetime.isCurrent(selection)
        }
        saveFailed = false
        workWriteTask?.cancel()
        workWriteTask = Task { @MainActor in
            await work.save(choice, isWriteCurrent: writeCurrent)
            guard !Task.isCancelled, writeCurrent() else { return }
            if work.value?.readySnapshot?.selection == choice {
                ModelNameMemory.rememberWorkChoice(work.value, account: account, for: actions.faceKey)
            }
        }
    }

    private func cloudPickLanded() {
        guard destination.isCloud else { return }
        work?.invalidateSelectionRead()
        Task { @MainActor in
            await loadWork()
            guard actions.isCurrent(), cloudSelectionConfirmed, let snapshot else { return }
            let offer: ManagedModelSnapshot? = if case let .value(value)? = self.offer {
                value
            } else {
                bootstrapEntry?.offer
            }
            ModelNameMemory.rememberCloudChoice(destination: snapshot, offer: offer, account: account, for: actions.faceKey)
        }
    }

    private var cloudSelectionConfirmed: Bool {
        PhoneModelPickerProjection.cloudSelectionConfirmed(
            work: work?.value, expectsWork: actions.makeWorkSelection != nil
        )
    }

    private func loadOffer(within budget: PhoneModelPickerRead, token: ModelPickerLifetime.Token) async {
        let result = await budget.scoped(isCurrent: actions.isCurrent) { await actions.readOffer() }
        guard lifetime.isCurrentLoad(token) else { return }
        if case let .value(value) = result { ModelNameMemory.remember(value, for: actions.faceKey) }
        offer = result
    }

    private func loadAccount(within budget: PhoneModelPickerRead) async {
        if let read = actions.subscriptions?.read { await accountState.reload(read, within: budget) }
    }

    private var rows: [PhoneModelPickerProjection.Row] {
        // A snapshot kept from an earlier read is drawn read-only and
        // unchecked while a later read loads or after it fails (W4-X2 r2).
        let atum = snapshot.map {
            PhoneModelPickerProjection.destination($0, destination: destination,
                                                   cloudEligibleAliases: cloudEligibleAliases,
                                                   destinationReady: destinationAuthoritativeForWrite,
                                                   names: names)
        } ?? []
        let rows = atum + PhoneModelPickerProjection.subscriptions(
            snapshot, destination: destination, account: account,
            destinationReady: destinationAuthoritativeForWrite,
            cloudSelectionConfirmed: cloudSelectionConfirmed
        )
        if destination.isCloud, !cloudSelectionConfirmed {
            return rows.map { $0.selected ? $0.selecting(false) : $0 }
        }
        return PhoneModelPickerProjection.yieldingToWork(rows, answering: answeringWork)
    }

    /// The offer's names over the ones an earlier read left (never built-in ones).
    private var names: ManagedModelNames {
        let cached = ModelNameMemory.names(for: actions.faceKey)
        if case let .value(value)? = offer {
            return ManagedModelNames(offer: value, cached: cached.all)
        }
        if let staleOffer = bootstrapEntry?.offer {
            return ManagedModelNames(offer: staleOffer, cached: cached.all)
        }
        return cached
    }

    private var cloudEligibleAliases: Set<String> {
        guard destinationAuthoritativeForWrite else { return [] }
        if let entry = bootstrapEntry {
            return entry.authoritativeCloudEligibleAliases
        }
        guard case let .value(value)? = offer else { return [] }
        return Set(value.models.lazy.filter { $0.eligibility == .ready }.map(\.alias))
    }

    private func choose(_ row: PhoneModelPickerProjection.Row) {
        guard workSaving == nil else { return }
        if row.isSubscription { return chooseSubscription(row) }
        guard savingRowID == nil, destinationAuthoritativeForWrite, let snapshot,
              !row.namePending, row.source == .atum,
              rows.contains(where: { $0.stableID == row.stableID && $0.selectable && !$0.selected }) else { return }
        savingRow = row
        saveFailed = false
        let operation = writes.begin(DestinationModelWrite(destination: destination.rawValue,
                                                           model: row.model))
        Task { @MainActor in
            let result = await actions.save(snapshot, destination, row.model, nil, operation)
            guard !Task.isCancelled else { return }
            savingRow = nil
            switch result {
            case let .saved(snapshot):
                self.snapshot = snapshot
                saveFailed = false
                writes.settled()
                cloudPickLanded()
            case .cancelled: break
            case let .refused(latest), let .consentRequired(_, latest):
                if let latest {
                    // A conflict carries the authoritative snapshot: settled.
                    self.snapshot = latest
                    writes.settled()
                }
                // Without it the outcome is unknown; an identical retry replays.
                saveFailed = true
            }
        }
    }

    /// The same 1.4 / 1.5 cloud write as the composer's picker, behind the
    /// same training-off gate for a ChatGPT pick.
    private func chooseSubscription(_ row: PhoneModelPickerProjection.Row) {
        guard savingRowID == nil, destinationAuthoritativeForWrite, let snapshot, actions.subscriptions?.save != nil,
              PhoneModelPickerProjection.canSelectSubscription(
                  row, snapshot: snapshot, account: account,
                  cloudSelectionConfirmed: cloudSelectionConfirmed) != nil else { return }
        let selection = lifetime.beginSelection()
        guard row.source == .chatGPTPlan else {
            return writeSubscription(row, consent: nil, selection: selection)
        }
        savingRow = row
        saveFailed = false
        Task { @MainActor in
            let decision = await ChatGPTTrainingGate.decide(source: row.source,
                                                            training: actions.subscriptions?.training)
            // A closed picker or a newer pick: this read decides nothing.
            guard !Task.isCancelled, lifetime.isCurrent(selection) else { return }
            switch decision {
            case let .write(consent):
                writeSubscription(row, consent: consent, selection: selection)
            case let .ask(status):
                savingRow = nil
                confirming = PendingChatGPTTraining(row: row, status: status, selection: selection)
            case .failed:
                savingRow = nil
                saveFailed = true
            }
        }
    }

    private func confirmed(_ pending: PendingChatGPTTraining, status: ChatGPTTrainingStatus) {
        guard lifetime.isCurrent(pending.selection) else { return }
        confirming = nil
        guard let consent = status.consent else {
            saveFailed = true
            return
        }
        // The card stood in for the list's Save: once its write lands the
        // sheet closes, as a Save from the list does.
        writeSubscription(pending.row, consent: consent, selection: pending.selection, closesOnSave: true)
    }

    private func retire() {
        lifetime.retire()
        activeForcedLoadToken = nil
        explicitRetrySettledFailure = false
        if let token = retryInterestToken, let principal = retryInterestPrincipal {
            actions.bootstrapStore?.releaseRetryInterest(token, for: principal)
        }
        retryInterestToken = nil
        retryInterestPrincipal = nil
        workWriteTask?.cancel()
        workWriteTask = nil
        if actions.bootstrapStore == nil {
            work?.retire()
            work = nil
            accountState.retire()
        }
        if destinationReadState == .loading { destinationReadState = .unavailable }
        confirming = nil
        savingRow = nil
    }

    private func writeSubscription(_ row: PhoneModelPickerProjection.Row, consent: ChatGPTTrainingConsent?,
                                   selection: ModelPickerLifetime.Token, closesOnSave: Bool = false) {
        guard lifetime.isCurrent(selection), destinationAuthoritativeForWrite,
              let snapshot, let save = actions.subscriptions?.save,
              row.source != .chatGPTPlan || consent != nil,
              let effort = PhoneModelPickerProjection.canSelectSubscription(
                  row, snapshot: snapshot, account: account,
                  cloudSelectionConfirmed: cloudSelectionConfirmed) else {
            savingRow = nil
            saveFailed = true
            return
        }
        savingRow = row
        saveFailed = false
        let operation = subscriptionWrites.begin(SubscriptionWrite(
            connection: row.connectionID, model: row.model, revision: snapshot.revision))
        Task { @MainActor in
            let result = await save(snapshot, row.source, row.model, effort, operation, consent) {
                lifetime.isCurrent(selection)
            }
            guard !Task.isCancelled, lifetime.isCurrent(selection) else { return }
            savingRow = nil
            switch result {
            case let .saved(snapshot):
                self.snapshot = snapshot
                saveFailed = false
                subscriptionWrites.settled()
                cloudPickLanded()
                if closesOnSave { dismiss() }
            case .cancelled: break
            case let .consentRequired(status, latest):
                // The consent changed under the write: nothing was retried.
                if let latest {
                    self.snapshot = latest
                }
                subscriptionWrites.settled()
                confirming = PendingChatGPTTraining(row: row, status: status, selection: selection)
            case let .refused(latest):
                if let latest {
                    self.snapshot = latest
                    subscriptionWrites.settled()
                }
                saveFailed = true
                if let read = actions.subscriptions?.read { await accountState.reload(read) }
            }
        }
    }

    private func copy(_ key: PhonePickerCopyKey) -> String { design.text(key.rawValue) }
    private func symbol(_ glyph: AtumGlyph) -> String { AtumVisualSystem(design: design).symbol(glyph) }
}
