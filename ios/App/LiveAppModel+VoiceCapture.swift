import AVFoundation
import AtumDesign
import CryptoKit
import Foundation
import OSLog
import UIKit
import AtumNativeAPI
import AtumChat
import AtumVoiceNote

@MainActor
extension LiveAppModel {
    /// Whether the open conversation takes voice notes now. No side effects:
    /// the composer reads it on every render (R17 VN2 fix r2).
    func admitsVoiceNotes(for store: LiveConversationStore) -> Bool {
        voiceNoteDestination(for: store) != nil
    }

    /// Builds or returns the composer voice-note engine for the open chat.
    func voiceNoteEngine(for store: LiveConversationStore) -> VoiceNoteEngine? {
        guard let destination = voiceNoteDestination(for: store),
              let context, context.runtime.ticket.session.userID == store.ownUserID,
              liveMatrix?.runtime === context.runtime,
              (try? context.runtime.requireCurrent()) != nil else { return nil }
        if let engine = store.voiceNoteEngine { return engine }
        let installationID = context.installation.id
        let accountGeneration = appAccountGeneration
        // The same recording can return for transcription consent or retry.
        // An intervening GET may already have moved the room back to included.
        var protectedRecording: (url: URL, generation: Int64?)?
        let engine = VoiceNoteEngine(
            canStart: { [weak self, weak store] in
                guard let self, let store else { return false }
                return self.appAccountGeneration == accountGeneration && self.voiceNoteDestination(for: store) == destination
            },
            send: { [weak self, weak store] draft, confirmed in
                guard let self, let store, let matrix = self.liveMatrix else {
                    throw VoiceNoteMatrixError.unavailable
                }
                let isCurrent: @MainActor @Sendable () -> Bool = { [weak self, weak store, weak matrix] in
                    guard let self, let store, let matrix else { return false }
                    return self.appAccountGeneration == accountGeneration && self.liveMatrix === matrix
                        && self.context?.runtime === matrix.runtime && self.context?.installation.id == installationID
                        && self.voiceNoteDestination(for: store) == destination
                        && (try? matrix.runtime.requireCurrent()) != nil
                }
                guard isCurrent(), draft.outgoing(filename: "Voice note.ogg") != nil else {
                    throw VoiceNoteMatrixError.unavailable
                }
                let room = try matrix.room(id: store.roomID)
                var memoryGate: NativeDispatchGate?
                var assistantAdmitted = false
                let admit: @MainActor (@escaping @MainActor () -> Bool) async throws -> VoiceNoteDeliveryAdmission = {
                    [weak self, weak store] current in
                    guard let self, let store, current() else { throw VoiceNoteMatrixError.unavailable }
                    let provider: VoiceNoteProvider?
                    let verifiedEncrypted: Bool
                    switch destination {
                    case .people:
                        memoryGate = nil
                        let nonPeople = self.knownAgentAndBotUserIDs
                        try await matrix.requireVoiceNotePeopleRoom(room, knownNonPeople: nonPeople)
                        guard current() else { throw VoiceNoteMatrixError.unavailable }
                        verifiedEncrypted = try await matrix.voiceNoteEncryption(room)
                        guard current(), self.knownAgentAndBotUserIDs == nonPeople else { throw VoiceNoteMatrixError.unavailable }
                        provider = nil
                    case let .assistant(userID):
                        let memory = self.chatMemoryStore
                        let epoch = memory.accountEpoch
                        let key = ChatMemoryRoomKey(accountID: store.ownUserID, roomID: store.roomID)
                        guard self.context?.runtime.ticket.session.userID == key.accountID else {
                            throw VoiceNoteMatrixError.unavailable
                        }
                        if protectedRecording?.url != draft.preview.url { protectedRecording = nil }
                        if memory.requiresProtectedSendAuthorization(roomID: key.roomID) {
                            if protectedRecording?.generation == nil {
                                let generation = memory.isComposerHeld(roomID: key.roomID)
                                    || memory.pendingReplay(for: key.roomID) != nil
                                    ? nil : memory.roomSnapshot(for: key.roomID)?.generation
                                protectedRecording = (draft.preview.url, generation)
                            }
                        }
                        guard !memory.isComposerHeld(roomID: key.roomID),
                              memory.pendingReplay(for: key.roomID) == nil else {
                            throw VoiceNoteMatrixError.unavailable
                        }
                        let consent = try await Self.assistantVoiceNoteConsent(admitsDispatch: {
                            await self.aiConsentAdmitsDispatch(roomID: store.roomID, context: store.aiConsentContext)
                        }, isCurrent: {
                            current() && memory.accountEpoch == epoch && self.aiProviderConsent == .allowed
                        }, load: { current in
                            try await matrix.voiceNoteConsent(room: room, assistantID: userID,
                                                              confirmed: confirmed, isCurrent: current)
                        })
                        guard current(), memory.accountEpoch == epoch, self.aiProviderConsent == .allowed else {
                            throw VoiceNoteMatrixError.unavailable
                        }
                        assistantAdmitted = true
                        switch consent {
                        case .unavailable: return .transcriptionUnavailable
                        case let .required(value): return .transcriptionRequired(value)
                        case let .allowed(value): provider = value
                        }
                        verifiedEncrypted = try await matrix.requireVoiceNoteAssistantRoom(room, assistantID: userID)
                        guard current(), memory.accountEpoch == epoch else { throw VoiceNoteMatrixError.unavailable }
                        if let recording = protectedRecording {
                            guard memory.activeAccountID == key.accountID, let intended = recording.generation,
                                  case .allow = await memory.authorizeProtectedSend(
                                      roomID: key.roomID, intendedGeneration: intended),
                                  current(), memory.accountEpoch == epoch else {
                                throw VoiceNoteMatrixError.unavailable
                            }
                            memoryGate = memory.releaseStillCurrent(for: key)
                        } else {
                            memoryGate = store.allowsOrdinarySend
                        }
                    }
                    guard current(), memoryGate?() != false else { throw VoiceNoteMatrixError.unavailable }
                    return .admitted(provider: provider, verifiedEncrypted: verifiedEncrypted)
                }
                let result = try await store.sendVoiceNote(draft, room: room, matrix: matrix, admit: admit) {
                    isCurrent() && memoryGate?() != false && (!assistantAdmitted || self.aiProviderConsent == .allowed)
                }
                if result == .sent { protectedRecording = nil }
                return result
            }
        )
        store.voiceNoteEngine = engine
        return engine
    }

    static func assistantVoiceNoteConsent(
        admitsDispatch: @MainActor () async -> Bool,
        isCurrent: @escaping @MainActor () -> Bool,
        load: @MainActor (@MainActor () -> Bool) async throws -> VoiceNoteTranscription.Decision
    ) async throws -> VoiceNoteTranscription.Decision {
        guard await admitsDispatch(), isCurrent() else { throw VoiceNoteMatrixError.unavailable }
        return try await load(isCurrent)
    }

    private func voiceNoteDestination(for store: LiveConversationStore) -> VoiceNoteDestination? {
        guard isSceneActive, !signOutInProgress, case .signedIn = stage,
              conversation === store, store.allowsVoiceNoteComposer, let liveMatrix,
              let row = liveMatrix.cachedJoinedRoomRow(store.roomID) else { return nil }
        switch companyWorkspace.roomClassification(store.roomID) {
        case .personal, .unknown: break
        default: return nil
        }
        switch store.kind {
        case .person, .group:
            guard case .personal = companyWorkspace.personalChatRestoreClassification(store.roomID),
                  row.roomType == nil, agentsRead.value != nil, appsRead.value != nil,
                  knownAgentAndBotUserIDs.isDisjoint(with: row.memberUserIDs) else { return nil }
            return .people
        case .assistant:
            guard row.roomType == "io.atum.assistant", agentsRead.condition == .fresh,
                  let agent = agentForRoom(store.roomID), agent.answering == .cloud,
                  let userID = agent.matrixUser?.rawValue else { return nil }
            return .assistant(userID: userID)
        case .appBot:
            return nil
        }
    }

    // MARK: Voice capture

    func recoverCaptureAtLaunch() async {
        if let captureRecovery { await captureRecovery.value; return }
        let task = Task {
            await captureActivity.endOrphanedActivities()
            do { try await captureQueue?.recover() }
            catch { Self.captureLog.error("Capture queue recovery failed") }
        }
        captureRecovery = task
        await task.value
    }

    /// Active cloud assistants that have a joined personal `io.atum.assistant`
    /// room, ordered with primary (`isDefault == true`) first, falling back to
    /// the cached primary assistant on cold launch before `agentsRead` settles.
    var captureDestinations: [CaptureDestination] {
        _ = captureStateRevision
        guard let owner = currentCaptureOwner else { return [] }
        let live = liveCaptureDestinations()
        if !live.isEmpty { return live }
        if !captureRosterSettledWithoutCloudAssistant,
           let cached = cachedPrimaryCaptureDestination, cached.owner == owner {
            return [cached.destination]
        }
        return []
    }

    var primaryCaptureDestination: CaptureDestination? {
        captureDestinations.first
    }

    var selectedCaptureDestination: CaptureDestination? {
        if let committed = captureController?.displayedDestination {
            return committed
        }
        let destinations = captureDestinations
        if let selectedID = selectedCaptureAssistantUserID,
           let match = destinations.first(where: { $0.assistantUserID == selectedID }) {
            return match
        }
        return destinations.first
    }

    /// Decision A10: evaluates voice capture eligibility for `entryPoint`
    /// under `scope` (defaulting to the live shared `activeSpaceScope`).
    func capturePolicyDecision(
        for entryPoint: SpaceCapturePolicy.EntryPoint,
        in scope: SpaceScope? = nil
    ) -> SpaceCapturePolicy.Decision {
        SpaceCapturePolicy.evaluate(scope: scope ?? activeSpaceScope, entryPoint: entryPoint)
    }

