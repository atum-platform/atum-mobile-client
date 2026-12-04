import AtumChat
import AtumDesign
import AtumNativeAPI
import Observation
import SwiftUI

extension AgentHomeSnapshot {
    /// Mirrors desktop's AGENT_HOMES_CLOUD_ONLY (2026-11-09). Existing Mac
    /// homes remain readable, but the only offered move is to the cloud.
    var offeredHomeDestinations: [AgentHomeLocation] { [.cloud] }
}

struct AssistantHomeValue: Equatable {
    let snapshot: AgentHomeSnapshot
    let destinations: ManagedModelDestinationSnapshot
    let cloudModels: ManagedModelSnapshot
    let application: AgentHomeModelApplication?
    let choiceOverride: AgentHomeModelChoice?
    let pendingNextTurn: Bool

    var choiceRevision: Int64 { application?.choiceRevision ?? destinations.revision }

    var currentChoice: AgentHomeModelChoice? {
        if let choiceOverride { return choiceOverride }
        if let application { return application.choice }
        guard let choice = try? legacyChoice(for: snapshot.placement.location) else { return nil }
        return choice
    }

    func legacyChoice(for home: AgentHomeLocation) throws -> AgentHomeModelChoice? {
        let destination = try ManagedModelDestinationID(home.destinationID)
        guard let choice = destinations.choice(for: destination) else { return nil }
        guard home == .cloud, let level = choice.managedEffort,
              let effort = AgentHomeModelEffort(rawValue: level.rawValue) else { return nil }
        return try AgentHomeModelChoice(home: .cloud, source: .atum,
                                        connectionRef: AgentHomeContract.managedConnectionRef,
                                        model: choice.model, effort: effort)
    }
}
enum AssistantHomeLoadResult {
    case value(AssistantHomeValue)
    case unavailable
    case failed
}

enum AssistantHomeCatalogResult { case value(AgentHomeMacCatalog), unavailable, failed }

struct AssistantHomeActions {
    let matrixAccountID: String
    // The authenticated phone channel authorizes owner writes in agent-home/2.5.
    // Each owner write also takes the request ID of its logical operation: a
    // retry passes the same one, with the same idempotency key in its input.
    let read: () async -> AssistantHomeLoadResult
    let catalog: (NativeID) async -> AssistantHomeCatalogResult
    let preflight: (AgentHomePreflightInput, NativeID) async -> Result<AgentHomeMovePreflight, Error>
    let move: (AgentHomeMoveInput, NativeID) async -> Result<AgentHomeMoveCommandResult, Error>
    let cancel: (AgentHomeCancelInput, NativeID) async -> Result<AgentHomeMoveCommandResult, Error>
    let progress: (NativeID) async -> Result<AgentHomeMoveProgress, Error>
    let writeModel: (AgentHomeModelChoiceInput, NativeID) async -> Result<AgentHomeModelChoiceResult, Error>
    let application: () async -> AgentHomeModelApplication?
}

private struct AgentHomeMovePayload: Hashable, Sendable {
    let target: AgentHomeLocation
    let epoch: Int64
    let activeMoveID: NativeID?
    let accepted: AgentHomeAcceptedPreflight
    let acceptsCheckpointLoss: Bool
}

@MainActor @Observable
private final class AssistantHomePendingMove {
    private(set) var moveID: NativeID?
    private(set) var unknownMoveID: NativeID?
    private(set) var baselineHomeEpoch: Int64?
    private(set) var confirmedActiveMoveID: NativeID?
    private(set) var confirmedProgress: AgentHomeMoveProgress?
    private(set) var submissionInFlight = false
    private var activeSubmissionToken: UUID?
    var writes = AgentHomeOwnerWrites<AgentHomeMovePayload>()
    private(set) var reconciling = false
    private var reconcileRequested = false
    private var nextReadSequence: UInt64 = 0
    private var latestAppliedReadSequence: UInt64 = 0
    @ObservationIgnored private var reconcileTask: Task<Void, Never>?
    @ObservationIgnored private var reconcileTaskID: UUID?
    @ObservationIgnored private var verifyActiveTask: Task<Void, Never>?
    @ObservationIgnored private var verifyActiveTaskID: UUID?

    var hasUnresolvedMove: Bool { unknownMoveID != nil }

    var hasActiveMove: Bool {
        submissionInFlight
            || unknownMoveID != nil
            || confirmedActiveMoveID != nil
            || (confirmedProgress.map { !$0.isTerminal } ?? false)
    }

    @discardableResult
    func beginSubmission(moveID: NativeID, homeEpoch: Int64) -> UUID {
        stopBackgroundChecks()
        let token = UUID()
        activeSubmissionToken = token
        submissionInFlight = true
        self.moveID = moveID
        unknownMoveID = moveID
        baselineHomeEpoch = homeEpoch
        confirmedActiveMoveID = nil
        confirmedProgress = nil
        return token
    }

    func isActiveSubmission(token: UUID) -> Bool {
        activeSubmissionToken == token
    }

    @discardableResult
    func finishSubmissionInconclusive(token: UUID, moveID: NativeID, homeEpoch: Int64) -> Bool {
        guard activeSubmissionToken == token else { return false }
        activeSubmissionToken = nil
        submissionInFlight = false
        self.moveID = moveID
        unknownMoveID = moveID
        baselineHomeEpoch = homeEpoch
        return true
    }

    func recordProgress(_ next: AgentHomeMoveProgress) {
        recordProgress(next, keepingReconcileTask: nil, keepingVerifyTask: nil)
    }

    private func recordProgress(_ next: AgentHomeMoveProgress,
                                keepingReconcileTask: UUID?,
                                keepingVerifyTask: UUID?) {
        stopBackgroundChecks(keepingReconcileTask: keepingReconcileTask,
                             keepingVerifyTask: keepingVerifyTask)
        if keepingReconcileTask != nil {
            reconciling = false
            reconcileRequested = false
        }
        activeSubmissionToken = nil
        submissionInFlight = false
        unknownMoveID = nil
        baselineHomeEpoch = nil
        writes.settled()
        confirmedProgress = next
        confirmedActiveMoveID = next.isTerminal ? nil : next.moveID
        moveID = next.isTerminal ? nil : next.moveID
    }

    func confirmActiveMove(_ activeMoveID: NativeID, homeEpoch: Int64) {
        stopBackgroundChecks()
        activeSubmissionToken = nil
        submissionInFlight = false
        unknownMoveID = nil
        baselineHomeEpoch = homeEpoch
        confirmedActiveMoveID = activeMoveID
        if confirmedProgress?.moveID != activeMoveID || confirmedProgress?.isTerminal == true {
            confirmedProgress = nil
        }
        moveID = activeMoveID
        writes.settled()
    }

    func resolved(keepMoveID: NativeID? = nil) {
        stopBackgroundChecks()
        activeSubmissionToken = nil
        submissionInFlight = false
        unknownMoveID = nil
        baselineHomeEpoch = nil
        confirmedActiveMoveID = nil
        confirmedProgress = nil
        moveID = keepMoveID
        writes.settled()
    }

    func beginRead() -> UInt64 {
        nextReadSequence &+= 1
        return nextReadSequence
    }

    @discardableResult
    func applyRead(_ snapshot: AgentHomeSnapshot, sequence: UInt64) -> Bool {
        guard sequence > latestAppliedReadSequence else { return false }
        latestAppliedReadSequence = sequence
        observeAuthoritativeSnapshot(snapshot)
        return true
    }

    func observeAuthoritativeSnapshot(_ snapshot: AgentHomeSnapshot) {
        if submissionInFlight { return }
        if let active = snapshot.placement.activeMove {
            if unknownMoveID != nil || confirmedActiveMoveID != active.moveID {
                confirmActiveMove(active.moveID, homeEpoch: snapshot.placement.homeEpoch)
            }
        } else {
            if let expectedEpoch = baselineHomeEpoch,
               snapshot.placement.homeEpoch != expectedEpoch {
                resolved(keepMoveID: nil)
                return
            }
            if confirmedProgress?.isTerminal == true {
                confirmedProgress = nil
            }
        }
    }

