import AtumChat
import AtumDesign
import AtumNativeAPI
import AtumVoiceNote
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// The composer (revamp plan B6, B11, B20, B21, B25, B26, §3.4). One glass
// pill in the chat screen's `.safeAreaBar(edge: .bottom)`: the field, which
// grows from one to six lines and then scrolls inside, the ink send circle,
// and the reply or edit chip inside the pill. Who is typing shows as the
// transcript's typing footer (`TypingRow`), never above the pill. Every
// chat has one controls row under the field: `+` at the leading edge, then
// (assistant chats) the provider-backed model chip, the dictation mic, and
// the send circle when there is something to send. While
// my assistant works on a turn (review C1) the composer knows it
// (`AssistantTurnStop`): VoiceOver reads the pill as working, and in a host
// that can reach the platform's stop route (`AssistantTurnStopActions`) the
// empty circle becomes Stop, then the disabled "Stopping…" control until the
// agent confirms (desktop #46, #87; `docs/ports/w4-e5-stop-wording.md`).
// STYLE §11's working placeholder ("Add to your request…") waits for its
// exported key. There is no focus control.
//
// It talks to the chat only through the frozen `ConversationStore`
// protocol: `draft`, `send()`, `replyTarget` / `cancelReply()`,
// `editTarget` / `cancelEdit()`, and `handle(_:)` for the two
// follow inputs it owns (`.composerGrew`, `.keyboardWillShow`).