    private var hasActiveSystemCapture: Bool {
        captureController?.activeCapture != nil && captureController?.lastCaptureSource != .inApp
    }

    /// Space-scoped capture destinations for the capture overlay (Decision A10).
    /// Inside `.company(_)`, refuses immediately BEFORE consulting
    /// `captureDestinations` or its cached personal fallback (unless an active
    /// system-initiated personal capture is currently running).
    func captureDestinations(in scope: SpaceScope) -> [CaptureDestination] {
        guard hasActiveSystemCapture
                || SpaceCapturePolicy.evaluate(scope: scope, entryPoint: .inApp).isAllowed else {
            return []
        }
        return captureDestinations
    }

    /// Space-scoped selected destination for the capture overlay (Decision A10).
    /// Returns `nil` in `.company(_)` without consulting personal destinations
    /// (unless an active system-initiated personal capture is currently running).
    func selectedCaptureDestination(in scope: SpaceScope) -> CaptureDestination? {
        guard hasActiveSystemCapture
                || SpaceCapturePolicy.evaluate(scope: scope, entryPoint: .inApp).isAllowed else {
            return nil
        }
        return selectedCaptureDestination
    }

    func selectCaptureDestination(_ assistantUserID: String, in scope: SpaceScope? = nil) {
        let effectiveScope = scope ?? activeSpaceScope
        guard hasActiveSystemCapture
                || SpaceCapturePolicy.evaluate(scope: effectiveScope, entryPoint: .inApp).isAllowed else {
            return
        }
        guard let destination = captureDestinations.first(where: { $0.assistantUserID == assistantUserID }) else {
            return
        }
        if captureController?.activeCapture != nil {
            guard captureController?.selectDestination(destination) == true else { return }
        }
        if selectedCaptureAssistantUserID != destination.assistantUserID {
            captureSession?.delivery.invalidatePreflightCache()
        }
        setSelectedCaptureAssistantUserID(destination.assistantUserID)
    }

    private func liveCaptureDestinations() -> [CaptureDestination] {
        guard !rosterAccessWithdrawn, !signOutInProgress,
              let agents = agentsRead.value?.agents, !agents.isEmpty,
              let matrix = liveMatrix else { return [] }
        let matrixRooms = matrix.rooms
        let assistantRoomIDs = Set(matrixRooms.compactMap { room -> String? in
            guard room.roomType == "io.atum.assistant", room.memberCount <= 2 else { return nil }
            return room.roomID
        })
        let predecessors = matrix.hiddenUpgradePredecessors(visibleRoomIDs: assistantRoomIDs)
        let candidates = matrixRooms.map { room in
            let personalOrUnknown: Bool = switch companyWorkspace.roomClassification(room.roomID) {
            case .personal, .unknown: true
            default: false
            }
            let excluded = predecessors.contains(room.roomID)
                || retiredAssistantRoomIDs.contains(room.roomID)
                || companyWorkspace.privateCosBindings.roomIDs.contains(room.roomID)
                || hiddenRooms.isHidden(roomID: room.roomID, latestTimestamp: room.latestTimestamp)
            return CaptureDestinationRoomCandidate(
                roomID: room.roomID,
                roomType: room.roomType,
                memberCount: room.memberCount,
                memberUserIDs: room.memberUserIDs,
                latestSenderID: room.latestSenderID,
                latestTimestamp: room.latestTimestamp,
                isPersonalOrUnknown: personalOrUnknown,
                isExcluded: excluded
            )
        }
        return CaptureDestination.resolve(agents: agents, rooms: candidates)
    }

    private var captureRosterSettledWithoutCloudAssistant: Bool {
        guard agentsRead.condition == .fresh else { return false }
        let hasActiveCloudAgent = (agentsRead.value?.agents ?? []).contains {
            $0.status == .active && $0.answering == .cloud && $0.matrixUser != nil
        }
        if !hasActiveCloudAgent { return true }
        return liveMatrix?.roomRosterProvenance == .synced && liveCaptureDestinations().isEmpty
    }

    func syncPrimaryCaptureDestinationCache() {
        guard let owner = currentCaptureOwner else { return }
        let live = liveCaptureDestinations()
        if let primary = live.first {
            if cachedPrimaryCaptureDestination?.owner != owner
                || cachedPrimaryCaptureDestination?.destination != primary {
                cachedPrimaryCaptureDestination = (owner, primary)
                CapturePrimaryAssistantCache.save(primary, generation: owner.account.generation, defaults: captureDefaults)
                captureStateRevision &+= 1
            }
        } else if captureRosterSettledWithoutCloudAssistant {
            if cachedPrimaryCaptureDestination != nil {
                cachedPrimaryCaptureDestination = nil
                CapturePrimaryAssistantCache.clear(generation: owner.account.generation, defaults: captureDefaults)
                captureStateRevision &+= 1
            }
        }
    }

    private func resolveHermesCaptureTarget(for item: CaptureQueue.Item,
                                            owner: CaptureQueue.Owner) -> CaptureDelivery.TargetResolution {
        syncPrimaryCaptureDestinationCache()
        let live = liveCaptureDestinations()
        let rosterSettled = agentsRead.condition == .fresh && liveMatrix?.roomRosterProvenance == .synced
        if let targetAssistantID = item.targetAssistantUserID {
            if let match = live.first(where: { $0.assistantUserID == targetAssistantID }) {
                return .resolved(match)
            }
            if !rosterSettled {
                if let cached = cachedPrimaryCaptureDestination,
                   cached.owner == owner,
                   cached.destination.assistantUserID == targetAssistantID,
                   item.targetRoomID == nil || item.targetRoomID == cached.destination.roomID {
                    return .resolved(cached.destination)
                }
                return .pendingHydration
            }
            return .unavailable
        }
        if let primary = live.first {
            return .resolved(primary)
        }
        if captureRosterSettledWithoutCloudAssistant {
            return .unavailable
        }
        if let cached = cachedPrimaryCaptureDestination, cached.owner == owner {
            return .resolved(cached.destination)
        }
        return .pendingHydration
    }

    func openVoiceCaptureSettings() {
        bumpCaptureSetupRequest()
        Task { await voiceCaptureHistory.refresh() }
    }

