import AtumChat
import AtumDesign
import AtumNativeAPI
import Observation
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

/// Manages a single presentation's retry-interest lease on `LiveModelBootstrapStore`.
@MainActor
private struct ModelPickerRetryLease {
    var token: UUID?
    var principal: NativeID?

    mutating func ensure(store: LiveModelBootstrapStore, principal: NativeID) {
        if self.principal == principal, token != nil { return }
        release(from: store)
        token = store.acquireRetryInterest(for: principal)
        self.principal = principal
    }

    mutating func release(from store: LiveModelBootstrapStore?) {
        if let token, let principal { store?.releaseRetryInterest(token, for: principal) }
        token = nil
        principal = nil
    }
}

private extension PhoneModelPickerWorkSelection {
    var answeringWork: WorkModelSelection? { PhoneModelPickerProjection.answeringWork(value) }
    var savingWork: WorkModelSelection? {
        if case let .saving(choice)? = value?.saveState { return choice }
        return nil
    }
    var hasSaveFailure: Bool {
        if case .failed? = value?.saveState { return true }
        return false
    }

    func makeWorkRows(select: @escaping (WorkModelSelection) -> Void) -> PhoneModelPickerList.WorkRows {
        .init(rows: rows, answering: answeringWork, saving: savingWork, select: select,
              planReadReason: PhoneModelPickerProjection.workPlanReadReason(
                  readsWork: true, eligibility: value?.eligibilityState),
              relayGreyed: PhoneModelPickerProjection.workRelayGreyed(state: value))
    }
}

/// Shared empty / error / loading placeholder used by both conversation and card model pickers.
private struct ModelPickerPlaceholderView: View {
    let design: LiveDesign
    let isUnavailable: Bool
    let isFailed: Bool
    let loadingAccessibilityID: String
    let onRetry: () -> Void

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        if isUnavailable {
            ContentUnavailableView(design.text(PhonePickerCopyKey.modelsUnavailable.rawValue),
                                   image: atum.symbol(.globe))
        } else if isFailed {
            ContentUnavailableView {
                Label(design.text(PhonePickerCopyKey.modelsFailed.rawValue),
                      image: atum.symbol(.alertCircle))
            } actions: {
                Button(design.text(PhonePickerCopyKey.modelsRetry.rawValue), action: onRetry)
            }
        } else {
            ProgressView().accessibilityIdentifier(loadingAccessibilityID)
        }
    }
}

/// Shared presentation state and fenced subscription/Work write coordinator
/// used by both `PhoneConversationModelPicker` and `PhoneModelDestinationsPicker`.
@MainActor @Observable
private final class ModelPickerSharedState {
    var savingRow: PhoneModelPickerProjection.Row?
    var saveFailed = false
    var confirming: PendingChatGPTTraining?
    var work: PhoneModelPickerWorkSelection?
    @ObservationIgnored var lifetime = ModelPickerLifetime()
    @ObservationIgnored var subscriptionWrites = ModelWriteRequests<SubscriptionWrite>()
    @ObservationIgnored var workWriteTask: Task<Void, Never>?
    @ObservationIgnored var retryLease = ModelPickerRetryLease()
    @ObservationIgnored var activeForcedLoadToken: ModelPickerLifetime.Token?

    init(work: PhoneModelPickerWorkSelection? = nil) {
        self.work = work
    }

    var savingRowID: String? { savingRow?.stableID }
    var answeringWork: WorkModelSelection? { work?.answeringWork }
    var workSaving: WorkModelSelection? { work?.savingWork }
    var workSaveFailed: Bool { work?.hasSaveFailure == true }

    func workRows(select: @escaping (WorkModelSelection) -> Void) -> PhoneModelPickerList.WorkRows? {
        work?.makeWorkRows(select: select)
    }

    func handleConnectionsChanged(_ registry: AccountConnections,
                                  read: PhoneSubscriptionAccountReads?,
                                  store: LiveModelBootstrapStore?,
                                  accountState: PhoneModelPickerAccount) {
        guard read?.isCurrent() == true else { return }
        if let store { store.recordAccountConnectionsLanded(registry) }
        else { accountState.landed(registry) }
    }