/// The composer pill. The chat screen places it with
/// `.safeAreaBar(edge: .bottom) { ChatComposer(...) }` and gives it the
/// screen's `ChatHaptics`, whose `actions(of:)` the screen gives its rows and
/// `messageActionSheets`, so reaction toggles tick too.
struct ChatComposer: View {
    let store: LiveConversationStore
    let design: LiveDesign
    let haptics: ChatHaptics
    let modelActions: AssistantModelActions?
    let modelDestinations: AssistantModelDestinationActions?
    let modelVisible: Bool
    @Binding var modelPickerPresented: Bool
    /// Stop for my assistant's turn; nil where the stop route is not
    /// reachable, and then no Stop is drawn.
    let turnStopActions: AssistantTurnStopActions?
    /// The field's prompt when the host names its own (a thread says "Reply",
    /// desktop `MatrixComposer` with `threadRootId`); nil keeps "Message {chat}".
    var placeholder: String? = nil
    /// R17 VN2: the room's voice-note engine (live chats only); nil draws no
    /// voice-note control.
    var voiceNotes: ChatVoiceNotes? = nil
    /// REQ-AGENT-INCOGNITO-01: optional pre-send gate for personal assistant rooms.
    /// Returns `true` when the gate intercepts the tap (leaving the draft intact
    /// until authorized) or `false` to dispatch synchronously as an ordinary send.
    var interceptSend: (@MainActor () -> Bool)? = nil

    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme
    /// W4-AH2: a look's accent fills the send circle (desktop `--look-accent`).
    @Environment(\.chatSendAccent) private var sendAccent
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.chatMediaPresenter) private var mediaPresenter
    @Environment(\.chatMediaAccess) private var mediaAccess
    @Environment(\.chatAttachmentCapability) private var attachmentCapability
    @Environment(\.appBotPresentation) private var appBot
    @Environment(\.appBotPresenter) private var appBotPresenter
    @Environment(\.appBotChatChips) private var appBotChatChips
    @State private var photoSelection = [PhotosPickerItem]()
    @State private var dictation: ComposerDictation
    /// R17 VN2: the voice-note engine's phase (`VoiceNotePhaseReader`).
    @State private var voicePhase = VoiceNotePresentation.Phase.idle
    /// §3.4's 36 pt circle, grown with Dynamic Type (polish P3, audit issue 9)
    /// up to `maxCircle`, so the glyphs inside it can follow the text.
    @ScaledMetric(relativeTo: .body) private var scaledCircle: CGFloat = 36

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
        self._dictation = State(initialValue: ComposerDictation(
            engine: SpeechDictationEngine(localeIdentifier: design.locale)
        ))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let refusal = store.mediaComposer.refusal {
                refusalLine(refusal)
            } else if let line = dictationRefusalLine {
                Text(line)
                    .font(.footnote)
                    .foregroundStyle(design.color("danger", scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 16)
                    .accessibilityIdentifier(AccessibilityID.composerDictationRefusal)
                    .transition(.opacity)
            } else if let line = turnLine {
                // An honest stop state: only what the platform answered.
                turnNotice(line)
            }
            ComposerMentionPicker(store: store, design: design)
            // Bot API 1.3: the app bot's suggestions, directly above the pill.
            if let chips = appBotChatChips {
                AppBotChatChipsStrip(context: chips, store: store, design: design,
                                     facts: chatChipFacts(chips))
            }
            composerSurface
        }
        .modifier(AppBotChatChipsLifecycle(context: appBotChatChips, store: store))
        // Polish P3 (audit issue 2): the lines above the pill (a refusal, the
        // stop notice, the @ picker) come and go with a quick
        // fade instead of popping.
        .chatMotion(.quick, value: lineState)
        .padding(.horizontal, design.kit.space(.s3))
        .padding(.top, 6)
        .padding(.bottom, design.kit.space(.s2))
        // B3: the composer growing (a new line, a chip, a notice line)
        // keeps the newest row visible while following. Handed over after
        // the layout pass: the store reads and writes its observed follow
        // state in `handle(_:)`, and doing that inside layout makes UIKit's
        // observation tracking lay the screen out again.
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { old, new in
            if new > old + 0.5 { Task { @MainActor in store.handle(.composerGrew) } }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            store.handle(.keyboardWillShow)
        }
        // "Trả lời" and "Sửa" bring the keyboard up on the pill.
        .onChange(of: store.replyTarget) { _, target in
            if target != nil { focused = true }
        }
        // HC-4: a starter chip filled the draft.
        .onChange(of: store.composerFocusRequest) { _, _ in focused = true }
        .onChange(of: (store as? LiveConversationStore)?.pendingComposerAction, initial: true) { _, _ in
            focusForWidget()
        }
        .onChange(of: store.editTarget) { _, target in
            if target != nil {
                dictation.cancel()
                focused = true
            }
        }
        .onDisappear { dictation.cancel() }
        // Slice 2: the chat's drop target takes no media while the ledge is up.
        .onChange(of: voiceNoteLedgeShown, initial: true) { _, shown in
            mediaPresenter?.voiceNoteLedgeShown = shown
        }
        .onDisappear { mediaPresenter?.voiceNoteLedgeShown = false }
        // The microphone is for the foreground only (Control Center, a call
        // banner and the app switcher all leave `.active`).
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { dictation.cancel() }
            else { focusForWidget() }
        }
        .onChange(of: dictation.refusal) { _, refusal in
            guard let refusal else { return }
            AccessibilityNotification.Announcement(ComposerDictationCopy.refusal(design, refusal)).post()
        }
        .background {
            // The phase reader must survive the switch from the pill to the ledge.
            // A Group background follows its active child and resets the phase on removal.
            if let engine = store.voiceNoteEngine { VoiceNotePhaseReader(engine: engine, phase: $voicePhase) }
        }
        .background { SendFailureHaptic(store: store, haptics: haptics) }
        .chatHaptics(haptics)
        .photosPicker(
            isPresented: Binding(get: { mediaPresenter?.photoPickerPresented ?? false },
                                 set: { mediaPresenter?.photoPickerPresented = $0 }),
            selection: $photoSelection,
            maxSelectionCount: max(1, MediaAttachmentPolicy.maximumItems - store.mediaComposer.items.count),
            selectionBehavior: .ordered,
            matching: .images,
            preferredItemEncoding: .compatible
        )
        .fileImporter(
            isPresented: Binding(get: { mediaPresenter?.fileImporterPresented ?? false },
                                 set: { mediaPresenter?.fileImporterPresented = $0 }),
            allowedContentTypes: [.item],
            allowsMultipleSelection: true,
            onCompletion: importFiles
        )
        .onChange(of: photoSelection) { _, items in
            guard !items.isEmpty else { return }
            Task { await importPhotos(items) }
        }
        .task { store.mediaComposer.setUploadLimit(await mediaAccess.uploadLimit()) }
        .onChange(of: store.mediaComposer.refusal) { _, refusal in
            guard let refusal else { return }
            AccessibilityNotification.Announcement(refusalText(refusal)).post()
        }
    }

    /// Desktop hides its composer surface and shows the voice-note ledge in
    /// its place while a note is being recorded, reviewed or sent.
    /// Admission is resolved once here per render (it has no side effects);
    /// the engine itself is made by the Record action.
    @ViewBuilder private var composerSurface: some View {
        let voiceAvailable = voiceNotes?.available(store) ?? false
        if let engine = store.voiceNoteEngine, voiceNoteLedgeShown {
            VoiceNoteLedgeView(engine: engine, design: design, available: voiceAvailable,
                               circle: circle, target: target, radius: pillRadius,
                               sent: { haptics.sent() })
        } else {
            pill(voiceStart: showsVoiceNoteStart(available: voiceAvailable))
        }
    }

    /// Desktop `MatrixVoiceStart`'s conditions (people chats, or a cloud
    /// assistant whose transcription the person allows).
    private func showsVoiceNoteStart(available: Bool) -> Bool {
        VoiceNotePresentation.showsStart(available: available, draftHasText: store.draftHasText,
                                         hasAttachments: !store.mediaComposer.items.isEmpty,
                                         isEditing: store.editTarget != nil,
                                         isReplying: store.replyTarget != nil,
                                         showsTurnStop: showsStopButton,
                                         dictationActive: dictation.isActive,
                                         sending: store.hasSendInFlight)
    }

    /// What can hide the Bot API 1.3 chips strip (`AppBotChatChipsPolicy.stripVisible`).
    /// Before the live checks answer, this account's cached chips may show
    /// in a room the cache verified with the same bot, unless the store has
    /// disproven it (`AppBotChatChipsPolicy.rendersCached`).
    private func chatChipFacts(_ chips: AppBotChatChipsContext) -> AppBotChatChipsPolicy.StripFacts {
        let evidence = store.chatChipsRoomEvidence(expectedBotUserID: chips.botUserID)
        return AppBotChatChipsPolicy.StripFacts(
            verifiedOneToOneAppBot: store.chatChipsBotUserID == chips.botUserID,
            roomIsEncrypted: store.roomIsEncrypted,
            composerReady: store.mediaComposer.refusal == nil && dictationRefusalLine == nil
                && !(mediaPresenter?.covers ?? false),
            replyOrEditActive: store.replyTarget != nil || store.editTarget != nil,
            voiceActive: dictation.isActive || voiceNoteLedgeShown,
            draftIsEmpty: store.draftIsEmpty,
            hasAttachments: !store.mediaComposer.items.isEmpty,
            cachedRoomEligible: AppBotChatChipsPolicy.rendersCached(
                evidence, cachedBotUserID: chips.controller.verifiedBots[chips.scope],
                expectedBotUserID: chips.botUserID))
    }

    /// The voice-note ledge replaces the pill (recording, review or send).
    private var voiceNoteLedgeShown: Bool {
        store.voiceNoteEngine != nil && VoiceNotePresentation.ledge(voicePhase, available: true).isShown
    }

    /// REQ-2026-12-06-04 Slice 2: whether a photo or file pasted into the
    /// field is staged, by the `+`'s own rules (the room's capability,
    /// editing, a picker over the chat, the ledge). A photos-only app chat
    /// stays open for photos; the paste handler narrows it by scope.
    private var acceptsPastedMedia: Bool {
        MediaAttachmentIntakePolicy.canAcceptDroppedOrPastedMedia(
            attachmentsClosed: MediaAttachmentIntakePolicy.attachmentsClosed(
                kind: store.kind, scope: attachmentCapability.scope,
                isReadOnly: false, isComposerHidden: false),
            isEditing: store.editTarget != nil,
            aiConsentBlocked: false,
            isCovered: mediaPresenter?.covers ?? false,
            isVoiceNoteLedgeShown: voiceNoteLedgeShown)
    }

    private func focusForWidget() {
        guard scenePhase == .active, let conversation = store as? LiveConversationStore,
              let action = conversation.pendingComposerAction,
              conversation.consumeComposerAction(action) else { return }
        focused = true
    }

    /// Record: the room's engine is made here, in the action, never while the
    /// composer's body is evaluated.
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
                          prompt: placeholder ?? ChatCopy.text(design, ChatCopy.Key.composerPlaceholder,
                                                               [.text(store.title)]),
                          focused: $focused,
                          acceptsPastedMedia: acceptsPastedMedia,
                          pasteScope: attachmentCapability.scope)
                .padding(.horizontal, 8)
            HStack(alignment: .center, spacing: 8) {
                if showsAddButton { addButton }
                Spacer(minLength: 0)
                if modelActions != nil || modelDestinations != nil {
                    ComposerModelChoiceButton(
                        design: design, actions: modelActions,
                        destinations: modelDestinations,
                        lastFallback: store.latestAnswerFallback,
                        isVisible: modelVisible,
                        presented: $modelPickerPresented
                    )
                }
                if showsMicButton { micButton }
                // Desktop #190: the round ink button is always Send,
                // disabled with nothing to send; Stop takes its place
                // during a live turn. The mic is the quiet icon beside it.
                if showsStopButton {
                    stopButton
                } else {
                    // Desktop `MatrixVoiceStart`: beside Send, never in
                    // its place (owner 2026-11-29).
                    if voiceStart {
                        VoiceNoteStartButton(design: design, circle: circle, target: target,
                                             start: startVoiceNote)
                        .chatMotionTransition(ChatMotion.controlSwap)
                    }
                    sendButton
                }
            }
            // Send ↔ Stop never changes this controls row's height; the
            // text field grows independently above it.
            .frame(minHeight: circle)
        }
        .padding(.horizontal, design.kit.space(.s1))
        .padding(.vertical, design.kit.space(.s1))
        .modifier(LiveGlass(design: design, radius: pillRadius))
        // Polish P3 (audit issue 2): send, Stop, "Stopping…", the mic's
        // listening state, the reply and edit chips and the field shrinking
        // back to one line after a send all move with `Motion.quick` instead
        // of swapping between frames. Outside the glass (fix round 2), so the
        // glass shape resizes in the same animation as what it holds and
        // nothing draws past its edge while a chip or the tray goes.
        .chatMotion(.quick, value: pillState(voiceStart: voiceStart))
        // The glass pill itself, for U7 and U8 (where the newest row sits,
        // no height jump on focus); its controls stay their own elements. A
        // container's accessibility frame is otherwise the union of its
        // children (measured: 24 pt for the field alone), so the shape gives
        // it the pill's own outline.
        .contentShape(.accessibility, RoundedRectangle(cornerRadius: pillRadius))
        .accessibilityElement(children: .contain)
        .accessibilityValue(store.canPresentTurnStop && turnStop.isWorking
                            ? ChatCopy.text(design, ChatCopy.Key.turnRunning) : "")
        .accessibilityIdentifier(Self.pillID)
    }

    /// What the pill shows; a change animates (`Motion.quick`).
    private struct PillState: Equatable {
        var reply: String?
        var editing: Bool
        var send: Bool
        var stop: AssistantTurnStop.Control
        var recording: Bool
        var attachments: Int
        var voiceNote: Bool
    }

    private func pillState(voiceStart: Bool) -> PillState {
        PillState(reply: store.replyTarget, editing: store.editTarget != nil, send: canSend,
                  stop: stopControl, recording: dictation.isRecording,
                  attachments: store.mediaComposer.items.count, voiceNote: voiceStart)
    }

    /// What the lines above the pill show; a change animates (`Motion.quick`).
    private struct LineState: Equatable {
        var refusal: MediaAttachmentRefusal?
        var dictation: String?
        var turn: String?
        var mentions: Bool
    }

    /// `mentions` is whether the `@` picker shows. It reads the store's
    /// `mentionQuery`, never the draft, so typing outside an `@word` does not
    /// re-render the composer; with no query nothing is computed.
    private var lineState: LineState {
        LineState(refusal: store.mediaComposer.refusal, dictation: dictationRefusalLine, turn: turnLine,
                  mentions: store.mentionQuery != nil
                      && (!store.mentionSuggestions.isEmpty || store.offersRoomMention))
    }

    /// §3.4's circle at this text size: 36 pt at the default size, at most
    /// `maxCircle`, so the controls row stays one row.
    private var circle: CGFloat { min(max(scaledCircle, Self.minCircle), Self.maxCircle) }
    /// Every control's tap target: never under 44 pt.
    private var target: CGFloat { max(Self.minTarget, circle) }

    /// The room's Stop state (`LiveConversationStore.turnStop`).
    private var turnStop: AssistantTurnStop { store.turnStop.stop }

    private var pillRadius: Double { design.palette.radii["composerExpanded"] ?? 28 }

    private var sendButton: some View {
        let editing = store.editTarget != nil
        // A look accent brings the ink chosen with it (`LookAccentFill`,
        // review r1); the idle Send keeps desktop's tint whatever the pack.
        let accent = canSend ? sendAccent : nil
        return Button(action: send) {
            Image(design.symbol(editing ? "Check" : "ArrowUp"))
                // Polish P3 (audit issue 9): the glyph follows the text (callout
                // is the old 16 pt at the default size), capped with the circle.
                .font(.callout)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                // Send ↔ Save morphs as one glyph.
                .contentTransition(.symbolEffect(.replace))
                // Desktop #190 keeps Send drawn with nothing to send: a 12 %
                // ink tint with a muted glyph (`.atum-composer-send:disabled`)
                // until there is a draft or a ready file.
                .foregroundStyle(accent.map { Color(lookHex: $0.ink) }
                                 ?? (canSend ? design.color("onInk", scheme: scheme)
                                             : design.color("muted", scheme: scheme)))
                .frame(width: circle, height: circle)
                // Look packs tint the live Send (its style draws the fill and
                // the pressed fill); idle Send keeps desktop's 12 % ink tint.
                .background {
                    if accent == nil {
                        Circle().fill(canSend ? design.color("ink", scheme: scheme)
                                              : design.color("ink", scheme: scheme).opacity(0.12))
                    }
                }
                // Match `addButton` / `VoiceNoteStartButton`: keep the 36x36 circle
                // frame while expanding the hit target to >=44 pt each way.
                .contentShape(Rectangle().inset(by: -(target - circle) / 2))
        }
        .lookSendButtonStyle(accent, circle: circle, target: target)
        .disabled(!canSend)
        .accessibilityLabel(ChatCopy.text(design, editing ? ChatCopy.Key.saveEdit : ChatCopy.Key.send))
        .accessibilityIdentifier(AccessibilityID.composerSend)
        .chatMotionTransition(ChatMotion.controlSwap)
    }

    /// Review C1 and Wave 4 E5: the send circle's Stop state as the desktop
    /// composer draws it. Idle: the ink circle with the stop glyph, "Stop".
    /// While a request is out or `stop_requested` is unconfirmed: a disabled
    /// ink capsule reading "Stopping…" (desktop `ak-btn--primary`). Once
    /// answered for this turn: the glyph again, disabled. Desktop dims a
    /// disabled Stop to 30 %.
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
                    // The visual stays the circle and the row keeps its
                    // height; the target is 44 pt each way (review C7): 44 wide
                    // in the layout, and 4 pt above and below by its shape.
                    .frame(width: target, height: circle)
                    .contentShape(Rectangle().inset(by: -(target - circle) / 2))
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .opacity(enabled ? 1 : Self.disabledStopOpacity)
            .accessibilityLabel(ChatCopy.text(design, ChatCopy.Key.stopTurn))
            // Desktop's tooltip on the disabled Stop when no exact target is
            // known: the pointer tooltip (`help`) and VoiceOver's hint.
            .modifier(StopTargetUnavailableHint(text: !enabled && turnStop.targetUnavailable
                                                ? ChatCopy.text(design, ChatCopy.Key.stopTargetUnavailable)
                                                : nil))
            .accessibilityIdentifier(Self.stopID)
            .chatMotionTransition(ChatMotion.controlSwap)
        case .stopping:
            let stopping = ChatCopy.text(design, ChatCopy.Key.turnStopping)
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
            // A bar control: uncapped, the label ran 305 pt wide off a 402 pt
            // screen at AX XXXL (run 5). It stops at xxxLarge like the other
            // composer controls, and a long press shows it full size.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .accessibilityShowsLargeContentViewer { Text(stopping) }
            .layoutPriority(1)
            .disabled(true)
            .opacity(Self.disabledStopOpacity)
            // Desktop `aria-label` and its `role="status"` text: VoiceOver
            // reads the control as "Stopping…", dimmed, and hears it once
            // when it starts (`announceStopping`).
            .accessibilityLabel(stopping)
            .accessibilityIdentifier(Self.stopID)
            .chatMotionTransition(ChatMotion.controlSwap)
        }
    }

    /// Desktop `NoticeBand` in the composer dock: one quiet glass band, the
    /// info glyph, ink text (`[data-matrix-composer-dock] > .notice-band`).
    private func turnNotice(_ line: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            // The glyph takes the text style of the line beside it.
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
        // At the largest sizes an uncapped band filled half the screen and
        // pushed the pill's controls under the keyboard; it stops growing at
        // the first accessibility size, still well above body.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .modifier(LiveGlass(design: design, radius: Double(design.kit.radius(.lg))))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(line)
        .accessibilityIdentifier(Self.turnLineID)
        .transition(.opacity)
    }

    /// Sends one stop for the turn shown, through the room's controller
    /// (`store.turnStop`), which outlives this view. A second tap while it is
    /// out does nothing, even after search rebuilt the composer; after a
    /// failure the retry re-sends the same request ID, so the platform
    /// (idempotent on owner and request ID) never sees two.
    private func stopTurn() {
        guard showsStopButton, let turnStopActions else { return }
        let store = store
        let haptics = haptics
        let sent = store.turnStop.tap(newRequestID: UUID().uuidString.lowercased(),
                                      send: turnStopActions.stop) { [weak store] _, result, accepted in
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
        case .refused: return ChatCopy.text(design, ChatCopy.Key.turnStopRefused)
        case .scheduledStopped: return ChatCopy.text(design, ChatCopy.Key.scheduledStopped)
        case nil: return nil
        }
    }

    /// B6: the store clears the draft in this same frame and queues the text;
    /// nothing is disabled and the field keeps focus, so the keyboard stays.
    private func send() {
        guard canSend else { return }
        // Words still being recognised must not land in the next draft.
        dictation.cancel()
        if interceptSend?() == true { return }
        store.send()
        haptics.sent()
    }

    private var showsAddButton: Bool {
        ComposerRules.showsAddButton(isEditing: store.editTarget != nil)
    }

    private var showsMicButton: Bool { ComposerRules.showsMicButton(isEditing: store.editTarget != nil) }

    private var dictationRefusalLine: String? {
        dictation.refusal.map { ComposerDictationCopy.refusal(design, $0) }
    }


    /// Reads the store's `draftHasText` (`ComposerRules.canSend` of the
    /// draft), so only an empty ↔ text flip re-renders the pill.
    private var canSend: Bool {
        if store.editTarget != nil { return store.draftHasText }
        return store.draftHasText || store.mediaComposer.canSend
    }

    /// The + opens the "more functions" menu (REQ-2026-12-06-02,
    /// REQ-COMPOSER-UNIFIED-PLUS-01): one native `Menu` in every chat. An app
    /// chat lists the app's own manifest actions first; every chat then lists
    /// Photos and Files (`AttachMenuContent`). It is named for what it holds:
    /// desktop's "App actions" when the app placed actions, otherwise "Add
    /// photos or files", both exported in every app language. The label
    /// keeps the `+` glyph, its circle frame and its 44 pt target, so the
    /// controls row lays out exactly as before.
    private var addButton: some View {
        Menu {
            AttachMenuContent(design: design,
                              appActions: appComposerActions,
                              scope: attachmentCapability.scope,
                              reason: attachmentCapability.reason.map { ChatAttachmentCopy.reason(design, $0) },
                              offersFiles: ComposerRules.addMenuOffersFiles(kind: store.kind),
                              isFull: store.mediaComposer.isFull,
                              openPhotos: { mediaPresenter?.photoPickerPresented = true },
                              openFiles: { mediaPresenter?.fileImporterPresented = true })
        } label: {
            Image(design.symbol("Plus"))
                // title2 is the old 22 pt at the default size.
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

    /// Each of the app's actions opens its route through the signed launch.
    /// An app still waiting for setup goes into setup instead, and a route the
    /// phone cannot open hands off to the continue-on-computer sheet (as the
    /// chat's notices do, `NoticeRow`).
    private var appComposerActions: [AttachMenuContent.AppAction] {
        guard let appBot else { return [] }
        let presenter = appBotPresenter
        let routes = appBot.composerActions.map { action in
            AttachMenuContent.AppAction(id: action.routeID,
                                        label: action.localizedLabel(locale: design.locale),
                                        icon: action.icon) {
                guard appBot.setupComplete else {
                    if presenter?.beginSetup(appBot, nil) != true {
                        presenter?.continueRequest = AppBotContinueRequest(app: appBot, kind: .setup)
                    }
                    return
                }
                if presenter?.openRoute(appBot, action.routeID) != true {
                    presenter?.continueRequest = AppBotContinueRequest(app: appBot, kind: .route)
                }
            }
        }
        guard appBot.hasProviderDirectIntake else { return routes }
        let setup = AttachMenuContent.AppAction(id: "native.setup",
                                                label: ChatCopy.text(design, .appBotFillIn),
                                                icon: "checklist") {
            if presenter?.beginSetup(appBot, nil) != true {
                presenter?.continueRequest = AppBotContinueRequest(app: appBot, kind: .setup)
            }
        }
        return [setup] + routes
    }

    /// Dictation: tap to listen, tap again to stop. The recognised words are
    /// appended to the draft; nothing is sent.
    private var micButton: some View {
        let recording = dictation.isRecording
        return Button {
            VoiceNotePlaybackCoordinator.shared.stopAll()
            dictation.clearRefusal()
            dictation.toggle(draft: { store.draft }, setDraft: { store.draft = $0 })
        } label: {
            Image(design.symbol("Mic"))
                // title3 (20 pt at the default size) stands in for the old 19.
                .font(.title3.weight(.light))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                // A quiet secondary icon at rest (desktop's ghost dictation
                // button beside Send); ink-filled while listening.
                .foregroundStyle(recording ? design.color("ground", scheme: scheme)
                                           : design.color("soft", scheme: scheme))
                .frame(width: circle, height: circle)
                .background(Circle().fill(recording ? design.color("ink", scheme: scheme) : .clear))
                .contentShape(Rectangle().inset(by: -(target - circle) / 2))
        }
        .buttonStyle(.plain)
        .disabled(dictation.state == .requesting || dictation.state == .finishing)
        .accessibilityLabel(ComposerDictationCopy.micLabel(design, recording: recording))
        .accessibilityValue(ComposerDictationCopy.micValue(design, recording: recording))
        .accessibilityAddTraits(recording ? .isSelected : [])
        .accessibilityIdentifier(AccessibilityID.composerMic)
    }

    private func refusalLine(_ refusal: MediaAttachmentRefusal) -> some View {
        Text(refusalText(refusal))
            .font(.footnote)
            .foregroundStyle(design.color("danger", scheme: scheme))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 16)
            .accessibilityIdentifier(AccessibilityID.mediaRefusal)
            .transition(.opacity)
            // A new refusal replacing the last one fades over (`Motion.quick`);
            // its arrival is the composer's `lineState`.
            .chatMotion(.quick, value: refusal)
    }

    private func refusalText(_ refusal: MediaAttachmentRefusal) -> String {
        if case .conversationClosed = refusal { return ConversationCopy(design: design).attachments }
        if let pending = refusal.pendingCopyKey { return ChatAttachmentCopy.text(design, pending) }
        if let number = refusal.numberArgument {
            return ChatCopy.text(design, refusal.copyKey, [.number(Int64(number))])
        }
        return ChatCopy.text(design, refusal.copyKey)
    }

    private func importPhotos(_ values: [PhotosPickerItem]) async {
        store.mediaComposer.beginSelection()
        let slots = max(0, MediaAttachmentPolicy.maximumItems - store.mediaComposer.items.count)
        if values.count > slots { store.mediaComposer.showTooMany() }
        for item in values.prefix(slots) {
            let name = item.itemIdentifier ?? "photo"
            guard let id = store.mediaComposer.reserve(.photo, name: name) else { break }
            guard let data = try? await item.loadTransferable(type: Data.self) else {
                await store.mediaComposer.finishPhoto(id: id, data: Data(), filename: name,
                                                      type: item.supportedContentTypes.first)
                continue
            }
            await store.mediaComposer.finishPhoto(id: id, data: data, filename: name,
                                                  type: item.supportedContentTypes.first)
        }
        photoSelection = []
        focused = true
    }

    private func importFiles(_ result: Result<[URL], any Error>) {
        guard case let .success(urls) = result else { return }
        store.mediaComposer.beginSelection()
        let slots = max(0, MediaAttachmentPolicy.maximumItems - store.mediaComposer.items.count)
        if urls.count > slots { store.mediaComposer.showTooMany() }
        for url in urls.prefix(slots) {
            guard let id = store.mediaComposer.reserve(.file, name: url.lastPathComponent) else { break }
            Task { await store.mediaComposer.finishFile(id: id, url: url) }
        }
        focused = true
    }

    /// §3.4: a 36 pt ink circle at the default text size, never smaller.
    private static let minCircle: CGFloat = 36
    /// The circle stops growing here (the Kit's phone control height), so a
    /// large text size never makes the controls row two rows.
    private static let maxCircle: CGFloat = 44
    /// The Kit's phone control height: the least a control may take to tap.
    private static let minTarget: CGFloat = 44
    static let stopID = "composer.stop"
    /// Desktop `disabled:opacity-30` on the composer Stop.
    static let disabledStopOpacity = 0.3
    static let turnLineID = "composer.turn"
    /// The pill's accessibility identifier (WS3's own, beside the frozen
    /// `composer.field` and `composer.send`).
    static let pillID = "composer.pill"
}