    /// Settings › Voice capture as every entry opens it: the owner-bound page
    /// once delivery has attached, and before that a read-only page that lists
    /// the current owner's recordings from this iPhone (or says they are
    /// locked). It is never nil, so the Settings rows never disappear.
    var voiceCaptureHistory: VoiceCaptureSettingsModel {
        let owner = currentCaptureOwner
        if let owner, captureSession?.owner == owner, let voiceCaptureSettings { return voiceCaptureSettings }
        if let cached = captureHistoryFallback, cached.owner == owner { return cached.model }
        let read: @MainActor () -> VoiceCaptureSettingsState = { [weak self] in
            guard let self, let owner, self.currentCaptureOwner == owner else { return .locked }
            return self.captureHistoryState(owner: owner)
        }
        let fallback = VoiceCaptureSettingsModel(state: read(), operations: .readOnly(
            refresh: read,
            deleteHeld: { [weak self] id in
                guard let self, let owner, UIApplication.shared.isProtectedDataAvailable,
                      self.currentCaptureOwner == owner, let queue = self.captureQueue,
                      let item = try queue.items(accountUserID: owner.account.userID).first(where: { $0.id == id }) else {
                    throw CaptureQueue.Failure.accountChanged
                }
                try queue.deleteHeld(id: id, owner: item.owner)
            },
            openSystemSettings: {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
        ))
        captureHistoryFallback = (owner, fallback)
        return fallback
    }

    private func captureHistoryState(owner: CaptureQueue.Owner) -> VoiceCaptureSettingsState {
        // Names only: the live roster, else the cached primary assistant. Nothing is written back.
        var destinations = captureDestinations
        if destinations.isEmpty,
           let cached = CapturePrimaryAssistantCache.load(generation: owner.account.generation,
                                                          defaults: captureDefaults) {
            destinations = [cached]
        }
        return VoiceCaptureSettingsState.history(
            owner: owner,
            queue: captureQueue,
            protectedDataAvailable: UIApplication.shared.isProtectedDataAvailable,
            agents: destinations.map {
                VoiceCaptureSettingsState.Agent(userID: $0.assistantUserID, name: $0.name, aliases: [])
            },
            primaryAssistantUserID: destinations.first?.assistantUserID
        )
    }

    func startVoiceCaptureFromHero() async {
        _ = await startVoiceCaptureFromApp()
    }

    /// Decision A10: enforces `SpaceCapturePolicy` before any in-app voice
    /// capture start, retry, or attention "Record now" consults
    /// `captureDestinations` or reaches `CaptureController`.
    @discardableResult
    func startVoiceCaptureFromApp(in scope: SpaceScope? = nil) async -> SpaceCapturePolicy.Decision {
        let decision = capturePolicyDecision(for: .inApp, in: scope)
        guard decision.isAllowed else { return decision }
        await captureController?.startOrRevealFromApp()
        return decision
    }

    func allowCaptureMicrophoneInPlace(attentionID: UUID) async {
        guard let controller = captureController, controller.attention?.id == attentionID else { return }
        guard capturePolicyDecision(for: .inApp).isAllowed else { return }
        if let settings = voiceCaptureSettings {
            await settings.allowMicrophone()
        } else {
            _ = await AVAudioApplication.requestRecordPermission()
        }
        guard controller.attention?.id == attentionID,
              capturePolicyDecision(for: .inApp).isAllowed else { return }
        await controller.resumeAfterSetup(attentionID: attentionID)
    }

    func requestAIProviderConsentPrompt() {
        guard case .signedIn = stage else { return }
        setAIConsentPromptRequested(true)
    }

    func dismissAIProviderConsentPrompt() {
        setAIConsentPromptRequested(false)
    }

    /// The same fence protects the Matrix write, its local effects, and the
    /// handoff to the recorder. A session can outlive its setup window.
    private func captureSetupIsCurrent(_ attentionID: UUID, owner: CaptureQueue.Owner,
                                       primary: CaptureDestination) -> Bool {
        guard !Task.isCancelled, !signOutInProgress, !rosterAccessWithdrawn,
              case let .signedIn(account) = stage, account.matrixUserID == owner.account.userID,
              currentCaptureOwner == owner, captureController?.attention?.id == attentionID,
              capturePolicyDecision(for: .inApp).isAllowed else { return false }
        return primaryCaptureDestination == primary
    }

    /// Read only. A local readiness mark suffices for microphone-only setup,
    /// but never use it to enable account-wide AI sharing.
    func preflightCaptureSetup(attentionID: UUID) async -> VoiceCaptureSetupPreflight {
        guard capturePolicyDecision(for: .inApp).isAllowed, let owner = currentCaptureOwner,
              let primary = primaryCaptureDestination,
              captureSetupIsCurrent(attentionID, owner: owner, primary: primary) else { return .unknown }
        if captureAccess == .ready(owner) { return .allowed }
        guard let session = captureSession, session.owner == owner, session.isCurrent() else { return .unknown }
        do {
            let room = try session.matrix.room(id: primary.roomID)
            let decision = try await session.matrix.voiceNoteConsent(
                room: room, assistantID: primary.assistantUserID, confirmed: nil,
                isCurrent: { session.isCurrent() && self.captureSession === session
                    && self.captureSetupIsCurrent(attentionID, owner: owner, primary: primary) }
            )
            guard captureSession === session, session.isCurrent(),
                  captureSetupIsCurrent(attentionID, owner: owner, primary: primary) else { return .unknown }
            switch decision {
            case .allowed: return .allowed
            case let .required(provider):
                return .confirm(.init(assistantUserID: primary.assistantUserID, provider: provider))
            case .unavailable: return .unknown
            }
        } catch {
            return .unknown
        }
    }

    /// Only the disclosure captured by the rendered button authorizes a write.
    /// A provider change, failed check or stale tap must not enable AI for the
    /// entire account (including unrelated chat queues).
    func completeUnifiedCaptureSetup(attentionID: UUID, shown: CaptureTranscriptionConsentRequest?,
                                     disclosedAI: Bool) async -> VoiceCaptureSetupResult {
        guard !Task.isCancelled, !signOutInProgress, let owner = currentCaptureOwner,
              let controller = captureController, controller.attention?.id == attentionID,
              capturePolicyDecision(for: .inApp).isAllowed else { return .failed }
        if captureRosterSettledWithoutCloudAssistant {
            await controller.resumeAfterSetup(attentionID: attentionID)
            return .started
        }
        guard let primary = primaryCaptureDestination,
              captureSetupIsCurrent(attentionID, owner: owner, primary: primary),
              disclosedAI || AIProviderConsentPolicy.allowsAssistantContent(aiProviderConsent) else { return .failed }
        let revision = aiConsentRevision
        if shown != nil || captureAccess != .ready(owner) {
            do {
                if let next = try await captureTranscriptionConsent(
                    for: primary, owner: owner, confirming: shown, setupAttentionID: attentionID
                ) {
                    return .disclose(next)
                }
            } catch {
                return .failed
            }
        }
        guard captureSetupIsCurrent(attentionID, owner: owner, primary: primary),
              aiConsentRevision == revision else { return .failed }
        if !AIProviderConsentPolicy.allowsAssistantContent(aiProviderConsent) {
            setAIProviderConsent(.allowed)
        }
        guard captureAccess == .ready(owner) else { return .failed }
        if AVAudioApplication.shared.recordPermission == .undetermined {
            _ = await AVAudioApplication.requestRecordPermission()
        }
        guard captureSetupIsCurrent(attentionID, owner: owner, primary: primary),
              captureAccess == .ready(owner) else { return .failed }
        // Refresh synchronously while the setup still belongs to this account.
        voiceCaptureSettings?.apply(captureSettingsState(owner: owner))
        // Starting consumes the attention before ActivityKit and microphone
        // startup can suspend. Keep checking A10 through the engine's canStart.
        await controller.resumeAfterSetup(attentionID: attentionID) { [weak self] in
            guard let self, !self.signOutInProgress, self.currentCaptureOwner == owner,
                  self.capturePolicyDecision(for: .inApp).isAllowed else { return false }
            return self.primaryCaptureDestination == primary
        }
        return .started
    }

    /// The recorder's "Open <Agent> chat" after a send: the same request the
    /// Voice capture page's Open chat makes, for the capture's own assistant.
    func openCaptureChat(roomID: String) {
        guard currentCaptureOwner != nil, canOpenPushedRoom(roomID) else { return }
        setCaptureChatRequest(CaptureChatRequest(roomID: roomID))
    }

    /// Capture's transcription consent in two deliberate steps
    /// (REQ-CAPTURE-DELIVERY-01); see `captureTranscriptionConsentStep`.
    /// Returns nil when the account allows `destination`'s current provider,
    /// else the (assistant, provider) the owner must be shown and confirm.
    private func captureTranscriptionConsent(
        for destination: CaptureDestination,
        owner: CaptureQueue.Owner,
        confirming: CaptureTranscriptionConsentRequest?,
        setupAttentionID: UUID? = nil
    ) async throws -> CaptureTranscriptionConsentRequest? {
        guard currentCaptureOwner == owner,
              let session = captureSession,
              session.owner == owner,
              session.isCurrent() else {
            throw CancellationError()
        }
        guard setupAttentionID != nil || AIProviderConsentPolicy.allowsAssistantContent(aiProviderConsent) else {
            requestAIProviderConsentPrompt()
            throw VoiceNoteMatrixError.unavailable
        }
        let revision = aiConsentRevision
        let isCurrent: @MainActor () -> Bool = {
            guard session.isCurrent(), self.captureSession === session else { return false }
            guard let setupAttentionID else { return true }
            return self.aiConsentRevision == revision
                && self.captureSetupIsCurrent(setupAttentionID, owner: owner, primary: destination)
        }
        guard isCurrent() else { throw CancellationError() }
        let room = try session.matrix.room(id: destination.roomID)
        let step: CaptureTranscriptionConsentStep
        do {
            step = try await Self.captureTranscriptionConsentStep(
                for: destination,
                confirming: confirming,
                userID: owner.account.userID,
                queue: captureQueue,
                primaryAssistantUserID: primaryCaptureDestination?.assistantUserID,
                isCurrent: isCurrent,
                decide: { confirmed in
                    try await session.matrix.voiceNoteConsent(
                        room: room,
                        assistantID: destination.assistantUserID,
                        confirmed: confirmed,
                        isCurrent: isCurrent
                    )
                }
            )
        } catch {
            // The readiness cache may have dropped a stale mark.
            if isCurrent() { captureStateRevision &+= 1 }
            throw error
        }
        guard isCurrent() else { throw CancellationError() }
        captureStateRevision &+= 1
        switch step {
        case .allowed(releasedHolds: false) where setupAttentionID != nil:
            // An already-authorized new primary still needs its own tap.
            guard let provider = VoiceCaptureTranscriptionConsentCache.grantedProvider(
                userID: owner.account.userID, assistantUserID: destination.assistantUserID
            ) else { throw VoiceNoteMatrixError.unavailable }
            return .init(assistantUserID: destination.assistantUserID, provider: provider)
        case .allowed:
            session.checkedTranscriptionConsent = true
            session.checkedAssistantUserID = destination.assistantUserID
            wakeCaptureWork()
            return nil
        case let .confirm(request):
            return request
        }
    }

    /// One step of capture transcription consent (REQ-CAPTURE-DELIVERY-01),
    /// on the composer's own decision (`VoiceNoteTranscription.decide`, which
    /// reads the assistant's live advertised provider).
    ///
    /// - `confirming == nil` only reads: `.allowed` when the account already
    ///   allows the assistant's current provider (its consent holds are
    ///   released), else `.confirm` with the request to show.
    /// - A confirmation grants only when it was shown for this exact
    ///   assistant and the assistant still advertises that exact provider.
    ///   A confirmation shown for another assistant (the primary switched
    ///   between the taps) is a read-only check of this one: no grant is
    ///   written, no recording is released, and a `.required` answer comes
    ///   back as a new request for a fresh tap. A provider switch on the same
    ///   assistant is the same: `decide` writes nothing and names the new one.
    /// - `.unavailable` (unfamiliar or missing provider) writes nothing,
    ///   keeps every recording, drops a stale readiness mark, and throws.
    ///
    /// Every answer updates the local readiness cache to follow the server.
    static func captureTranscriptionConsentStep(
        for destination: CaptureDestination,
        confirming: CaptureTranscriptionConsentRequest?,
        userID: String,
        queue: CaptureQueue?,
        primaryAssistantUserID: String?,
        defaults: UserDefaults = .standard,
        isCurrent: @MainActor () -> Bool,
        decide: @MainActor (VoiceNoteProvider?) async throws -> VoiceNoteTranscription.Decision
    ) async throws -> CaptureTranscriptionConsentStep {
        let bound = confirming.flatMap { $0.assistantUserID == destination.assistantUserID ? $0.provider : nil }
        let shownForAnotherAssistant = confirming != nil && bound == nil
        let decision = try await decide(bound)
        guard isCurrent() else { throw CancellationError() }
        VoiceCaptureTranscriptionConsentCache.record(decision, userID: userID,
                                                     assistantUserID: destination.assistantUserID,
                                                     defaults: defaults)
        switch decision {
        case .allowed:
            // Nothing is released on a tap that was shown for someone else;
            // this assistant's own "Allow transcription" check releases them.
            guard !shownForAnotherAssistant else { return .allowed(releasedHolds: false) }
            if let queue {
                releaseTranscriptionConsentHolds(in: queue, userID: userID, for: destination,
                                                 primaryAssistantUserID: primaryAssistantUserID)
            }
            return .allowed(releasedHolds: true)
        case let .required(provider):
            return .confirm(.init(assistantUserID: destination.assistantUserID, provider: provider))
        case .unavailable:
            throw VoiceNoteMatrixError.unavailable
        }
    }

    /// Releases only `transcriptionConsentRequired` holds made for
    /// `destination`'s assistant, after the server allowed it. Every other
    /// hold (`roomChanged`, `mediaTooLarge`, other assistants) is untouched.
    static func releaseTranscriptionConsentHolds(in queue: CaptureQueue, userID: String,
                                                 for destination: CaptureDestination,
                                                 primaryAssistantUserID primaryID: String?) {
        guard let items = try? queue.items(accountUserID: userID) else { return }
        for item in items where item.lastError == "transcriptionConsentRequired" && item.state.isDeliveryState {
            let matchesTarget = item.targetAssistantUserID == destination.assistantUserID
                || (item.targetAssistantUserID == nil
                    && (destination.isPrimary || destination.assistantUserID == primaryID))
            guard matchesTarget else { continue }
            _ = try? queue.updateDelivery(id: item.id, owner: item.owner) {
                $0.lastError = nil
            }
        }
    }

    var captureAccess: CaptureController.Access {
        resolveCaptureAccess(
            aiConsentChoice: { owner in captureAIProviderConsent(for: owner) },
            transcriptionConsentGranted: { userID, assistantUserID in
                VoiceCaptureTranscriptionConsentCache.isGranted(
                    userID: userID,
                    assistantUserID: assistantUserID
                )
            }
        )
    }

    func resolveCaptureAccess(
        aiConsentChoice: (CaptureQueue.Owner) -> AIProviderConsentChoice?,
        transcriptionConsentGranted: (String, String) -> Bool
    ) -> CaptureController.Access {
        _ = captureStateRevision
        guard let owner = currentCaptureOwner else { return .signedOut }
        if captureRosterSettledWithoutCloudAssistant { return .roomUnavailable }
        guard let primary = primaryCaptureDestination else { return .needsSetup }
        guard AIProviderConsentPolicy.allowsAssistantContent(aiConsentChoice(owner)),
              transcriptionConsentGranted(owner.account.userID, primary.assistantUserID) else {
            return .needsSetup
        }
        return .ready(owner)
    }

    private func captureAIProviderConsent(for owner: CaptureQueue.Owner) -> AIProviderConsentChoice? {
        if case .signedIn = stage {
            return aiProviderConsent
        }
        guard stage == .booting, lockedCaptureOwner == owner else { return nil }
        return aiConsentStore.choice(accountID: owner.account.userID)
    }

    func handleQueuedCapture(
        id: UUID,
        owner: CaptureQueue.Owner,
        scheduleDelivery: @MainActor (Date?) -> Void = LiveCaptureRuntime.scheduleDelivery
    ) {
        if let session = captureSession, session.owner == owner {
            scheduleDelivery(.now)
            wakeCaptureWork()
        } else if currentCaptureOwner == owner {
            scheduleDelivery(.now)
        }
    }

    var currentCaptureOwner: CaptureQueue.Owner? {
        guard !accountAccessFenced else { return nil }
        if let shareAccount, let ticket = context?.runtime.ticket {
            return .init(account: shareAccount, deviceID: ticket.session.deviceID)
        }
        guard stage == .booting, !signOutInProgress else { return nil }
        return lockedCaptureOwner
    }

    func captureUnavailable(_ reason: CaptureController.StartUnavailable) {
        // In-place capture attention is owned by CaptureController.attention and
        // presented inside the single scene-local capture window; keep Settings
        // state fresh without hijacking navigation.
        if reason != .signedOut {
            Task { await voiceCaptureSettings?.refresh() }
        }
    }

    func installCaptureSession(_ matrix: LiveMatrixSession) {
        let previous = captureSession?.owner
        retireCaptureWork()
        guard let owner = currentCaptureOwner, let captureQueue else {
            setVoiceCaptureSettings(nil)
            cachedPrimaryCaptureDestination = nil
            setSelectedCaptureAssistantUserID(nil)
            captureStateRevision &+= 1
            return
        }
        CaptureOwnerCache.save(owner, defaults: captureDefaults)
        if cachedPrimaryCaptureDestination?.owner != owner {
            cachedPrimaryCaptureDestination = CapturePrimaryAssistantCache
                .load(generation: owner.account.generation, defaults: captureDefaults)
                .map { (owner, $0) }
        }
        let isCurrent: NativeDispatchGate = { [weak self, weak matrix] in
            guard let self, let matrix else { return false }
            return self.liveMatrix === matrix && self.currentCaptureOwner == owner
        }
        let intake = CaptureIntakeClient(matrix: matrix, isCurrent: isCurrent, separateAccountBearer: { [weak self] in
            guard let self, isCurrent(), let refresh = self.domainRefreshForClient ?? self.context?.domainRefresh,
                  let metadata = self.metadata else { throw CancellationError() }
            if !self.isSceneActive {
                guard let token = refresh.storedAccessTokenWithoutRefresh(now: .now, minimumValidity: 0) else {
                    throw NativeDomainClientFailure.authenticationRefused
                }
                return token
            }
            let transport = self.transport
            return try await refresh.accessToken(now: .now, preflight: {
                guard isCurrent() else { throw CancellationError() }
                _ = try await MASProduction.metadata(using: transport)
                guard isCurrent() else { throw CancellationError() }
            }, exchange: { request in
                try await transport.refresh(request, metadata: metadata)
            })
        })
        let delivery = CaptureDelivery(
            queue: captureQueue,
            root: captureQueue.root,
            owner: owner,
            matrix: matrix,
            resolveTarget: { [weak self] item in
                guard let self else { return .pendingHydration }
                return self.resolveHermesCaptureTarget(for: item, owner: owner)
            },
            admitsAIConsent: { [weak self] roomID in
                guard let self else { return false }
                guard self.aiProviderConsent == .allowed else { return false }
                return await self.aiConsentAdmitsDispatch(roomID: roomID)
            },
            consentRevision: { [weak self] in
                guard let self else { return 0 }
                return self.aiConsentRevision
            },
            onTranscriptionConsentDecision: { [weak self] destination, decision in
                guard let self, isCurrent() else { return }
                VoiceCaptureTranscriptionConsentCache.record(decision, userID: owner.account.userID,
                                                             assistantUserID: destination.assistantUserID)
                self.captureStateRevision &+= 1
            },
            isCurrent: isCurrent
        )
        delivery.onUploadProgressChanged = { [weak self] attempt, measurement in
            guard let self, isCurrent() else { return }
            let attemptChanged = self.liveCaptureUploadAttempt != attempt
            self.setLiveCaptureUploadAttempt(attempt)
            self.setLiveCaptureUploadMeasurement(measurement)
            if attemptChanged {
                Task { @MainActor [weak self] in
                    guard let self, isCurrent() else { return }
                    await self.voiceCaptureSettings?.refresh()
                }
            }
        }
        captureSession = LiveCaptureSession(owner: owner, matrix: matrix, intake: intake,
                                            delivery: delivery, isCurrent: isCurrent)
        let shouldClearCapture = CaptureSessionContinuity.shouldClearActiveCapture(
            previousSessionOwner: previous,
            activeCaptureOwner: captureController?.inFlightCaptureOwner,
            nextOwner: owner
        )
        if previous != owner {
            resetRetiredCaptureState()
        }
        if shouldClearCapture {
            setSelectedCaptureAssistantUserID(nil)
            captureController?.clearForAccountChange()
        }
        _ = retiredCaptureRoomCache.absorbPersistedConfirmed(
            RetiredCaptureRoomStore.load(for: owner.account.generation)
        )
        _ = retiredCaptureRoomCache.setCachedRegistrationRoomID(
            CaptureRegistrationCache.roomID(for: owner.account.generation)
        )
        if retiredCaptureRoomIDs != retiredCaptureRoomCache.retiredRoomIDs {
            setRetiredCaptureRoomIDs(retiredCaptureRoomCache.retiredRoomIDs)
        }
        reconcileRetiredCaptureRooms(rooms: matrix.rooms, matrix: matrix)
        syncPrimaryCaptureDestinationCache()
        if previous != owner || voiceCaptureSettings == nil {
            setVoiceCaptureSettings(makeCaptureSettings(owner: owner))
        }
        captureStateRevision &+= 1
        captureConnectivityMonitor.start { [weak self] in
            self?.handleCaptureConnectivityRestored()
        }
        wakeCaptureWork()
    }

    private func handleCaptureConnectivityRestored() {
        guard let session = captureSession, session.isCurrent() else { return }
        _ = session.delivery.prepareForConnectivityRecovery()
        wakeCaptureWork()
    }

    func retireCaptureWork() {
        captureConnectivityMonitor.stop()
        captureSession?.delivery.invalidatePreflightCache()
        lockedCaptureOwner = nil
        captureWake?.cancel()
        captureWake = nil
        captureWork?.cancel()
        captureWork = nil
        captureWorkRequested = false
        // A tap still waiting on this session fails now; the retired worker
        // only ever touches this session's own ledger.
        captureSession?.manualPasses.finish()
        cancelRetiredCaptureProbes(clearInFlight: true)
        captureSession?.delivery.resetLiveUploadProgress()
        captureSession = nil
        setLiveCaptureUploadAttempt(nil)
        setLiveCaptureUploadMeasurement(nil)
        setCaptureChatRequest(nil)
        if currentCaptureOwner == nil {
            setSelectedCaptureAssistantUserID(nil)
            cachedPrimaryCaptureDestination = nil
            captureController?.clearForAccountChange()
        }
    }

    private func makeCaptureSettings(owner: CaptureQueue.Owner) -> VoiceCaptureSettingsModel {
        let userID = owner.account.userID
        return VoiceCaptureSettingsModel(state: captureSettingsState(owner: owner), operations: .init(
            refresh: { [weak self] in self?.captureSettingsState(owner: owner) ?? .init(signedIn: false) },
            allowMicrophone: { _ = await AVAudioApplication.requestRecordPermission() },
            allowRouting: { [weak self] confirming in
                guard let self, self.currentCaptureOwner == owner else { throw CancellationError() }
                self.syncPrimaryCaptureDestinationCache()
                guard let primary = self.primaryCaptureDestination else {
                    throw VoiceNoteMatrixError.unavailable
                }
                return try await self.captureTranscriptionConsent(for: primary, owner: owner, confirming: confirming)
            },
            createRoom: { [weak self] in
                guard let self, self.currentCaptureOwner == owner else { throw CancellationError() }
                self.syncPrimaryCaptureDestinationCache()
                guard self.primaryCaptureDestination != nil else { throw VoiceNoteMatrixError.unavailable }
            },
            cancel: { _ in throw CancellationError() },
            decide: { _, _ in throw CancellationError() },
            setAliases: { _, _ in throw CancellationError() },
            retryNow: { [weak self] in
                guard let self, self.currentCaptureOwner == owner,
                      let session = self.captureSession, session.isCurrent() else { throw CancellationError() }
                self.syncPrimaryCaptureDestinationCache()
                session.checkedTranscriptionConsent = false
                // The owner asked: run now, past the retry deadline
                // (REQ-CAPTURE-DELIVERY-01). Every other delivery gate holds.
                // The ticket binds this tap to the manual pass that serves
                // it, even when an automatic pass is running or follows.
                let passes = session.manualPasses
                let ticket = passes.request()
                guard let work = self.wakeCaptureWork() else {
                    passes.finish()
                    throw CancellationError()
                }
                _ = await work.value
                // That pass's own result: a failed item or a failed pass says
                // so; a hold it reached (e.g. consent) shows on its own row.
                guard session.isCurrent(),
                      let outcome = passes.outcome(for: ticket) else {
                    throw CancellationError()
                }
                try outcome.check()
            },
            allowHeldTranscription: { [weak self] id, confirming in
                guard let self, self.currentCaptureOwner == owner, let queue = self.captureQueue,
                      let item = try queue.items(accountUserID: userID).first(where: { $0.id == id }) else {
                    throw CaptureQueue.Failure.accountChanged
                }
                self.syncPrimaryCaptureDestinationCache()
                let target: CaptureDestination? = if let assistantID = item.targetAssistantUserID {
                    self.captureDestinations.first(where: { $0.assistantUserID == assistantID })
                } else {
                    self.primaryCaptureDestination
                }
                guard let target else { throw CaptureDelivery.Failure.roomChanged }
                return try await self.captureTranscriptionConsent(for: target, owner: owner, confirming: confirming)
            },
            checkHeldRecovery: { [weak self] id in
                guard let self, self.currentCaptureOwner == owner else { throw CaptureQueue.Failure.accountChanged }
                self.syncPrimaryCaptureDestinationCache()
                try Task.checkCancellation()
                guard let session = self.currentCaptureSession(owner) else { throw CancellationError() }
                return try await session.delivery.checkHeldRecovery(
                        id: id,
                        roster: { [weak self] in self?.captureRecoveryRoster() ?? .init(destinations: [], settled: false) },
                        syncObservedAt: { session.syncObservedAt },
                        refresh: { [weak self] wait in await self?.refreshForHeldRecovery(session, wait: wait) }
                    )
            },
            confirmHeldRecovery: { [weak self] proposal in
                guard let self, self.currentCaptureOwner == owner else { throw CaptureQueue.Failure.accountChanged }
                self.syncPrimaryCaptureDestinationCache()
                try Task.checkCancellation()
                guard let session = self.currentCaptureSession(owner) else { throw CancellationError() }
                let result = try await session.delivery.confirmHeldRecovery(
                        proposal,
                        roster: { [weak self] in self?.captureRecoveryRoster() ?? .init(destinations: [], settled: false) },
                        syncObservedAt: { session.syncObservedAt },
                        refresh: { [weak self] wait in await self?.refreshForHeldRecovery(session, wait: wait) }
                    )
                if result == .queued, self.currentCaptureSession(owner) != nil {
                    _ = await self.wakeCaptureWork()?.value
                }
                return result
            },
            deleteHeld: { [weak self] id in
                guard let self, self.currentCaptureOwner == owner, let queue = self.captureQueue,
                      let item = try queue.items(accountUserID: userID).first(where: { $0.id == id }) else {
                    throw CaptureQueue.Failure.accountChanged
                }
                // A recovery check or release for this recording finishes first.
                if self.captureSession?.delivery.isRecoveringHeld(id) == true {
                    throw CaptureQueue.Failure.invalidState
                }
                try queue.deleteHeld(id: id, owner: item.owner)
            },
            openChat: { [weak self] in
                guard let self, self.currentCaptureOwner == owner,
                      let primary = self.primaryCaptureDestination,
                      self.canOpenPushedRoom(primary.roomID) else { return }
                self.setCaptureChatRequest(CaptureChatRequest(roomID: primary.roomID))
            },
            openSystemSettings: {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
        ))
    }

    /// The live capture session for `owner`, or nil when another account (or
    /// none) is current or the session's runtime has been retired.
    private func currentCaptureSession(_ owner: CaptureQueue.Owner) -> LiveCaptureSession? {
        guard currentCaptureOwner == owner, let session = captureSession, session.owner == owner,
              session.isCurrent() else { return nil }
        return session
    }

    /// Held-recording recovery checks today's joined cloud assistant rooms
    /// only, never the cold-launch primary cache.
    private func captureRecoveryRoster() -> CaptureDelivery.HeldRecoveryRoster {
        let rooms = liveMatrix?.roomRosterProvenance
        return .init(destinations: liveCaptureDestinations(),
                     settled: agentsRead.condition == .fresh && rooms == .synced,
                     why: "agents=" + Self.readConditionCode(agentsRead.condition)
                        + " rooms=" + Self.provenanceCode(rooms))
    }

    nonisolated private static func provenanceCode(_ provenance: LiveMatrixRosterProvenance?) -> String {
        switch provenance {
        case .synced: "synced"
        case .sdkCache: "sdk_cache"
        case .awaitingCache: "awaiting_cache"
        case nil: "no_session"
        }
    }

    /// Held-recording recovery found its inputs stale. Bring them up to date
    /// through the normal paths, within 12 s in total: read agents again if
    /// the last read is not fresh (`refreshAgentRoster`), wait for the room
    /// list to report a sync, and take the same catch-up checkpoint as
    /// `runCaptureWork`. The check then looks once more and shows a definite
    /// result; nothing here sends.
    private func refreshForHeldRecovery(_ session: LiveCaptureSession,
                                        wait: CaptureDelivery.HeldRecoveryWait) async {
        guard currentCaptureOwner == session.owner else { return }
        let started = ContinuousClock.now
        LiveFlowLog.capture(.heldRefresh, outcome: "started", code: wait.rawValue,
                            detail: captureRecoveryRoster().why)
        let finished = await MobileBoundedWait.run(atMost: .seconds(12)) { [weak self] in
            guard let self else { return }
            if self.agentsRead.condition != .fresh, let client = self.domainClient {
                _ = await self.refreshAgentRoster(using: client)
                LiveFlowLog.capture(.heldRefresh, outcome: "agents_read",
                                    code: Self.readConditionCode(self.agentsRead.condition))
            }
            // The room list reports its own sync; wait for it, bounded above.
            var polls = 0
            while self.liveMatrix?.roomRosterProvenance != .synced, polls < 40, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                polls += 1
            }
            // Reacquire the owner-bound session after waiting for the roster.
            if let live = self.currentCaptureSession(session.owner) {
                self.syncPrimaryCaptureDestinationCache()
                let checkpoint = await self.captureCatchUpCheckpoint(live, force: true)
                LiveFlowLog.capture(.heldRefresh, outcome: "checkpoint",
                                    code: checkpoint ? (live === session ? "observed" : "observed_new_session") : "unavailable")
            }
        }
        let elapsed = ContinuousClock.now - started
        LiveFlowLog.capture(.heldRefresh, outcome: finished ? "finished" : "timed_out",
                            code: elapsed < .seconds(2) ? "lt2s" : elapsed < .seconds(6) ? "lt6s" : "lt12s",
                            detail: captureRecoveryRoster().why)
    }

    /// An authenticated catch-up read of the primary assistant room (or any
    /// live assistant room) supplies a fresh sync checkpoint when the room
    /// list had no new publication. `force` takes one regardless of age.
    @discardableResult
    private func captureCatchUpCheckpoint(_ session: LiveCaptureSession, force: Bool) async -> Bool {
        guard force || Date().timeIntervalSince(session.syncObservedAt ?? .distantPast) >= 120,
              let roomID = primaryCaptureDestination?.roomID ?? liveCaptureDestinations().first?.roomID,
              (try? await session.matrix.captureHistory(roomID: roomID, from: nil, limit: 1)) != nil,
              session.isCurrent() else { return false }
        session.syncObservedAt = .now
        return true
    }

    private func captureSettingsState(owner: CaptureQueue.Owner) -> VoiceCaptureSettingsState {
        // Another account (or none) is current: this page shows nothing of `owner`'s.
        guard UIApplication.shared.isProtectedDataAvailable, currentCaptureOwner == owner,
              let queue = captureQueue else { return .locked }
        // Delivery detached (relaunch, reconnect): keep listing the recordings, read-only.
        guard captureSession != nil else { return captureHistoryState(owner: owner) }
        syncPrimaryCaptureDestinationCache()
        let userID = owner.account.userID
        let items = (try? queue.items(accountUserID: userID)) ?? []
        let local = VoiceCaptureSettingsState.project(queue: items, file: { item in
            guard item.state != .unrecoverable, let ogg = try? queue.files(id: item.id, owner: item.owner).ogg,
                  FileManager.default.fileExists(atPath: ogg.path) else { return nil }
            return ogg
        })
        let delivery = captureSession?.delivery
        let recordings = VoiceCaptureSettingsState.projectRecordings(
            queue: items,
            evidence: (try? delivery?.deliveryEvidence()) ?? [],
            unconfirmed: (try? delivery?.unconfirmedSends()) ?? [],
            jobs: (try? delivery?.jobs()) ?? [],
            primaryAssistantUserID: captureDestinations.first?.assistantUserID,
            liveUploadingID: delivery?.liveUploadAttempt?.recordingID
        )
        let microphone: VoiceCaptureSettingsState.Microphone = switch AVAudioApplication.shared.recordPermission {
        case .granted: .allowed
        case .denied: .denied
        default: .undetermined
        }
        let destinations = captureDestinations
        let primary = destinations.first
        let hasConsent = primary.map {
            AIProviderConsentPolicy.allowsAssistantContent(aiProviderConsent)
                && VoiceCaptureTranscriptionConsentCache.isGranted(
                    userID: userID,
                    assistantUserID: $0.assistantUserID
                )
        } ?? false
        let roomState: VoiceCaptureSettingsState.Room = if captureRosterSettledWithoutCloudAssistant {
            .unavailable
        } else if primary != nil {
            .ready
        } else {
            .needed
        }
        let agents = destinations.map {
            VoiceCaptureSettingsState.Agent(userID: $0.assistantUserID, name: $0.name, aliases: [])
        }
        return .init(
            microphone: microphone,
            routingConsent: hasConsent,
            room: roomState,
            liveActivitiesEnabled: captureActivity.isEnabled,
            agents: agents,
            commands: [],
            confirmations: [],
            waiting: local.waiting,
            recovered: local.recovered,
            held: local.held,
            recordings: recordings
        )
    }

    func cancelRetiredCaptureProbes(clearInFlight: Bool = true) {
        retiredCaptureProbeToken &+= 1
        retiredCaptureProbeTask?.cancel()
        retiredCaptureProbeTask = nil
        if clearInFlight {
            retiredCaptureRoomCache.clearInFlight()
        }
    }

    func resetRetiredCaptureState() {
        retiredCaptureProbeToken &+= 1
        retiredCaptureProbeTask?.cancel()
        retiredCaptureProbeTask = nil
        retiredCaptureProbeSessionID = nil
        retiredCaptureRoomCache.reset()
        setRetiredCaptureRoomIDs([])
    }

    func retiredScrubbedAppIconCount(excluding retired: Set<String>) -> Int? {
        guard let home = lastAuthoritativeHome else { return nil }
        return Badge.appIconCount(home.rows.compactMap { row -> Badge.AppIconRow? in
            guard !retired.contains(row.roomID), !retired.contains(row.id) else { return nil }
            return Badge.AppIconRow(input: row.badgeInput, isListed: true,
                                    isJoined: !row.isInvitation, isHidden: false)
        } + home.companyAppIconRows)
    }

    private func handleConfirmedRetiredCaptureRooms(_ newlyConfirmed: Set<String>) {
        guard !newlyConfirmed.isEmpty else { return }
        if let generation = shareAccount?.generation ?? context?.installation.generation {
            RetiredCaptureRoomStore.record(newlyConfirmed, for: generation)
            widgetPublisher?.pruneRetiredRooms(
                retiredCaptureRoomIDs,
                accountGeneration: generation,
                recomputedAppIconCount: retiredScrubbedAppIconCount(excluding: retiredCaptureRoomIDs)
            )
            if chatListIsAuthoritative, let lastAuthoritativeHome {
                widgetPublisher?.observe(lastAuthoritativeHome, accountGeneration: generation,
                                         isAuthoritative: true,
                                         excludingRoomIDs: retiredCaptureRoomIDs)
            }
        }
        scrubRetiredCaptureRoomsFromSavedChatList()
    }

    private func scrubRetiredCaptureRoomsFromSavedChatList() {
        guard let scope = chatListSnapshotScope, let cached = savedChatList,
              context?.installation.id == scope.installationID,
              context?.runtime.ticket.session.userID == scope.accountID else { return }
        saveChatListSnapshot(eligibleRosterSnapshot(cached), for: scope)
    }

    func reconcileRetiredCaptureRooms(rooms: [LiveMatrixRoomRow], matrix: LiveMatrixSession) {
        guard liveMatrix === matrix, !signOutInProgress, !rosterAccessWithdrawn else { return }
        let matrixID = ObjectIdentifier(matrix)
        if retiredCaptureProbeSessionID != matrixID {
            retiredCaptureProbeSessionID = matrixID
            cancelRetiredCaptureProbes(clearInFlight: true)
            retiredCaptureRoomCache.clearRetryCooldowns()
        }
        if retiredCaptureRoomCache.syncSessionEpoch(matrix.sessionEpoch) {
            cancelRetiredCaptureProbes(clearInFlight: false)
        }
        if let generation = shareAccount?.generation ?? context?.installation.generation {
            _ = retiredCaptureRoomCache.absorbPersistedConfirmed(
                RetiredCaptureRoomStore.load(for: generation)
            )
            _ = retiredCaptureRoomCache.setCachedRegistrationRoomID(
                CaptureRegistrationCache.roomID(for: generation)
            )
        }
        let newlyConfirmed = retiredCaptureRoomCache.absorbKnownMarkers(from: rooms)
        let current = retiredCaptureRoomCache.retiredRoomIDs
        if retiredCaptureRoomIDs != current {
            setRetiredCaptureRoomIDs(current)
        }
        if !newlyConfirmed.isEmpty {
            handleConfirmedRetiredCaptureRooms(newlyConfirmed)
        }
        guard retiredCaptureProbeTask == nil else { return }
        let candidates = retiredCaptureRoomCache.claimRoomsToProbe(from: rooms)
        guard !candidates.isEmpty else { return }
        let epoch = matrix.sessionEpoch
        retiredCaptureProbeToken &+= 1
        let token = retiredCaptureProbeToken
        retiredCaptureProbeTask = Task { @MainActor [weak self, weak matrix] in
            var completedBatch = false
            defer {
                if let self, self.retiredCaptureProbeToken == token {
                    self.retiredCaptureProbeTask = nil
                    if !completedBatch {
                        self.retiredCaptureRoomCache.clearInFlight()
                    }
                }
            }
            for roomID in candidates {
                guard !Task.isCancelled, let self, let matrix,
                      self.liveMatrix === matrix,
                      !self.signOutInProgress, !self.rosterAccessWithdrawn,
                      matrix.sessionEpoch == epoch else { return }
                let result = await matrix.probeCaptureRoomMarker(roomID: roomID)
                guard !Task.isCancelled, self.liveMatrix === matrix,
                      !self.signOutInProgress, !self.rosterAccessWithdrawn,
                      matrix.sessionEpoch == epoch else { return }
                if self.retiredCaptureRoomCache.finishProbe(roomID: roomID, result: result) {
                    self.setRetiredCaptureRoomIDs(self.retiredCaptureRoomCache.retiredRoomIDs)
                    self.handleConfirmedRetiredCaptureRooms([roomID])
                }
            }
            completedBatch = true
            guard !Task.isCancelled, let self, let matrix,
                  self.liveMatrix === matrix,
                  self.retiredCaptureProbeToken == token,
                  !self.signOutInProgress, !self.rosterAccessWithdrawn,
                  matrix.sessionEpoch == epoch else { return }
            self.retiredCaptureProbeTask = nil
            self.reconcileRetiredCaptureRooms(rooms: matrix.rooms, matrix: matrix)
        }
    }

    func refreshRetiredCaptureRoomAccountData(matrix: LiveMatrixSession) async {
        guard liveMatrix === matrix, !signOutInProgress, !rosterAccessWithdrawn else { return }
        let epoch = matrix.sessionEpoch
        let roomID = await matrix.cachedCaptureRoomAccountDataID()
        guard liveMatrix === matrix, !signOutInProgress, !rosterAccessWithdrawn,
              matrix.sessionEpoch == epoch else { return }
        _ = retiredCaptureRoomCache.recordAccountDataRoomID(roomID)
        reconcileRetiredCaptureRooms(rooms: matrix.rooms, matrix: matrix)
    }

    private func bindCaptureRegistration(_ roomID: String?, owner: CaptureQueue.Owner) {
        UserDefaults.standard.set(roomID, forKey: CaptureRegistrationCache.key(for: owner.account.generation))
    }

    private static func captureAliasesKey(userID: String) -> String {
        let digest = SHA256.hash(data: Data(userID.utf8)).map { String(format: "%02x", $0) }.joined()
        return "capture.aliases." + digest
    }

    /// Checks whether the primary cloud assistant already has MSC4133
    /// transcription consent in Matrix global account data and warms the local
    /// cache so accounts that already sent a voice note are immediately ready.
    private func restoreCaptureAssistantReady(_ session: LiveCaptureSession) async {
        syncPrimaryCaptureDestinationCache()
        guard let primary = primaryCaptureDestination else { return }
        if session.checkedTranscriptionConsent,
           session.checkedAssistantUserID == primary.assistantUserID {
            return
        }
        let userID = session.owner.account.userID
        // A mark from before providers were recorded is checked once online
        // (read-only) so a provider switch since then cannot stay "ready".
        if VoiceCaptureTranscriptionConsentCache.grantedProvider(userID: userID,
                                                                 assistantUserID: primary.assistantUserID) != nil {
            session.checkedTranscriptionConsent = true
            session.checkedAssistantUserID = primary.assistantUserID
            return
        }
        guard let room = try? session.matrix.room(id: primary.roomID) else { return }
        do {
            let decision = try await session.matrix.voiceNoteConsent(
                room: room,
                assistantID: primary.assistantUserID,
                confirmed: nil,
                isCurrent: session.isCurrent
            )
            guard session.isCurrent() else { return }
            VoiceCaptureTranscriptionConsentCache.record(decision, userID: userID,
                                                         assistantUserID: primary.assistantUserID)
            captureStateRevision &+= 1
            switch decision {
            case .allowed, .required:
                session.checkedTranscriptionConsent = true
                session.checkedAssistantUserID = primary.assistantUserID
            case .unavailable:
                break
            }
        } catch {
            Self.captureLog.debug("Existing assistant voice transcription consent could not be checked")
        }
    }

    func captureSyncObserved(_ matrix: LiveMatrixSession) {
        guard let session = captureSession, session.matrix === matrix, session.isCurrent() else { return }
        if matrix.roomRosterProvenance == .synced { session.syncObservedAt = .now }
        syncPrimaryCaptureDestinationCache()
        wakeCaptureWork()
    }

    /// A pass skips the journal's retry deadline only when the owner's
    /// explicit "Try now" registered with the session's `manualPasses` before
    /// it started. Automatic wakes keep it. When the worker stops for any
    /// reason, a tap it did not serve fails instead of lingering.
    @discardableResult
    func wakeCaptureWork() -> Task<Bool, Never>? {
        guard let session = captureSession, session.isCurrent() else { return nil }
        captureWake?.cancel()
        captureWake = nil
        if let captureWork {
            captureWorkRequested = true
            return captureWork
        }
        let passes = session.manualPasses
        let task = Task { [weak self] in
            let backgroundAssertion = LiveBackgroundAssertion(name: "atum.capture-delivery")
            defer { backgroundAssertion.end() }
            var success = false
            // Cancelled, expired or retired: a queued tap this worker never
            // served is answered as failed, not consumed by a later wake.
            await passes.serve({ ignoreBackoff in
                guard let self else { return .passFailed }
                self.captureWorkRequested = false
                let pass = await self.runCaptureWork(session, ignoreBackoff: ignoreBackoff)
                success = pass.success
                return pass.outcome
            }, again: {
                guard let self else { return false }
                return self.captureSession === session && self.captureWorkRequested
            })
            guard let self else { return false }
            if self.captureSession === session {
                self.captureWork = nil
                self.scheduleCaptureWake(session)
            }
            return success
        }
        captureWork = task
        return task
    }

    /// `success` keeps its meaning for background delivery; `outcome` is the
    /// pass's own result, reported to a "Try now" it served.
    private func runCaptureWork(_ session: LiveCaptureSession, ignoreBackoff: Bool = false) async
        -> (success: Bool, outcome: CaptureManualPasses.Outcome) {
        await recoverCaptureAtLaunch()
        guard !Task.isCancelled, session.isCurrent() else { return (false, .passFailed) }
        await restoreCaptureAssistantReady(session)
        guard !Task.isCancelled, session.isCurrent() else { return (false, .passFailed) }

        // An authenticated catch-up read of the primary assistant room supplies
        // a fresh checkpoint when the room list had no new publication.
        if primaryCaptureDestination != nil { await captureCatchUpCheckpoint(session, force: false) }
        let observedAt = session.syncObservedAt
        var success = true
        var failures: [UUID: String]?
        do {
            failures = try await session.delivery.deliverToAssistant(syncObservedAt: observedAt,
                                                                     ignoreBackoff: ignoreBackoff)
        } catch { success = false }
        // Settle completion UI even when another capture in the pass failed.
        if session.isCurrent() { await captureController?.refreshDeliveryFeedback(owner: session.owner) }
        if session.isCurrent() { await voiceCaptureSettings?.refresh() }
        return (success, CaptureManualPasses.Outcome(passSucceeded: success && session.isCurrent(), failures: failures))
    }

    private func scheduleCaptureWake(_ session: LiveCaptureSession) {
        guard session.isCurrent(), let queue = captureQueue else { return }
        let retry = try? session.delivery.nextDeliveryRetry()
        let hasQueued = (try? queue.items(accountUserID: session.owner.account.userID).contains {
            !$0.isHeld && [.queued, .uploading, .sent].contains($0.state)
        }) ?? false
        let catchUp: Date? = hasQueued ? .now + 120 : nil
        let next = [retry, catchUp].compactMap { $0 }.min()
        LiveCaptureRuntime.scheduleDelivery(at: next)
        guard isSceneActive, let next else { return }
        captureWake = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(1, next.timeIntervalSinceNow))) } catch { return }
            self?.captureWake = nil
            if LiveScenePhaseRelay.shared.phase == .active { self?.wakeCaptureWork() }
        }
    }

    func prepareForCaptureIntent() async {
        if captureController?.recordingID != nil { return }
        await recoverCaptureAtLaunch()
        if hydrateLockedColdLaunchCaptureIfEligible(
            isProtectedDataUnavailableOrLocking: CaptureDeviceLockState.shared.isProtectedDataUnavailableOrLocking,
            isProtectedDataAvailable: UIApplication.shared.isProtectedDataAvailable
        ) {
            return
        }
        lockedCaptureOwner = nil
        await bootstrap()
        if let session = captureSession, session.isCurrent() {
            await restoreCaptureAssistantReady(session)
        }
    }

    /// Immediately and synchronously fences locked/background voice capture
    /// access whenever the session is locally revoked (`endStrandedSession`) or
    /// the server accepts account deletion, before any async teardown begins.
    func fenceCaptureAccessForRevokedOrDeletedAccount(defaults: UserDefaults? = nil) {
        let resolvedDefaults = defaults ?? captureDefaults
        let knownGeneration = context?.installation.generation
            ?? lockedCaptureOwner?.account.generation
            ?? captureSession?.owner.account.generation
            ?? CaptureOwnerCache.load(defaults: resolvedDefaults)?.account.generation
            ?? CaptureOwnerCache.activeGeneration(defaults: resolvedDefaults)
        accountAccessFenced = true
        cancelScheduledDomainReads()
        syncCompanyBotProfile()
        performMobileWorkStoreReset()
        resetCompanyWorkForSignOut()
        lockedCaptureOwner = nil
        CaptureOwnerCache.clear(defaults: resolvedDefaults)
        if let knownGeneration {
            CapturePrimaryAssistantCache.clear(generation: knownGeneration, defaults: resolvedDefaults)
        }
        cachedPrimaryCaptureDestination = nil
        setSelectedCaptureAssistantUserID(nil)
        captureController?.clearForAccountChange()
        captureStateRevision &+= 1
    }

    @discardableResult
    func hydrateLockedColdLaunchCaptureIfEligible(
        isProtectedDataUnavailableOrLocking: Bool,
        isProtectedDataAvailable: Bool,
        defaults: UserDefaults? = nil
    ) -> Bool {
        guard !accountAccessFenced else { return false }
        let resolvedDefaults = defaults ?? captureDefaults
        let hasPendingSignOut = localSignOut?.hasPendingJournal ?? false
        let cachedOwner = CaptureOwnerCache.load(defaults: resolvedDefaults)
        let installation = installationCheckForLockedCapture(isProtectedDataAvailable: isProtectedDataAvailable)
        guard let owner = CaptureSessionContinuity.validatedLockedColdLaunchOwner(
            stageIsBooting: stage == .booting,
            isProtectedDataUnavailableOrLocking: isProtectedDataUnavailableOrLocking,
            hasPendingLocalSignOut: hasPendingSignOut,
            cachedOwner: cachedOwner,
            installation: installation
        ) else {
            return false
        }
        lockedCaptureOwner = owner
        cachedPrimaryCaptureDestination = CapturePrimaryAssistantCache
            .load(generation: owner.account.generation, defaults: resolvedDefaults)
            .map { (owner, $0) }
        captureStateRevision &+= 1
        Self.captureLog.info("Admitted locked cold-launch capture owner from cache")
        return true
    }

    private func installationCheckForLockedCapture(
        isProtectedDataAvailable: Bool
    ) -> CaptureSessionContinuity.InstallationCheck {
        guard marker.hasActiveInstallationFile() else { return .missing }
        do {
            if let installation = try marker.load() {
                return .matched(installation.generation)
            }
            return .missing
        } catch {
            if !isProtectedDataAvailable {
                return .unreadableWhileLocked(hasActiveFile: marker.hasActiveInstallationFile())
            }
            return .unreadableWhileUnlocked
        }
    }

    /// Acceptance is irreversible. The sheet and flow can both report it,
    /// and later local sign-out can fail before phone cleanup runs.
    func accountDeletionAccepted(owner: String) {
        guard context?.runtime.ticket.session.userID == owner, !accountAccessFenced else { return }
        fenceCaptureAccessForRevokedOrDeletedAccount()
        if usesLiveAccountCleanup {
            mobileWorkStore.wipeForAccountDeletion(owner: owner, vault: SecureEnclavePhoneKeyVault())
        }
        resetCompanyWorkForSignOut()
    }

    func signOutAfterAccountDeletion(owner: String) async -> AccountSignOutResult {
        guard context?.runtime.ticket.session.userID == owner else { return .failed }
        accountDeletionAccepted(owner: owner)
        return await signOut(confirmedRecoverySaved: true, allowUnfinishedRecovery: true,
                             preserveHistory: false, deletingAccount: true)
    }

    func purgeCaptureForDeletion(owner: CaptureQueue.Owner) async throws {
        let userID = owner.account.userID
        retireCaptureWork()
        await recoverCaptureAtLaunch()
        if let controller = captureController {
            // Sign-out is already fencing both start and delivery. Give an
            // already-started writer time to close before deleting its files.
            let deadline = ContinuousClock.now + .seconds(12)
            capture: while true {
                switch controller.state {
                case let .recording(capture):
                    await controller.stopAndSend(captureID: capture.id, trigger: .activityDismissed)
                case .starting, .saving:
                    guard ContinuousClock.now < deadline else { throw CaptureQueue.Failure.invalidState }
                    try await Task.sleep(for: .milliseconds(50))
                case .idle, .completed:
                    break capture
                }
            }
        }
        try captureQueue?.deleteAccount(userID: userID)
        bindCaptureRegistration(nil, owner: owner)
        RetiredCaptureRoomStore.clear(generation: owner.account.generation)
        CapturePrimaryAssistantCache.clear(generation: owner.account.generation, defaults: captureDefaults)
        CaptureOwnerCache.clear(defaults: captureDefaults)
        lockedCaptureOwner = nil
        resetRetiredCaptureState()
        cachedPrimaryCaptureDestination = nil
        setSelectedCaptureAssistantUserID(nil)
        VoiceCaptureConsent.withdraw(for: userID)
        VoiceCaptureTranscriptionConsentCache.clear(for: userID)
        UserDefaults.standard.removeObject(forKey: Self.captureAliasesKey(userID: userID))
    }

    func runBackgroundCaptureDelivery(
        isProtectedDataUnavailableOrLocking: @MainActor () -> Bool = {
            CaptureDeviceLockState.shared.startObserving()
            return CaptureDeviceLockState.shared.isProtectedDataUnavailableOrLocking
        },
        scheduleDelivery: @MainActor (Date?) -> Void = LiveCaptureRuntime.scheduleDelivery
    ) async -> Bool {
        if stage == .booting && isProtectedDataUnavailableOrLocking() {
            Self.captureLog.info("Deferring background capture delivery while device is locked")
            scheduleDelivery(.now + 120)
            return false
        }
        await bootstrap()
        guard !Task.isCancelled else { return false }
        if let captureWork { return await captureWork.value }
        guard let work = wakeCaptureWork() else { return false }
        return await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
    }

    func stopQueuedCaptureFromNotification(_ id: UUID) async {
        await bootstrap()
        guard let session = captureSession, session.isCurrent() else { return }
        do {
            try await captureNotificationStop.perform(id, cancel: { captureID in
                _ = try await session.intake.cancel(captureID: captureID)
            })
            if session.isCurrent() {
                session.delivery.resumeStatusPolling()
                wakeCaptureWork()
            }
        } catch {
            Self.captureLog.error("Capture notification stop could not be confirmed")
        }
    }
}