    func verifyConfirmedActiveMove(actions: AssistantHomeActions,
                                   onTerminalReady: @escaping @MainActor () async -> Void) {
        guard !submissionInFlight, unknownMoveID == nil,
              let activeID = confirmedActiveMoveID,
              verifyActiveTask == nil else { return }
        let taskID = UUID()
        verifyActiveTaskID = taskID
        verifyActiveTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.verifyActiveTaskID == taskID {
                    self.verifyActiveTask = nil
                    self.verifyActiveTaskID = nil
                }
            }
            switch await actions.progress(activeID) {
            case let .success(next):
                guard !Task.isCancelled, !self.submissionInFlight,
                      self.confirmedActiveMoveID == activeID else { return }
                self.recordProgress(next, keepingReconcileTask: nil, keepingVerifyTask: taskID)
                if next.isTerminal, next.state == .ready {
                    await onTerminalReady()
                }
            case let .failure(error):
                guard !Task.isCancelled, !self.submissionInFlight,
                      self.confirmedActiveMoveID == activeID else { return }
                if case let .http(http) = error as? NativeDomainClientFailure,
                   http.response.error == .notFound {
                    self.resolved(keepMoveID: nil)
                }
            }
        }
    }

    func stopBackgroundChecks() {
        stopBackgroundChecks(keepingReconcileTask: nil, keepingVerifyTask: nil)
    }

    private func stopBackgroundChecks(keepingReconcileTask: UUID?,
                                      keepingVerifyTask: UUID?) {
        if keepingReconcileTask == nil || reconcileTaskID != keepingReconcileTask {
            reconcileTask?.cancel()
            reconcileTask = nil
            reconcileTaskID = nil
            reconciling = false
            reconcileRequested = false
        }
        if keepingVerifyTask == nil || verifyActiveTaskID != keepingVerifyTask {
            verifyActiveTask?.cancel()
            verifyActiveTask = nil
            verifyActiveTaskID = nil
        }
    }

    func reconcile(actions: AssistantHomeActions,
                   onProgress: @escaping @MainActor (AgentHomeMoveProgress) async -> Void,
                   onRead: @escaping @MainActor (AssistantHomeValue) -> Void) {
        guard !submissionInFlight, let id = unknownMoveID else { return }
        if reconciling {
            reconcileRequested = true
            return
        }
        reconciling = true
        let taskID = UUID()
        reconcileTaskID = taskID
        reconcileTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runReconcileLoop(taskID: taskID, moveID: id, actions: actions,
                                      onProgress: onProgress, onRead: onRead)
        }
    }

    private func runReconcileLoop(taskID: UUID,
                                  moveID id: NativeID,
                                  actions: AssistantHomeActions,
                                  onProgress: @escaping @MainActor (AgentHomeMoveProgress) async -> Void,
                                  onRead: @escaping @MainActor (AssistantHomeValue) -> Void) async {
        guard !Task.isCancelled, reconcileTaskID == taskID else { return }
        defer {
            if reconcileTaskID == taskID {
                reconciling = false
                reconcileRequested = false
                reconcileTask = nil
                reconcileTaskID = nil
            }
        }
        while !Task.isCancelled, !submissionInFlight, unknownMoveID == id {
            reconcileRequested = false
            let expectedEpoch = baselineHomeEpoch
            switch await actions.progress(id) {
            case let .success(next):
                guard !Task.isCancelled, !submissionInFlight, unknownMoveID == id else { return }
                recordProgress(next, keepingReconcileTask: taskID, keepingVerifyTask: nil)
                await onProgress(next)
                return
            case let .failure(error):
                guard !Task.isCancelled, !submissionInFlight, unknownMoveID == id else { return }
                let progressConfirmedMissing: Bool
                if case let .http(http) = error as? NativeDomainClientFailure,
                   http.response.error == .notFound {
                    progressConfirmedMissing = true
                } else {
                    progressConfirmedMissing = false
                }
                let readSeq = beginRead()
                switch await actions.read() {
                case let .value(latest):
                    guard !Task.isCancelled, !submissionInFlight, unknownMoveID == id else { return }
                    guard applyRead(latest.snapshot, sequence: readSeq) else { break }
                    onRead(latest)
                    if latest.snapshot.placement.activeMove != nil {
                        return
                    } else if progressConfirmedMissing
                        || (expectedEpoch != nil && latest.snapshot.placement.homeEpoch != expectedEpoch) {
                        if unknownMoveID != nil {
                            resolved(keepMoveID: nil)
                        }
                        return
                    }
                case .unavailable, .failed:
                    break
                }
            }
            if !reconcileRequested { break }
        }
    }
}

/// The one assistant-card "where it lives" row. It loads the authoritative
/// summary and presents one sheet for destination, model, disclosures and
/// progress. The card's model row is separate: this row is only the place.
struct AssistantHomeCardControl: View {
    let design: LiveDesign
    let assistantName: String
    let actions: AssistantHomeActions

