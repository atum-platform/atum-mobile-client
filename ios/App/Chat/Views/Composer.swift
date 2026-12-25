import AtumChat
import AtumDesign
import AtumNativeAPI
import AtumVoiceNote
import SwiftUI
import UIKit

/// Composer glass pill hosted in `ChatScreen`'s `.safeAreaBar(edge: .bottom)`.
/// Keeps Slice C1 snapshot isolation (`draftHasText`, `draftIsEmpty`, `mentionQuery`,
/// `SendFailureHaptic`) so timeline streaming never re-renders the composer.
struct ChatComposer: View {
    let store: LiveConversationStore
    let design: LiveDesign
    let haptics: ChatHaptics
    let modelActions: AssistantModelActions?
    let modelDestinations: AssistantModelDestinationActions?
    let modelVisible: Bool
    @Binding var modelPickerPresented: Bool
    let turnStopActions: AssistantTurnStopActions?
    var placeholder: String? = nil
    var voiceNotes: ChatVoiceNotes? = nil
    var interceptSend: (@MainActor () -> Bool)? = nil

    @State private var focused = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.chatRowEnvironment) private var chat
    @Environment(\.appBotChatChips) private var appBotChatChips
    @State private var voicePhase = VoiceNotePresentation.Phase.idle
    @ScaledMetric(relativeTo: .body) private var scaledCircle: CGFloat = 36

    private var sendAccent: LookAccentFill? { chat.sendAccent }
    private var mediaPresenter: ChatMediaPresenter? { chat.mediaPresenter }
    private var mediaAccess: ChatMediaAccess { chat.mediaAccess }
    private var attachmentCapability: ChatAttachmentCapability { chat.attachmentCapability }
    private var appBot: AppBotPresentation? { chat.appBot }
    private var appBotPresenter: AppBotPresenter? { chat.appBotPresenter }

    init(store: LiveConversationStore, design: LiveDesign, haptics: ChatHaptics,
         modelActions: AssistantModelActions?,
         modelDestinations: AssistantModelDestinationActions? = nil,
         modelVisible: Bool,
         modelPickerPresented: Binding<Bool>,
         turnStopActions: AssistantTurnStopActions? = nil,
         placeholder: String? = nil,
         voiceNotes: ChatVoiceNotes? = nil,
         interceptSend: (@MainActor () -> Bool)? = nil) {
        self.store = store
        self.design = design
        self.haptics = haptics
        self.modelActions = modelActions
        self.modelDestinations = modelDestinations
        self.modelVisible = modelVisible
        self._modelPickerPresented = modelPickerPresented
        self.turnStopActions = turnStopActions
        self.placeholder = placeholder
        self.voiceNotes = voiceNotes
        self.interceptSend = interceptSend
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let refusal = store.mediaComposer.refusal {
                refusalLine(refusal)
            } else if let line = turnLine {
                turnNotice(line)
            }
            ComposerMentionPicker(store: store, design: design)
            if let chips = appBotChatChips {
                AppBotChatChipsStrip(context: chips, store: store, design: design, facts: chatChipFacts(chips))
            }
            composerSurface
        }
        .chatMotion(.quick, value: lineState)
        .padding(.horizontal, design.kit.space(.s3))
        .padding(.top, 6)
        .padding(.bottom, design.kit.space(.s2))
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            store.handle(.keyboardWillShow)
        }
        .onChange(of: ComposerFocusSignal(
            replyTarget: store.replyTarget, editTarget: store.editTarget,
            storeFocusRequest: store.composerFocusRequest, mediaFocusRequest: mediaPresenter?.composerFocusRequest
        )) { old, new in
            if new.shouldFocus(after: old) { focused = true }
        }
        .onChange(of: ComposerWidgetFocusSignal(action: store.pendingComposerAction, isSceneActive: scenePhase == .active),
                  initial: true) { _, signal in
            if signal.shouldAttemptFocus { focusForWidget() }
        }
        .onChange(of: voiceNoteLedgeShown, initial: true) { _, shown in
            mediaPresenter?.voiceNoteLedgeShown = shown
        }
        .onDisappear { mediaPresenter?.voiceNoteLedgeShown = false }
        .background {
            if let engine = store.voiceNoteEngine { VoiceNotePhaseReader(engine: engine, phase: $voicePhase) }
        }
        .background { SendFailureHaptic(store: store, haptics: haptics) }
        .chatHaptics(haptics)
        .task { store.mediaComposer.setUploadLimit(await mediaAccess.uploadLimit()) }
        .onChange(of: store.mediaComposer.refusal) { _, refusal in
            guard let refusal else { return }
            AccessibilityNotification.Announcement(refusalText(refusal)).post()
        }
    }

    @ViewBuilder private var composerSurface: some View {
        let voiceAvailable = voiceNotes?.available(store) ?? false
        if let engine = store.voiceNoteEngine, voiceNoteLedgeShown {
            VoiceNoteLedgeView(engine: engine, design: design, available: voiceAvailable,
                               circle: circle, target: target, radius: pillRadius, sent: { haptics.sent() })
        } else {
            pill(voiceStart: showsVoiceNoteStart(available: voiceAvailable))
        }
    }

    private func showsVoiceNoteStart(available: Bool) -> Bool {
        VoiceNotePresentation.showsStart(available: available, draftHasText: store.draftHasText,
                                         hasAttachments: !store.mediaComposer.items.isEmpty,
                                         isEditing: store.editTarget != nil,
                                         isReplying: store.replyTarget != nil,
                                         showsTurnStop: showsStopButton,
                                         sending: store.hasSendInFlight,
                                         awaitingAnswer: store.isAwaitingAnswer)
    }

    private func chatChipFacts(_ chips: AppBotChatChipsContext) -> AppBotChatChipsPolicy.StripFacts {
        AppBotChatChipsPolicy.StripFacts(
            verifiedOneToOneAppBot: store.chatChipsRoomEvidence(expectedBotUserID: chips.botUserID) == .verified
                && chips.controller.accountGeneration == chips.scope.accountGeneration
                && chips.scope.roomID == store.roomID
                && chips.controller.verifiedBots[chips.scope] == chips.botUserID,
            roomIsEncrypted: store.roomIsEncrypted,
            composerReady: store.mediaComposer.refusal == nil && !(mediaPresenter?.covers ?? false),
            replyOrEditActive: store.replyTarget != nil || store.editTarget != nil,
            voiceActive: voiceNoteLedgeShown,
            draftIsEmpty: store.draftIsEmpty,
            hasAttachments: !store.mediaComposer.items.isEmpty)
    }

    private var voiceNoteLedgeShown: Bool {
        store.voiceNoteEngine != nil && VoiceNotePresentation.ledge(voicePhase, available: true).isShown
    }

    private var acceptsPastedMedia: Bool {
        MediaAttachmentIntakePolicy.canAcceptDroppedOrPastedMedia(
            attachmentsClosed: MediaAttachmentIntakePolicy.attachmentsClosed(
                kind: store.kind, scope: attachmentCapability.scope, isReadOnly: false, isComposerHidden: false),
            isEditing: store.editTarget != nil, aiConsentBlocked: false,
            isCovered: mediaPresenter?.covers ?? false, isVoiceNoteLedgeShown: voiceNoteLedgeShown)
    }

    private func focusForWidget() {
        guard scenePhase == .active, let action = store.pendingComposerAction,
              store.consumeComposerAction(action) else { return }
        focused = true
    }

    private func startVoiceNote() {
        guard let engine = voiceNotes?.engine(store) else { return }
        focused = false
        VoiceNotePlaybackCoordinator.shared.stopAll()
        Task { await engine.start() }
    }

    private func pill(voiceStart: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ComposerChipRow(store: store, design: design)
            AttachmentTray(state: store.mediaComposer, design: design)
            ComposerField(store: store,
                          prompt: placeholder ?? ChatCopy.text(design, .composerPlaceholder, [.text(store.title)]),
                          focused: $focused, acceptsPastedMedia: acceptsPastedMedia,
                          pasteScope: attachmentCapability.scope)
                .padding(.horizontal, 8)
            HStack(alignment: .center, spacing: 8) {
                if ComposerRules.showsAddButton(isEditing: store.editTarget != nil) { addButton }
                Spacer(minLength: 0)
                if modelActions != nil || modelDestinations != nil {
                    ComposerModelChoiceButton(
                        design: design, actions: modelActions, destinations: modelDestinations,
                        lastFallback: store.latestAnswerFallback, isVisible: modelVisible,
                        presented: $modelPickerPresented
                    )
                }
                if showsStopButton {
                    stopButton
                } else {
                    if voiceStart {
                        VoiceNoteStartButton(design: design, circle: circle, target: target, start: startVoiceNote)
                            .chatMotionTransition(ChatMotion.controlSwap)
                    }
                    sendButton
                }
            }
            .frame(minHeight: circle)
        }
        .padding(.horizontal, design.kit.space(.s1))
        .padding(.vertical, design.kit.space(.s1))
        .modifier(LiveGlass(design: design, radius: pillRadius))
        .chatMotion(.quick, value: PillState(reply: store.replyTarget, editing: store.editTarget != nil,
                                             send: canSend, stop: stopControl,
                                             attachments: store.mediaComposer.items.count, voiceNote: voiceStart))
        .contentShape(.accessibility, RoundedRectangle(cornerRadius: pillRadius))
        .accessibilityElement(children: .contain)
        .accessibilityValue(store.canPresentTurnStop && turnStop.isWorking ? ChatCopy.text(design, .turnRunning) : "")
        .accessibilityIdentifier(Self.pillID)
    }

    private struct PillState: Equatable {
        var reply: String?, editing: Bool, send: Bool, stop: AssistantTurnStop.Control, attachments: Int, voiceNote: Bool
    }

    private struct LineState: Equatable {
        var refusal: MediaAttachmentRefusal?, turn: String?, mentions: Bool
    }

    private var lineState: LineState {
        LineState(refusal: store.mediaComposer.refusal, turn: turnLine,
                  mentions: store.mentionQuery != nil && (!store.mentionSuggestions.isEmpty || store.offersRoomMention))
    }

    private var circle: CGFloat { min(max(scaledCircle, Self.minCircle), Self.maxCircle) }
    private var target: CGFloat { max(Self.minTarget, circle) }
    private var turnStop: AssistantTurnStop { store.turnStop.stop }
    private var pillRadius: Double { design.palette.radii["composerExpanded"] ?? 28 }

    private var sendButton: some View {
        let editing = store.editTarget != nil
        let accent = canSend ? sendAccent : nil
        return Button(action: send) {
            Image(design.symbol(editing ? "Check" : "ArrowUp"))
                .font(.callout)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(accent.map { Color(lookHex: $0.ink) }
                                 ?? (canSend ? design.color("onInk", scheme: scheme)
                                             : design.color("muted", scheme: scheme)))
                .frame(width: circle, height: circle)
                .background {
                    if accent == nil {
                        Circle().fill(canSend ? design.color("ink", scheme: scheme)
                                              : design.color("ink", scheme: scheme).opacity(0.12))
                    }
                }
                .contentShape(Rectangle().inset(by: -(target - circle) / 2))
        }
        .lookSendButtonStyle(accent, circle: circle, target: target)
        .disabled(!canSend)
        .accessibilityLabel(ChatCopy.text(design, editing ? .saveEdit : .send))
        .accessibilityIdentifier(AccessibilityID.composerSend)
        .chatMotionTransition(ChatMotion.controlSwap)
    }

    @ViewBuilder private var stopButton: some View {
        switch stopControl {
        case .hidden:
            EmptyView()
        case let .stop(enabled):
            Button(action: stopTurn) {
                Image(design.symbol("StopFilled"))
                    .font(.subheadline)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .foregroundStyle(design.color("onInk", scheme: scheme))
                    .frame(width: circle, height: circle)
                    .background(Circle().fill(design.color("ink", scheme: scheme)))
                    .frame(width: target, height: circle)
                    .contentShape(Rectangle().inset(by: -(target - circle) / 2))
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .opacity(enabled ? 1 : Self.disabledStopOpacity)
            .accessibilityLabel(ChatCopy.text(design, .stopTurn))
            .modifier(StopTargetUnavailableHint(text: !enabled && turnStop.targetUnavailable
                                                ? ChatCopy.text(design, .stopTargetUnavailable) : nil))
            .accessibilityIdentifier(Self.stopID)
            .chatMotionTransition(ChatMotion.controlSwap)
        case .stopping:
            let stopping = ChatCopy.text(design, .turnStopping)
            Button(action: stopTurn) {
                Text(stopping)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .foregroundStyle(design.color("onInk", scheme: scheme))
                    .padding(.horizontal, 14)
                    .frame(minHeight: circle)
                    .background(Capsule().fill(design.color("ink", scheme: scheme)))
                    .fixedSize()
                    .contentShape(Rectangle().inset(by: -(target - circle) / 2))
            }
            .buttonStyle(.plain)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .accessibilityShowsLargeContentViewer { Text(stopping) }
            .layoutPriority(1)
            .disabled(true)
            .opacity(Self.disabledStopOpacity)
            .accessibilityLabel(stopping)
            .accessibilityIdentifier(Self.stopID)
            .chatMotionTransition(ChatMotion.controlSwap)
        }
    }

    private func turnNotice(_ line: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(design.symbol("Info"))
                .font(.subheadline)
                .foregroundStyle(design.color("soft", scheme: scheme))
                .accessibilityHidden(true)
            Text(line)
                .font(.subheadline)
                .foregroundStyle(design.color("ink", scheme: scheme))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 12)
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .modifier(LiveGlass(design: design, radius: Double(design.kit.radius(.lg))))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(line)
        .accessibilityIdentifier(Self.turnLineID)
        .transition(.opacity)
    }

    private func stopTurn() {
        guard showsStopButton, let turnStopActions else { return }
        let store = store, haptics = haptics
        let sent = store.turnStop.tap(newRequestID: UUID().uuidString.lowercased(), send: turnStopActions.stop) { [weak store] _, result, accepted in
            if accepted, result == .failed, store?.canPresentTurnStop == true { haptics.failed() }
        }
        if sent != nil { haptics.stopped() }
    }

    private var showsStopButton: Bool { stopControl != .hidden }

    private var stopControl: AssistantTurnStop.Control {
        guard store.canPresentTurnStop, let turnStopActions, store.editTarget == nil else { return .hidden }
        if turnStop.presentsScheduledStop, !turnStopActions.supportsScheduledStop { return .hidden }
        if let target = turnStop.selection, turnStopActions.unavailableTargets.contains(target) { return .hidden }
        return turnStop.control(canSend: canSend)
    }

    private var turnLine: String? {
        guard store.canPresentTurnStop, turnStopActions != nil else { return nil }
        switch turnStop.notice {
        case .refused: return ChatCopy.text(design, .turnStopRefused)
        case .scheduledStopped: return ChatCopy.text(design, .scheduledStopped)
        case nil: return nil
        }
    }

    private func send() {
        guard canSend else { return }
        if interceptSend?() == true { return }
        store.send()
        haptics.sent()
    }

    private var canSend: Bool {
        store.editTarget != nil ? store.draftHasText : (store.draftHasText || store.mediaComposer.canSend)
    }

    private var addButton: some View {
        Menu {
            AttachMenuContent(design: design, appActions: appComposerActions, scope: attachmentCapability.scope,
                              reason: attachmentCapability.reason.map { ChatAttachmentCopy.reason(design, $0) },
                              offersFiles: ComposerRules.addMenuOffersFiles(kind: store.kind),
                              isFull: store.mediaComposer.isFull,
                              openPhotos: { openPicker(.photos) }, openFiles: { openPicker(.files) })
        } label: {
            Image(design.symbol("Plus"))
                .font(.title2.weight(.light))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(design.color("ink", scheme: scheme))
                .frame(width: circle, height: circle)
                .contentShape(Rectangle().inset(by: -(target - circle) / 2))
        }
        .menuOrder(.fixed)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .accessibilityLabel(ChatCopy.text(design, appComposerActions.isEmpty ? .addFiles : .appBotActions))
        .accessibilityIdentifier(AccessibilityID.mediaAdd)
        .chatMotionTransition(ChatMotion.controlSwap)
    }

    private func openPicker(_ kind: ChatMediaPresenter.Picker) {
        if focused {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            focused = false
        }
        mediaPresenter?.openPicker(kind, for: store.mediaComposer)
    }

    private var appComposerActions: [AttachMenuContent.AppAction] {
        guard let appBot else { return [] }
        let presenter = appBotPresenter
        let openSetup = {
            if presenter?.beginSetup(appBot, nil) != true {
                presenter?.continueRequest = AppBotContinueRequest(app: appBot, kind: .setup)
            }
        }
        let routes = appBot.composerActions.map { action in
            AttachMenuContent.AppAction(id: action.routeID, label: action.localizedLabel(locale: design.locale), icon: action.icon) {
                guard appBot.setupComplete else { openSetup(); return }
                if presenter?.openRoute(appBot, action.routeID) != true {
                    presenter?.continueRequest = AppBotContinueRequest(app: appBot, kind: .route)
                }
            }
        }
        guard appBot.hasProviderDirectIntake else { return routes }
        let setup = AttachMenuContent.AppAction(id: "native.setup", label: ChatCopy.text(design, .appBotFillIn),
                                                icon: "checklist", run: openSetup)
        return [setup] + routes
    }

    private func refusalLine(_ refusal: MediaAttachmentRefusal) -> some View {
        Text(refusalText(refusal))
            .font(.footnote)
            .foregroundStyle(design.color("danger", scheme: scheme))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 16)
            .accessibilityIdentifier(AccessibilityID.mediaRefusal)
            .transition(.opacity)
            .chatMotion(.quick, value: refusal)
    }

    private func refusalText(_ refusal: MediaAttachmentRefusal) -> String {
        if case .conversationClosed = refusal { return ConversationCopy(design: design).attachments }
        if let pending = refusal.pendingCopyKey { return ChatAttachmentCopy.text(design, pending) }
        if let number = refusal.numberArgument { return ChatCopy.text(design, refusal.copyKey, [.number(Int64(number))]) }
        return ChatCopy.text(design, refusal.copyKey)
    }

    private static let minCircle: CGFloat = 36
    private static let maxCircle: CGFloat = 44
    private static let minTarget: CGFloat = 44
    static let stopID = "composer.stop"
    static let disabledStopOpacity = 0.3
    static let turnLineID = "composer.turn"
    static let pillID = "composer.pill"
}