enum CaptureRegistrationCache {
    static func key(for generation: UUID) -> String {
        "capture.room." + WidgetSnapshot.generation(for: generation)
    }

    static func roomID(for generation: UUID, defaults: UserDefaults = .standard) -> String? {
        guard let value = defaults.string(forKey: key(for: generation)),
              CaptureRoom.isRoomID(value) else { return nil }
        return value
    }

    static func clear(generation: UUID, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key(for: generation))
    }
}

enum CapturePrimaryAssistantCache {
    static func key(for generation: UUID) -> String {
        "capture.primaryAssistant." + WidgetSnapshot.generation(for: generation)
    }

    static func load(generation: UUID, defaults: UserDefaults = .standard) -> CaptureDestination? {
        guard let data = defaults.data(forKey: key(for: generation)),
              let decoded = try? JSONDecoder().decode(CaptureDestination.self, from: data),
              !decoded.assistantUserID.isEmpty,
              CaptureRoom.isRoomID(decoded.roomID) else {
            return nil
        }
        return decoded
    }

    static func save(_ destination: CaptureDestination, generation: UUID,
                     defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(destination) else { return }
        defaults.set(data, forKey: key(for: generation))
    }

    static func clear(generation: UUID, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key(for: generation))
    }
}

/// Non-secret verified capture owner persisted in `UserDefaults.standard`
/// (`AfterFirstUnlock`) so a locked cold-launch Action Button press can admit
/// capture without reading `WhenUnlocked` Keychain items or awaiting network auth.
///
/// The cached owner is strictly bound to an `AfterFirstUnlock` active-generation
/// key written only on verified sign-in (`installCaptureSession`) and cleared
/// synchronously on revocation, account deletion acceptance, sign-out start,
/// local sign-out resume, or empty installation marker.
enum CaptureOwnerCache {
    static let key = "capture.owner.v1"
    static let activeGenerationKey = "capture.owner.activeGeneration.v1"