    @State private var value: AssistantHomeValue?
    @State private var condition: Condition = .loading
    @State private var showsSheet = false
    @State private var sheetHasActiveMove = false
    @State private var pendingMove = AssistantHomePendingMove()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.atumAIProviderConsentAllowed) private var aiConsentAllowed

    private enum Condition: Equatable { case loading, ready, unavailable, failed }
    private var copy: AgentHomeCopy { AgentHomeCopy(design: design) }
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var hasActiveMove: Bool {
        value?.snapshot.placement.activeMove != nil || pendingMove.hasActiveMove || sheetHasActiveMove
    }

    var body: some View {
        // The task and the sheet hang off the container, not off one row, so a
        // row that swaps for the other never cancels the read or the sheet.
        row
            .task { await load() }
            .onChange(of: aiConsentAllowed, initial: true) { _, allowed in
                if !allowed, !hasActiveMove { showsSheet = false }
                if allowed, pendingMove.hasUnresolvedMove, !pendingMove.submissionInFlight { reconcilePendingMove() }
            }
            .onChange(of: showsSheet) { _, open in
                if !open {
                    sheetHasActiveMove = false
                    Task { await load() }
                    if pendingMove.hasUnresolvedMove, !pendingMove.submissionInFlight { reconcilePendingMove() }
                }
            }
            .onDisappear { pendingMove.stopBackgroundChecks() }
            .atumSheet(isPresented: $showsSheet) {
                NavigationStack {
                    AssistantHomeMoveSheet(design: design, assistantName: assistantName,
                                           actions: actions, initialValue: value,
                                           parentValue: value,
                                           pendingMove: pendingMove,
                                           onRequestReconcile: { reconcilePendingMove() },
                                           onActiveMoveChanged: { sheetHasActiveMove = $0 }) { next in
                        value = next
                        condition = .ready
                    }
                }
            }
    }

    private var row: some View {
        Button {
            guard canOpen else { return }
            showsSheet = true
        } label: {
            HStack(spacing: 8) {
                Text(copy.text(.livesOn))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                Spacer(minLength: 8)
                Text(verbatim: valueText)
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .lineLimit(1)
                    .multilineTextAlignment(.trailing)
                if canOpen {
                    Image(atum.symbol(.chevronRight))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                        .accessibilityHidden(true)
                } else if condition == .loading {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(minHeight: 52)
            .padding(.horizontal, 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canOpen)
        .accessibilityLabel(copy.text(.livesOn) + ", " + valueText)
        .accessibilityIdentifier("assistant.card.home")
    }

    private var valueText: String {
        switch condition {
        case .loading: return copy.text(.loading)
        case .unavailable: return copy.text(.movesUnavailable)
        case .failed: return copy.text(.loadFailed)
        case .ready:
            guard let value else { return copy.text(.loadFailed) }
            return copy.placeName(value.snapshot.placement.location, snapshot: value.snapshot)
        }
    }

    /// Reachable when the platform advertises placement, and also while the assistant's
    /// Mac is not answering: the owner can still wait, move to the cloud knowingly, or cancel.
    private var canOpen: Bool {
        guard let snapshot = value?.snapshot else { return false }
        if snapshot.placement.activeMove != nil || pendingMove.hasActiveMove || sheetHasActiveMove { return true }
        guard aiConsentAllowed else { return false }
        return snapshot.moveCapability == .available || snapshot.waitsForHomeMac
    }

    @MainActor private func load() async {
        // `condition` starts as `.loading`. A later read keeps the row that is
        // showing until its answer arrives, so coming back from the sheet does
        // not flash the row.
        let readSeq = pendingMove.beginRead()
        switch await actions.read() {
        case let .value(next):
            guard pendingMove.applyRead(next.snapshot, sequence: readSeq) else { return }
            value = next; condition = .ready
            if pendingMove.confirmedActiveMoveID != nil, next.snapshot.placement.activeMove == nil {
                pendingMove.verifyConfirmedActiveMove(actions: actions) { await load() }
            }
        case .unavailable: condition = .unavailable
        case .failed: if value == nil { condition = .failed }
        }
    }

    private func reconcilePendingMove() {
        pendingMove.reconcile(
            actions: actions,
            onProgress: { next in
                if next.isTerminal, next.state == .ready {
                    await load()
                }
            },
            onRead: { latest in
                value = latest
                condition = .ready
            }
        )
    }
}

private struct AssistantHomeMoveSheet: View {
    let design: LiveDesign
    let assistantName: String
    let actions: AssistantHomeActions
    let initialValue: AssistantHomeValue?
    let parentValue: AssistantHomeValue?
    let pendingMove: AssistantHomePendingMove
    let onRequestReconcile: () -> Void
    let onActiveMoveChanged: (Bool) -> Void
    let onValue: (AssistantHomeValue) -> Void

    @State private var value: AssistantHomeValue?
    @State private var loadFailed = false
    @State private var selectedHome: AgentHomeLocation?
    @State private var selectedChoice: AgentHomeModelChoice?
    @State private var catalog: AgentHomeMacCatalog?
    @State private var catalogFailed = false
    @State private var preflight: AgentHomeMovePreflight?
    @State private var progress = AgentHomeProgressTracker()
    @State private var busy = false
    @State private var commandFailed = false
    @State private var acceptsCheckpointLoss = false
    @State private var modelSaveFailed = false
    @State private var modelSavingRowID: String?
    // One logical owner write each. A retry reuses BOTH the request ID and the
    // idempotency key until a definitive answer; a changed effect (the payload)
    // is another operation with a fresh pair.
    @State private var modelWrites = AgentHomeOwnerWrites<ModelPayload>()
    @State private var preflightWrites = AgentHomeOwnerWrites<PreflightPayload>()
    @State private var cancelWrites = AgentHomeOwnerWrites<CancelPayload>()
    @State private var cancelID: NativeID?
    @State private var pollTask: Task<Void, Never>?
    @State private var activePollMoveID: NativeID?
    @State private var consentBox = ConsentBox()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.atumAIProviderConsentAllowed) private var aiConsentAllowed
    @Environment(\.atumAllowAIProviderConsent) private var allowAIProviderConsent

    private var currentAIConsentAllowed: Bool { aiConsentAllowed && consentBox.allowed }

    @MainActor
    private final class ConsentBox {
        private(set) var allowed = true
        private(set) var generation: UInt64 = 0
        private var activeCancels: [UUID: () -> Void] = [:]

        func setAllowed(_ next: Bool) {
            if next != allowed || !next {
                generation &+= 1
            }
            allowed = next
            if !next {
                let cancels = Array(activeCancels.values)
                activeCancels.removeAll()
                for cancel in cancels { cancel() }
            }
        }

        func registerCancel(_ id: UUID, _ cancel: @escaping () -> Void) {
            if !allowed {
                cancel()
                return
            }
            activeCancels[id] = cancel
        }

        func unregisterCancel(_ id: UUID) {
            activeCancels.removeValue(forKey: id)
        }
    }

    /// Every field of each request that can differ between two attempts.
    private struct ModelPayload: Hashable, Sendable {
        let choice: AgentHomeModelChoice
        let revision: Int64
        let home: AgentHomeLocation
        let homeID: NativeID
        let epoch: Int64
        let activeMoveID: NativeID?
    }
    private struct PreflightPayload: Hashable, Sendable {
        let target: AgentHomeLocation
        let choice: AgentHomeModelChoice
        let epoch: Int64
        let activeMoveID: NativeID?
        let catalogRevision: Int64
    }
    private struct CancelPayload: Hashable, Sendable {
        let moveID: NativeID
        let epoch: Int64
    }

    init(design: LiveDesign, assistantName: String, actions: AssistantHomeActions,
         initialValue: AssistantHomeValue?,
         parentValue: AssistantHomeValue? = nil,
         pendingMove: AssistantHomePendingMove,
         onRequestReconcile: @escaping () -> Void = {},
         onActiveMoveChanged: @escaping (Bool) -> Void = { _ in },
         onValue: @escaping (AssistantHomeValue) -> Void) {
        self.design = design; self.assistantName = assistantName; self.actions = actions
        self.initialValue = initialValue
        self.parentValue = parentValue ?? initialValue
        self.pendingMove = pendingMove
        self.onRequestReconcile = onRequestReconcile
        self.onActiveMoveChanged = onActiveMoveChanged
        self.onValue = onValue
        _value = State(initialValue: initialValue)
        _selectedHome = State(initialValue: initialValue?.snapshot.placement.location)
        _selectedChoice = State(initialValue: initialValue?.currentChoice)
    }

    private var copy: AgentHomeCopy { AgentHomeCopy(design: design) }
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    private static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? NativeDomainClientFailure) == .cancelled
    }

    private func activeMoveID(in value: AssistantHomeValue) -> NativeID? {
        if let current = progress.progress {
            return current.isTerminal ? nil : current.moveID
        }
        if let confirmed = pendingMove.confirmedProgress {
            return confirmed.isTerminal ? nil : confirmed.moveID
        }
        return value.snapshot.placement.activeMove?.moveID
            ?? pendingMove.confirmedActiveMoveID
            ?? pendingMove.unknownMoveID
    }

    private var hasActiveMove: Bool {
        if pendingMove.hasActiveMove { return true }
        return value.map { activeMoveID(in: $0) != nil } ?? false
    }

    private func syncActiveMove() {
        onActiveMoveChanged(hasActiveMove)
    }

    private func startPoll(_ value: AssistantHomeValue, moveID: NativeID) {
        if activePollMoveID == moveID, pollTask != nil { return }
        pollTask?.cancel()
        activePollMoveID = moveID
        pollTask = Task { @MainActor in
            defer {
                if !Task.isCancelled, activePollMoveID == moveID {
                    pollTask = nil
                    activePollMoveID = nil
                }
            }
            await poll(value, moveID: moveID)
        }
    }

    private func stopPoll() {
        pollTask?.cancel()
        pollTask = nil
        activePollMoveID = nil
    }

    var body: some View {
        Group {
            if let value { content(value) }
            else if loadFailed {
                ContentUnavailableView {
                    Label(copy.text(.loadFailed), image: atum.symbol(.alertCircle))
                } actions: {
                    Button(copy.text(.retry)) { Task { await load() } }
                }
            } else { ProgressView().accessibilityIdentifier("assistant.home.loading") }
        }
        .phoneScreenName(copy.text(.title))
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button { dismiss() } label: { atum.barIcon(.close) }
                    .accessibilityLabel(copy.text(.close))
            }
        }
        .task {
            if pendingMove.hasUnresolvedMove, !pendingMove.submissionInFlight { onRequestReconcile() }
            if let activeID = pendingMove.confirmedActiveMoveID, let currentValue = value,
               progress.progress == nil {
                startPoll(currentValue, moveID: activeID)
            }
            if value == nil { await load() } else { await loadCatalogForSelection() }
        }
        .onChange(of: aiConsentAllowed, initial: true) { _, allowed in
            consentBox.setAllowed(allowed)
        }
        .onChange(of: parentValue) { oldValue, latest in
            guard let latest, latest != value else { return }
            let previousEpoch = value?.snapshot.placement.homeEpoch ?? oldValue?.snapshot.placement.homeEpoch
            self.value = latest
            if !aiConsentAllowed || latest.snapshot.placement.homeEpoch != previousEpoch {
                selectedHome = latest.snapshot.placement.location
                selectedChoice = latest.currentChoice
            }
            if let active = latest.snapshot.placement.activeMove {
                startPoll(latest, moveID: active.moveID)
            }
            syncActiveMove()
        }
        .onChange(of: pendingMove.confirmedProgress, initial: true) { _, confirmed in
            guard let confirmed else { return }
            _ = progress.receive(confirmed)
            if confirmed.isTerminal {
                stopPoll()
            } else if let currentValue = value {
                startPoll(currentValue, moveID: confirmed.moveID)
            }
            syncActiveMove()
        }
        .onChange(of: hasActiveMove, initial: true) { _, active in
            onActiveMoveChanged(active)
        }
        .onDisappear { stopPoll() }
    }

    private func content(_ value: AssistantHomeValue) -> some View {
        List {
            if !aiConsentAllowed {
                Section {
                    AIProviderConsentCard(design: design, placement: .chat, allow: allowAIProviderConsent)
                }
            }
            currentSummary(value)
            if value.snapshot.waitsForHomeMac { waitingSection(value) }
            destinationSection(value)
            modelSection(value)
            if let preflight { disclosureSection(preflight) }
            if let current = progress.progress { progressSection(current, value: value) }
            if commandFailed || modelSaveFailed { errorSection }
            actionSection(value)
        }
        .scrollContentBackground(.hidden)
        .background(atum.color(.ground, scheme: scheme))
    }

    private func currentSummary(_ value: AssistantHomeValue) -> some View {
        Section {
            LabeledContent(copy.text(.livesOn),
                           value: copy.homeName(value.snapshot.placement.location,
                                                snapshot: value.snapshot))
            if let choice = value.currentChoice {
                LabeledContent(copy.text(.model),
                               value: copy.provider(choice.source) + " · "
                                   + copy.modelName(choice, names: modelNames(value), catalog: catalog))
            }
            LabeledContent(copy.text(.status),
                           value: copy.reachability(value.snapshot.currentHomeReachability))
            if let application = value.application {
                Text(verbatim: copy.application(
                    application,
                    home: copy.homeName(value.snapshot.placement.location,
                                        snapshot: value.snapshot)
                ))
                    .font(.footnote)
                    .foregroundStyle(application.status == .unavailable
                        ? atum.color(.danger, scheme: scheme) : atum.color(.muted, scheme: scheme))
            }
        } header: { Text(verbatim: assistantName) }
    }

    /// The assistant's Mac is not answering: Atum waits for it, and the one other way
    /// out (the cloud, losing the work since the last checkpoint) stays the owner's to take.
    private func waitingSection(_ value: AssistantHomeValue) -> some View {
        Section {
            Text(verbatim: copy.waitingForHome(homeName: copy.homeName(value.snapshot.placement.location,
                                                                       snapshot: value.snapshot)))
                .font(.footnote).foregroundStyle(atum.color(.muted, scheme: scheme))
                .accessibilityIdentifier("assistant.home.waiting")
        }
    }

    private func destinationSection(_ value: AssistantHomeValue) -> some View {
        Section(copy.text(.chooseHome)) {
            ForEach(destinations(value), id: \.location) { destination in
                Button {
                    selectHome(destination.location, value: value)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: destination.name)
                            if let status = destination.status {
                                Text(verbatim: status).font(.footnote)
                                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                            }
                        }
                        Spacer()
                        if selectedHome == destination.location {
                            Image(atum.symbol(.check)).accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!aiConsentAllowed || !destination.enabled || busy || activeMoveID(in: value) != nil)
                .accessibilityValue(selectedHome == destination.location ? copy.text(.selected) : "")
                .accessibilityIdentifier("assistant.home.destination." + destination.location.destinationID)
            }
        }
    }

    @ViewBuilder private func modelSection(_ value: AssistantHomeValue) -> some View {
        Section(copy.text(.model)) {
            if let selectedHome {
                NavigationLink {
                    modelPicker(value, home: selectedHome)
                } label: {
                    HStack {
                        Text(copy.text(.chooseModel))
                        Spacer()
                        Text(verbatim: selectedChoice.map {
                            copy.provider($0.source) + " · "
                                + copy.modelName($0, names: modelNames(value), catalog: catalog)
                        } ?? copy.text(.notSelected))
                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                        .multilineTextAlignment(.trailing)
                    }
                }
                .disabled(!aiConsentAllowed || busy || activeMoveID(in: value) != nil || (selectedHome.deviceID != nil && catalog == nil))
                .accessibilityIdentifier("assistant.home.model")
                if value.snapshot.waitsForHomeMac, selectedHome == value.snapshot.placement.location {
                    // The waiting note above says why; a stale catalog here is that same wait.
                    EmptyView()
                } else if catalogFailed {
                    Text(verbatim: copy.text(.catalogUnavailable))
                        .font(.footnote).foregroundStyle(atum.color(.danger, scheme: scheme))
                } else if let catalog, catalog.freshness == .unavailable {
                    Text(verbatim: copy.text(.catalogUnavailable))
                        .font(.footnote).foregroundStyle(atum.color(.danger, scheme: scheme))
                } else if let catalog, catalog.freshness == .stale {
                    Text(verbatim: copy.text(.catalogStale))
                        .font(.footnote).foregroundStyle(atum.color(.danger, scheme: scheme))
                } else if let catalog,
                          let connection = catalog.connections.first(where: { $0.state == .needsAttention }) {
                    Text(verbatim: copy.connectionNeedsAttention(
                        provider: connection.providerLabel.rawValue,
                        home: copy.homeName(selectedHome, snapshot: value.snapshot)
                    ))
                    .font(.footnote).foregroundStyle(atum.color(.danger, scheme: scheme))
                }
            }
        }
    }

    @ViewBuilder private func modelPicker(_ value: AssistantHomeValue, home: AgentHomeLocation) -> some View {
        if !aiConsentAllowed {
            List {
                Section {
                    AIProviderConsentCard(design: design, placement: .chat, allow: allowAIProviderConsent)
                }
            }
            .scrollContentBackground(.hidden)
            .background(atum.color(.ground, scheme: scheme))
            .phoneScreenName(copy.text(.chooseModel))
        } else {
            let rows = home == .cloud
                ? AgentHomeModelRows.cloud(value.cloudModels, selected: selectedChoice, names: modelNames(value))
                : catalog.map {
                    AgentHomeModelRows.mac($0, selected: selectedChoice, names: modelNames(value))
                } ?? []
            PhoneModelPickerList(
                design: design, matrixAccountID: actions.matrixAccountID,
                destinationID: home.destinationID, rows: rows,
                context: home == .cloud ? .cloudAssistant : .mac,
                savingRowID: modelSavingRowID, saveFailed: modelSaveFailed
            ) { row, _ in choose(row, home: home, value: value) }
            .phoneScreenName(copy.text(.chooseModel))
        }
    }

    private func modelNames(_ value: AssistantHomeValue) -> ManagedModelNames {
        let cached = ModelNameMemory.names(accountID: actions.matrixAccountID, principal: value.snapshot.agentPrincipal.rawValue)
        return ManagedModelNames(offer: value.cloudModels, cached: cached.all)
    }

    private func disclosureSection(_ preflight: AgentHomeMovePreflight) -> some View {
        Section(copy.text(.actualLosses)) {
            if preflight.common.featureLosses.isEmpty {
                Text(verbatim: copy.text(.noLosses))
            } else {
                ForEach(preflight.common.featureLosses, id: \.self) { loss in
                    Label(copy.loss(loss), image: atum.symbol(.alertCircle))
                }
            }
            if case let .disclosed(timestamp) = preflight.common.checkpointLoss {
                Text(verbatim: copy.checkpoint(timestamp))
                    .font(.footnote).foregroundStyle(atum.color(.danger, scheme: scheme))
                Toggle(copy.text(.acceptCheckpointLoss), isOn: $acceptsCheckpointLoss)
                    .accessibilityIdentifier("assistant.home.accept-checkpoint-loss")
            }
            if preflight.outcome == .blocked {
                Text(verbatim: copy.blocked(preflight.reason, target: selectedHome))
                    .foregroundStyle(atum.color(.danger, scheme: scheme))
            }
        }
    }

    private func progressSection(_ current: AgentHomeMoveProgress,
                                 value: AssistantHomeValue) -> some View {
        Section(copy.text(.status)) {
            Text(verbatim: copy.progress(current, snapshot: value.snapshot))
                .font(.headline)
            if current.state == .failed {
                Text(verbatim: copy.failure(current, snapshot: value.snapshot))
                    .font(.footnote).foregroundStyle(atum.color(.danger, scheme: scheme))
            }
            if current.state == .ready, current.modelApplication == .pendingNextTurn {
                Text(verbatim: copy.text(.modelNextTurn))
                    .font(.footnote).foregroundStyle(atum.color(.muted, scheme: scheme))
            }
        }
    }

    private var errorSection: some View {
        Section {
            Text(verbatim: copy.text(modelSaveFailed ? .modelSaveFailed : .commandFailed))
                .foregroundStyle(atum.color(.danger, scheme: scheme))
        }
    }

    @ViewBuilder private func actionSection(_ value: AssistantHomeValue) -> some View {
        Section {
            if activeMoveID(in: value) != nil {
                Button(copy.text(.cancelMove), role: .destructive) { Task { await cancel(value) } }
                    .disabled(busy)
                    .accessibilityIdentifier("assistant.home.cancel")
            } else if progress.progress?.state == .failed {
                Button(copy.text(.retry)) { resetMove() }
                    .disabled(busy)
                    .accessibilityIdentifier("assistant.home.retry")
            } else if selectedHome != value.snapshot.placement.location {
                Button(moveButtonTitle) { startMoveAction(value) }
                    .disabled(!canAdvanceMove(value))
                    .accessibilityIdentifier("assistant.home.move")
            // No owner-signer availability branch remains: the phone's MAS
            // bearer and authenticated channel authorize the four owner writes.
            // Platform capability and operation state still gate each action.
            }
        }
    }

    private var moveButtonTitle: String {
        if busy { return copy.text(.working) }
        if preflight?.outcome == .ready { return copy.move(assistantName) }
        return copy.text(.reviewMove)
    }

    private func canAdvanceMove(_ value: AssistantHomeValue) -> Bool {
        guard currentAIConsentAllowed, !busy, selectedChoice != nil,
              activeMoveID(in: value) == nil else { return false }
        if let preflight {
            guard preflight.outcome == .ready else { return false }
            if case .disclosed = preflight.common.checkpointLoss { return acceptsCheckpointLoss }
        }
        return selectedHome != value.snapshot.placement.location
    }

    private struct Destination {
        let location: AgentHomeLocation
        let name: String
        let status: String?
        let enabled: Bool
    }

    private func destinations(_ value: AssistantHomeValue) -> [Destination] {
        value.snapshot.offeredHomeDestinations.map { location in
            Destination(location: location, name: copy.text(.cloud), status: nil, enabled: true)
        }
    }

    private func selectHome(_ home: AgentHomeLocation, value: AssistantHomeValue) {
        guard selectedHome != home, activeMoveID(in: value) == nil else { return }
        selectedHome = home
        selectedChoice = (try? value.legacyChoice(for: home)) ?? nil
        catalog = nil; catalogFailed = false
        resetMove()
        Task { await loadCatalogForSelection() }
    }

    private func choose(_ row: PhoneModelPickerProjection.Row, home: AgentHomeLocation,
                        value: AssistantHomeValue) {
        guard currentAIConsentAllowed, activeMoveID(in: value) == nil else { return }
        let choice: AgentHomeModelChoice?
        if home == .cloud {
            guard let offer = value.cloudModels.models.first(where: { $0.alias == row.model }) else { return }
            choice = AgentHomeModelRows.cloudChoice(for: offer)
        } else {
            choice = try? catalog?.choice(connectionRef: row.connectionID, model: row.model)
        }
        guard let choice else { return }
        selectedChoice = choice
        resetMove()
        guard AgentHomeModelRoute.select(currentHome: value.snapshot.placement.location,
                                         selectedHome: home) == .currentHomeWrite else { return }
        saveCurrentModel(choice, value: value, rowID: row.stableID)
    }

    private func saveCurrentModel(_ choice: AgentHomeModelChoice,
                                  value: AssistantHomeValue, rowID: String) {
        guard currentAIConsentAllowed, modelSavingRowID == nil else { return }
        modelSavingRowID = rowID
        modelSaveFailed = false
        let box = consentBox
        let saveGeneration = box.generation
        let cancelToken = UUID()
        let identity = modelWrites.begin(ModelPayload(
            choice: choice, revision: value.choiceRevision, home: value.snapshot.placement.location,
            homeID: value.snapshot.placement.homeID, epoch: value.snapshot.placement.homeEpoch,
            activeMoveID: value.snapshot.placement.activeMove?.moveID
        ))
        let task = Task { @MainActor in
            defer {
                box.unregisterCancel(cancelToken)
                if modelSavingRowID == rowID { modelSavingRowID = nil }
            }
            guard box.allowed, box.generation == saveGeneration, !Task.isCancelled else {
                selectedChoice = self.value?.currentChoice
                modelWrites.settled()
                return
            }
            do {
                let input = try AgentHomeModelChoiceInput(
                    idempotencyKey: identity.idempotencyKey, agentPrincipal: value.snapshot.agentPrincipal,
                    currentHome: value.snapshot.placement.location,
                    expectedHomeID: value.snapshot.placement.homeID,
                    expectedHomeEpoch: value.snapshot.placement.homeEpoch,
                    expectedActiveMoveID: value.snapshot.placement.activeMove?.moveID,
                    expectedChoiceRevision: value.choiceRevision, choice: choice
                )
                switch await actions.writeModel(input, identity.requestID) {
                case let .success(.receipt(receipt)):
                    guard box.allowed, box.generation == saveGeneration, !Task.isCancelled else {
                        selectedChoice = self.value?.currentChoice
                        modelWrites.settled()
                        return
                    }
                    let application = await actions.application()
                    guard box.allowed, box.generation == saveGeneration, !Task.isCancelled else {
                        selectedChoice = self.value?.currentChoice
                        modelWrites.settled()
                        return
                    }
                    let applicationMatches = application?.choiceRevision == receipt.choiceRevision
                        && application?.choice == receipt.choice
                    let next = AssistantHomeValue(
                        snapshot: value.snapshot, destinations: value.destinations,
                        cloudModels: value.cloudModels, application: applicationMatches ? application : nil,
                        choiceOverride: receipt.choice,
                        pendingNextTurn: applicationMatches ? false : true
                    )
                    self.value = next
                    selectedChoice = receipt.choice
                    onValue(next)
                    modelWrites.settled()
                case .success(.refused):
                    modelWrites.settled()
                    guard box.allowed, box.generation == saveGeneration, !Task.isCancelled else {
                        selectedChoice = self.value?.currentChoice
                        return
                    }
                    modelSaveFailed = true
                    let readSeq = pendingMove.beginRead()
                    if case let .value(latest) = await actions.read() {
                        guard box.allowed, box.generation == saveGeneration, !Task.isCancelled else {
                            selectedChoice = self.value?.currentChoice
                            modelSaveFailed = false
                            return
                        }
                        guard pendingMove.applyRead(latest.snapshot, sequence: readSeq) else { return }
                        self.value = latest; selectedChoice = latest.currentChoice; onValue(latest)
                    } else if !box.allowed || box.generation != saveGeneration || Task.isCancelled {
                        selectedChoice = self.value?.currentChoice
                        modelSaveFailed = false
                        return
                    }
                case let .failure(error):
                    if !box.allowed || box.generation != saveGeneration || Task.isCancelled || Self.isCancellation(error) {
                        selectedChoice = self.value?.currentChoice
                        modelSaveFailed = false
                        modelWrites.settled()
                        return
                    }
                    modelSaveFailed = true
                    if AgentHomeOwnerWriteIdentity.isFinalAnswer(error) { modelWrites.settled() }
                }
            } catch {
                modelWrites.settled()
                if !box.allowed || box.generation != saveGeneration || Task.isCancelled || Self.isCancellation(error) {
                    selectedChoice = self.value?.currentChoice
                    modelSaveFailed = false
                } else {
                    modelSaveFailed = true
                }
            }
        }
        box.registerCancel(cancelToken) { task.cancel() }
    }

    @MainActor private func load() async {
        loadFailed = false
        let readSeq = pendingMove.beginRead()
        switch await actions.read() {
        case let .value(next):
            guard pendingMove.applyRead(next.snapshot, sequence: readSeq) else { return }
            value = next
            if !aiConsentAllowed || (!pendingMove.hasUnresolvedMove && !pendingMove.submissionInFlight) {
                selectedHome = next.snapshot.placement.location
                selectedChoice = next.currentChoice
            }
            onValue(next)
            if let active = next.snapshot.placement.activeMove {
                startPoll(next, moveID: active.moveID)
            } else if let activeID = pendingMove.confirmedActiveMoveID, progress.progress == nil {
                startPoll(next, moveID: activeID)
            }
            syncActiveMove()
            await loadCatalogForSelection()
        case .unavailable, .failed: loadFailed = true
        }
    }

    @MainActor private func loadCatalogForSelection() async {
        guard let deviceID = selectedHome?.deviceID else { catalog = nil; catalogFailed = false; return }
        catalogFailed = false
        switch await actions.catalog(deviceID) {
        case let .value(value):
            catalog = value
            if selectedChoice == nil,
               let destination = try? ManagedModelDestinationID("mac:" + deviceID.rawValue),
               let legacy = self.value?.destinations.choice(for: destination) {
                let matches = value.connections.flatMap { connection in
                    connection.models.compactMap { model -> (AgentHomeConnection, AgentHomeCatalogModel)? in
                        guard connection.source.managedDestinationSource == legacy.source,
                              model.model == legacy.model else { return nil }
                        return (connection, model)
                    }
                }
                if matches.count == 1 {
                    selectedChoice = try? value.choice(connectionRef: matches[0].0.connectionRef,
                                                       model: matches[0].1.model,
                                                       effort: AgentHomeModelEffort(rawValue: legacy.effort))
                }
            }
        case .unavailable, .failed: catalog = nil; catalogFailed = true
        }
    }

    private func startMoveAction(_ value: AssistantHomeValue) {
        guard currentAIConsentAllowed, !busy else { return }
        let box = consentBox
        let saveGeneration = box.generation
        let cancelToken = UUID()
        let task = Task { @MainActor in
            defer { box.unregisterCancel(cancelToken) }
            await advanceMove(value, consentGeneration: saveGeneration)
        }
        box.registerCancel(cancelToken) { task.cancel() }
    }

    @MainActor private func advanceMove(_ value: AssistantHomeValue,
                                        consentGeneration: UInt64) async {
        guard consentBox.allowed, consentBox.generation == consentGeneration, !Task.isCancelled,
              let target = selectedHome, let choice = selectedChoice else { return }
        if let preflight, preflight.outcome == .ready {
            await commit(value, preflight: preflight, consentGeneration: consentGeneration)
            return
        }
        busy = true; defer { busy = false }
        commandFailed = false
        do {
            let catalogRevision: Int64 = target == .cloud ? 0 : (catalog?.catalogRevision ?? -1)
            let identity = preflightWrites.begin(PreflightPayload(
                target: target, choice: choice, epoch: value.snapshot.placement.homeEpoch,
                activeMoveID: value.snapshot.placement.activeMove?.moveID,
                catalogRevision: catalogRevision
            ))
            let input = try AgentHomePreflightInput(
                idempotencyKey: identity.idempotencyKey, agentPrincipal: value.snapshot.agentPrincipal,
                target: target, chosenModel: choice,
                catalogRevision: catalogRevision,
                expectedHomeEpoch: value.snapshot.placement.homeEpoch,
                expectedActiveMoveID: value.snapshot.placement.activeMove?.moveID
            )
            switch await actions.preflight(input, identity.requestID) {
            case let .success(result):
                preflightWrites.settled()
                guard consentBox.allowed, consentBox.generation == consentGeneration, !Task.isCancelled else { return }
                preflight = result
            case let .failure(error):
                if !consentBox.allowed || consentBox.generation != consentGeneration
                    || Task.isCancelled || Self.isCancellation(error) {
                    commandFailed = false
                    preflightWrites.settled()
                    return
                }
                commandFailed = true
                if AgentHomeOwnerWriteIdentity.isFinalAnswer(error) { preflightWrites.settled() }
            }
        } catch {
            preflightWrites.settled()
            if !consentBox.allowed || consentBox.generation != consentGeneration
                || Task.isCancelled || Self.isCancellation(error) {
                commandFailed = false
            } else {
                commandFailed = true
            }
        }
    }

    @MainActor private func commit(_ value: AssistantHomeValue,
                                   preflight: AgentHomeMovePreflight,
                                   consentGeneration: UInt64) async {
        guard consentBox.allowed, consentBox.generation == consentGeneration, !Task.isCancelled,
              let target = selectedHome, selectedChoice != nil else { return }
        busy = true; defer { busy = false }
        commandFailed = false
        do {
            let id = pendingMove.moveID ?? ModelWriteRequests<AgentHomeMovePayload>.freshID()
            let acceptsLoss: Bool
            if case .disclosed = preflight.common.checkpointLoss { acceptsLoss = acceptsCheckpointLoss }
            else { acceptsLoss = false }
            let accepted = preflight.common.accepted
            let identity = pendingMove.writes.begin(AgentHomeMovePayload(
                target: target, epoch: value.snapshot.placement.homeEpoch,
                activeMoveID: value.snapshot.placement.activeMove?.moveID,
                accepted: accepted, acceptsCheckpointLoss: acceptsLoss
            ))
            let input = try AgentHomeMoveInput(
                moveID: id, idempotencyKey: identity.idempotencyKey, agentPrincipal: value.snapshot.agentPrincipal,
                target: target, expectedHomeEpoch: value.snapshot.placement.homeEpoch,
                expectedActiveMoveID: value.snapshot.placement.activeMove?.moveID,
                acceptedPreflight: accepted,
                acceptCheckpointLoss: acceptsLoss
            )
            let submissionToken = pendingMove.beginSubmission(moveID: id, homeEpoch: value.snapshot.placement.homeEpoch)
            onActiveMoveChanged(true)
            switch await actions.move(input, identity.requestID) {
            case let .success(.progress(next)):
                guard pendingMove.isActiveSubmission(token: submissionToken) else {
                    syncActiveMove()
                    return
                }
                pendingMove.recordProgress(next)
                _ = progress.receive(next)
                if next.isTerminal {
                    stopPoll()
                    await finishIfReady(next)
                } else {
                    startPoll(value, moveID: id)
                }
                syncActiveMove()
            case .success(.refused):
                if pendingMove.isActiveSubmission(token: submissionToken) {
                    pendingMove.resolved(keepMoveID: nil)
                }
                self.preflight = nil
                acceptsCheckpointLoss = false
                if consentBox.allowed, consentBox.generation == consentGeneration, !Task.isCancelled {
                    commandFailed = true
                }
                syncActiveMove()
            case let .failure(error):
                if !consentBox.allowed || consentBox.generation != consentGeneration
                    || Task.isCancelled || Self.isCancellation(error) {
                    commandFailed = false
                    if pendingMove.finishSubmissionInconclusive(token: submissionToken, moveID: id,
                                                               homeEpoch: value.snapshot.placement.homeEpoch) {
                        onRequestReconcile()
                    }
                    syncActiveMove()
                    return
                }
                commandFailed = true
                if AgentHomeOwnerWriteIdentity.isFinalAnswer(error) {
                    if pendingMove.isActiveSubmission(token: submissionToken) {
                        pendingMove.resolved(keepMoveID: nil)
                    }
                } else if pendingMove.finishSubmissionInconclusive(token: submissionToken, moveID: id,
                                                                   homeEpoch: value.snapshot.placement.homeEpoch) {
                    onRequestReconcile()
                }
                syncActiveMove()
            }
        } catch {
            if !pendingMove.hasUnresolvedMove && !pendingMove.submissionInFlight {
                pendingMove.resolved(keepMoveID: nil)
            }
            syncActiveMove()
            if !consentBox.allowed || consentBox.generation != consentGeneration
                || Task.isCancelled || Self.isCancellation(error) {
                commandFailed = false
            } else {
                commandFailed = true
            }
        }
    }

    /// Reads the move's progress on a backing-off cadence. A rate limit or a
    /// dropped connection says nothing about the move, so it only waits longer;
    /// the last record stays on screen and the move is never reported failed
    /// for it. Only an answer the platform means as final ends the loop.
    @MainActor private func poll(_ value: AssistantHomeValue, moveID: NativeID) async {
        var polling = AgentHomeProgressPolling()
        var delay = polling.delay(after: .started)
        while !Task.isCancelled, progress.progress?.isTerminal != true {
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            // A cancel or another read may have ended the move while this slept.
            guard progress.progress?.isTerminal != true else { return }
            switch await actions.progress(moveID) {
            case let .success(next):
                let changed = progress.receive(next)
                pendingMove.recordProgress(next)
                syncActiveMove()
                if changed, next.isTerminal { await finishIfReady(next); return }
                delay = polling.delay(after: changed ? .changed : .unchanged)
            case let .failure(error):
                switch AgentHomeProgressPolling.classify(error) {
                case .cancelled: return
                case .definitive: commandFailed = true; return
                case .transient: delay = polling.delay(after: .transientFailure)
                case let .rateLimited(retryAfter): delay = polling.delay(after: .rateLimited(retryAfter: retryAfter))
                }
            }
        }
    }

    @MainActor private func cancel(_ value: AssistantHomeValue) async {
        guard let moveID = activeMoveID(in: value) ?? pendingMove.moveID else { return }
        pendingMove.stopBackgroundChecks()
        busy = true; commandFailed = false
        do {
            let cancelID = self.cancelID ?? ModelWriteRequests<CancelPayload>.freshID()
            self.cancelID = cancelID
            let identity = cancelWrites.begin(CancelPayload(
                moveID: moveID, epoch: value.snapshot.placement.homeEpoch
            ))
            let input = try AgentHomeCancelInput(cancelID: cancelID, idempotencyKey: identity.idempotencyKey,
                                                 agentPrincipal: value.snapshot.agentPrincipal,
                                                 moveID: moveID,
                                                 expectedHomeEpoch: value.snapshot.placement.homeEpoch,
                                                 expectedActiveMoveID: moveID)
            switch await actions.cancel(input, identity.requestID) {
            case let .success(.progress(next)):
                pendingMove.recordProgress(next)
                _ = progress.receive(next); self.cancelID = nil; cancelWrites.settled()
                if next.isTerminal {
                    stopPoll()
                    await finishIfReady(next)
                }
                syncActiveMove()
            case let .success(.refused(refusal)):
                self.cancelID = nil; cancelWrites.settled()
                if refusal.reason == .committedEpochPreserved {
                    startPoll(value, moveID: moveID)
                } else {
                    commandFailed = true
                    if pendingMove.unknownMoveID == moveID, !pendingMove.submissionInFlight { onRequestReconcile() }
                }
                syncActiveMove()
            case let .failure(error):
                commandFailed = true
                if AgentHomeOwnerWriteIdentity.isFinalAnswer(error) {
                    self.cancelID = nil; cancelWrites.settled()
                    if pendingMove.unknownMoveID == moveID, !pendingMove.submissionInFlight { onRequestReconcile() }
                }
            }
        } catch { commandFailed = true; self.cancelID = nil; cancelWrites.settled() }
        busy = false
    }

    @MainActor private func finishIfReady(_ final: AgentHomeMoveProgress) async {
        guard final.state == .ready else { return }
        let readSeq = pendingMove.beginRead()
        switch await actions.read() {
        case let .value(next):
            guard pendingMove.applyRead(next.snapshot, sequence: readSeq) else { return }
            value = next; selectedHome = next.snapshot.placement.location
            selectedChoice = next.currentChoice; onValue(next)
        case .unavailable, .failed: break
        }
    }

    private func resetMove() {
        guard !pendingMove.hasActiveMove else { return }
        stopPoll()
        preflight = nil; progress = AgentHomeProgressTracker(); acceptsCheckpointLoss = false
        commandFailed = false; preflightWrites.settled(); pendingMove.resolved(keepMoveID: nil)
        cancelWrites.settled(); cancelID = nil
        syncActiveMove()
    }
}