    func startWorkSave(_ choice: WorkModelSelection,
                       scopeCurrent: @escaping NativeDispatchGate,
                       onSettled: @escaping @MainActor (PhoneModelPickerWorkSelection) async -> Void) {
        guard let work else { return }
        let selection = lifetime.beginSelection()
        let writeCurrent: NativeDispatchGate = { [weak self] in
            scopeCurrent() && (self?.lifetime.isCurrent(selection) == true)
        }
        saveFailed = false
        workWriteTask?.cancel()
        workWriteTask = Task { @MainActor in
            await work.save(choice, isWriteCurrent: writeCurrent)
            guard !Task.isCancelled, writeCurrent() else { return }
            await onSettled(work)
        }
    }

    struct SubscriptionContext {
        let snapshot: ManagedModelDestinationSnapshot
        let account: PhoneSubscriptionAccount?
        let cloudSelectionConfirmed: Bool
        let subscriptions: AssistantSubscriptionActions
        let onSaved: @MainActor (ManagedModelDestinationSnapshot) async -> Void
        let onLatest: @MainActor (ManagedModelDestinationSnapshot) -> Void
        let onReloadAccount: @MainActor () async -> Void
        let onDismiss: @MainActor () -> Void
    }

    func chooseSubscription(_ row: PhoneModelPickerProjection.Row, context: SubscriptionContext) {
        guard PhoneModelPickerProjection.canSelectSubscription(
            row, snapshot: context.snapshot, account: context.account,
            cloudSelectionConfirmed: context.cloudSelectionConfirmed) != nil else { return }
        let selection = lifetime.beginSelection()
        guard row.source == .chatGPTPlan else {
            return writeSubscription(row, consent: nil, selection: selection, closesOnSave: false, context: context)
        }
        savingRow = row
        saveFailed = false
        Task { @MainActor in
            let decision = await ChatGPTTrainingGate.decide(source: row.source, training: context.subscriptions.training)
            guard !Task.isCancelled, self.lifetime.isCurrent(selection) else { return }
            switch decision {
            case let .write(consent):
                self.writeSubscription(row, consent: consent, selection: selection, closesOnSave: false, context: context)
            case let .ask(status):
                self.savingRow = nil
                self.confirming = PendingChatGPTTraining(row: row, status: status, selection: selection)
            case .failed:
                self.savingRow = nil
                self.saveFailed = true
            }
        }
    }

    func confirmTraining(_ pending: PendingChatGPTTraining, status: ChatGPTTrainingStatus, context: SubscriptionContext?) {
        guard lifetime.isCurrent(pending.selection) else { return }
        confirming = nil
        guard let consent = status.consent, let context else {
            savingRow = nil
            saveFailed = true
            return
        }
        writeSubscription(pending.row, consent: consent, selection: pending.selection, closesOnSave: true, context: context)
    }

    private func writeSubscription(_ row: PhoneModelPickerProjection.Row,
                                   consent: ChatGPTTrainingConsent?,
                                   selection: ModelPickerLifetime.Token,
                                   closesOnSave: Bool,
                                   context: SubscriptionContext) {
        guard lifetime.isCurrent(selection),
              row.source != .chatGPTPlan || consent != nil,
              let effort = PhoneModelPickerProjection.canSelectSubscription(
                  row, snapshot: context.snapshot, account: context.account,
                  cloudSelectionConfirmed: context.cloudSelectionConfirmed) else {
            savingRow = nil
            saveFailed = true
            return
        }
        savingRow = row
        saveFailed = false
        let operation = subscriptionWrites.begin(SubscriptionWrite(
            connection: row.connectionID, model: row.model, revision: context.snapshot.revision))
        Task { @MainActor in
            let result = await context.subscriptions.save(
                context.snapshot, row.source, row.model, effort, operation, consent
            ) { self.lifetime.isCurrent(selection) }
            guard !Task.isCancelled, self.lifetime.isCurrent(selection) else { return }
            defer { self.savingRow = nil }
            switch result {
            case let .saved(value):
                self.subscriptionWrites.settled()
                await context.onSaved(value)
                if closesOnSave { context.onDismiss() }
            case .cancelled: break
            case let .consentRequired(status, latest):
                if let latest { context.onLatest(latest) }
                self.subscriptionWrites.settled()
                self.confirming = PendingChatGPTTraining(row: row, status: status, selection: selection)
            case let .refused(latest):
                if let latest {
                    context.onLatest(latest)
                    self.subscriptionWrites.settled()
                }
                self.saveFailed = true
                await context.onReloadAccount()
            }
        }
    }