    private struct Record: Codable, Equatable {
        let userID: String
        let generation: UUID
        let deviceID: String
    }

    static func activeGeneration(defaults: UserDefaults = .standard) -> UUID? {
        guard let raw = defaults.string(forKey: activeGenerationKey) else { return nil }
        return UUID(uuidString: raw)
    }

    static func load(defaults: UserDefaults = .standard) -> CaptureQueue.Owner? {
        guard let activeGeneration = activeGeneration(defaults: defaults),
              let data = defaults.data(forKey: key),
              let record = try? JSONDecoder().decode(Record.self, from: data),
              !record.userID.isEmpty,
              !record.deviceID.isEmpty,
              record.generation == activeGeneration else {
            return nil
        }
        return CaptureQueue.Owner(
            account: ShareAccount(userID: record.userID, generation: record.generation),
            deviceID: record.deviceID
        )
    }

    static func save(_ owner: CaptureQueue.Owner, defaults: UserDefaults = .standard) {
        guard !owner.account.userID.isEmpty, !owner.deviceID.isEmpty,
              let data = try? JSONEncoder().encode(Record(
                  userID: owner.account.userID,
                  generation: owner.account.generation,
                  deviceID: owner.deviceID
              )) else { return }
        defaults.set(data, forKey: key)
        defaults.set(owner.account.generation.uuidString, forKey: activeGenerationKey)
    }