// MARK: - Words: the pinned export, then desktop's own pending words

/// Every word the "where it lives" row and sheet show. Each key reads the
/// pinned export; a word the pin does not carry yet reads desktop's own value
/// in the app language from `AgentHomePendingCopy` (D-8). There are no
/// phone literals here, so no locale shows another language.
@MainActor
struct AgentHomeCopy {
    enum Key: String, CaseIterable {
        case title, livesOn, livesOnLoading, move, model, loading, movesUnavailable, loadFailed
        case retry, close, chooseHome, chooseModel, cloud, available, cloudPlace
        case selected, notSelected, catalogUnavailable, catalogStale
        case actualLosses, noLosses, acceptCheckpointLoss, status
        case modelNextTurn, commandFailed, modelSaveFailed, cancelMove, working, reviewMove
    }

    enum Source: Equatable {
        case export(String)
        case pending(AgentHomePendingCopy.Key)
    }

    private static let words = "src.matrix.agent-home-copy.words."

    /// Where each word comes from. Exported desktop words keep their meaning;
    /// the phone-only labels (Close, Selected, Status, …) use the export's
    /// existing words for the same thing.
    static func source(_ key: Key) -> Source {
        switch key {
        case .title: .export(words + "title")
        case .livesOn: .export(words + "livesOn")
        case .move: .export(words + "move")
        case .model: .export(words + "model")
        case .cloud: .export(words + "cloud")
        case .cloudPlace: .export(words + "cloudPlace")
        case .available: .export(words + "ready")
        case .chooseHome: .export(words + "moveSection")
        case .actualLosses: .export(words + "actualLosses")
        case .noLosses: .export(words + "noLosses")
        case .reviewMove: .export(words + "reviewMove")
        case .cancelMove: .export(words + "cancel")
        case .working: .export(words + "moving")
        case .close: .export("desktop.common.close")
        case .chooseModel, .notSelected: .export("src.matrix.model-picker-copy.COPY.chooseModel")
        case .selected: .export("src.matrix.mobile-device-copy.mobileDeviceCopy.uiSelected")
        case .status: .export(AssistantCardCopyKey.setupRow.rawValue)
        case .modelNextTurn: .export(AssistantCardCopyKey.footnote.rawValue)
        case .modelSaveFailed: .export(AssistantCardCopyKey.saveFailed.rawValue)
        case .livesOnLoading, .loading: .pending(.finding)
        case .movesUnavailable: .pending(.unavailableFallback)
        case .loadFailed: .pending(.unknownPlace)
        case .retry: .pending(.retryRead)
        case .catalogUnavailable: .pending(.unavailableCatalog)
        case .catalogStale: .pending(.refusalCatalogStale)
        case .acceptCheckpointLoss: .pending(.acceptCheckpointLoss)
        case .commandFailed: .pending(.endedFallback)
        }
    }