    func retire(store: LiveModelBootstrapStore?,
                ownsWork: Bool,
                accountState: PhoneModelPickerAccount,
                keepingSettledAccount: Bool) {
        lifetime.retire()
        activeForcedLoadToken = nil
        retryLease.release(from: store)
        workWriteTask?.cancel()
        workWriteTask = nil
        if ownsWork {
            work?.retire()
            work = nil
        }
        if store == nil {
            accountState.retire(keepingSettled: keepingSettledAccount)
        }
        confirming = nil
        savingRow = nil
    }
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
    @State private var unavailable = false
    @State private var loadFailed = false
    @State private var pickedAtum: PhoneModelPickerProjection.ChipPick?
    private var pickedAtumModel: String? { pickedAtum?.row.model }
    @State private var savingEffort: ManagedModelEffort?
    @State private var writes = ModelWriteRequests<ConversationModelWrite>()
    @State private var destinationWrites = ModelWriteRequests<ConversationDestinationWrite>()
    @State private var accountState: PhoneModelPickerAccount
    private var account: PhoneSubscriptionAccount? { accountState.value }
    private var handoffs: [PhoneModelPickerProjection.WorkPlanHandoff] { account?.workPlanHandoffs ?? [] }
    @State private var shared: ModelPickerSharedState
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
        _shared = State(initialValue: ModelPickerSharedState(work: resolvedWork))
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
            work: shared.work?.value, expectsWork: destinations?.makeWorkSelection != nil
        )
    }

    private var subscriptionSelectionConfirmed: Bool { pickedAtumModel == nil && cloudSelectionConfirmed }

    private var workForThinking: WorkModelSelectionSnapshot? {
        guard let work = shared.work, work.agentPrincipal == snapshot?.agentPrincipal,
              let state = work.value else { return nil }
        if case .saving = state.saveState { return nil }
        return state.readySnapshot
    }

    private func thinking(in rows: [PhoneModelPickerProjection.Row]) -> PhoneModelPickerProjection.Thinking? {
        PhoneModelPickerProjection.workThinking(shared.work?.value)
            ?? snapshot.flatMap { PhoneModelPickerProjection.conversationThinking(offer: $0, rows: rows, work: workForThinking) }
    }

    private var saving: Bool { shared.savingRowID != nil || savingEffort != nil || shared.workSaving != nil }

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
        !rows.isEmpty || shared.savingRow != nil || !handoffs.isEmpty || shared.work?.rows.isEmpty == false
    }

    var body: some View {
        // One stable container: its disappearance is the picker closing, not
        // the list giving way to the training card.
        ZStack { content }
            .task { await load() }
            .onChange(of: bootstrapEntry) { _, entry in
                guard let entry, destinations?.isCurrent() == true, shared.activeForcedLoadToken == nil else { return }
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
            if let confirming = shared.confirming, let training = destinations?.subscriptions?.training {
                ChatGPTTrainingConfirmView(design: design, actions: training, status: confirming.status,
                                           isSelectionCurrent: { shared.lifetime.isCurrent(confirming.selection) },
                                           onConfirmed: { confirmed(confirming, status: $0) },
                                           onKeep: { shared.confirming = nil })
            } else if hasRenderableContent {
                PhoneModelPickerList(
                    design: design,
                    matrixAccountID: actions?.matrixAccountID ?? destinations?.matrixAccountID ?? "",
                    destinationID: cloudDestination.rawValue,
                    rows: rows,
                    context: .conversation,
                    savingRowID: shared.savingRowID,
                    savingRow: shared.savingRow,
                    saveFailed: shared.saveFailed || shared.workSaveFailed,
                    thinking: thinking,
                    stagedThinking: { row in
                        guard atumWritable, row.source == .atum, !row.isSubscription, let snapshot else { return nil }
                        return PhoneModelPickerProjection.stagedThinking(snapshot, model: row.model,
                                                                         destinationWrite: savesThroughDestination)
                    },
                    savingEffort: savingEffort ?? shared.workSaving?.effort,
                    showsEffortCost: shared.answeringWork == nil,
                    selectEffort: { level in
                        if let model = thinking?.model { chooseEffort(level, shownModel: model) }
                    },
                    planConnects: PhoneModelPickerList.planConnects(account),
                    planSignInAgain: PhoneModelPickerList.planSignInAgain(account),
                    makeConnectionsPoll: destinations?.subscriptions?.makeConnectionsPoll,
                    macPresence: destinations?.bootstrapStore?.macPairingPresence ?? .unknown,
                    onConnectionsChanged: { registry in
                        shared.handleConnectionsChanged(
                            registry, read: destinations?.subscriptions?.read,
                            store: destinations?.bootstrapStore, accountState: accountState
                        )
                    },
                    destinationStatus: PhoneModelPickerStatus.destination(destinationReadState),
                    providerStatuses: PhoneModelPickerStatus.providers(account),
                    handoffs: handoffs,
                    work: shared.workRows(select: chooseWork),
                    retry: { _ in Task { await load(force: true) } },
                    select: { row, effort in choose(row, effort: effort) }
                )
            } else {
                ModelPickerPlaceholderView(
                    design: design,
                    isUnavailable: unavailable,
                    isFailed: loadFailed,
                    loadingAccessibilityID: "assistant.model.loading",
                    onRetry: { Task { await load(force: true) } }
                )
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
        guard let token = shared.lifetime.beginLoad() else { return }
        defer { shared.lifetime.endLoad(token) }
        let budget = destinations?.makeBootstrapBudget?() ?? PhoneModelPickerRead()
        unavailable = false
        loadFailed = false

        if let store = destinations?.bootstrapStore, let principal = destinations?.agentPrincipal,
           let destinations {
            shared.retryLease.ensure(store: store, principal: principal)
            if shared.work?.value == nil {
                shared.work = store.sharedWorkSelection(for: principal)
            }
            if force {
                shared.activeForcedLoadToken = token
                destinationRead.begin()
                offerReadState = .loading
            } else if let cached = store.entry(for: principal) {
                adoptBootstrapEntry(cached)
            }
            defer {
                if shared.activeForcedLoadToken == token { shared.activeForcedLoadToken = nil }
            }
            var entry = await store.bootstrap(for: principal, force: force, budget: budget)
            guard shared.lifetime.isCurrentLoad(token) else { return }
            if shared.activeForcedLoadToken == token { shared.activeForcedLoadToken = nil }
            guard destinations.isCurrent() else {
                resetOnScopeLoss()
                return
            }
            if entry.offer == nil, entry.destination == nil,
               entry.offerState == .unavailable, entry.destinationState == .unavailable,
               let live = store.entry(for: principal) {
                entry = live
            }
            if shared.work?.value == nil {
                shared.work = store.sharedWorkSelection(for: principal)
            }
            adoptBootstrapEntry(entry)
            if hasRenderableContent { return }
            if !force, entry.isRetrying || store.isRetrying(principal) {
                await store.waitForPendingRetry(for: principal)
                guard shared.lifetime.isCurrentLoad(token) else { return }
                guard destinations.isCurrent() else {
                    resetOnScopeLoss()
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

        if shared.work?.value == nil { shared.work = destinations?.makeWorkSelection?() }
        async let accountLoad: Void = loadAccount(within: budget)
        async let workLoad: Void = loadWork(within: budget)
        async let offerRead = loadOffer(within: budget, token: token)
        async let defaultsRead = loadDestination(within: budget, token: token)
        let (offer, defaults, _, _) = await (offerRead, defaultsRead, accountLoad, workLoad)
        guard shared.lifetime.isCurrentLoad(token) else { return }
        if case .value? = offer { return }
        if case .value? = defaults { return }
        unavailable = Task.isCancelled || offer?.state == .unavailable || defaults?.state == .unavailable
        loadFailed = !unavailable
    }

    @MainActor private func adoptBootstrapEntry(_ entry: LiveModelBootstrapStore.AgentEntry) {
        if let offer = entry.offer, entry.isOfferAuthoritativeForWrite {
            if offer.revision >= snapshot?.revision ?? .min {
                apply(offer, notifyParent: false)
            } else {
                offerReadState = .ready
            }
        } else {
            if let offer = entry.offer, offer.revision >= snapshot?.revision ?? .min {
                // Keep cached offer visible read-only for SWR display without granting write authority.
                ModelNameMemory.remember(offer, for: modelFaceKey)
                snapshot = offer
                pickedAtum = PhoneModelPickerProjection.reconciled(pickedAtum, destination: destination, offer: offer)
            }
            if entry.degradedDomains.contains(.offer) || entry.offerState == .failed {
                offerReadState = .failed
            } else {
                offerReadState = entry.offerState
            }
        }
        if let dest = entry.destination, entry.isDestinationAuthoritativeForWrite {
            applyDestination(dest, notifyParent: false)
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
                    if let dest = entry.destination { applyDestination(dest, notifyParent: false) }
                }
            }
        }
    }

    @MainActor private func resetOnScopeLoss() {
        destinationRead = PhoneModelPickerDestinationRead(canRead: false)
        offerReadState = .unavailable
        snapshot = nil
        pickedAtum = nil
        unavailable = true
    }

    private func loadAccount(within budget: PhoneModelPickerRead) async {
        if let read = destinations?.subscriptions?.read { await accountState.reload(read, within: budget) }
    }

    /// A read only: opening the picker never writes a Work or cloud choice.
    private func loadWork(within budget: PhoneModelPickerRead = PhoneModelPickerRead()) async {
        await shared.work?.reload(within: budget)
        if let confirmed = shared.work?.value?.readySnapshot { onWorkSelection(confirmed) }
    }

    /// A Work row's tap: `work_selection_set` for that plan and model, and
    /// nothing else. The cloud choice is left as it is.
    private func chooseWork(_ choice: WorkModelSelection) {
        guard let work = shared.work, !saving,
              let row = work.rows.first(where: { $0.id.matchesModel(choice) }), row.selectable,
              !row.selected else { return }
        let scopeCurrent = destinations?.isCurrent
        shared.startWorkSave(choice, scopeCurrent: { scopeCurrent?() ?? true }) { work in
            guard !work.hasSaveFailure, let saved = work.value?.readySnapshot, saved.selection == choice else {
                await loadWork()
                return
            }
            ModelNameMemory.rememberWorkChoice(work.value, account: account, for: modelFaceKey)
            pickedAtum = nil
            onWorkSelection(saved)
            dismiss()
        }
    }

    private func loadOffer(within budget: PhoneModelPickerRead, token: ModelPickerLifetime.Token) async
        -> AssistantModelLoadResult? {
        await loadOffer(within: budget, isCurrent: { shared.lifetime.isCurrentLoad(token) })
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
        guard shared.lifetime.isCurrentLoad(token) else { return nil }
        guard destinations.isCurrent() else {
            resetOnScopeLoss()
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
        guard shared.workSaving == nil else { return }
        if row.isSubscription { return chooseSubscription(row) }
        let model = row.model
        guard shared.savingRowID == nil, savingEffort == nil, atumWritable, !row.namePending, row.source == .atum,
              rows.contains(where: { $0.stableID == row.stableID && $0.selectable && !$0.selected }) else { return }
        let offered = snapshot?.models.first(where: { $0.alias == model })
        let staged = chosen.flatMap { offered?.efforts.contains($0) == true ? $0 : nil }
        if let destination = destinationRead.readySnapshot, savesThroughDestination {
            let destinationLevel = staged.flatMap {
                PhoneModelPickerProjection.destinationEfforts.contains($0) ? $0 : nil
            }
            let effort = destinationLevel ?? offered?.selectionEffort
            shared.savingRow = row
            saveDestination(destination, model: model, effort: effort)
            return
        }
        if let snapshot, let offer = offered {
            guard offer.eligibility == .ready, let effort = staged ?? offer.selectionEffort else { return }
            shared.savingRow = row
            save(snapshot, model: model, effort: effort)
            return
        }
        guard let destination = destinationRead.readySnapshot else { return }
        shared.savingRow = row
        saveDestination(destination, model: model)
    }

    /// A thinking-level change writes the model that answers now with the new
    /// level: the same fenced save a model pick makes.
    private func chooseEffort(_ level: ManagedModelEffort, shownModel: String) {
        guard !saving else { return }
        if let work = shared.work, let thinking = PhoneModelPickerProjection.workThinking(work.value),
           thinking.model == shownModel, thinking.canChange(to: level) {
            let selection = shared.lifetime.beginSelection()
            let scopeCurrent = destinations?.isCurrent
            let writeCurrent: NativeDispatchGate = {
                (scopeCurrent?() ?? true) && shared.lifetime.isCurrent(selection)
            }
            shared.workWriteTask?.cancel()
            shared.workWriteTask = Task { @MainActor in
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
        shared.saveFailed = false
        let operation = writes.begin(ConversationModelWrite(model: model, effort: effort,
                                                            revision: snapshot.revision))
        Task { @MainActor in
            let result = await actions.save(snapshot, model, effort, operation, workFence) {
                workFence == nil || workFence == workForThinking
            }
            guard !Task.isCancelled, shared.work?.value != nil || workFence == nil else { return }
            defer {
                shared.savingRow = nil
                savingEffort = nil
            }
            switch result {
            case let .saved(value):
                apply(value)
                shared.work?.recordSavedSelection(.init(revision: value.revision, selection: nil))
                if actions.isCurrent() {
                    ModelNameMemory.rememberCloudChoice(destination: nil, offer: value, account: nil, for: modelFaceKey)
                }
                reportAtumPick(value.choice.model, revision: value.revision)
                writes.settled()
                await loadWork()
                return
            case let .conflict(latest):
                if let latest { apply(latest) }
                shared.saveFailed = true
                writes.settled()
            case .failed:
                shared.saveFailed = true
            }
            if workFence != nil { await loadWork() }
        }
    }

    private func saveDestination(_ snapshot: ManagedModelDestinationSnapshot, model: String,
                                 effort: ManagedModelEffort? = nil) {
        guard let destinations else { return }
        let selection = shared.lifetime.beginSelection()
        shared.saveFailed = false
        let operation = destinationWrites.begin(ConversationDestinationWrite(
            model: model, effort: effort, revision: snapshot.revision
        ))
        Task { @MainActor in
            let result = await destinations.save(snapshot, cloudDestination, model, effort, operation)
            guard !Task.isCancelled, shared.lifetime.isCurrent(selection) else { return }
            defer { shared.savingRow = nil }
            switch result {
            case let .saved(value):
                pickedAtum = nil
                applyDestination(value)
                shared.work?.invalidateSelectionRead()
                onPick(nil)
                destinationWrites.settled()
                let budget = PhoneModelPickerRead()
                async let workLoad: Void = loadWork(within: budget)
                _ = await loadOffer(within: budget, isCurrent: { shared.lifetime.isCurrent(selection) })
                await workLoad
                if cloudSelectionConfirmed { rememberCloudChoice(value) }
            case .cancelled: break
            case let .refused(latest), let .consentRequired(_, latest):
                if let latest { applyDestination(latest) }
                shared.saveFailed = true
                destinationWrites.settled()
            }
        }
    }

    private func subscriptionContext(for row: PhoneModelPickerProjection.Row) -> ModelPickerSharedState.SubscriptionContext? {
        guard let destination = destinationRead.readySnapshot,
              let subscriptions = destinations?.subscriptions else { return nil }
        return .init(
            snapshot: destination, account: account,
            cloudSelectionConfirmed: subscriptionSelectionConfirmed, subscriptions: subscriptions,
            onSaved: { value in
                pickedAtum = nil
                applyDestination(value)
                shared.work?.invalidateSelectionRead()
                onPick(PhoneModelPickerProjection.settledDestinationPick(row, destination: value))
                await loadWork()
                if cloudSelectionConfirmed { rememberCloudChoice(value) }
            },
            onLatest: { applyDestination($0) },
            onReloadAccount: { await accountState.reload(subscriptions.read) },
            onDismiss: { dismiss() }
        )
    }

    private func chooseSubscription(_ row: PhoneModelPickerProjection.Row) {
        guard shared.savingRowID == nil, savingEffort == nil,
              let context = subscriptionContext(for: row) else { return }
        shared.chooseSubscription(row, context: context)
    }

    private func confirmed(_ pending: PendingChatGPTTraining, status: ChatGPTTrainingStatus) {
        shared.confirmTraining(pending, status: status, context: subscriptionContext(for: pending.row))
    }

    private func retire() {
        shared.retire(store: destinations?.bootstrapStore, ownsWork: ownsWorkSelection,
                      accountState: accountState, keepingSettledAccount: true)
        if destinationReadState == .loading { destinationRead.settle(.unavailable) }
        savingEffort = nil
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

    private func apply(_ value: ManagedModelSnapshot, notifyParent: Bool = true) {
        ModelNameMemory.remember(value, for: modelFaceKey)
        snapshot = value
        offerReadState = .ready
        pickedAtum = PhoneModelPickerProjection.reconciled(pickedAtum, destination: destination, offer: value)
        unavailable = false
        loadFailed = false
        shared.saveFailed = false
        if notifyParent { onSnapshot(value) }
    }

    private func applyDestination(_ value: ManagedModelDestinationSnapshot, notifyParent: Bool = true) {
        destinationRead.settle(.value(value))
        pickedAtum = PhoneModelPickerProjection.reconciled(pickedAtum, destination: value, offer: snapshot)
        unavailable = false
        loadFailed = false
        shared.saveFailed = false
        if notifyParent { onDestination(value) }
    }

    private var cloudDestination: ManagedModelDestinationID {
        try! ManagedModelDestinationID("cloud")
    }

    private func phoneCopy(_ key: PhoneModelPickerStateCopyKey) -> String { design.text(key.rawValue) }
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
    @State private var writes = ModelWriteRequests<DestinationModelWrite>()
    @State private var accountState = PhoneModelPickerAccount()
    private var account: PhoneSubscriptionAccount? { accountState.value }
    private var handoffs: [PhoneModelPickerProjection.WorkPlanHandoff] { account?.workPlanHandoffs ?? [] }
    @State private var shared = ModelPickerSharedState()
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
                guard let entry, actions.isCurrent(), shared.activeForcedLoadToken == nil else { return }
                adoptDestinationsEntry(entry, allowSilentRetryLoading: !explicitRetrySettledFailure)
                if hasRenderableContent {
                    explicitRetrySettledFailure = false
                }
            }
            .onModelPickerRefresh { await loadWork() }
    }

    private var hasRenderableContent: Bool {
        !rows.isEmpty || shared.savingRow != nil || !handoffs.isEmpty || shared.work?.rows.isEmpty == false
    }

    private var content: some View {
        Group {
            if let confirming = shared.confirming, let training = actions.subscriptions?.training {
                ChatGPTTrainingConfirmView(design: design, actions: training, status: confirming.status,
                                           isSelectionCurrent: { shared.lifetime.isCurrent(confirming.selection) },
                                           onConfirmed: { confirmed(confirming, status: $0) },
                                           onKeep: { shared.confirming = nil })
            } else if hasRenderableContent {
                PhoneModelPickerList(
                    design: design,
                    matrixAccountID: actions.matrixAccountID,
                    destinationID: destination.rawValue,
                    rows: rows,
                    context: .cloudAssistant,
                    savingRowID: shared.savingRowID,
                    savingRow: shared.savingRow,
                    saveFailed: shared.saveFailed || shared.workSaveFailed,
                    planConnects: PhoneModelPickerList.planConnects(account),
                    planSignInAgain: PhoneModelPickerList.planSignInAgain(account),
                    makeConnectionsPoll: actions.subscriptions?.makeConnectionsPoll,
                    macPresence: actions.bootstrapStore?.macPairingPresence ?? .unknown,
                    onConnectionsChanged: { registry in
                        shared.handleConnectionsChanged(
                            registry, read: actions.subscriptions?.read,
                            store: actions.bootstrapStore, accountState: accountState
                        )
                    },
                    destinationStatus: PhoneModelPickerStatus.destination(destinationReadState),
                    providerStatuses: PhoneModelPickerStatus.providers(account),
                    handoffs: handoffs,
                    work: shared.workRows(select: chooseWork),
                    retry: { _ in Task { await load(force: true) } },
                    select: { row, _ in choose(row) }
                )
            } else {
                ModelPickerPlaceholderView(
                    design: design,
                    isUnavailable: destinationReadState == .unavailable,
                    isFailed: destinationReadState == .failed,
                    loadingAccessibilityID: "assistant.model.destinations.loading",
                    onRetry: { Task { await load(force: true) } }
                )
            }
        }
    }

    @MainActor private func load(force: Bool = false) async {
        guard let token = shared.lifetime.beginLoad() else { return }
        defer { shared.lifetime.endLoad(token) }
        let budget = actions.makeBootstrapBudget?() ?? PhoneModelPickerRead()
        if let store = actions.bootstrapStore, let principal = actions.agentPrincipal {
            shared.retryLease.ensure(store: store, principal: principal)
            accountState = store.accountState
            if shared.work?.value == nil {
                shared.work = store.sharedWorkSelection(for: principal)
            }
            if force {
                explicitRetrySettledFailure = false
                shared.activeForcedLoadToken = token
                destinationReadState = .loading
                offer = nil
            } else if let cached = store.entry(for: principal) {
                adoptDestinationsEntry(cached, allowSilentRetryLoading: true)
            }
            defer {
                if shared.activeForcedLoadToken == token { shared.activeForcedLoadToken = nil }
            }
            var entry = await store.bootstrap(for: principal, force: force, budget: budget)
            guard shared.lifetime.isCurrentLoad(token) else { return }
            if shared.activeForcedLoadToken == token { shared.activeForcedLoadToken = nil }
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
                    guard shared.lifetime.isCurrentLoad(token) else { return }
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
        if shared.work?.value == nil { shared.work = actions.makeWorkSelection?() }
        async let accountLoad: Void = loadAccount(within: budget)
        async let workLoad: Void = loadWork(within: budget)
        async let offerLoad: Void = loadOffer(within: budget, token: token)
        let result = await budget.scoped(isCurrent: actions.isCurrent) { await actions.read() }
        if shared.lifetime.isCurrentLoad(token) {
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

    private func loadWork(within budget: PhoneModelPickerRead = PhoneModelPickerRead()) async {
        await shared.work?.reload(within: budget)
    }

    private func chooseWork(_ choice: WorkModelSelection) {
        guard let work = shared.work, shared.savingRowID == nil, shared.workSaving == nil,
              let row = work.rows.first(where: { $0.id == choice }), row.selectable,
              !row.selected else { return }
        shared.startWorkSave(choice, scopeCurrent: actions.isCurrent) { work in
            guard !work.hasSaveFailure, work.value?.readySnapshot?.selection == choice else { return }
            ModelNameMemory.rememberWorkChoice(work.value, account: account, for: actions.faceKey)
            dismiss()
        }
    }

    private func cloudPickLanded() {
        guard destination.isCloud else { return }
        shared.work?.invalidateSelectionRead()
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
            work: shared.work?.value, expectsWork: actions.makeWorkSelection != nil
        )
    }

    private func loadOffer(within budget: PhoneModelPickerRead, token: ModelPickerLifetime.Token) async {
        let result = await budget.scoped(isCurrent: actions.isCurrent) { await actions.readOffer() }
        guard shared.lifetime.isCurrentLoad(token) else { return }
        if case let .value(value) = result { ModelNameMemory.remember(value, for: actions.faceKey) }
        offer = result
    }

    private func loadAccount(within budget: PhoneModelPickerRead) async {
        if let read = actions.subscriptions?.read { await accountState.reload(read, within: budget) }
    }

    private var rows: [PhoneModelPickerProjection.Row] {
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
        return PhoneModelPickerProjection.yieldingToWork(rows, answering: shared.answeringWork)
    }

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
        guard shared.workSaving == nil else { return }
        if row.isSubscription { return chooseSubscription(row) }
        guard shared.savingRowID == nil, destinationAuthoritativeForWrite, let snapshot,
              !row.namePending, row.source == .atum,
              rows.contains(where: { $0.stableID == row.stableID && $0.selectable && !$0.selected }) else { return }
        shared.savingRow = row
        shared.saveFailed = false
        let operation = writes.begin(DestinationModelWrite(destination: destination.rawValue,
                                                           model: row.model))
        Task { @MainActor in
            let result = await actions.save(snapshot, destination, row.model, nil, operation)
            guard !Task.isCancelled else { return }
            shared.savingRow = nil
            switch result {
            case let .saved(snapshot):
                self.snapshot = snapshot
                shared.saveFailed = false
                writes.settled()
                cloudPickLanded()
            case .cancelled: break
            case let .refused(latest), let .consentRequired(_, latest):
                if let latest {
                    self.snapshot = latest
                    writes.settled()
                }
                shared.saveFailed = true
            }
        }
    }

    private var subscriptionContext: ModelPickerSharedState.SubscriptionContext? {
        guard destinationAuthoritativeForWrite, let snapshot,
              let subscriptions = actions.subscriptions else { return nil }
        return .init(
            snapshot: snapshot, account: account,
            cloudSelectionConfirmed: cloudSelectionConfirmed, subscriptions: subscriptions,
            onSaved: { saved in
                self.snapshot = saved
                shared.saveFailed = false
                cloudPickLanded()
            },
            onLatest: { self.snapshot = $0 },
            onReloadAccount: { await accountState.reload(subscriptions.read) },
            onDismiss: { dismiss() }
        )
    }

    private func chooseSubscription(_ row: PhoneModelPickerProjection.Row) {
        guard shared.savingRowID == nil, let context = subscriptionContext else { return }
        shared.chooseSubscription(row, context: context)
    }

    private func confirmed(_ pending: PendingChatGPTTraining, status: ChatGPTTrainingStatus) {
        shared.confirmTraining(pending, status: status, context: subscriptionContext)
    }

    private func retire() {
        explicitRetrySettledFailure = false
        shared.retire(store: actions.bootstrapStore, ownsWork: actions.bootstrapStore == nil,
                      accountState: accountState, keepingSettledAccount: false)
        if destinationReadState == .loading { destinationReadState = .unavailable }
    }
}