/// The assistant composer chip shows the last resolved model until a live
/// read answers. An empty history shows only the model picker's globe.
private struct ComposerModelChoiceButton: View {
    let design: LiveDesign
    /// The 1.1 offer: eligibility and thinking levels. Nil when that read is
    /// not available; the 1.3/1.4 destination read still names the choice.
    let actions: AssistantModelActions?
    /// The 1.3/1.4 destination defaults: the authority for the cloud choice
    /// and the connected subscriptions. Either read alone keeps the chip.
    let destinations: AssistantModelDestinationActions?
    /// The fallback that answered the assistant's latest reply (desktop
    /// `lastFallback`, `matrixLatestAnswerFallback`), for the chip's warning.
    var lastFallback: ChatSubscriptionFallback? = nil
    let isVisible: Bool
    @Binding var presented: Bool

    @State private var snapshot: ManagedModelSnapshot?
    @State private var destination: ManagedModelDestinationSnapshot?
    @State private var destinationReadState = PhoneModelPickerReadState.unavailable
    /// The row a successful pick wrote, so the chip names it at once with
    /// that row's own name and mark. A newer readback that saves something
    /// else drops it (`PhoneModelPickerProjection.reconciled`).
    @State private var picked: PhoneModelPickerProjection.ChipPick?
    /// The account's subscription status, shared through `LiveModelBootstrapStore`
    /// when live or owned locally in scripted hosts.
    @State private var accountState = PhoneModelPickerAccount()
    /// The assistant's Work selection, reused from `LiveModelBootstrapStore` when live.
    @State private var work: PhoneModelPickerWorkSelection?
    @State private var readLifetime = ModelPickerLifetime()
    /// Every read of the first load has answered (or given up). Before that a
    /// cloud face is not drawn: the Work read after it may answer instead.
    @State private var readsSettled = false
    /// Bounded first-ever cold hold (`WorkStartupHold`, 4 s cap). Removed
    /// immediately (0 s hold) whenever a durable cached face exists.
    @State private var workReadLanded = false
    @State private var workGraceOver = false
    /// The chip warning's words are open in their popover.
    @State private var showsWarning = false
    @State private var retryInterestToken: UUID?
    @State private var retryInterestPrincipal: NativeID?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.atumAIProviderConsentAllowed) private var aiConsentAllowed
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    private var bootstrapEntry: LiveModelBootstrapStore.AgentEntry? {
        guard let store = destinations?.bootstrapStore,
              let principal = destinations?.agentPrincipal else { return nil }
        return store.entry(for: principal)
    }

    private var effectiveOffer: ManagedModelSnapshot? {
        if let live = bootstrapEntry?.offer, live.revision >= snapshot?.revision ?? .min { return live }
        return snapshot ?? bootstrapEntry?.offer
    }

    private var effectiveDestination: ManagedModelDestinationSnapshot? {
        if let live = bootstrapEntry?.destination, live.revision >= destination?.revision ?? .min { return live }
        return destination ?? bootstrapEntry?.destination
    }

    private var effectiveDestinationReadState: PhoneModelPickerReadState {
        bootstrapEntry?.destinationState ?? destinationReadState
    }

    private var effectiveReadsSettled: Bool {
        if let entry = bootstrapEntry {
            return entry.isSettled && entry.destinationState != .failed
        }
        return readsSettled
    }

    private var isRetryingSilently: Bool {
        guard let store = destinations?.bootstrapStore,
              let principal = destinations?.agentPrincipal else { return false }
        return store.isRetrying(principal)
    }

    private var effectiveAccountState: PhoneModelPickerAccount {
        destinations?.bootstrapStore?.accountState ?? accountState
    }

    private var effectiveWork: PhoneModelPickerWorkSelection? {
        guard aiConsentAllowed else { return nil }
        if let work, work.value != nil { return work }
        if let store = destinations?.bootstrapStore, let principal = destinations?.agentPrincipal {
            return store.sharedWorkSelection(for: principal)
        }
        return work
    }

    /// Durable SWR chip face, suppressing rich `.work` faces whenever AI consent is revoked.
    private var rememberedFace: PhoneModelPickerProjection.ChipShown? {
        guard let face = ModelNameMemory.face(for: modelFaceKey) else { return nil }
        if case .work = face, !aiConsentAllowed { return nil }
        return face
    }

    private func isColdReadFailed(shown: PhoneModelPickerProjection.ChipShown?) -> Bool {
        let workState = effectiveWork?.value?.readState ?? bootstrapEntry?.workSelectionState
        let workHasSnapshot = effectiveWork?.value?.snapshot != nil || bootstrapEntry?.workSelection != nil
        return PhoneModelPickerProjection.shouldShowChipColdError(
            shown: shown,
            destinationReadState: effectiveDestinationReadState,
            workReadState: workState,
            workHasSnapshot: workHasSnapshot,
            expectsWork: destinations?.makeWorkSelection != nil,
            aiConsentAllowed: aiConsentAllowed,
            retryingSilently: isRetryingSilently
        )
    }

    var body: some View {
        // Durable SWR chip face (provider mark + model name + reasoning effort)
        // renders immediately on frame 0 (< 50 ms) with 0 s startup hold.
        // True first-ever cold launch (no cached face) is capped at 4 s.
        let cachedFace = rememberedFace
        let known = self.shown
        let held = holdsChip(hasCachedFace: cachedFace != nil) && known == nil
        let shown = held ? nil : known
        let coldFailed = isColdReadFailed(shown: shown)
        let label = shown?.name ?? PhoneModelPickerCopy(design: design).text(.modelList)
        // Desktop `chipWarning` (`model-picker.tsx` :2736): the plan that
        // answers cannot now, or the latest answer fell back from it.
        let warning = held ? nil : PhoneModelPickerProjection.chipWarning(
            shown, greyed: chipGreyed(shown, hasCachedModel: cachedFace != nil || effectiveWork?.value?.snapshot != nil),
            lastFallback: lastFallback,
            names: ManagedModelNames(offer: effectiveOffer, cached: ModelNameMemory.names(for: modelFaceKey).all)
        ).map { PhoneModelPickerCopy(design: design).chipWarning($0) }
        // T3 Code's closed chip (`ComposerModelControl.tsx:13-121`,
        // `ComposerToolbar.tsx:27-138`): the provider's mark, the model's name in
        // the foreground weight 500, the reasoning level muted after it, and a
        // small chevron, in a 44 pt control with a 12 pt corner.
        let summary = held ? nil : PhoneModelPickerCatalog.chipSummary(
            PhoneModelPickerProjection.chipEffort(shown, offer: effectiveOffer))
        HStack(spacing: design.kit.space(.s2)) {
            if let warning { warningGlyph(warning) }
            Button {
                guard aiConsentAllowed else { return }
                if shown == nil, coldFailed {
                    Task { await read(force: true) }
                }
                presented = true
            } label: {
                HStack(spacing: design.kit.space(.s2)) {
                    if warning != nil {
                        EmptyView() // the glyph is `warningGlyph`, outside this button
                    } else if case let .work(face)? = shown {
                        AccountPlanMark(design: design, plan: face.plan, size: 16)
                    } else if case let .cloud(face)? = shown {
                        ProviderMark(design: design, art: ProviderMark.art(source: face.source,
                                                                            connectionLabel: face.connectionLabel),
                                     size: 16)
                    }
                    if held {
                        startupBar
                    } else if let shown {
                        Text(verbatim: shown.name)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(atum.color(.ink, scheme: scheme))
                            .lineLimit(1)
                            .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 0.6 : 0.85)
                            .layoutPriority(1)
                        // At accessibility sizes the name keeps the room: the level
                        // is not drawn there, and VoiceOver still reads it as the value.
                        if let summary, !dynamicTypeSize.isAccessibilitySize {
                            Text(verbatim: summary)
                                .font(.caption)
                                .foregroundStyle(atum.color(.muted, scheme: scheme))
                                .lineLimit(1)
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
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .accessibilityHidden(true)
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                // With a warning the glyph's own button holds the leading inset.
                .padding(.leading, warning == nil ? design.kit.space(.s2) : 0)
                .padding(.trailing, design.kit.space(.s2))
                .frame(minHeight: design.kit.phoneControlHeight(.regular))
                .contentShape(RoundedRectangle(cornerRadius: design.kit.radius(.lg) - 2, style: .continuous)) // design-lint: allow: T3 rounded-xl (12 pt)
            }
            .buttonStyle(.plain)
            .disabled(!aiConsentAllowed)
            .accessibilityLabel(warning.map { "\(label) · \($0)" } ?? label)
            // T3 reads the reasoning summary after the name (`ComposerModelControl.tsx:56-64`);
            // as the value, VoiceOver reads it in the same place.
            .accessibilityValue(summary ?? "")
            // The hold has no words of its own: the label is the picker's name
            // alone (desktop `aria-label={copy.modelPicker}`).
            .accessibilityIdentifier(AccessibilityID.composerModel)
        }
        #if DEBUG
        .onChange(of: held, initial: true) { _, now in
            UITestProbe.append("chip.startup \(now ? "held" : "released")", to: "model-chip.txt")
        }
        .onChange(of: label, initial: true) { _, now in
            UITestProbe.append("chip.label \(now)", to: "model-chip.txt")
        }
        #endif
        .task(id: workHoldKey) {
            workReadLanded = WorkStartupReads.shared.hasLanded(workHoldKey) || bootstrapEntry?.isSettled == true
            workGraceOver = false
            guard !workReadLanded, rememberedFace == nil else { return }
            try? await Task.sleep(for: WorkStartupHold.grace)
            if !Task.isCancelled { workGraceOver = true }
        }
        .atumSheet(isPresented: $presented) {
            NavigationStack {
                PhoneConversationModelPicker(
                    design: design, actions: actions, destinations: destinations,
                    initialSnapshot: effectiveOffer, initialDestination: effectiveDestination,
                    onSnapshot: { adopt(offer: $0) },
                    onDestination: { adopt(destination: $0) },
                    accountState: effectiveAccountState,
                    sharedWork: effectiveWork,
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
            // T3 Code presents its model sheet full height (`Stack.tsx:228-233`
            // `THREAD_SETTINGS_ROUTE` detent "full").
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
            .atumDesign(visual: atum)
        }
        .onChange(of: shown, initial: true) { _, next in
            if let next, aiConsentAllowed, destinations?.isCurrent() ?? actions?.isCurrent() ?? false {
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
        }
        .onChange(of: bootstrapEntry) { _, entry in
            guard let entry, aiConsentAllowed, destinations?.isCurrent() == true else { return }
            if let offer = entry.offer { adopt(offer: offer) }
            if let dest = entry.destination { adopt(destination: dest) }
            destinationReadState = entry.destinationState
            if entry.isSettled {
                landWorkRead()
                readsSettled = entry.destinationState != .failed
            }
            if entry.workSelection?.selection != nil { picked = nil }
        }
        .onChange(of: workHoldKey) { _, _ in
            releaseRetryInterest()
            readLifetime.retire()
            snapshot = nil
            destination = nil
            destinationReadState = .unavailable
            picked = nil
            readsSettled = false
            work = nil
            if isVisible { Task { await read() } }
        }
        .onChange(of: isVisible) { _, visible in
            if !visible {
                releaseRetryInterest()
            }
        }
        .task { if isVisible { await read() } }
        .onModelPickerRefresh(isVisible: isVisible && !presented) { await read() }
        .onChange(of: aiConsentAllowed, initial: true) { _, allowed in
            if !allowed {
                presented = false
                readLifetime.retire()
                releaseRetryInterest()
                if destinations?.bootstrapStore == nil {
                    work?.retire()
                }
                work = nil
            }
        }
        .onDisappear {
            readLifetime.retire()
            releaseRetryInterest()
        }
    }

    /// Desktop `chipWarning` (`model-picker.tsx` :2842-2872): the danger
    /// glyph on the chip, its words in a hover tip. The phone has no hover:
    /// tapping the glyph shows the same words in a popover, as the fallback
    /// line under an answer does (`SubscriptionFallbackLine`); the rest of the
    /// chip still opens the picker. VoiceOver already hears the words in the
    /// chip's label, so the glyph is not a second element.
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

        if let store = destinations?.bootstrapStore, let principal = destinations?.agentPrincipal,
           let destinations {
            guard destinations.isCurrent() else { return }
            ensureRetryInterest(store: store, principal: principal)
            if let cached = store.entry(for: principal) {
                if let cachedOffer = cached.offer { adopt(offer: cachedOffer) }
                if let cachedDest = cached.destination { adopt(destination: cachedDest) }
                destinationReadState = cached.destinationState
                work = store.sharedWorkSelection(for: principal)
                if cached.isSettled {
                    landWorkRead()
                    readsSettled = destinationReadState != .failed
                }
            }
            let entry = await store.bootstrap(for: principal, force: force)
            guard aiConsentAllowed, destinations.isCurrent(),
                  readLifetime.isCurrentLoad(token), !Task.isCancelled else {
                if !aiConsentAllowed { work = nil }
                return
            }
            if let offer = entry.offer { adopt(offer: offer) }
            if let dest = entry.destination { adopt(destination: dest) }
            destinationReadState = entry.destinationState
            work = store.sharedWorkSelection(for: principal)
            landWorkRead()
            if effectiveWork?.value?.readySnapshot?.selection != nil { picked = nil }
            readsSettled = destinationReadState != .failed
            return
        }

        // Scripted/non-store path: run all 4 independent domains CONCURRENTLY
        // via `@MainActor` helpers returning `Sendable` results (Swift 6 safe).
        readsSettled = false
        if destinations != nil { destinationReadState = .loading }
        if work?.value == nil { work = destinations?.makeWorkSelection?() }
        let localWork = work
        let localReadAccount = destinations?.subscriptions?.read
        async let offerResult = readOfferDirect()
        async let destinationResult = readDestinationDirect()
        async let workLoad: Void = readWorkDirect(localWork)
        async let accountLoad: Void = readAccountDirect(localReadAccount)
        let (offer, dest, _, _) = await (offerResult, destinationResult, workLoad, accountLoad)
        let scopeStillCurrent = destinations?.isCurrent() ?? actions?.isCurrent() ?? true
        guard aiConsentAllowed, scopeStillCurrent, readLifetime.isCurrentLoad(token), !Task.isCancelled else {
            if !aiConsentAllowed {
                work?.retire()
                work = nil
            }
            return
        }
        if case let .value(value)? = offer { adopt(offer: value) }
        if let dest {
            if case let .value(value) = dest { adopt(destination: value) }
            destinationReadState = dest.state
        }
        landWorkRead()
        guard !presented else { return }
        if work?.value?.readySnapshot?.selection != nil { picked = nil }
        readsSettled = destinationReadState != .failed
    }

    @MainActor private func readOfferDirect() async -> AssistantModelLoadResult? {
        await actions?.read()
    }

    @MainActor private func readDestinationDirect() async -> AssistantModelDestinationLoadResult? {
        await destinations?.read()
    }

    @MainActor private func readWorkDirect(_ target: PhoneModelPickerWorkSelection?) async {
        await target?.reload()
    }

    @MainActor private func readAccountDirect(_ reads: PhoneSubscriptionAccountReads?) async {
        if let reads { await accountState.reload(reads) }
    }

    private var answeringWork: WorkModelSelection? {
        guard aiConsentAllowed else { return nil }
        return PhoneModelPickerProjection.answeringWork(effectiveWork?.value)
    }

    private var workFace: PhoneModelPickerProjection.WorkFace? {
        PhoneModelPickerProjection.workFace(answeringWork, reported: effectiveAccountState.value?.workPlanHandoffs ?? [],
                                            state: effectiveWork?.value)
    }

    private func adopt(offer: ManagedModelSnapshot) {
        guard offer.revision >= snapshot?.revision ?? .min else { return }
        ModelNameMemory.remember(offer, for: modelFaceKey)
        snapshot = offer
        picked = PhoneModelPickerProjection.reconciled(picked, destination: destination, offer: offer)
    }

    /// The destination is the authority for the cloud's saved choice: a newer
    /// one that saves something else ends the pick's hold on the chip.
    private func adopt(destination value: ManagedModelDestinationSnapshot) {
        guard value.revision >= destination?.revision ?? .min else { return }
        destination = value
        destinationReadState = .ready
        picked = PhoneModelPickerProjection.reconciled(picked, destination: value, offer: snapshot)
    }

    private func adopt(workSelection saved: WorkModelSelectionSnapshot) {
        guard aiConsentAllowed else { return }
        if work?.value == nil {
            if let store = destinations?.bootstrapStore, let principal = destinations?.agentPrincipal {
                work = store.sharedWorkSelection(for: principal)
            } else {
                work = destinations?.makeWorkSelection?()
            }
        }
        effectiveWork?.recordConfirmedSelection(saved)
        landWorkRead()
        if effectiveWork?.value?.readySnapshot?.selection != nil { picked = nil }
    }

    // MARK: Work startup hold (desktop #190, bounded to 4 s / 0 s with durable cache)

    /// This assistant's scope (account and agent), as `ModelNameMemory` keys it.
    private var workHoldKey: String? {
        modelFaceKey.map { $0.accountID + "\u{0}" + $0.principal }
    }

    private func landWorkRead() {
        WorkStartupReads.shared.markLanded(workHoldKey)
        workReadLanded = true
    }

    private func holdsChip(hasCachedFace: Bool) -> Bool {
        WorkStartupHold.holdsChip(expectsWork: destinations?.makeWorkSelection != nil,
                                  picked: picked != nil, firstReadLanded: workReadLanded,
                                  graceOver: workGraceOver, hasCachedFace: hasCachedFace)
    }

    /// Desktop's `data-matrix-model-loading` bar: 64 × 10 pt, the Kit's
    /// small radius, the chip's ink at 20 %, pulsing; still under Reduce Motion.
    private var startupBar: some View {
        RoundedRectangle(cornerRadius: design.kit.radius(.sm), style: .continuous)
            .fill(atum.color(.soft, scheme: scheme).opacity(0.2))
            .frame(width: 64, height: 10)
            .phaseAnimator(reduceMotion ? [1.0] : [1.0, 0.5]) { bar, opacity in
                bar.opacity(opacity)
            } animation: { _ in
                // Desktop Tailwind `animate-pulse`: a 2 s loop, half each way.
                .timingCurve(0.4, 0, 0.6, 1, duration: 1) // design-lint: allow: a loop, no Motion token loops
            }
            .accessibilityHidden(true)
    }

    private static var cloud: ManagedModelDestinationID { try! ManagedModelDestinationID("cloud") }
    private var modelFaceKey: ModelNameMemory.Scope? { destinations?.faceKey ?? actions?.faceKey }

    /// The chip's name and mark facts (`PhoneModelPickerProjection.chip`):
    /// a pick still current, else the saved choice's, never a raw id.
    private var face: PhoneModelPickerProjection.ChipFace? {
        PhoneModelPickerProjection.chip(pick: picked, destination: effectiveDestination,
                                        offer: effectiveOffer, account: effectiveAccountState.value,
                                        names: ModelNameMemory.names(for: modelFaceKey))
    }

    /// The face drawn now (`PhoneModelPickerProjection.shownChip`): never a
    /// guess while the reads are in flight. Its mark is the one the picker
    /// row draws, its connection label included.
    private var shown: PhoneModelPickerProjection.ChipShown? {
        let cloudConfirmed = PhoneModelPickerProjection.cloudFaceConfirmedForDisplay(
            work: effectiveWork?.value, expectsWork: destinations?.makeWorkSelection != nil
        )
        return PhoneModelPickerProjection.shownChip(
            settled: effectiveReadsSettled && cloudConfirmed, picked: picked != nil && cloudConfirmed,
            work: workFace, cloud: face,
            remembered: rememberedFace,
            destinationIsRemembered: effectiveDestination != nil && effectiveDestinationReadState == .unavailable)
    }

    private func ensureRetryInterest(store: LiveModelBootstrapStore, principal: NativeID) {
        if retryInterestPrincipal == principal, retryInterestToken != nil { return }
        releaseRetryInterest()
        retryInterestToken = store.acquireRetryInterest(for: principal)
        retryInterestPrincipal = principal
    }

    private func releaseRetryInterest() {
        if let token = retryInterestToken, let principal = retryInterestPrincipal {
            destinations?.bootstrapStore?.releaseRetryInterest(token, for: principal)
        }
        retryInterestToken = nil
        retryInterestPrincipal = nil
    }

    /// Desktop `relayChip` `greyed`: the answering Work plan's settled read
    /// greys it (`chipWorkRelayGreyed`), never flashing a warning glyph over a
    /// valid cached/active model during transient eligibility refresh blips.
    private func chipGreyed(_ shown: PhoneModelPickerProjection.ChipShown?,
                            hasCachedModel: Bool)
        -> PhoneModelPickerProjection.WorkRelayGreyed? {
        guard case let .work(face)? = shown else { return nil }
        return PhoneModelPickerProjection.chipWorkRelayGreyed(
            face.plan, state: effectiveWork?.value, hasCachedModel: hasCachedModel
        )
    }
}

/// The reply chip (B21) or the edit chip (B20, people chats) inside the
/// pill, with a 2 pt rule like the quote it will become. It reads the rows
/// only while a target is set, so the composer does not follow the
/// transcript otherwise.
private struct ComposerChipRow: View {
    let store: any ConversationStore
    let design: LiveDesign
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if store.editTarget != nil {
            let chip = ComposerRules.editChip(editTarget: store.editTarget, rows: store.snapshot.rows)
            row(title: ChatCopy.text(design, ChatCopy.Key.editing), preview: chip?.preview ?? .none,
                cancelLabel: ChatCopy.Key.cancelEdit, id: "composer.edit") { store.cancelEdit() }
        } else if store.replyTarget != nil {
            let chip = ComposerRules.replyChip(replyTarget: store.replyTarget, rows: store.snapshot.rows,
                                               kind: store.kind, roomTitle: store.title)
            row(title: title(chip?.who ?? .unnamed), preview: chip?.preview ?? .none,
                cancelLabel: ChatCopy.Key.cancelReply, id: "composer.reply") { store.cancelReply() }
        }
    }

    private func title(_ who: ComposerChip.Who) -> String {
        switch who {
        case .me: ChatCopy.text(design, ChatCopy.Key.replyingTo, [.text(ChatCopy.text(design, ChatCopy.Key.you))])
        case let .named(name): ChatCopy.text(design, ChatCopy.Key.replyingTo, [.text(name)])
        case .unnamed: ChatCopy.text(design, ChatCopy.Key.reply)
        }
    }

    private func row(title: String, preview: ComposerChip.Preview, cancelLabel: ChatCopy.Key, id: String,
                     cancel: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Rectangle()
                .fill(design.color("ink", scheme: scheme))
                .frame(width: 2)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                if let line = previewText(preview) {
                    Text(verbatim: line)
                        .font(.footnote)
                        .foregroundStyle(design.color("soft", scheme: scheme))
                        .lineLimit(1)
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
        case .photo: ChatCopy.text(design, ChatCopy.Key.photo)
        case let .file(name): name
        case .none: nil
        }
    }
}

// MARK: - Haptics (B26)

/// The chat screen's haptic triggers (B26): a light impact on send, one
/// warning on a failed send, a selection tick on a reaction toggle; nothing
/// for messages that arrive while I am in the chat. The context menu keeps
/// the system's own haptic. One per chat screen: the composer applies the
/// feedback; rows and the menu tick reactions through `actions(of:)`.
@MainActor
@Observable
final class ChatHaptics {
    private(set) var sends = 0
    private(set) var failures = 0
    private(set) var reactions = 0
    private(set) var stops = 0

    /// The store the cached actions wrap, held weakly and compared by
    /// identity: a freed store's address can be reused by a new one, so an
    /// `ObjectIdentifier` alone could hand the new store the old actions,
    /// whose weak captures are nil (reply, delete, retry and react would do
    /// nothing).
    @ObservationIgnored private weak var tickingStore: AnyObject?
    @ObservationIgnored private var tickingActions: ChatActions?

    func sent() { sends &+= 1 }
    func failed() { failures &+= 1 }
    func reactionToggled() { reactions &+= 1 }
    func stopped() { stops &+= 1 }

    /// The store's row actions with the reaction tick, built once per store
    /// so rows always get the same value (a fresh `ChatActions` on every
    /// screen render would look like a new environment value to every row).
    func actions(of store: any ConversationStore) -> ChatActions {
        if let tickingActions, let tickingStore, tickingStore === store { return tickingActions }
        let actions = store.actions.tickingReactions(self)
        tickingStore = store
        tickingActions = actions
        return actions
    }
}

extension View {
    /// B26's three feedbacks, driven by `haptics`.
    func chatHaptics(_ haptics: ChatHaptics) -> some View {
        sensoryFeedback(.impact(weight: .light), trigger: haptics.sends)
            .sensoryFeedback(.warning, trigger: haptics.failures)
            .sensoryFeedback(.selection, trigger: haptics.reactions)
            .sensoryFeedback(.impact(weight: .light), trigger: haptics.stops)
    }
}

extension ChatActions {
    /// The same actions, with a selection tick on every reaction toggle, from
    /// the menu's palette or a reaction chip (B22, B26).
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

/// What a host that can reach the platform's stop route does with one stop
/// request: `POST /api/matrix/v1/cloud/stop` (`CloudTurnStop`) for the room's
/// agent, mapped to `AssistantTurnStopResult`. Anything short of a confirmed
/// reply is `.failed`.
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

/// B25: plain multi-line text. Return inserts a newline (no
/// `submitLabel`, no `onSubmit`); only the circle sends.
///
/// The only view that reads `store.draft`, so a keystroke re-renders this
/// field and nothing around it (the pill reads the store's `draftHasText`,
/// `draftIsEmpty` and `mentionQuery`). Focus stays the composer's: reply,
/// edit, a starter chip and the widget move it through `focused`.
private struct ComposerField: View {
    let store: LiveConversationStore
    let prompt: String
    let focused: FocusState<Bool>.Binding
    let acceptsPastedMedia: Bool
    /// REQ-BOT-API-PHOTOS-ONLY-01: what a paste may stage in this room.
    let pasteScope: MediaAttachmentIntakeScope

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        TextField(prompt, text: Binding(get: { store.draft }, set: { store.draft = $0 }), axis: .vertical)
            .lineLimit(1...ComposerRules.maximumLines)
            .font(.body)
            .focused(focused)
            .padding(.vertical, 7)
            .accessibilityIdentifier(AccessibilityID.composerField)
            // Slice 2: Paste (edit menu or Command-V) of a photo or file
            // stages it in the tray; text keeps pasting into the draft.
            .background {
                ComposerMediaPasteBridge(accepts: acceptsPastedMedia, scope: pasteScope) { providers in
                    store.mediaComposer.importItemProviders(providers, acceptsMedia: acceptsPastedMedia,
                                                            scope: pasteScope)
                }
            }
            // A vertical field keeps the height of the largest text size it
            // has shown: after Dynamic Type goes back down, the pill stayed
            // two lines tall (G-scroll check 6 screenshots, and the layout
            // moved under the accessibility audit). A new field per size;
            // the draft lives in the store, so nothing is lost.
            .id(dynamicTypeSize)
    }
}

/// Watches the rows for a send of mine that fails while the chat is open
/// (`SendFailureWatch`), invisibly, so the pill itself never re-renders on
/// a new snapshot. Keyed on the store's snapshot counter, so no pass
/// compares the rows.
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


/// The `@` member picker: a short list above the pill while the end of the
/// draft is an `@word`. A pick replaces that word with the person's name and
/// the send carries `m.mentions.user_ids` for it (see `MentionRules`). The list
/// shows only names and handles, so it adds no copy.
struct ComposerMentionPicker: View {
    let store: LiveConversationStore
    let design: LiveDesign

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let suggestions = store.mentionSuggestions
        // Chat parity S14: the room row only with notify power (rechecked on
        // the pick and again at send), after the people, as desktop orders it.
        let offersRoom = store.offersRoomMention
        if !suggestions.isEmpty || offersRoom {
            VStack(spacing: 0) {
                ForEach(suggestions) { candidate in
                    Button { store.pickMention(candidate) } label: {
                        HStack(spacing: 10) {
                            Image(design.symbol("UserCircle"))
                                .font(.title3)
                                .foregroundStyle(design.color("muted", scheme: scheme))
                                .accessibilityHidden(true)
                            Text(verbatim: candidate.name)
                                .font(.body)
                                .foregroundStyle(design.color("ink", scheme: scheme))
                                .lineLimit(1)
                            if let handle = candidate.handle {
                                Text(verbatim: "@" + handle)
                                    .font(.footnote)
                                    .foregroundStyle(design.color("soft", scheme: scheme))
                                    .lineLimit(1)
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

/// The live Send on a look accent: the accent fill, and pressed the fill the
/// accent policy moved away from the ink, at full strength, so the glyph
/// keeps its contrast while pressed (review r1). Without an accent, the plain
/// style as before (`.plain` is a primitive style, so it is chosen at the
/// call site rather than forwarded from `makeBody`).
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
        if let accent {
            buttonStyle(LookSendButtonStyle(accent: accent, circle: circle, target: target))
        } else {
            buttonStyle(.plain)
        }
    }
}

/// The disabled Stop's "Stop target unavailable" (desktop `title`), when it applies.
private struct StopTargetUnavailableHint: ViewModifier {
    let text: String?

    // Unconditional, so the control keeps its identity (and its swap
    // transition) when the hint comes or goes; an empty hint says nothing.
    func body(content: Content) -> some View {
        content
            .help(Text(verbatim: text ?? ""))
            .accessibilityHint(Text(verbatim: text ?? ""))
    }
}