    let design: LiveDesign
    private var locale: String { design.locale }

    func text(_ key: Key) -> String {
        switch Self.source(key) {
        case let .export(name): design.text(name)
        case let .pending(pending): self.pending(pending)
        }
    }

    private func pending(_ key: AgentHomePendingCopy.Key, argument: String? = nil) -> String {
        if let export = AgentHomePendingCopy.exportKey(key), design.copy.contains(export) {
            return design.text(export, arguments: argument.map { [.text($0)] } ?? [])
        }
        return AgentHomePendingCopy.text(key, locale: locale, argument: argument)
    }

    func summary(home: String, provider: String?, model: String?) -> String {
        guard let provider, let model else {
            return [home, provider].compactMap { $0 }.joined(separator: " · ")
        }
        return design.text(Self.words + "summary", arguments: [.text(home), .text(provider), .text(model)])
    }

    /// The sheet's primary action once the move is reviewed.
    func move(_ name: String) -> String { text(.move) }

    func provider(_ source: AgentHomeModelSource) -> String {
        switch source { case .atum: "Atum"; case .chatGPTPlan: "ChatGPT"; case let .ownKey(name): name }
    }

    /// A place mid-sentence: "the cloud", a Mac's name, or "another Mac".
    func homeName(_ home: AgentHomeLocation, snapshot: AgentHomeSnapshot) -> String {
        switch home {
        case .cloud: text(.cloud)
        case let .mac(id): snapshot.device(id)?.displayName ?? design.text(Self.words + "anotherMac")
        }
    }

