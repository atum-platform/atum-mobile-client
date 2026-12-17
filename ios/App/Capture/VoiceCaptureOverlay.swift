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
/// "■ Stop and send" pill in the thumb zone. After Stop, saving and finished
/// outcomes are an 88 pt tinted status circle inside a live progress ring,
/// the Saved → Sending → Sent rail, a heading, at most one short line and
/// pill actions (`VoiceCaptureStatusPresentation`,
/// `REQ-VOICE-CAPTURE-VISUAL-STATUS-UX-01`).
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
    /// Measured upload progress for THIS capture's live attempt while it is
    /// `.sending` (`0...1`, clamped). Nil draws the unmeasured sweep instead.
    var uploadFraction: Double? = nil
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
    /// The Saved → Sending → Sent rail's dots.
    @ScaledMetric(relativeTo: .caption) private var railDotSide: CGFloat = 14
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
        case .saving, .finished:
            if let status = presentation {
                statusView(status)
            }
        }
    }

    /// What the saving / finished canvas draws, as plain data (unit-tested).
    private var presentation: VoiceCaptureStatusPresentation? {
        VoiceCaptureStatusPresentation.make(
            phase, copy: copy, agent: activeDestination?.name, uploadFraction: uploadFraction,
            locale: design.locale,
            canOpenChat: onOpenChat != nil && activeDestination != nil,
            canOpenVoiceCapture: onOpenVoiceCaptureSettings != nil,
            canRetry: onRetry != nil)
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

    // MARK: Status (saving and finished)

    /// After Stop (`REQ-VOICE-CAPTURE-VISUAL-STATUS-UX-01`): one 88 pt status
    /// circle inside a live progress ring, the Saved → Sending → Sent rail,
    /// one short title, at most one short line, and calm pill actions. Never
    /// a wall of delivery text.
    private func statusView(_ status: VoiceCaptureStatusPresentation) -> some View {
        ViewThatFits(in: .vertical) {
            statusBody(status, fillsHeight: true)
            ScrollView(.vertical, showsIndicators: false) {
                statusBody(status, fillsHeight: false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // V2b: Stop releases straight into `.sending`, which settles in place
        // to `.sent` or `.needsAction`; the badge, rail, words and pills ease
        // across instead of snapping the re-centred stack.
        .motion(.quick, value: status.tone)
        .motion(.quick, value: status.steps)
    }

    private func statusBody(_ status: VoiceCaptureStatusPresentation, fillsHeight: Bool) -> some View {
        VStack(spacing: kit.space(.s4)) {
            if fillsHeight { Spacer(minLength: kit.space(.s4)) }
            statusBadge(status)
                .accessibilityHidden(true)
            if let steps = status.steps {
                progressRail(steps)
            }
            VStack(spacing: kit.space(.s2)) {
                caption(status.title, font: .title3.weight(.semibold))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                if let detail = status.detail {
                    caption(detail, font: kit.font(.callout))
                        .monospacedDigit()
                        .frame(maxWidth: 280)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(status.accessibilitySummary)
            .accessibilityIdentifier("capture.overlay.status")
            if fillsHeight { Spacer(minLength: kit.space(.s4)) }
            if status.dismiss != nil {
                statusActions(status)
            }
        }
        .padding(.horizontal, kit.space(.s5))
        .padding(.bottom, kit.space(.s5))
        .frame(maxWidth: .infinity)
    }

    /// The mockup's `.foot` pills: at most one primary action, then the calm
    /// Done / Dismiss.
    private func statusActions(_ status: VoiceCaptureStatusPresentation) -> some View {
        VStack(spacing: kit.space(.s2)) {
            switch status.primary {
            case .openChat:
                if let onOpenChat, let destination = activeDestination {
                    pill(copy.hermesOpenChat(destination.name), kind: .secondary, lines: 3,
                         id: "capture.overlay.openChat") { onOpenChat(destination) }
                }
            case .openVoiceCapture:
                if let onOpenVoiceCaptureSettings {
                    pill(copy.overlayFailedOpenVoiceCapture, kind: .primary, lines: 3,
                         id: "capture.overlay.openVoiceCapture") { onOpenVoiceCaptureSettings() }
                }
            case .reviewAndSend:
                if let onOpenVoiceCaptureSettings {
                    pill(copy.overlayReviewAndSend, kind: .primary, lines: 3,
                         id: "capture.overlay.openVoiceCapture") { onOpenVoiceCaptureSettings() }
                }
            case .retry:
                if let onRetry {
                    pill(copy.overlayTryAgain, kind: .primary, lines: 2, id: "capture.overlay.retry") { onRetry() }
                }
            case nil:
                EmptyView()
            }
            // Earlier recordings stay one tap away when this one never started.
            if status.offersRecordings, let onOpenVoiceCaptureSettings {
                pill(copy.recordingsOpen, kind: .secondary, lines: 2,
                     id: "capture.overlay.openRecordings") { onOpenVoiceCaptureSettings() }
            }
            Button {
                onFinished()
            } label: {
                Text(status.dismiss == .done ? copy.overlayDone : copy.dismiss)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(AtumKitButtonStyle(kind: .plain, height: .regular))
            .accessibilityIdentifier("capture.overlay.dismiss")
        }
    }

    private func pill(_ title: String, kind: AtumKitButtonStyle.Kind, lines: Int, id: String,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? lines : 1)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(AtumKitButtonStyle(kind: kind, height: .primary))
        .accessibilityIdentifier(id)
    }

    /// The mockup's 88 pt `.res` circle (`.ok` green, `.warn` amber, `.dng`
    /// red, `.q` quiet) inside its status ring: a sweep while work runs
    /// unmeasured, the measured arc while uploading, a full toned ring once
    /// settled.
    private func statusBadge(_ status: VoiceCaptureStatusPresentation) -> some View {
        let side = badgeSide
        let line = max(3, side * 0.05)
        let inner = side - 2 * (line + kit.space(.s1))
        return ZStack {
            statusRing(status.ring, tone: status.tone, line: line)
            Circle()
                .fill(kit.color(status.tone.fillRole, scheme: scheme))
                .frame(width: inner, height: inner)
            statusGlyph(status.glyph)
                .resizable()
                .scaledToFit()
                .frame(width: inner * 0.42, height: inner * 0.42)
                .foregroundStyle(kit.color(status.tone.glyphRole, scheme: scheme))
        }
        .frame(width: side, height: side)
    }

    @ViewBuilder
    private func statusRing(_ ring: VoiceCaptureStatusPresentation.Ring,
                            tone: VoiceCaptureStatusPresentation.Tone, line: CGFloat) -> some View {
        let track = Circle()
            .inset(by: line / 2)
            .stroke(kit.color(.fillQuiet, scheme: scheme), lineWidth: line)
        let stroke = StrokeStyle(lineWidth: line, lineCap: .round)
        let ink = kit.color(tone.ringRole, scheme: scheme)
        switch ring {
        case .sweep:
            ZStack {
                track
                if reduceMotion {
                    // Calm, still quarter arc: work is running, nothing spins.
                    Circle().inset(by: line / 2).trim(from: 0, to: 0.25)
                        .stroke(ink, style: stroke)
                        .rotationEffect(.degrees(-90))
                } else {
                    TimelineView(.animation) { context in
                        let period = 1.1
                        let turn = context.date.timeIntervalSinceReferenceDate
                            .truncatingRemainder(dividingBy: period) / period
                        Circle().inset(by: line / 2).trim(from: 0, to: 0.28)
                            .stroke(ink, style: stroke)
                            .rotationEffect(.degrees(turn * 360 - 90))
                    }
                }
            }
        case let .progress(fraction):
            ZStack {
                track
                Circle().inset(by: line / 2).trim(from: 0, to: fraction)
                    .stroke(ink, style: stroke)
                    .rotationEffect(.degrees(-90))
                    .motion(.quick, value: fraction)
            }
        case .full:
            Circle()
                .inset(by: line / 2)
                .stroke(ink, lineWidth: line)
        }
    }

    private func statusGlyph(_ glyph: VoiceCaptureStatusPresentation.Glyph) -> Image {
        switch glyph {
        case .phone: Image(atum.symbol(.deviceMobile))
        case .upload: Image(atum.symbol(.arrowUpRight))
        case .check: Image(atum.symbol(.check))
        case .alert: Image(atum.symbol(.alertCircle))
        case .cloudOff: Image(atum.symbol(.cloudOff))
        case .microphone: Image(design.symbol("Mic"))
        }
    }

    private var badgeSide: CGFloat { min(finishBadgeSide, dynamicTypeSize.isAccessibilitySize ? 96 : 120) }

    // MARK: Saved → Sending → Sent rail

    /// Three dots joined by thin tracks. Labels sit under the dots when they
    /// fit; at 320 pt or accessibility sizes the rail falls back to dots, and
    /// VoiceOver reads one short line for it either way.
    private func progressRail(_ steps: [VoiceCaptureStatusPresentation.Step]) -> some View {
        let labels = VoiceCaptureStatusPresentation.railLabels(steps, copy: copy)
        return ViewThatFits(in: .horizontal) {
            railRow(steps, labels: labels, showsLabels: true)
            railRow(steps, labels: labels, showsLabels: false)
        }
        .frame(maxWidth: 300)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(VoiceCaptureStatusPresentation.railAccessibilityLabel(steps, copy: copy))
        .accessibilityIdentifier("capture.overlay.progress")
    }

    private func railRow(_ steps: [VoiceCaptureStatusPresentation.Step], labels: [String],
                         showsLabels: Bool) -> some View {
        let dot = min(railDotSide, 20)
        return HStack(alignment: .top, spacing: kit.space(.s1)) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                if index > 0 {
                    Capsule()
                        .fill(railTrackColor(steps[index]))
                        .frame(minWidth: kit.space(.s4), maxWidth: .infinity)
                        .frame(height: 2)
                        .padding(.top, dot / 2 - 1)
                }
                VStack(spacing: kit.space(.s1)) {
                    railDot(step, side: dot)
                    if showsLabels {
                        Text(labels[index])
                            .font(kit.font(.caption))
                            .fontWeight(step == .active || step == .paused ? .semibold : .regular)
                            .foregroundStyle(railLabelColor(step))
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func railDot(_ step: VoiceCaptureStatusPresentation.Step, side: CGFloat) -> some View {
        switch step {
        case .done:
            Circle()
                .fill(kit.color(.ok, scheme: scheme))
                .frame(width: side, height: side)
                .overlay {
                    Image(atum.symbol(.check))
                        .resizable()
                        .scaledToFit()
                        .frame(width: side * 0.55, height: side * 0.55)
                        .foregroundStyle(kit.color(.okFill, scheme: scheme))
                }
        case .active:
            ZStack {
                if reduceMotion {
                    Circle()
                        .stroke(kit.color(.ink, scheme: scheme).opacity(0.25), lineWidth: 2)
                        .frame(width: side * 1.6, height: side * 1.6)
                } else {
                    TimelineView(.animation) { context in
                        let pulse = context.date.timeIntervalSinceReferenceDate
                            .truncatingRemainder(dividingBy: 1.4) / 1.4
                        Circle()
                            .stroke(kit.color(.ink, scheme: scheme).opacity(0.35 * (1 - pulse)), lineWidth: 2)
                            .frame(width: side, height: side)
                            .scaleEffect(1 + pulse * 0.8)
                    }
                }
                Circle()
                    .fill(kit.color(.ink, scheme: scheme))
                    .frame(width: side * 0.7, height: side * 0.7)
            }
            .frame(width: side, height: side)
        case .paused:
            Circle()
                .fill(kit.color(.warn, scheme: scheme))
                .frame(width: side, height: side)
        case .upcoming:
            Circle()
                .fill(kit.color(.fillQuiet, scheme: scheme))
                .overlay { Circle().strokeBorder(kit.color(.line2, scheme: scheme), lineWidth: 1.5) }
                .frame(width: side, height: side)
        }
    }

    /// The track leading into a step: green once that step is done, ink while
    /// it is running, amber where it paused, quiet ahead.
    private func railTrackColor(_ into: VoiceCaptureStatusPresentation.Step) -> Color {
        switch into {
        case .done: kit.color(.ok, scheme: scheme)
        case .active: kit.color(.ink, scheme: scheme)
        case .paused: kit.color(.warn, scheme: scheme)
        case .upcoming: kit.color(.line2, scheme: scheme)
        }
    }

    private func railLabelColor(_ step: VoiceCaptureStatusPresentation.Step) -> Color {
        switch step {
        case .done: atum.color(.soft, scheme: scheme)
        case .active: atum.color(.ink, scheme: scheme)
        case .paused: kit.color(.warn, scheme: scheme)
        case .upcoming: atum.color(.muted, scheme: scheme)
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
        case .finished: presentation?.announcement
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

// MARK: - Status presentation (REQ-VOICE-CAPTURE-VISUAL-STATUS-UX-01)

/// What the recorder draws once Stop is pressed, as plain data: the status
/// circle's tone, ring and glyph, the Saved → Sending → Sent rail, one short
/// title, at most one short line, and which pills to offer. Pure, so every
/// phase is unit-tested without rendering (`VoiceCaptureStatusPresentationTests`).
///
/// Owner feedback 2026-12-17: "should have simple, clear status/progress
/// visual instead of a bunch of text". Sending is therefore a live ring and
/// a rail, never "Saved · awaiting delivery confirmation" or a reminder that
/// the clip is kept on this iPhone while it is still on its way.
struct VoiceCaptureStatusPresentation: Equatable {
    enum Tone: Equatable, Sendable {
        case quiet, ok, warn, danger

        var fillRole: AtumKit.ColorRole {
            switch self {
            case .quiet: .fillQuiet
            case .ok: .okFill
            case .warn: .warnFill
            case .danger: .dangerFill
            }
        }

        var ringRole: AtumKit.ColorRole {
            switch self {
            case .quiet: .ink
            case .ok: .ok
            case .warn: .warn
            case .danger: .danger
            }
        }

        var glyphRole: AtumKit.ColorRole {
            switch self {
            case .quiet: .ink2
            case .ok: .ok
            case .warn: .warn
            case .danger: .danger
            }
        }
    }

    enum Ring: Equatable, Sendable {
        /// A continuous sweep: work is running but not measured.
        case sweep
        /// The measured arc for this capture's live attempt, `0...1`.
        case progress(Double)
        /// A full ring in the tone: settled.
        case full
    }

    enum Glyph: Equatable, Sendable { case phone, upload, check, alert, cloudOff, microphone }

    /// One dot on the Saved → Sending → Sent rail.
    enum Step: Equatable, Sendable { case done, active, paused, upcoming }

    enum Action: Equatable, Sendable { case openChat, openVoiceCapture, reviewAndSend, retry }

    enum Dismiss: Equatable, Sendable {
        /// "Done": nothing is wrong, the overlay may go.
        case done
        /// "Dismiss": something needs the person later.
        case dismiss
    }

    var tone: Tone
    var ring: Ring
    var glyph: Glyph
    /// Exactly three steps, or nil where nothing was saved to send.
    var steps: [Step]?
    var title: String
    var detail: String?
    var primary: Action?
    /// "See recordings" beside Try again, when this capture never started.
    var offersRecordings = false
    /// Nil: no pills at all (saving, or a phase that dismisses itself).
    var dismiss: Dismiss?

    /// What VoiceOver reads on `capture.overlay.status`.
    var accessibilitySummary: String {
        [title, detail].compactMap { $0 }.joined(separator: ", ")
    }

    /// What is announced when the phase changes: never a passing percentage.
    var announcement: String {
        if case .progress = ring { return title }
        return accessibilitySummary
    }

    static let savingSteps: [Step] = [.active, .upcoming, .upcoming]
    static let sendingSteps: [Step] = [.done, .active, .upcoming]
    static let sentSteps: [Step] = [.done, .done, .done]
    static let pausedSteps: [Step] = [.done, .paused, .upcoming]

    /// A real fraction in `0...1`, or nil.
    static func clamped(_ fraction: Double?) -> Double? {
        guard let fraction, fraction.isFinite else { return nil }
        return min(1, max(0, fraction))
    }

    /// The overlay's measured upload ring: only while THIS capture is
    /// `.sending`, only for its live attempt, and only from that attempt's
    /// own measurement, so a previous recording's or a finished attempt's
    /// bytes never colour the ring.
    @MainActor
    static func liveUploadFraction(state: CaptureController.State, attempt: CaptureUploadAttempt?,
                                   measurement: CaptureUploadMeasurement?) -> Double? {
        guard case let .completed(capture, .sending) = state,
              let attempt, attempt.recordingID == capture.id,
              let measurement, measurement.attempt == attempt else { return nil }
        return clamped(measurement.fraction)
    }

    /// `62%`, in the app's locale.
    static func percent(_ fraction: Double, locale: String) -> String {
        fraction.formatted(.percent.precision(.fractionLength(0)).locale(Locale(identifier: locale)))
    }

    /// The rail's three labels; step two says Paused where sending stopped.
    @MainActor
    static func railLabels(_ steps: [Step], copy: CaptureCopy) -> [String] {
        let paused = steps.count > 1 && steps[1] == .paused
        return [copy.overlayStepSaved, paused ? copy.overlayStepPaused : copy.overlayStepSending,
                copy.overlayStepSent]
    }

    /// One short line for VoiceOver: where the capture stands on the rail.
    @MainActor
    static func railAccessibilityLabel(_ steps: [Step], copy: CaptureCopy) -> String {
        let labels = railLabels(steps, copy: copy)
        if let index = steps.firstIndex(where: { $0 == .active || $0 == .paused }) {
            return labels[index]
        }
        return steps.allSatisfy { $0 == .done } ? labels[2] : labels[0]
    }

    /// The presentation for `phase`; nil while starting or recording.
    /// - Parameters:
    ///   - agent: the destination's display name; empty means none.
    ///   - uploadFraction: measured bytes for THIS capture's live attempt.
    @MainActor
    static func make(_ phase: VoiceCaptureOverlay.Phase, copy: CaptureCopy, agent: String?,
                     uploadFraction: Double?, locale: String, canOpenChat: Bool,
                     canOpenVoiceCapture: Bool, canRetry: Bool) -> Self? {
        let agent = agent.flatMap { $0.isEmpty ? nil : $0 }
        switch phase {
        case .starting, .recording:
            return nil
        case .saving:
            return saving(copy)
        case let .finished(result, hasLocalCopy):
            switch result {
            case .recording, .saving:
                return saving(copy)
            case .sending:
                let fraction = clamped(uploadFraction)
                return Self(tone: .quiet, ring: fraction.map(Ring.progress) ?? .sweep, glyph: .upload,
                            steps: sendingSteps,
                            title: agent.map { copy.overlaySendingTo($0) } ?? copy.overlaySending,
                            detail: fraction.map { percent($0, locale: locale) },
                            primary: nil, dismiss: .done)
            case .sent:
                let primary: Action? = if canOpenChat, agent != nil {
                    .openChat
                } else if canOpenVoiceCapture {
                    .openVoiceCapture
                } else {
                    nil
                }
                return Self(tone: .ok, ring: .full, glyph: .check, steps: sentSteps,
                            title: agent.map { copy.overlaySentTo($0) } ?? copy.sent,
                            detail: agent.map { copy.overlaySentToDetail($0) } ?? copy.sentDetail,
                            primary: primary, dismiss: .done)
            case .needsAction:
                return Self(tone: .warn, ring: .full, glyph: .alert, steps: pausedSteps,
                            title: copy.overlayNeedsAction, detail: copy.overlayFailedKept,
                            primary: canOpenVoiceCapture ? .reviewAndSend : nil, dismiss: .dismiss)
            case .savedOnPhone:
                return Self(tone: .warn, ring: .full, glyph: .cloudOff, steps: pausedSteps,
                            title: copy.savedOnPhone, detail: copy.savedOnPhoneDetail,
                            primary: canOpenVoiceCapture ? .openVoiceCapture : nil, dismiss: .dismiss)
            case .failed where hasLocalCopy:
                let primary: Action? = canOpenVoiceCapture ? .reviewAndSend : (canRetry ? .retry : nil)
                return Self(tone: .danger, ring: .full, glyph: .alert, steps: pausedSteps,
                            title: copy.overlayNeedsAction, detail: copy.overlayFailedKept,
                            primary: primary, dismiss: .dismiss)
            case .failed:
                return Self(tone: .danger, ring: .full, glyph: .alert, steps: nil,
                            title: copy.overlayFailedStart, detail: nil,
                            primary: canRetry ? .retry : nil,
                            offersRecordings: canRetry && canOpenVoiceCapture, dismiss: .dismiss)
            case .micBusy:
                return Self(tone: .warn, ring: .full, glyph: .microphone, steps: nil,
                            title: copy.micBusy, detail: nil,
                            primary: canRetry ? .retry : nil,
                            offersRecordings: canRetry && canOpenVoiceCapture, dismiss: .dismiss)
            case .tooShort:
                // Dismisses itself after `finishedHold`; no pills.
                return Self(tone: .warn, ring: .full, glyph: .alert, steps: nil,
                            title: copy.tooShort, detail: nil, primary: nil, dismiss: nil)
            }
        }
    }

    @MainActor
    private static func saving(_ copy: CaptureCopy) -> Self {
        Self(tone: .quiet, ring: .sweep, glyph: .phone, steps: savingSteps,
             title: copy.saving, detail: nil, primary: nil, dismiss: nil)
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