/// Assistant model picker chip backed directly by `LiveModelBootstrapStore`
/// (with lightweight local fallback only for scripted hosts without a bootstrap store).
private struct ComposerModelChoiceButton: View {
    let design: LiveDesign
    let actions: AssistantModelActions?
    let destinations: AssistantModelDestinationActions?
    var lastFallback: ChatSubscriptionFallback? = nil
    let isVisible: Bool
    @Binding var presented: Bool

    /// Local-only state for scripted hosts when `destinations?.bootstrapStore == nil`,
    /// plus transient chip-pick overrides.
    @MainActor private struct FallbackState {
        var offer: ManagedModelSnapshot?
        var destination: ManagedModelDestinationSnapshot?
        var destinationState = PhoneModelPickerReadState.unavailable
        var account = PhoneModelPickerAccount()
        var work: PhoneModelPickerWorkSelection?
        var settled = false
    }

    @State private var fallback = FallbackState()
    @State private var picked: PhoneModelPickerProjection.ChipPick?
    @State private var readLifetime = ModelPickerLifetime()
    @State private var workReadLanded = false
    @State private var workGraceOver = false
    @State private var showsWarning = false
    @State private var retryInterest: (token: UUID, principal: NativeID)?
    @State private var appliedLifecycle: ComposerModelLifecycleInput?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.atumAIProviderConsentAllowed) private var aiConsentAllowed

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var modelFaceKey: ModelNameMemory.Scope? { destinations?.faceKey ?? actions?.faceKey }
    private var workHoldKey: String? { modelFaceKey.map { $0.accountID + "\u{0}" + $0.principal } }

    private var bootstrapEntry: LiveModelBootstrapStore.AgentEntry? {
        guard let store = destinations?.bootstrapStore, let principal = destinations?.agentPrincipal else { return nil }
        return store.entry(for: principal)
    }

    private var lifecycleInput: ComposerModelLifecycleInput {
        ComposerModelLifecycleInput(workHoldKey: workHoldKey, isVisible: isVisible, aiConsentAllowed: aiConsentAllowed)
    }

    private var effectiveOffer: ManagedModelSnapshot? {
        let live = bootstrapEntry?.offer
        if let live, live.revision >= fallback.offer?.revision ?? .min { return live }
        return fallback.offer ?? live
    }

    private var effectiveDestination: ManagedModelDestinationSnapshot? {
        let live = bootstrapEntry?.destination
        if let live, live.revision >= fallback.destination?.revision ?? .min { return live }
        return fallback.destination ?? live
    }

    private var effectiveDestinationReadState: PhoneModelPickerReadState {
        bootstrapEntry?.destinationState ?? fallback.destinationState
    }

    private var effectiveReadsSettled: Bool {
        if let entry = bootstrapEntry { return entry.isSettled && entry.destinationState != .failed }
        return fallback.settled
    }

    private var effectiveAccountState: PhoneModelPickerAccount {
        destinations?.bootstrapStore?.accountState ?? fallback.account
    }

    private var effectiveWork: PhoneModelPickerWorkSelection? {
        guard aiConsentAllowed else { return nil }
        if let store = destinations?.bootstrapStore, let principal = destinations?.agentPrincipal {
            return store.sharedWorkSelection(for: principal)
        }
        return fallback.work
    }

    private var rememberedFace: PhoneModelPickerProjection.ChipShown? {
        guard let face = ModelNameMemory.face(for: modelFaceKey) else { return nil }
        if case .work = face, !aiConsentAllowed { return nil }
        return face
    }

    private var activePick: PhoneModelPickerProjection.ChipPick? {
        PhoneModelPickerProjection.reconciled(picked, destination: effectiveDestination, offer: effectiveOffer)
    }

    var body: some View {
        let cachedFace = rememberedFace
        let cachedNames = ModelNameMemory.names(for: modelFaceKey)
        let entry = bootstrapEntry
        let known = shownFace(remembered: cachedFace, names: cachedNames)
        let landed = workReadLanded || entry?.isSettled == true
        let held = WorkStartupHold.holdsChip(expectsWork: destinations?.makeWorkSelection != nil,
                                             picked: activePick != nil, firstReadLanded: landed,
                                             graceOver: workGraceOver, hasCachedFace: cachedFace != nil) && known == nil
        let shown = held ? nil : known
        let retrying = destinations?.bootstrapStore.flatMap { store in
            destinations?.agentPrincipal.map { store.isRetrying($0) }
        } ?? false
        let coldFailed = PhoneModelPickerProjection.shouldShowChipColdError(
            shown: shown, destinationReadState: effectiveDestinationReadState,
            workReadState: effectiveWork?.value?.readState ?? entry?.workSelectionState,
            workHasSnapshot: effectiveWork?.value?.snapshot != nil || entry?.workSelection != nil,
            expectsWork: destinations?.makeWorkSelection != nil,
            aiConsentAllowed: aiConsentAllowed, retryingSilently: retrying
        )
        let label = shown?.name ?? PhoneModelPickerCopy(design: design).text(.modelList)
        let greyed: PhoneModelPickerProjection.WorkRelayGreyed? = if case let .work(face)? = shown {
            PhoneModelPickerProjection.chipWorkRelayGreyed(
                face.plan, state: effectiveWork?.value,
                hasCachedModel: cachedFace != nil || effectiveWork?.value?.snapshot != nil)
        } else { nil }
        let warning = held ? nil : PhoneModelPickerProjection.chipWarning(
            shown, greyed: greyed, lastFallback: lastFallback,
            names: ManagedModelNames(offer: effectiveOffer, cached: cachedNames.all)
        ).map { PhoneModelPickerCopy(design: design).chipWarning($0) }
        let summary = held ? nil : PhoneModelPickerCatalog.chipSummary(
            PhoneModelPickerProjection.chipEffort(shown, offer: effectiveOffer))
        let visibleName = shown.map { PhoneModelPickerCatalog.chipName($0, marked: warning == nil) }
        let gap = design.kit.space(dynamicTypeSize >= .xxLarge ? .s1 : .s2)

        HStack(spacing: gap) {
            if let warning { warningGlyph(warning) }
            Button {
                guard aiConsentAllowed else { return }
                if shown == nil, coldFailed { Task { await read(force: true) } }
                presented = true
            } label: {
                HStack(spacing: gap) {
                    if warning == nil {
                        if case let .work(face)? = shown {
                            AccountPlanMark(design: design, plan: face.plan, size: 16)
                        } else if case let .cloud(face)? = shown {
                            ProviderMark(design: design,
                                         art: ProviderMark.art(source: face.source, connectionLabel: face.connectionLabel),
                                         size: 16)
                        }
                    }
                    if held {
                        startupBar
                    } else if let visibleName {
                        Text(verbatim: visibleName)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(atum.color(.ink, scheme: scheme))
                            .lineLimit(1)
                            .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 0.6 : 0.85)
                            .frame(minWidth: summary != nil && !dynamicTypeSize.isAccessibilitySize
                                   ? design.kit.phoneControlHeight(.regular) + design.kit.space(.s2) : nil,
                                   alignment: .leading)
                            .layoutPriority(1)
                        if let summary, !dynamicTypeSize.isAccessibilitySize {
                            Text(verbatim: summary)
                                .font(.caption)
                                .foregroundStyle(atum.color(.muted, scheme: scheme))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .layoutPriority(2)
                        }
                    } else if coldFailed {
                        Image(atum.symbol(.alertCircle))
                            .foregroundStyle(atum.color(.danger, scheme: scheme))
                            .accessibilityHidden(true)
                    } else {
                        Image(atum.symbol(.globe)).accessibilityHidden(true)
                    }
                    Image(atum.symbol(.chevronDown))
                        .font(.caption2.weight(.semibold))
                        .fixedSize()
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .accessibilityHidden(true)
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                .padding(.leading, warning == nil ? gap : 0)
                .padding(.trailing, gap)
                .frame(minHeight: design.kit.phoneControlHeight(.regular))
                .contentShape(RoundedRectangle(cornerRadius: design.kit.radius(.lg) - 2, style: .continuous)) // design-lint: allow: T3 rounded-xl (12 pt)
            }
            .buttonStyle(.plain)
            .disabled(!aiConsentAllowed)
            .accessibilityLabel(warning.map { "\(label) · \($0)" } ?? label)
            .accessibilityValue(summary ?? "")
            .accessibilityIdentifier(AccessibilityID.composerModel)
        }
        #if DEBUG
        .onChange(of: ComposerModelChipProbeSnapshot(held: held, label: label, visibleName: visibleName),
                  initial: true) { old, now in
            for line in ComposerModelChipProbeSnapshot.diffLines(from: old == now ? nil : old, to: now) {
                UITestProbe.append(line, to: "model-chip.txt")
            }
        }
        #endif
        .task(id: workHoldKey) {
            workReadLanded = WorkStartupReads.shared.hasLanded(workHoldKey) || bootstrapEntry?.isSettled == true
            workGraceOver = false
            guard !workReadLanded, rememberedFace == nil else { return }
            try? await Task.sleep(for: WorkStartupHold.grace)
            if !Task.isCancelled { workGraceOver = true }
        }
        .task(id: lifecycleInput.readKey) {
            guard !Task.isCancelled else { return }
            applyLifecycleTransition(to: lifecycleInput)
            if isVisible && aiConsentAllowed { await read() }
        }
        .atumSheet(isPresented: $presented) {
            NavigationStack {
                PhoneConversationModelPicker(
                    design: design, actions: actions, destinations: destinations,
                    initialSnapshot: effectiveOffer, initialDestination: effectiveDestination,
                    onSnapshot: { adopt(offer: $0) },
                    onDestination: { adopt(destination: $0) },
                    accountState: effectiveAccountState, sharedWork: effectiveWork,
                    onPick: { row in
                        effectiveWork?.invalidateSelectionRead()
                        picked = row.map {
                            .init(row: $0, destinationRevision: effectiveDestination?.revision,
                                  offerRevision: effectiveOffer?.revision)
                        }
                    },
                    onWorkSelection: { adopt(workSelection: $0) },
                    onClose: { presented = false }
                )
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
            .atumDesign(visual: atum)
        }
        .onChange(of: shown, initial: true) { _, next in
            guard let next, aiConsentAllowed, destinations?.isCurrent() ?? actions?.isCurrent() ?? false else { return }
            let effort = PhoneModelPickerProjection.chipEffort(next, offer: effectiveOffer)
            let machines: [WorkPlanMachine]? = if case let .work(face) = next {
                effectiveWork?.value?.planMachines[face.plan]
            } else { nil }
            let revision: Int64? = if case .work = next {
                effectiveWork?.value?.snapshot?.revision
            } else {
                effectiveDestination?.revision ?? effectiveOffer?.revision
            }
            ModelNameMemory.remember(next, effort: effort, machines: machines,
                                     selectionRevision: revision, for: modelFaceKey)
        }
        .onChange(of: entry?.offer) { _, offer in
            if let offer, aiConsentAllowed, destinations?.isCurrent() == true {
                ModelNameMemory.remember(offer, for: modelFaceKey)
            }
        }
        .onChange(of: entry?.isSettled) { _, settled in
            if settled == true { landWorkRead() }
        }
        .onChange(of: entry?.workSelection?.selection) { _, selection in
            if selection != nil { picked = nil }
        }
        .onChange(of: lifecycleInput, initial: true) { _, current in
            applyLifecycleTransition(to: current)
        }
        .onModelPickerRefresh(isVisible: isVisible && !presented) { await read() }
        .onDisappear {
            readLifetime.retire()
            releaseRetryInterest()
        }
    }

    private func warningGlyph(_ warning: String) -> some View {
        Button { showsWarning = true } label: {
            ProviderMark(design: design, art: .template(asset: atum.symbol(.alertCircle),
                                                        color: atum.color(.danger, scheme: scheme)))
                .padding(.leading, design.kit.space(.s2))
                .frame(minHeight: design.kit.phoneControlHeight(.regular))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showsWarning, arrowEdge: .bottom) {
            Text(verbatim: warning)
                .font(.footnote)
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .padding(.horizontal, design.kit.space(.s3))
                .padding(.vertical, design.kit.space(.s2))
                .presentationCompactAdaptation(.popover)
                .accessibilityIdentifier(AccessibilityID.composerModel + ".warning")
        }
        .accessibilityHidden(true)
        .accessibilityIdentifier(AccessibilityID.composerModel + ".glyph")
    }

    private func read(force: Bool = false) async {
        guard aiConsentAllowed, !Task.isCancelled, let token = readLifetime.beginLoad() else { return }
        defer { readLifetime.endLoad(token) }

        if let store = destinations?.bootstrapStore, let principal = destinations?.agentPrincipal, let destinations {
            guard destinations.isCurrent() else { return }
            if retryInterest?.principal != principal {
                releaseRetryInterest()
                retryInterest = (store.acquireRetryInterest(for: principal), principal)
            }
            if let offer = store.entry(for: principal)?.offer { ModelNameMemory.remember(offer, for: modelFaceKey) }
            let entry = await store.bootstrap(for: principal, force: force)
            guard aiConsentAllowed, destinations.isCurrent(),
                  readLifetime.isCurrentLoad(token), !Task.isCancelled else { return }
            if let offer = entry.offer { ModelNameMemory.remember(offer, for: modelFaceKey) }
            landWorkRead()
            if effectiveWork?.value?.readySnapshot?.selection != nil { picked = nil }
            return
        }

        // Scripted host path without `LiveModelBootstrapStore`.
        fallback.settled = false
        if destinations != nil { fallback.destinationState = .loading }
        if fallback.work?.value == nil { fallback.work = destinations?.makeWorkSelection?() }
        let localWork = fallback.work
        let localReadAccount = destinations?.subscriptions?.read
        // The host's read closures are not Sendable. Keep them on the view's actor.
        async let offerResult = readOfferDirect()
        async let destResult = readDestinationDirect()
        async let workLoad: Void = readWorkDirect(localWork)
        async let accountLoad: Void = readAccountDirect(localReadAccount)
        let (offer, dest, _, _) = await (offerResult, destResult, workLoad, accountLoad)
        guard aiConsentAllowed, destinations?.isCurrent() ?? actions?.isCurrent() ?? true,
              readLifetime.isCurrentLoad(token), !Task.isCancelled else {
            if !aiConsentAllowed { fallback.work?.retire(); fallback.work = nil }
            return
        }
        if case let .value(value)? = offer { adopt(offer: value) }
        if let dest {
            if case let .value(value) = dest { adopt(destination: value) }
            fallback.destinationState = dest.state
        }
        landWorkRead()
        guard !presented else { return }
        if fallback.work?.value?.readySnapshot?.selection != nil { picked = nil }
        fallback.settled = fallback.destinationState != .failed
    }

    private func readOfferDirect() async -> AssistantModelLoadResult? { await actions?.read() }
    private func readDestinationDirect() async -> AssistantModelDestinationLoadResult? { await destinations?.read() }
    private func readWorkDirect(_ work: PhoneModelPickerWorkSelection?) async { await work?.reload() }
    private func readAccountDirect(_ reads: PhoneSubscriptionAccountReads?) async {
        if let reads { await fallback.account.reload(reads) }
    }

    private func adopt(offer: ManagedModelSnapshot) {
        guard offer.revision >= fallback.offer?.revision ?? .min else { return }
        ModelNameMemory.remember(offer, for: modelFaceKey)
        fallback.offer = offer
        picked = PhoneModelPickerProjection.reconciled(picked, destination: effectiveDestination, offer: offer)
    }

    private func adopt(destination value: ManagedModelDestinationSnapshot) {
        guard value.revision >= fallback.destination?.revision ?? .min else { return }
        fallback.destination = value
        fallback.destinationState = .ready
        picked = PhoneModelPickerProjection.reconciled(picked, destination: value, offer: effectiveOffer)
    }

    private func adopt(workSelection saved: WorkModelSelectionSnapshot) {
        guard aiConsentAllowed else { return }
        if destinations?.bootstrapStore == nil, fallback.work?.value == nil {
            fallback.work = destinations?.makeWorkSelection?()
        }
        effectiveWork?.recordConfirmedSelection(saved)
        landWorkRead()
        if effectiveWork?.value?.readySnapshot?.selection != nil { picked = nil }
    }

    private func landWorkRead() {
        WorkStartupReads.shared.markLanded(workHoldKey)
        workReadLanded = true
    }

    private var startupBar: some View {
        RoundedRectangle(cornerRadius: design.kit.radius(.sm), style: .continuous)
            .fill(atum.color(.soft, scheme: scheme).opacity(0.2))
            .frame(width: 64, height: 10)
            .phaseAnimator(reduceMotion ? [1.0] : [1.0, 0.5]) { bar, opacity in
                bar.opacity(opacity)
            } animation: { _ in
                .timingCurve(0.4, 0, 0.6, 1, duration: 1) // design-lint: allow: a loop, no Motion token loops
            }
            .accessibilityHidden(true)
    }

    private func applyLifecycleTransition(to current: ComposerModelLifecycleInput) {
        guard appliedLifecycle != current else { return }
        let effects = ComposerModelLifecycleInput.transition(from: appliedLifecycle, to: current)
        appliedLifecycle = current
        if effects.releaseRetryInterest { releaseRetryInterest() }
        if effects.resetScope {
            readLifetime.retire()
            fallback = FallbackState()
            picked = nil
        }
        if effects.revokeConsent {
            presented = false
            readLifetime.retire()
            if destinations?.bootstrapStore == nil { fallback.work?.retire() }
            fallback.work = nil
        }
    }

    private func shownFace(remembered: PhoneModelPickerProjection.ChipShown?,
                           names: ManagedModelNames) -> PhoneModelPickerProjection.ChipShown? {
        let workValue = aiConsentAllowed ? effectiveWork?.value : nil
        let answering = PhoneModelPickerProjection.answeringWork(workValue)
        let workFace = PhoneModelPickerProjection.workFace(
            answering, reported: effectiveAccountState.value?.workPlanHandoffs ?? [], state: workValue)
        let cloud = PhoneModelPickerProjection.chip(
            pick: activePick, destination: effectiveDestination,
            offer: effectiveOffer, account: effectiveAccountState.value, names: names)
        let cloudConfirmed = PhoneModelPickerProjection.cloudFaceConfirmedForDisplay(
            work: workValue, expectsWork: destinations?.makeWorkSelection != nil)
        return PhoneModelPickerProjection.shownChip(
            settled: effectiveReadsSettled && cloudConfirmed, picked: activePick != nil && cloudConfirmed,
            work: workFace, cloud: cloud, remembered: remembered,
            destinationIsRemembered: effectiveDestination != nil && effectiveDestinationReadState == .unavailable)
    }

    private func releaseRetryInterest() {
        if let active = retryInterest {
            destinations?.bootstrapStore?.releaseRetryInterest(active.token, for: active.principal)
        }
        retryInterest = nil
    }
}