    /// The card row's value: a place standing alone, never mid-sentence.
    func placeName(_ home: AgentHomeLocation, snapshot: AgentHomeSnapshot) -> String {
        switch home {
        case .cloud: text(.cloudPlace)
        case let .mac(id): snapshot.device(id)?.displayName ?? pending(.unnamedMac)
        }
    }

    func modelName(_ choice: AgentHomeModelChoice, names: ManagedModelNames,
                   catalog: AgentHomeMacCatalog?) -> String {
        let peerLabel = catalog?.connections.first(where: { $0.connectionRef == choice.connectionRef })?
            .models.first(where: { $0.model == choice.model })?.label
        return AgentHomeModelRows.modelName(source: choice.source, model: choice.model,
                                            peerLabel: peerLabel, names: names)
            ?? PhoneModelPickerCopy(design: design).text(.modelLoading)
    }

    func application(_ value: AgentHomeModelApplication, home: String) -> String {
        switch value.status {
        case .applied: text(.available)
        case .pending: design.text(Self.words + "waitingForMac", arguments: [.text(home)])
        case .unavailable: pending(.readinessUnavailable)
        }
    }

    func connectionNeedsAttention(provider: String, home: String) -> String {
        design.text(Self.words + "noModels", arguments: [.text(home)])
    }

