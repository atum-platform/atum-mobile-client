import AtumChat
import SwiftUI

/// The full-screen voice capture screen (`REQ-W5A-ACTION-BUTTON-FULLSCREEN-01` /
/// `REQ-W5A-NAV-HERO-FABLE-UX-01`). One screen serves the Action Button, nav
/// hero, Control Center / Lock Screen control, and Siri shortcut.
///
/// Drawn as the owner-approved mobile redesign's recorder
/// (`REQ-VOICE-CAPTURE-MOCKUP-UX-01`, design review `recorder(o)`): a top band
/// with "× Discard" and "Goes to <Agent> ▾", a stage centred on the 120 pt
/// obsidian Atum Eclipse medallion inside two audio-reactive rings, a light
/// 52 pt tabular timer with one instruction line, and a full-width
/// "■ Stop and send" pill in the thumb zone. Finished outcomes are an 88 pt
/// tinted status circle, a heading, one muted line and pill actions.
///
/// Layout and interaction boundaries:
/// - Opaque ground background (no underlying screen bleed-through).
/// - Top header band owns Discard (top-leading, glass) and the cloud assistant
///   destination chip (top-trailing, glass Menu when multiple assistants exist,
///   quiet capsule when one exists), and is completely inert so a near-miss
///   never triggers stop-and-send.
/// - Everything below the top header band is a tap-anywhere stop-and-send
///   surface, paired with a real Stop pill button in the thumb zone for Switch
///   Control, Voice Control, keyboard, and VoiceOver.
/// - Discard cancels immediately under 10 s and asks confirmation bound to the
///   exact `captureID` from 10 s onwards; the stage dims behind the question.
struct VoiceCaptureOverlay: View {
    /// What the overlay draws, from the controller's state.
    enum Phase: Equatable, Sendable {
        case starting(captureID: UUID)
        case recording(captureID: UUID, startedAt: Date)
        case saving(captureID: UUID)
        case finished(CaptureActivityState.Phase, hasLocalCopy: Bool = false)

        /// The controller's state as an overlay phase; nil only when idle.
        @MainActor init?(_ state: CaptureController.State, hasLocalCopy: Bool = false) {
            switch state {
            case .idle: return nil
            case let .starting(capture): self = .starting(captureID: capture.id)
            case let .recording(capture): self = .recording(captureID: capture.id, startedAt: capture.startedAt)
            case let .saving(capture): self = .saving(captureID: capture.id)
            case let .completed(_, phase): self = .finished(phase, hasLocalCopy: hasLocalCopy)
            }
        }

        var activeCaptureID: UUID? {
            switch self {
            case let .starting(id), let .recording(id, _): id
            case .saving, .finished: nil
            }
        }

        var autoDismisses: Bool {
            switch self {
            case let .finished(result, _):
                switch result {
                case .tooShort: true
                case .sent, .savedOnPhone, .sending, .needsAction, .micBusy, .failed, .recording, .saving: false
                }
            default:
                false
            }
        }
    }

    /// Auto-dismiss hold for non-error finished outcomes (sent / saved / too short).
    static let finishedHold: Duration = .milliseconds(1500)
    /// The timer and caption switch to warning state here (29:30).
    static let warningSeconds: TimeInterval = maximumSeconds - 30
    /// Discard confirms from this many seconds of audio onwards.
    static let discardConfirmSeconds: TimeInterval = 10
    static let maximumSeconds = TimeInterval(VoiceCaptureFormat.maximumMilliseconds) / 1000

    let design: LiveDesign
    let phase: Phase
    /// Live normalized microphone level in `0...1` while recording.
    var audioLevel: Double = 0
    /// Active cloud assistant destinations available for direct Hermes-native delivery.
    var destinations: [CaptureDestination] = []
    /// Currently selected cloud assistant destination (defaults to `destinations.first`).
    var selectedDestination: CaptureDestination? = nil
    /// Updates the live capture destination without interrupting recording.
    var onSelectDestination: ((String) -> Void)? = nil
    /// Whether to show the secondary Action button cue below the Stop pill.
    var showsActionButtonHint = true
    /// Clock used to evaluate the 10-second Discard confirmation boundary.
    var now: () -> Date = Date.init
    /// Stops and sends the given capture (routed through the 600 ms user-stop guard).
    let stop: (UUID) -> Void
    /// Discards the given capture without saving or sending.
    var cancel: ((UUID) -> Void)? = nil
    /// Called once an auto-dismissing finished phase completes or the user dismisses.
    var onFinished: () -> Void = {}
    /// Retries recording from an actionable failure state (`.failed` / `.micBusy`).
    var onRetry: (() -> Void)? = nil
    /// Opens Settings › Voice capture when a failed or held capture still has a local copy.
    var onOpenVoiceCaptureSettings: (() -> Void)? = nil
    /// Opens the assistant's chat after a send ("Open <Agent> chat"). When nil,
    /// a sent capture keeps the Voice capture route.
    var onOpenChat: ((CaptureDestination) -> Void)? = nil

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The recorder timer: the mockup's light 52 pt, following Dynamic Type up to 1.3×.
    @ScaledMetric(relativeTo: .largeTitle) private var timerSize: CGFloat = 52
    @ScaledMetric(relativeTo: .largeTitle) private var finishBadgeSide: CGFloat = 88
    /// The recorder's centrepiece: the mockup's `medallion(120)`.
    @ScaledMetric(relativeTo: .largeTitle) private var medallionSide: CGFloat = 120
    @State private var pendingDiscardCaptureID: UUID?
    @State private var announcedWarningCaptureID: UUID?