private struct ComposerChipRow: View {
    let store: any ConversationStore
    let design: LiveDesign
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if store.editTarget != nil {
            let chip = ComposerRules.editChip(editTarget: store.editTarget, rows: store.snapshot.rows)
            row(title: ChatCopy.text(design, .editing), preview: chip?.preview ?? .none,
                cancelLabel: .cancelEdit, id: "composer.edit") { store.cancelEdit() }
        } else if store.replyTarget != nil {
            let chip = ComposerRules.replyChip(replyTarget: store.replyTarget, rows: store.snapshot.rows,
                                               kind: store.kind, roomTitle: store.title)
            row(title: title(chip?.who ?? .unnamed), preview: chip?.preview ?? .none,
                cancelLabel: .cancelReply, id: "composer.reply") { store.cancelReply() }
        }
    }

    private func title(_ who: ComposerChip.Who) -> String {
        switch who {
        case .me: ChatCopy.text(design, .replyingTo, [.text(ChatCopy.text(design, .you))])
        case let .named(name): ChatCopy.text(design, .replyingTo, [.text(name)])
        case .unnamed: ChatCopy.text(design, .reply)
        }
    }

    private func row(title: String, preview: ComposerChip.Preview, cancelLabel: ChatCopy.Key, id: String,
                     cancel: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Rectangle().fill(design.color("ink", scheme: scheme)).frame(width: 2)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.footnote.weight(.semibold)).lineLimit(1)
                if let line = previewText(preview) {
                    Text(verbatim: line).font(.footnote).foregroundStyle(design.color("soft", scheme: scheme)).lineLimit(1)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(id)
            Spacer(minLength: 0)
            Button(action: cancel) {
                Image(design.symbol("X"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(design.color("muted", scheme: scheme))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(ChatCopy.text(design, cancelLabel))
            .accessibilityIdentifier(id + ".cancel")
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 6)
        .padding(.trailing, 4)
    }

    private func previewText(_ preview: ComposerChip.Preview) -> String? {
        switch preview {
        case let .text(line): line
        case .photo: ChatCopy.text(design, .photo)
        case let .file(name): name
        case .none: nil
        }
    }
}

// MARK: - Haptics

@MainActor
@Observable
final class ChatHaptics {
    private(set) var sends = 0
    private(set) var failures = 0
    private(set) var reactions = 0
    private(set) var stops = 0

    @ObservationIgnored private weak var tickingStore: AnyObject?
    @ObservationIgnored private var tickingActions: ChatActions?

    func sent() { sends &+= 1 }
    func failed() { failures &+= 1 }
    func reactionToggled() { reactions &+= 1 }
    func stopped() { stops &+= 1 }

    func actions(of store: any ConversationStore) -> ChatActions {
        if let tickingActions, let tickingStore, tickingStore === store { return tickingActions }
        let actions = store.actions.tickingReactions(self)
        tickingStore = store
        tickingActions = actions
        return actions
    }
}

extension View {
    func chatHaptics(_ haptics: ChatHaptics) -> some View {
        sensoryFeedback(.impact(weight: .light), trigger: haptics.sends)
            .sensoryFeedback(.warning, trigger: haptics.failures)
            .sensoryFeedback(.selection, trigger: haptics.reactions)
            .sensoryFeedback(.impact(weight: .light), trigger: haptics.stops)
    }
}

extension ChatActions {
    @MainActor
    func tickingReactions(_ haptics: ChatHaptics) -> ChatActions {
        var actions = self
        let toggle = toggleReaction
        actions.toggleReaction = { [weak haptics] itemID, key in
            haptics?.reactionToggled()
            toggle(itemID, key)
        }
        return actions
    }
}

struct AssistantTurnStopActions {
    let unavailableTargets: Set<AssistantTurnStopIntent.Target>
    let supportsScheduledStop: Bool
    let stop: @MainActor (AssistantTurnStopIntent) async -> AssistantTurnStopResult

    init(unavailableTargets: Set<AssistantTurnStopIntent.Target> = [],
         supportsScheduledStop: Bool = true,
         stop: @escaping @MainActor (AssistantTurnStopIntent) async -> AssistantTurnStopResult) {
        self.unavailableTargets = unavailableTargets
        self.supportsScheduledStop = supportsScheduledStop
        self.stop = stop
    }
}

private struct ComposerField: View {
    let store: LiveConversationStore
    let prompt: String
    @Binding var focused: Bool
    let acceptsPastedMedia: Bool
    let pasteScope: MediaAttachmentIntakeScope

    var body: some View {
        ComposerTextEditor(store: store, prompt: prompt, focused: $focused,
                           acceptsPastedMedia: acceptsPastedMedia, pasteScope: pasteScope)
            .overlay(alignment: .topLeading) {
                if store.draft.isEmpty {
                    Text(verbatim: prompt)
                        .font(.body)
                        .foregroundStyle(Color(uiColor: .placeholderText))
                        .lineLimit(1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 7)
    }
}

private struct ComposerTextEditor: UIViewRepresentable {
    let store: LiveConversationStore
    let prompt: String
    @Binding var focused: Bool
    let acceptsPastedMedia: Bool
    let pasteScope: MediaAttachmentIntakeScope

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> ComposerTextView {
        let view = ComposerTextView()
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        view.textColor = .label
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.isScrollEnabled = false
        view.scrollsToTop = false
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.accessibilityIdentifier = AccessibilityID.composerField
        view.applyDraft(store.draft)
        return view
    }

    func updateUIView(_ view: ComposerTextView, context: Context) {
        context.coordinator.parent = self
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(context.environment.dynamicTypeSize))
        let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits)
        if view.font != font { view.font = font; view.invalidateIntrinsicContentSize() }
        view.accessibilityLabel = prompt
        view.applyDraft(store.draft)
        let accepts = acceptsPastedMedia, scope = pasteScope, mediaComposer = store.mediaComposer
        view.pasteHandler.claim = { providers in
            mediaComposer.importItemProviders(providers, acceptsMedia: accepts, scope: scope)
        }
        view.pasteHandler.scope = scope
        view.pasteHandler.accepts = accepts
        view.pasteHandler.apply(to: view)
        view.wantsFocus = focused
        if focused, !view.isFirstResponder, view.window != nil {
            Task { @MainActor in if view.wantsFocus, !view.isFirstResponder { view.becomeFirstResponder() } }
        } else if !focused, view.isFirstResponder {
            Task { @MainActor in if !view.wantsFocus, view.isFirstResponder { view.resignFirstResponder() } }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView view: ComposerTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let lineHeight = ceil((view.font ?? .preferredFont(forTextStyle: .body)).lineHeight)
        let content = ceil(view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        let maximum = lineHeight * CGFloat(ComposerRules.maximumLines)
        let scrolls = content > maximum
        if view.isScrollEnabled != scrolls { view.isScrollEnabled = scrolls }
        return CGSize(width: width, height: min(max(content, lineHeight), maximum))
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ComposerTextEditor
        init(_ parent: ComposerTextEditor) { self.parent = parent }

        func textViewDidChange(_ textView: UITextView) {
            let text = textView.text ?? ""
            (textView as? ComposerTextView)?.synchronizedDraft = text
            if parent.store.draft != text { parent.store.draft = text }
            textView.invalidateIntrinsicContentSize()
            if textView.isScrollEnabled { textView.scrollRangeToVisible(textView.selectedRange) }
        }

        func textViewDidBeginEditing(_ textView: UITextView) { if !parent.focused { parent.focused = true } }
        func textViewDidEndEditing(_ textView: UITextView) { if parent.focused { parent.focused = false } }
    }
}

private struct SendFailureHaptic: View {
    let store: LiveConversationStore
    let haptics: ChatHaptics
    @State private var watch = SendFailureWatch()

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: StoreRevisionKey(store, store.snapshotRevision), initial: true) { _, _ in
                if watch.observe(store.snapshot) { haptics.failed() }
            }
    }
}

struct ComposerMentionPicker: View {
    let store: LiveConversationStore
    let design: LiveDesign
    @Environment(\.colorScheme) private var scheme
    @Environment(\.chatRowEnvironment.loadMatrixThumbnail) private var loadMatrixThumbnail

    var body: some View {
        let bot = store.companyBot
        let suggestions = store.mentionSuggestions
        let offersRoom = store.offersRoomMention
        if !suggestions.isEmpty || offersRoom {
            VStack(spacing: 0) {
                ForEach(suggestions) { candidate in
                    Button { store.pickMention(candidate) } label: {
                        HStack(spacing: 10) {
                            if bot.agentUserID == candidate.userID {
                                CompanyBotFace(identity: bot, name: candidate.name, size: 28,
                                               loadMatrixThumbnail: loadMatrixThumbnail?.load)
                            } else {
                                Image(design.symbol("UserCircle"))
                                    .font(.title3)
                                    .foregroundStyle(design.color("muted", scheme: scheme))
                                    .accessibilityHidden(true)
                            }
                            Text(verbatim: candidate.name).font(.body).foregroundStyle(design.color("ink", scheme: scheme)).lineLimit(1)
                            if let handle = candidate.handle {
                                Text(verbatim: "@" + handle).font(.footnote).foregroundStyle(design.color("soft", scheme: scheme)).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("composer.mention." + candidate.userID)
                }
                if offersRoom {
                    RoomMentionSuggestionRow(design: design) { Task { await store.pickRoomMention() } }
                }
            }
            .modifier(LiveGlass(design: design, radius: 20))
            .padding(.horizontal, 4)
            .transition(.opacity)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("composer.mentions")
        }
    }
}

private struct LookSendButtonStyle: ButtonStyle {
    let accent: LookAccentFill
    let circle: CGFloat
    let target: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Circle().fill(Color(lookHex: configuration.isPressed ? accent.pressedFill : accent.fill)))
            .contentShape(Rectangle().inset(by: -(target - circle) / 2))
    }
}

private extension View {
    @ViewBuilder func lookSendButtonStyle(_ accent: LookAccentFill?, circle: CGFloat, target: CGFloat) -> some View {
        if let accent { buttonStyle(LookSendButtonStyle(accent: accent, circle: circle, target: target)) }
        else { buttonStyle(.plain) }
    }
}

private struct StopTargetUnavailableHint: ViewModifier {
    let text: String?
    func body(content: Content) -> some View {
        content.help(Text(verbatim: text ?? "")).accessibilityHint(Text(verbatim: text ?? ""))
    }
}