    func reachability(_ value: AgentHomeReachability) -> String {
        switch value.state {
        case "reachable": text(.available)
        case "asleep": pending(.readinessAsleep)
        default: pending(.readinessUnavailable)
        }
    }

    func deviceUnavailable(_ reason: AgentHomeNamedDevice.Eligibility.Reason) -> String {
        switch reason {
        case .offline: pending(.unavailableOffline)
        case .versionUnsupported: pending(.unavailableVersionUnsupported)
        case .homeConflict: pending(.unavailableHomeConflict)
        // A Mac the platform does not list as ready has no active set-up for this assistant (or it lapsed), and
        // only that Mac can fix it: say what to do, in the owner's language, not just that models are missing.
        case .notEnrolled, .catalogUnavailable:
            AgentHomePlacementCopy.text(.openAtumOnMac, locale: locale)
        }
    }

    /// The short row status for the Mac the assistant is waiting on.
    func waitingForMac(_ name: String) -> String {
        AgentHomePlacementCopy.text(.waitingForMac, locale: locale, name: name)
    }

    /// The note under "Lives on" while that Mac is not answering.
    func waitingForHome(homeName: String) -> String {
        AgentHomePlacementCopy.text(.waitingForHome, locale: locale, name: homeName)
    }

    /// Every loss the platform names is in the export; a newer one this pin
    /// does not know reads as desktop's general "Some local access won't move."
    func loss(_ loss: AgentHomeFeatureLoss) -> String {
        let export = Self.words + "losses." + loss.rawValue
        return design.copy.contains(export) ? design.text(export) : text(.actualLosses)
    }