    private var kit: AtumKit { design.kit }
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var copy: CaptureCopy { CaptureCopy(design: design) }
    private var canDiscard: Bool { cancel != nil && phase.activeCaptureID != nil }
    private var activeDestination: CaptureDestination? {
        selectedDestination ?? destinations.first
    }
    /// The medallion never grows past 1.2× (144 pt), and stays compact at accessibility sizes.
    private var medallion: CGFloat {
        dynamicTypeSize.isAccessibilitySize ? min(medallionSide, 96) : min(medallionSide, 144)
    }
    private var isConfirmingDiscard: Bool { pendingDiscardCaptureID != nil }

    var body: some View {
        VStack(spacing: 0) {
            topHeaderBand
            stopRegion
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(atum.color(.ground, scheme: scheme).ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("capture.overlay")
        .accessibilityAction(.magicTap) { stopIfRecording() }
        .accessibilityAction(.escape) { requestDiscard() }
        .alert(
            copy.overlayDiscardTitle,
            isPresented: Binding(
                get: { pendingDiscardCaptureID != nil },
                set: { if !$0 { pendingDiscardCaptureID = nil } }
            )
        ) {
            Button(copy.overlayDiscardConfirm, role: .destructive) {
                let targetID = pendingDiscardCaptureID
                pendingDiscardCaptureID = nil
                if let targetID { cancel?(targetID) }
            }
            .accessibilityIdentifier("capture.overlay.discard.confirm")
            Button(copy.overlayDiscardKeep, role: .cancel) {
                pendingDiscardCaptureID = nil
            }
            .accessibilityIdentifier("capture.overlay.discard.keep")
        }
        .task(id: phase) {
            guard phase.autoDismisses else { return }
            try? await Task.sleep(for: Self.finishedHold)
            guard !Task.isCancelled else { return }
            onFinished()
        }
        .onChange(of: phase) { previous, current in
            if let pending = pendingDiscardCaptureID, current.activeCaptureID != pending {
                pendingDiscardCaptureID = nil
            }
            if case let .recording(id, _) = current, announcedWarningCaptureID != id {
                announcedWarningCaptureID = nil
            }
            announceTransition(from: previous, to: current)
        }
    }

    // MARK: Top band

    /// Inert header band strictly above the tap-anywhere stop region.
    /// Tapping anywhere here never triggers stop-and-send.
    private var topHeaderBand: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: kit.space(.s2)))
            : AnyLayout(HStackLayout(spacing: kit.space(.s3)))
        return layout {
            if canDiscard {
                Button {
                    requestDiscard()
                } label: {
                    Label {
                        Text(copy.overlayDiscard)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    } icon: {
                        Image(atum.symbol(.close))
                            .font(kit.font(.callout))
                            .accessibilityHidden(true)
                    }
                    .labelStyle(.titleAndIcon)
                }
                .buttonStyle(AtumKitButtonStyle(kind: .glass, height: .regular))
                .accessibilityLabel(copy.overlayDiscard)
                .accessibilityIdentifier("capture.overlay.discard")
                .accessibilitySortPriority(2)
            }
            if !dynamicTypeSize.isAccessibilitySize {
                Spacer(minLength: kit.space(.s2))
            }
            if phase.activeCaptureID != nil, let current = activeDestination {
                destinationChip(current)
            }
        }
        .frame(minHeight: kit.phoneControlHeight(.regular))
        .padding(.horizontal, kit.space(.s4))
        .padding(.top, kit.space(.s2))
        .padding(.bottom, kit.space(.s3))
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture {}
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("capture.overlay.topBand")
    }

    @ViewBuilder
    private func destinationChip(_ current: CaptureDestination) -> some View {
        let labelText = copy.overlayDestinationGoesTo(current.name)
        if destinations.count > 1, let onSelectDestination {
            Menu {
                ForEach(destinations) { destination in
                    Button {
                        onSelectDestination(destination.assistantUserID)
                    } label: {
                        if destination.assistantUserID == current.assistantUserID {
                            Label(destination.name, image: atum.symbol(.check))
                        } else {
                            Text(destination.name)
                        }
                    }
                    .accessibilityIdentifier("capture.overlay.destination.option.\(destination.assistantUserID)")
                }
            } label: {
                HStack(spacing: kit.space(.s1)) {
                    Text(labelText)
                        .font(kit.font(.callout))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                        .minimumScaleFactor(0.85)
                    Image(atum.symbol(.chevronDown))
                        .font(kit.font(.caption))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(kit.color(.ink, scheme: scheme))
                .padding(.horizontal, kit.space(.s4))
                .frame(minHeight: kit.phoneControlHeight(.regular))
                .background { destinationChipBackground(interactive: true) }
                .contentShape(Capsule())
            }
            .accessibilityLabel(labelText)
            .accessibilityIdentifier("capture.overlay.destination")
            .accessibilitySortPriority(2)
        } else {
            Text(labelText)
                .font(kit.font(.callout))
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                .minimumScaleFactor(0.85)
                .padding(.horizontal, kit.space(.s4))
                .frame(minHeight: kit.phoneControlHeight(.regular))
                .background { destinationChipBackground(interactive: false) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(labelText)
                .accessibilityIdentifier("capture.overlay.destination")
                .accessibilitySortPriority(1)
        }
    }

    @ViewBuilder
    private func destinationChipBackground(interactive: Bool) -> some View {
        if interactive {
            if opaque {
                Capsule().fill(kit.color(.raised, scheme: scheme))
            } else {
                Capsule().fill(.clear).glassEffect(.regular.interactive(), in: Capsule())
            }
        } else {
            Capsule().fill(kit.color(.fillQuiet, scheme: scheme))
        }
    }

    // MARK: Stage

    private var stopRegion: some View {
        ZStack {
            if case .recording = phase {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { stopIfRecording() }
                    .accessibilityHidden(true)
            } else if phase.autoDismisses {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { onFinished() }
                    .accessibilityHidden(true)
            }
            canvas
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var canvas: some View {
        switch phase {
        case let .recording(captureID, startedAt):
            TimelineView(.periodic(from: startedAt, by: 1)) { context in
                let elapsed = max(0, context.date.timeIntervalSince(startedAt))
                recordingView(captureID: captureID, elapsed: elapsed)
            }
        case .starting:
            startingView
        case .saving:
            savingView
        case let .finished(result, hasLocalCopy):
            finishedView(result: result, hasLocalCopy: hasLocalCopy)
        }
    }

    private func recordingView(captureID: UUID, elapsed: TimeInterval) -> some View {
        let shown = min(elapsed, Self.maximumSeconds)
        let warns = shown >= Self.warningSeconds
        return ViewThatFits(in: .vertical) {
            recordingBody(shown: shown, warns: warns, showOrb: true, fillsHeight: true)
            recordingBody(shown: shown, warns: warns, showOrb: false, fillsHeight: true)
            ScrollView(.vertical, showsIndicators: false) {
                recordingBody(shown: shown, warns: warns, showOrb: false, fillsHeight: false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: warns) { wasWarning, isWarning in
            guard !wasWarning, isWarning, announcedWarningCaptureID != captureID else { return }
            announcedWarningCaptureID = captureID
            AccessibilityNotification.Announcement(copy.overlayAnnouncementThirtySeconds).post()
        }
    }

    /// The mockup's `.stage` (medallion in its rings, timer, one instruction
    /// line, 18 pt apart) over its `.foot` (Stop and send, Action Button cue).
    private func recordingBody(shown: TimeInterval, warns: Bool, showOrb: Bool,
                               fillsHeight: Bool) -> some View {
        VStack(spacing: kit.space(.s5)) {
            if fillsHeight { Spacer(minLength: kit.space(.s2)) }
            VStack(spacing: dynamicTypeSize.isAccessibilitySize ? kit.space(.s3) : kit.space(.s5)) {
                if showOrb {
                    ZStack {
                        VoiceCaptureLevelRings(design: design, audioLevel: audioLevel,
                                               side: medallion, reduceMotion: reduceMotion)
                        VoiceCaptureMedallion(design: design, side: medallion)
                    }
                    .padding(medallion * 0.28)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                VStack(spacing: kit.space(.s3)) {
                    timer(shown: shown, warns: warns)
                    instruction(warns: warns)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .opacity(isConfirmingDiscard ? 0.4 : 1)
            .motion(.quick, value: isConfirmingDiscard)
            if fillsHeight { Spacer(minLength: kit.space(.s3)) }
            stopControls
        }
        .padding(.horizontal, kit.space(.s5))
        .padding(.bottom, kit.space(.s5))
        .frame(maxWidth: .infinity)
    }

    private func instruction(warns: Bool) -> some View {
        Group {
            if warns {
                Text(copy.overlayInstructionWarning30)
                    .fontWeight(.semibold)
                    .foregroundStyle(kit.color(.warn, scheme: scheme))
            } else {
                Text(copy.overlayInstructionTapAnywhere)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
            }
        }
        .font(kit.font(.callout))
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 280)
        .accessibilityIdentifier("capture.overlay.caption")
    }

    /// The mockup's starting state: the medallion alone and "Starting…".
    private var startingView: some View {
        ViewThatFits(in: .vertical) {
            startingBody(showOrb: true)
            ScrollView(.vertical, showsIndicators: false) {
                startingBody(showOrb: false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func startingBody(showOrb: Bool) -> some View {
        VStack(spacing: kit.space(.s5)) {
            Spacer(minLength: kit.space(.s2))
            if showOrb {
                VoiceCaptureMedallion(design: design, side: medallion)
                    .padding(medallion * 0.28)
                    .accessibilityHidden(true)
            }
            caption(copy.overlayStarting, font: kit.font(.callout))
                .accessibilityIdentifier("capture.overlay.status")
            Spacer(minLength: kit.space(.s3))
        }
        .padding(.horizontal, kit.space(.s5))
        .padding(.bottom, kit.space(.s5))
        .frame(maxWidth: .infinity)
    }

    /// The mockup's saving state: a quiet status circle with a spinner.
    private var savingView: some View {
        VStack(spacing: kit.space(.s4)) {
            Spacer(minLength: kit.space(.s4))
            statusCircle(fill: .fillQuiet) {
                ProgressView()
                    .controlSize(.large)
                    .tint(kit.color(.ink2, scheme: scheme))
            }
            .accessibilityHidden(true)
            caption(copy.saving, font: .title3.weight(.semibold))
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .accessibilityIdentifier("capture.overlay.status")
            Spacer(minLength: kit.space(.s4))
        }
        .padding(.horizontal, kit.space(.s5))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func finishedView(result: CaptureActivityState.Phase, hasLocalCopy: Bool) -> some View {
        ViewThatFits(in: .vertical) {
            finishedBody(result: result, hasLocalCopy: hasLocalCopy, fillsHeight: true)
            ScrollView(.vertical, showsIndicators: false) {
                finishedBody(result: result, hasLocalCopy: hasLocalCopy, fillsHeight: false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // V2b: Stop releases straight into `.sending`, which settles in place
        // to `.sent` or `.needsAction`; the badge, words and pill ease across
        // instead of snapping the re-centred stack.
        .motion(.quick, value: result)
    }

    private func finishedBody(result: CaptureActivityState.Phase, hasLocalCopy: Bool, fillsHeight: Bool) -> some View {
        let summaryLabel = [finishedTitle(result, hasLocalCopy: hasLocalCopy),
                            finishedDetail(result, hasLocalCopy: hasLocalCopy)]
            .compactMap { $0 }
            .joined(separator: ", ")
        return VStack(spacing: kit.space(.s4)) {
            if fillsHeight { Spacer(minLength: kit.space(.s4)) }
            finishedBadge(for: result)
                .accessibilityHidden(true)
            VStack(spacing: kit.space(.s2)) {
                caption(finishedTitle(result, hasLocalCopy: hasLocalCopy), font: .title3.weight(.semibold))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                if let detail = finishedDetail(result, hasLocalCopy: hasLocalCopy) {
                    caption(detail, font: kit.font(.callout))
                        .frame(maxWidth: 280)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(summaryLabel)
            .accessibilityIdentifier("capture.overlay.status")
            if fillsHeight { Spacer(minLength: kit.space(.s4)) }
            if !phase.autoDismisses {
                finishedActions(result: result, hasLocalCopy: hasLocalCopy)
            }
        }
        .padding(.horizontal, kit.space(.s5))
        .padding(.bottom, kit.space(.s5))
        .frame(maxWidth: .infinity)
    }

    /// The mockup's `.foot` pills for a finished capture.
    private func finishedActions(result: CaptureActivityState.Phase, hasLocalCopy: Bool) -> some View {
        VStack(spacing: kit.space(.s2)) {
            if result == .sent, let onOpenChat, let destination = activeDestination, !destination.name.isEmpty {
                Button {
                    onOpenChat(destination)
                } label: {
                    Text(copy.hermesOpenChat(destination.name))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(AtumKitButtonStyle(kind: .secondary, height: .primary))
                .accessibilityIdentifier("capture.overlay.openChat")
            } else if (result == .failed && hasLocalCopy) || [.sent, .savedOnPhone, .sending, .needsAction].contains(result),
                      let onOpenVoiceCaptureSettings {
                Button {
                    onOpenVoiceCaptureSettings()
                } label: {
                    Text(copy.overlayFailedOpenVoiceCapture)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(AtumKitButtonStyle(kind: .primary, height: .primary))
                .accessibilityIdentifier("capture.overlay.openVoiceCapture")
            } else if [.micBusy, .failed].contains(result), let onRetry {
                Button {
                    onRetry()
                } label: {
                    Text(copy.overlayTryAgain)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(AtumKitButtonStyle(kind: .primary, height: .primary))
                .accessibilityIdentifier("capture.overlay.retry")
                // Earlier recordings stay one tap away when this one never started.
                if let onOpenVoiceCaptureSettings {
                    Button {
                        onOpenVoiceCaptureSettings()
                    } label: {
                        Text(copy.recordingsOpen)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(AtumKitButtonStyle(kind: .secondary, height: .primary))
                    .accessibilityIdentifier("capture.overlay.openRecordings")
                }
            }

            Button {
                onFinished()
            } label: {
                Text(copy.dismiss)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(AtumKitButtonStyle(kind: .plain, height: .regular))
            .accessibilityIdentifier("capture.overlay.dismiss")
        }
    }

    /// The mockup's `<button class="bp lg">■ Stop and send</button>` and its quiet cue.
    private var stopControls: some View {
        VStack(spacing: kit.space(.s2)) {
            Button {
                stopIfRecording()
            } label: {
                HStack(spacing: kit.space(.s2)) {
                    Image(design.symbol("StopFilled"))
                        .font(kit.font(.callout))
                        .accessibilityHidden(true)
                    Text(copy.stopSend)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(AtumKitButtonStyle(kind: .primary, height: .primary))
            .accessibilityLabel(copy.stopSend)
            .accessibilityHint(stopAccessibilityHint)
            .accessibilityIdentifier("capture.overlay.stop")
            .accessibilitySortPriority(3)

            if showsActionButtonHint {
                Text(copy.overlayActionButtonHint)
                    .font(kit.font(.caption))
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    /// The mockup's 88 pt `.res` circles: `.ok` green, `.warn` amber, `.dng` red, `.q` quiet.
    private func finishedBadge(for result: CaptureActivityState.Phase) -> some View {
        let (glyph, fillRole, inkRole): (Image, AtumKit.ColorRole, AtumKit.ColorRole) = switch result {
        case .sent: (Image(atum.symbol(.check)), .okFill, .ok)
        case .sending, .recording, .saving: (Image(atum.symbol(.cloud)), .fillQuiet, .ink2)
        case .savedOnPhone: (Image(atum.symbol(.cloudOff)), .warnFill, .warn)
        case .micBusy: (Image(design.symbol("Mic")), .warnFill, .warn)
        case .tooShort, .needsAction: (Image(atum.symbol(.alertCircle)), .warnFill, .warn)
        case .failed: (Image(atum.symbol(.alertCircle)), .dangerFill, .danger)
        }
        return statusCircle(fill: fillRole) {
            glyph
                .resizable()
                .scaledToFit()
                .frame(width: badgeSide * 0.44, height: badgeSide * 0.44)
                .foregroundStyle(kit.color(inkRole, scheme: scheme))
        }
    }

    private var badgeSide: CGFloat { min(finishBadgeSide, dynamicTypeSize.isAccessibilitySize ? 96 : 120) }

    private func statusCircle<Content: View>(fill: AtumKit.ColorRole,
                                             @ViewBuilder content: () -> Content) -> some View {
        Circle()
            .fill(kit.color(fill, scheme: scheme))
            .frame(width: badgeSide, height: badgeSide)
            .overlay { content() }
    }

    /// The mockup's `.timer`: weight 300, tabular digits, −0.02 em, warn tint from 29:30.
    private func timer(shown: TimeInterval, warns: Bool) -> some View {
        let size = min(timerSize, 52 * 1.3)
        return Text(Self.clock(shown))
            .font(.system(size: size, weight: .light)) // design-lint: allow mockup recorder timer, 52 pt scaled by Dynamic Type up to 1.3×
            .monospacedDigit()
            .tracking(-size * 0.02)
            .foregroundStyle(warns ? kit.color(.warn, scheme: scheme) : atum.color(.ink, scheme: scheme))
            .lineLimit(1)
            .minimumScaleFactor(0.5)
    }

    private func caption(_ text: String, font: Font) -> some View {
        Text(text)
            .font(font)
            .foregroundStyle(atum.color(.soft, scheme: scheme))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 0.7 : 1)
    }

    private func stopIfRecording() {
        guard case let .recording(captureID, _) = phase else { return }
        stop(captureID)
    }

    private func requestDiscard() {
        guard let cancel else { return }
        switch phase {
        case let .starting(captureID):
            cancel(captureID)
        case let .recording(captureID, startedAt):
            let elapsed = max(0, now().timeIntervalSince(startedAt))
            if elapsed >= Self.discardConfirmSeconds {
                pendingDiscardCaptureID = captureID
            } else {
                cancel(captureID)
            }
        case .saving, .finished:
            break
        }
    }

    private func finishedTitle(_ phase: CaptureActivityState.Phase, hasLocalCopy: Bool) -> String {
        switch phase {
        case .recording: copy.recording
        case .saving: copy.saving
        case .sent:
            if let name = activeDestination?.name, !name.isEmpty {
                copy.overlaySentTo(name)
            } else {
                copy.sent
            }
        case .savedOnPhone: copy.savedOnPhone
        case .sending: copy.overlaySending
        case .needsAction: copy.overlayNeedsAction
        case .tooShort: copy.tooShort
        case .micBusy: copy.micBusy
        case .failed: hasLocalCopy ? copy.failed : copy.overlayFailedStart
        }
    }

    private func finishedDetail(_ phase: CaptureActivityState.Phase, hasLocalCopy: Bool) -> String? {
        switch phase {
        case .sent:
            if let name = activeDestination?.name, !name.isEmpty {
                copy.overlaySentToDetail(name)
            } else {
                copy.sentDetail
            }
        case .savedOnPhone: copy.savedOnPhoneDetail
        // Past the 8 s window delivery is still running; never guess it is offline.
        case .sending, .needsAction: copy.overlayFailedKept
        case .failed: hasLocalCopy ? copy.overlayFailedKept : nil
        default: nil
        }
    }

    private var stopAccessibilityHint: String {
        if showsActionButtonHint {
            return copy.overlayInstructionTapAnywhere + ", " + copy.overlayActionButtonHint
        }
        return copy.overlayInstructionTapAnywhere
    }

    private func announceTransition(from previous: Phase, to current: Phase) {
        guard previous != current else { return }
        let announcement: String? = switch current {
        case .starting: nil
        case .recording: copy.recording
        case .saving: copy.saving
        case let .finished(result, hasLocalCopy):
            [finishedTitle(result, hasLocalCopy: hasLocalCopy),
             finishedDetail(result, hasLocalCopy: hasLocalCopy)]
                .compactMap { $0 }
                .joined(separator: ", ")
        }
        if let announcement {
            AccessibilityNotification.Announcement(announcement).post()
        }
    }

    /// `mm:ss`, as the Live Activity's system timer draws it.
    static func clock(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds.rounded(.down))
        let minutes = whole / 60
        let rest = whole % 60
        return (minutes < 10 ? "0" : "") + "\(minutes):" + (rest < 10 ? "0" : "") + "\(rest)"
    }
}

// MARK: - Unified first-time setup (REQ-VOICE-CAPTURE-MOCKUP-UX-01)

/// The setup step's silent, read-only look at the primary assistant's live
/// transcription provider, before the owner has agreed to anything.
enum VoiceCaptureSetupPreflight: Equatable, Sendable {
    /// The account must agree to exactly this (assistant, provider): the
    /// disclosure names it, and only this request may be granted on Allow.
    case confirm(CaptureTranscriptionConsentRequest)
    /// The account already allows the assistant's provider.
    case allowed
    /// Offline, no assistant yet, or the check failed: the generic line.
    case unknown
}

/// What one "Allow and start recording" tap did.
enum VoiceCaptureSetupResult: Equatable, Sendable {
    /// Every consent the screen disclosed is in place and recording resumed
    /// (or the controller moved on to its own next state).
    case started
    /// Nothing was granted: the screen must name this request first (it was
    /// not on screen yet, or the assistant or provider changed since).
    case disclose(CaptureTranscriptionConsentRequest)
    case failed
}

/// In-place setup and blocked states mounted directly inside the single
/// scene-local capture window so the user resolves permissions, consent, or
/// Live Activity requirements without being redirected to Settings.
///
/// First-time setup is ONE calm step (`REQ-VOICE-CAPTURE-MOCKUP-UX-01`): a
/// microphone prompt, the AI assistant question and the transcription
/// provider question used to be up to four separate screens and modals.
/// Now an undetermined microphone, missing AI consent and missing
/// transcription consent all show the same screen: the Atum medallion, one
/// title, one plain line, and a quiet disclosure naming the exact
/// transcription provider (App Store 5.1.1(i) / 5.1.2(i)) above one
/// "Allow and start recording" button that grants exactly what is shown,
/// asks iOS for the microphone, and starts recording on the same canvas.
struct VoiceCaptureAttentionOverlay: View {
    struct Actions {
        var allowMicrophone: (@MainActor () async -> Void)?
        /// Legacy single-shot setup (hosts without the unified step).
        var completeSetup: (@MainActor () async -> Bool)?
        var needsAIConsent = false
        var isCurrent: @MainActor () -> Bool = { true }
        /// Read-only provider check for the unified setup disclosure. Never grants.
        var preflightSetup: (@MainActor () async -> VoiceCaptureSetupPreflight)? = nil
        /// The unified Allow: grants only the request that was on screen
        /// (nil when only the generic line was shown), then records.
        var completeUnifiedSetup: (@MainActor (CaptureTranscriptionConsentRequest?) async
            -> VoiceCaptureSetupResult)? = nil
        var recordNow: (@MainActor () async -> Void)?
        var openSystemSettings: (@MainActor () -> Void)?
        var dismiss: @MainActor () -> Void
        /// Settings › Voice capture, without recording, sending or granting
        /// anything: the recordings stay reachable from every blocked state,
        /// including a cold start before delivery attaches.
        var openRecordings: (@MainActor () -> Void)? = nil
    }

    let design: LiveDesign
    let attention: CaptureController.Attention
    let actions: Actions

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .largeTitle) private var medallionSide: CGFloat = 96
    @ScaledMetric(relativeTo: .largeTitle) private var badgeSide: CGFloat = 88
    @State private var actionTask: Task<Void, Never>?
    private var isBusy: Bool { actionTask != nil }
    @State private var setupFailed = false
    /// The preflight's answer; nil while it is still checking.
    @State private var preflight: VoiceCaptureSetupPreflight?
    @State private var preflightTask: Task<VoiceCaptureSetupPreflight, Never>?

    private var kit: AtumKit { design.kit }
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var copy: CaptureCopy { CaptureCopy(design: design) }

    /// First-time setup: one screen whatever is still missing.
    private var isUnifiedSetup: Bool {
        attention.reason == .microphoneUndetermined || attention.reason == .needsSetup
    }

    /// The exact request the disclosure names on screen right now.
    private var shownRequest: CaptureTranscriptionConsentRequest? {
        if case let .confirm(request) = preflight { return request }
        return nil
    }

    var body: some View {
        ZStack {
            atum.color(.ground, scheme: scheme)
                .ignoresSafeArea()
            ViewThatFits(in: .vertical) {
                bodyStack(fillsHeight: true)
                ScrollView(.vertical, showsIndicators: false) {
                    bodyStack(fillsHeight: false)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("capture.attention")
        .task(id: attention.id) {
            await runPreflight()
        }
        .onDisappear {
            preflightTask?.cancel()
            // Once the controller has consumed the attention, it owns startup.
            if actions.isCurrent() { actionTask?.cancel() }
        }
    }

    private func bodyStack(fillsHeight: Bool) -> some View {
        VStack(spacing: kit.space(.s5)) {
            if fillsHeight { Spacer(minLength: kit.space(.s4)) }
            centrepiece
            VStack(spacing: kit.space(.s2)) {
                Text(heading)
                    .font(kit.font(.title))
                    .fontWeight(.semibold)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(message)
                    .font(kit.font(.callout))
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 320)
                    .accessibilityIdentifier("capture.attention.message")
                if setupFailed {
                    Text(copy.errorGeneric)
                        .font(kit.font(.caption))
                        .foregroundStyle(kit.color(.danger, scheme: scheme))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("capture.attention.error")
                }
            }
            if fillsHeight { Spacer(minLength: kit.space(.s4)) }
            actionButtons
        }
        .padding(.horizontal, kit.space(.s5))
        .padding(.vertical, kit.space(.s4))
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var centrepiece: some View {
        switch attention.reason {
        case .microphoneDenied:
            // The mockup's `micdenied`: an amber microphone circle.
            let side = min(badgeSide, dynamicTypeSize.isAccessibilitySize ? 96 : 120)
            Circle()
                .fill(kit.color(.warnFill, scheme: scheme))
                .frame(width: side, height: side)
                .overlay {
                    Image(design.symbol("Mic"))
                        .resizable()
                        .scaledToFit()
                        .frame(width: side * 0.44, height: side * 0.44)
                        .foregroundStyle(kit.color(.warn, scheme: scheme))
                }
                .accessibilityHidden(true)
        default:
            VoiceCaptureMedallion(design: design,
                                  side: dynamicTypeSize.isAccessibilitySize ? min(medallionSide, 88)
                                                                            : min(medallionSide, 104))
        }
    }

    @ViewBuilder
    private var actionButtons: some View {
        VStack(spacing: kit.space(.s3)) {
            switch attention.reason {
            case .microphoneUndetermined, .needsSetup:
                if actions.completeUnifiedSetup != nil || actions.completeSetup != nil
                    || actions.allowMicrophone != nil {
                    // Bind the action to what this render displayed. Reading
                    // @State inside the later Task could authorize a provider
                    // that arrived between the tap and the task running.
                    let shown = shownRequest
                    if actions.needsAIConsent {
                        Text(AIConsentText.text(design, .body))
                            .font(kit.font(.caption))
                            .foregroundStyle(atum.color(.soft, scheme: scheme))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: 320)
                            .accessibilityIdentifier("capture.attention.aiDisclosure")
                    }
                    Text(disclosure)
                        .font(kit.font(.caption))
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 320)
                        .accessibilityIdentifier("capture.attention.disclosure")
                    asyncPrimaryButton(setupFailed ? copy.overlayTryAgain : copy.overlaySetupUnifiedAllowAndRecord,
                                       id: "capture.attention.allowAndStart") {
                        await allowAndRecord(shown: shown)
                    }
                }
                dismissButton(kind: .plain)

            case .microphoneDenied:
                if let openSettings = actions.openSystemSettings {
                    Button {
                        openSettings()
                    } label: {
                        Text(copy.openSettings)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(AtumKitButtonStyle(kind: .primary, height: .primary))
                    .accessibilityIdentifier("capture.attention.openSettings")
                }
                dismissButton(kind: .plain)

            case .liveActivitiesDisabled, .activityStartFailed:
                if let recordNow = actions.recordNow {
                    asyncPrimaryButton(copy.overlaySetupRecordNow, id: "capture.attention.recordNow") {
                        await recordNow()
                    }
                }
                if let openSettings = actions.openSystemSettings {
                    Button {
                        openSettings()
                    } label: {
                        Text(copy.openSettings)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(AtumKitButtonStyle(kind: .secondary, height: .primary))
                    .accessibilityIdentifier("capture.attention.openSettings")
                }
                dismissButton(kind: .plain)

            case .signedOut, .roomUnavailable:
                dismissButton(kind: .primary)
            }
            if let openRecordings = actions.openRecordings {
                Button {
                    openRecordings()
                } label: {
                    Text(copy.recordingsOpen)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(AtumKitButtonStyle(kind: .plain, height: .regular))
                .accessibilityIdentifier("capture.attention.openRecordings")
            }
        }
    }

    /// The quiet 5.1.1(i) / 5.1.2(i) line: the exact provider once the
    /// preflight named it, else the generic line.
    private var disclosure: String {
        if let request = shownRequest {
            return copy.overlaySetupUnifiedDisclosure(provider: design.displayName(request.provider))
        }
        return copy.overlaySetupUnifiedDisclosureGeneric
    }

    private func runPreflight() async {
        guard !Task.isCancelled, !isBusy, actions.isCurrent() else { return }
        preflight = nil
        preflightTask = nil
        guard isUnifiedSetup, let check = actions.preflightSetup else {
            preflight = .unknown
            return
        }
        let task = Task { @MainActor in await check() }
        preflightTask = task
        let result = await task.value
        guard !Task.isCancelled, actions.isCurrent(), preflightTask == task else { return }
        preflight = result
    }

    /// One tap: whatever the disclosure showed, then the microphone, then recording.
    private func allowAndRecord(shown: CaptureTranscriptionConsentRequest?) async {
        setupFailed = false
        if let unified = actions.completeUnifiedSetup {
            if shown == nil, let task = preflightTask {
                let result = await task.value
                guard !Task.isCancelled, actions.isCurrent(), preflightTask == task else { return }
                if case .confirm = result {
                    preflight = result
                    announceDisclosure()
                    return
                }
            }
            // A late read must never overwrite a newer disclosure from the tap.
            preflightTask = nil
            let result = await unified(shown)
            guard !Task.isCancelled, actions.isCurrent() else { return }
            switch result {
            case .started:
                break
            case let .disclose(next):
                preflight = .confirm(next)
                announceDisclosure()
            case .failed:
                setupFailed = true
            }
        } else if attention.reason == .microphoneUndetermined, let allowMicrophone = actions.allowMicrophone {
            await allowMicrophone()
        } else if let completeSetup = actions.completeSetup {
            if !(await completeSetup()) { setupFailed = true }
        } else if let allowMicrophone = actions.allowMicrophone {
            await allowMicrophone()
        }
    }

    private func announceDisclosure() {
        AccessibilityNotification.Announcement(disclosure).post()
    }

    private func asyncPrimaryButton(_ title: String, id: String,
                                    action: @escaping @MainActor () async -> Void) -> some View {
        Button {
            guard !isBusy, actions.isCurrent() else { return }
            actionTask = Task { @MainActor in
                guard !Task.isCancelled, actions.isCurrent() else { return }
                await action()
                guard !Task.isCancelled, actions.isCurrent() else { return }
                actionTask = nil
            }
        } label: {
            HStack(spacing: kit.space(.s2)) {
                if isBusy { ProgressView().controlSize(.small) }
                Text(title)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(AtumKitButtonStyle(kind: .primary, height: .primary))
        .disabled(isBusy)
        .accessibilityIdentifier(id)
    }

    private func dismissButton(kind: AtumKitButtonStyle.Kind) -> some View {
        Button {
            actions.dismiss()
        } label: {
            Text(copy.dismiss)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(AtumKitButtonStyle(kind: kind, height: kind == .primary ? .primary : .regular))
        .accessibilityIdentifier("capture.attention.dismiss")
    }

    private var heading: String {
        switch attention.reason {
        case .microphoneUndetermined, .needsSetup: copy.overlaySetupUnifiedTitle
        case .roomUnavailable: copy.roomUnavailable
        default: copy.title
        }
    }

    private var message: String {
        switch attention.reason {
        case .signedOut: copy.signedOut
        case .microphoneUndetermined, .needsSetup: copy.overlaySetupUnifiedBody
        case .microphoneDenied: copy.micDenied
        case .roomUnavailable: copy.overlaySetupNoCloudAssistant
        case .liveActivitiesDisabled, .activityStartFailed: copy.overlaySetupLiveActivities
        }
    }
}

// MARK: - Medallion and level rings

/// The real obsidian Atum Eclipse medallion (`AtumBrandTile.heroMedallion`,
/// the root bar's voice hero, never a redrawn crescent or a mic glyph) at
/// recorder size: the mockup's `medallion(120)`. Drawn once per appearance
/// and side; Reduce Transparency and Increased Contrast get the flat cut.
struct VoiceCaptureMedallion: View {
    let design: LiveDesign
    let side: CGFloat

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let rounded = max(1, side.rounded())
        if let image = AtumBrandTile.cachedHeroMedallion(
            side: rounded, dark: scheme == .dark,
            solid: reduceTransparency || contrast == .increased, scale: displayScale) {
            Image(uiImage: image)
                .renderingMode(.original)
                .resizable()
                .frame(width: rounded, height: rounded)
                .accessibilityHidden(true)
        } else {
            VoiceCaptureMicBadge(design: design, size: .overlay)
        }
    }
}

/// The mockup's `.lvl` (18 pt out, 12% ink) and `.lvl.b` (34 pt out, 6% ink)
/// rings around the medallion, following the live microphone level instead
/// of a fixed pulse. Under Reduce Motion they keep their size and only their
/// opacity tracks the level.
private struct VoiceCaptureLevelRings: View {
    let design: LiveDesign
    let audioLevel: Double
    let side: CGFloat
    let reduceMotion: Bool

    @Environment(\.colorScheme) private var scheme

    private var level: Double { min(1, max(0, audioLevel)) }
    private var quantizedLevel: Int { Int((level * 20).rounded()) }

    var body: some View {
        let ink = design.kit.color(.ink, scheme: scheme)
        ZStack {
            Circle()
                .fill(ink.opacity(0.06 + level * 0.06))
                .frame(width: side * (1 + 68 / 120), height: side * (1 + 68 / 120))
                .scaleEffect(reduceMotion ? 1 : 0.92 + level * 0.16)
            Circle()
                .fill(ink.opacity(0.12 + level * 0.10))
                .frame(width: side * (1 + 36 / 120), height: side * (1 + 36 / 120))
                .scaleEffect(reduceMotion ? 1 : 0.95 + level * 0.12)
        }
        .motion(.quick, value: quantizedLevel)
        .accessibilityHidden(true)
    }
}