    static func clear(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
        defaults.removeObject(forKey: activeGenerationKey)
    }
}

enum CaptureSessionContinuity {
    enum InstallationCheck: Equatable {
        case matched(UUID)
        case missing
        case unreadableWhileLocked(hasActiveFile: Bool)
        case unreadableWhileUnlocked
    }

    /// Decides whether installing `nextOwner` should clear an in-flight capture.
    ///
    /// On a locked cold-launch, recording starts before `captureSession` attaches
    /// (`previousSessionOwner == nil`). When the phone unlocks and `installCaptureSession`
    /// attaches for the same owner, returning `false` keeps the recording alive.
    /// Any owner mismatch always clears.
    static func shouldClearActiveCapture(
        previousSessionOwner: CaptureQueue.Owner?,
        activeCaptureOwner: CaptureQueue.Owner?,
        nextOwner: CaptureQueue.Owner
    ) -> Bool {
        if let previousSessionOwner, previousSessionOwner != nextOwner {
            return true
        }
        if let activeCaptureOwner, activeCaptureOwner != nextOwner {
            return true
        }
        return false
    }

    /// Validates whether a locked cold-launch may admit `cachedOwner` without
    /// touching `WhenUnlocked` Keychain items or running blocking network bootstrap.
    static func validatedLockedColdLaunchOwner(
        stageIsBooting: Bool,
        isProtectedDataUnavailableOrLocking: Bool,
        hasPendingLocalSignOut: Bool,
        cachedOwner: CaptureQueue.Owner?,
        installation: InstallationCheck
    ) -> CaptureQueue.Owner? {
        guard stageIsBooting,
              isProtectedDataUnavailableOrLocking,
              !hasPendingLocalSignOut,
              let cachedOwner else {
            return nil
        }
        switch installation {
        case let .matched(generation):
            return generation == cachedOwner.account.generation ? cachedOwner : nil
        case let .unreadableWhileLocked(hasActiveFile):
            return hasActiveFile ? cachedOwner : nil
        case .missing, .unreadableWhileUnlocked:
            return nil
        }
    }
}

/// Background execution time for one short operation. Ended explicitly, or by
/// the system's expiration callback; never held past either.
@MainActor
final class LiveCaptureSession {
    struct Pointer: Decodable { let roomId: String }

    let owner: CaptureQueue.Owner
    let matrix: LiveMatrixSession
    let intake: CaptureIntakeClient
    let delivery: CaptureDelivery
    let isCurrent: NativeDispatchGate
    var roomUnavailable = false
    var checkedRegistration = false
    var checkedTranscriptionConsent = false
    var checkedAssistantUserID: String?
    var syncObservedAt: Date?
    /// This session's "Try now" taps (REQ-CAPTURE-DELIVERY-01).
    let manualPasses = CaptureManualPasses()

    init(owner: CaptureQueue.Owner, matrix: LiveMatrixSession, intake: CaptureIntakeClient,
         delivery: CaptureDelivery, isCurrent: @escaping NativeDispatchGate) {
        self.owner = owner
        self.matrix = matrix
        self.intake = intake
        self.delivery = delivery
        self.isCurrent = isCurrent
    }
}