    func checkpoint(_ timestamp: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(timestamp) / 1_000)
        let time = date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened)
            .locale(Locale(identifier: locale)))
        return pending(.lastCheckpoint, argument: time)
    }

    func blocked(_ reason: AgentHomeMovePreflight.BlockReason?, target: AgentHomeLocation? = nil) -> String {
        guard let reason else { return text(.commandFailed) }
        // The platform says `target_unavailable` for a Mac that has no active set-up for the assistant (never for
        // the cloud); its closed reasons have no word for that, so this client says it plainly.
        if reason == .targetUnavailable, target?.deviceID != nil {
            return AgentHomePlacementCopy.text(.macNotSetUp, locale: locale)
        }
        return switch reason {
        case .targetUnavailable: pending(.refusalTargetUnavailable)
        case .connectionUnavailable: pending(.refusalConnectionUnavailable)
        case .catalogStale: pending(.refusalCatalogStale)
        case .notEligible: pending(.refusalNotEligible)
        case .unknownExportClass: pending(.refusalUnknownExportClass)
        case .cloudControllerVersionUnsupported: pending(.refusalCloudVersion)
        }
    }

    func progress(_ value: AgentHomeMoveProgress, snapshot: AgentHomeSnapshot) -> String {
        let target = homeName(value.target, snapshot: snapshot)
        let export = Self.words + "progress." + value.state.rawValue
        guard design.copy.contains(export) else { return text(.working) }
        let arguments: [AtumCopy.Argument] = [.waitingForDestination, .ready].contains(value.state)
            ? [.text(target)] : []
        return design.text(export, arguments: arguments)
    }

    /// Why the last move did not finish, as desktop's one calm sentence.
    func failure(_ value: AgentHomeMoveProgress, snapshot: AgentHomeSnapshot) -> String {
        switch value.failureReason {
        case .targetUnavailable: pending(.issueTargetUnavailable)
        case .destinationUnreachable:
            waitingForMac(homeName(value.authoritativeHome, snapshot: snapshot))
        case .sourceUnreachable: pending(.refusalCurrentHomeUnreachable)
        case .modelUnavailable: pending(.refusalModelUnavailable)
        default: text(.commandFailed)
        }
    }
}
