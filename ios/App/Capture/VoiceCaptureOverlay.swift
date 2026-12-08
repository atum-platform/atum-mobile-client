import AtumChat
import SwiftUI

/// The full-screen in-app voice capture experience (action-button-voice §3.4;
/// `REQ-W5A-ACTION-BUTTON-FULLSCREEN-01`). When Action Button, Control Center,
/// Lock Screen Control, or Shortcut starts capture, Atum foregrounds immediately
/// and presents this full-screen cover starting from `.starting` so there is
/// never a flash of the underlying screen.
///
/// The whole canvas is an effortless tap-anywhere Stop & Send surface (plus
/// pressing & holding the Action Button again stops & sends). A separated
/// secondary Cancel pill at the bottom sits above the tap backdrop so tapping
/// Cancel safely discards the live recording without ever sending it.
struct VoiceCaptureOverlay: View {
    /// What the overlay draws, from the controller's state.
    enum Phase: Equatable, Sendable {
        case starting
        case recording(startedAt: Date)
        case saving
        case finished(CaptureActivityState.Phase)

        /// The controller's state as an overlay phase; nil only when idle.
        @MainActor init?(_ state: CaptureController.State) {
            switch state {
            case .idle: return nil
            case .starting: self = .starting
            case let .recording(capture): self = .recording(startedAt: capture.startedAt)
            case .saving: self = .saving
            case let .completed(_, phase): self = .finished(phase)
            }
        }
    }

    /// The overlay stays up this long on a finished phase (§3.4).
    static let finishedHold: Duration = .milliseconds(1500)
    /// The timer turns to the warning colour here (§3.3, §3.4).
    static let warningSeconds: TimeInterval = 570
    static let maximumSeconds = TimeInterval(VoiceCaptureFormat.maximumMilliseconds) / 1000

    let design: LiveDesign
    let phase: Phase
    /// Live normalized microphone level in `0...1` while recording.
    var audioLevel: Double = 0
    /// First owned assistant name for the glanceable routing hint, if any.
    var exampleAgent: String? = nil
    /// Stops and sends the current capture; the controller ignores a stale or second stop.
    let stop: () -> Void
    /// Safely discards the live capture without saving or sending.
    var cancel: (() -> Void)? = nil
    /// Called once a finished phase has been shown for `finishedHold`.
    var onFinished: () -> Void = {}

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .largeTitle) private var timerSize: CGFloat = 56
    @ScaledMetric(relativeTo: .largeTitle) private var finishBadgeSide: CGFloat = 88
    @ScaledMetric(relativeTo: .largeTitle) private var startingRingSide: CGFloat = 112

    private var kit: AtumKit { design.kit }
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var copy: CaptureCopy { CaptureCopy(design: design) }
    private var isRecording: Bool { if case .recording = phase { true } else { false } }
    private var canCancel: Bool {
        guard cancel != nil else { return false }
        switch phase {
        case .starting, .recording: return true
        case .saving, .finished: return false
        }
    }

    var body: some View {
        // Layer 1 (backdrop) owns the full-screen tap-anywhere Stop & Send hit
        // target and the primary `capture.overlay` accessibility element.
        // Layer 2 (visual chrome) is non-interactive (`allowsHitTesting(false)`)
        // and hidden from accessibility so touches anywhere on the hero, timer,
        // or guidance pass cleanly through to Layer 1 without VoiceOver clutter.
        // Layer 3 (Cancel pill) sits above Layer 1 with its own hit testing and
        // accessibility element so tapping Cancel never triggers stop-and-send.
        ZStack {
            backdrop
            visualCanvas
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if canCancel {
                cancelBar
            }
        }
        .task(id: phase) {
            guard case .finished = phase else { return }
            try? await Task.sleep(for: Self.finishedHold)
            guard !Task.isCancelled else { return }
            onFinished()
        }
        .onChange(of: phase) { previous, current in
            announceTransition(from: previous, to: current)
        }
    }

    private var backdrop: some View {
        atum.color(.cell, scheme: scheme).opacity(0.98)
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture(perform: stopIfRecording)
            .modifier(OverlayAccessibility(isRecording: isRecording, label: accessibilityLabel,
                                           hint: accessibilityHint, stop: { stopIfRecording() }))
    }

    private var visualCanvas: some View {
        ViewThatFits(in: .vertical) {
            canvasBody(fillsHeight: true)
            ScrollView(.vertical, showsIndicators: false) {
                canvasBody(fillsHeight: false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func canvasBody(fillsHeight: Bool) -> some View {
        switch phase {
        case let .recording(startedAt):
            TimelineView(.periodic(from: startedAt, by: 1)) { context in
                let elapsed = max(0, context.date.timeIntervalSince(startedAt))
                recordingLayout(elapsed: elapsed, fillsHeight: fillsHeight)
            }
        case .starting:
            startingLayout(fillsHeight: fillsHeight)
        case .saving:
            savingLayout(fillsHeight: fillsHeight)
        case let .finished(result):
            finishedLayout(result: result, fillsHeight: fillsHeight)
        }
    }

    private func recordingLayout(elapsed: TimeInterval, fillsHeight: Bool) -> some View {
        let shown = min(elapsed, Self.maximumSeconds)
        let warns = shown >= Self.warningSeconds
        let verticalSpacing = dynamicTypeSize.isAccessibilitySize ? kit.space(.s3) : kit.space(.s5)
        return VStack(spacing: verticalSpacing) {
            statusPill(
                text: copy.overlayLimit,
                dotColor: warns ? kit.color(.warn, scheme: scheme) : kit.color(.danger, scheme: scheme),
                textColor: warns ? kit.color(.warn, scheme: scheme) : atum.color(.ink, scheme: scheme),
                pulses: !reduceMotion
            )
            if fillsHeight { Spacer(minLength: kit.space(.s3)) }
            VStack(spacing: dynamicTypeSize.isAccessibilitySize ? kit.space(.s3) : kit.space(.s4)) {
                ZStack {
                    VoiceCaptureAudioHalo(design: design, audioLevel: audioLevel,
                                          warns: warns, reduceMotion: reduceMotion)
                    VoiceCaptureMicBadge(design: design, size: .overlay)
                }
                timer(shown: shown, warns: warns)
                routingHintStrip
            }
            if fillsHeight { Spacer(minLength: kit.space(.s3)) }
            stopGuidance
        }
        .padding(.horizontal, kit.space(.s4))
        .padding(.top, kit.space(.s4))
        .padding(.bottom, kit.space(.s4))
        .frame(maxWidth: .infinity)
    }

    private func startingLayout(fillsHeight: Bool) -> some View {
        let verticalSpacing = dynamicTypeSize.isAccessibilitySize ? kit.space(.s3) : kit.space(.s5)
        return VStack(spacing: verticalSpacing) {
            statusPill(
                text: copy.overlayStarting,
                dotColor: atum.color(.muted, scheme: scheme),
                textColor: atum.color(.soft, scheme: scheme),
                pulses: false
            )
            if fillsHeight { Spacer(minLength: kit.space(.s3)) }
            VStack(spacing: dynamicTypeSize.isAccessibilitySize ? kit.space(.s3) : kit.space(.s4)) {
                ZStack {
                    Circle()
                        .stroke(kit.color(.line2, scheme: scheme), lineWidth: kit.space(.s1))
                        .frame(width: min(startingRingSide, 160), height: min(startingRingSide, 160))
                    VoiceCaptureMicBadge(design: design, size: .overlay)
                        .opacity(0.75)
                }
                Text(Self.clock(0))
                    .font(.system(size: min(timerSize, dynamicTypeSize.isAccessibilitySize ? 72 : 112), weight: .semibold)) // design-lint: allow §3.4 timer, 56 pt scaled by Dynamic Type
                    .monospacedDigit()
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                routingHintStrip
            }
            if fillsHeight { Spacer(minLength: kit.space(.s3)) }
            HStack(spacing: kit.space(.s2)) {
                ProgressView()
                    .controlSize(.small)
                Text(copy.overlayStarting)
                    .font(kit.font(.callout))
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
            }
            .padding(.vertical, kit.space(.s2))
        }
        .padding(.horizontal, kit.space(.s4))
        .padding(.top, kit.space(.s4))
        .padding(.bottom, kit.space(.s4))
        .frame(maxWidth: .infinity)
    }

    private func savingLayout(fillsHeight: Bool) -> some View {
        VStack(spacing: kit.space(.s5)) {
            if fillsHeight { Spacer(minLength: kit.space(.s4)) }
            VoiceCaptureMicBadge(design: design, size: .overlay)
                .opacity(0.85)
            ProgressView()
            caption(copy.saving, font: .title3.weight(.semibold))
                .foregroundStyle(atum.color(.ink, scheme: scheme))
            if fillsHeight { Spacer(minLength: kit.space(.s4)) }
        }
        .padding(.horizontal, kit.space(.s4))
        .frame(maxWidth: .infinity)
    }

    private func finishedLayout(result: CaptureActivityState.Phase, fillsHeight: Bool) -> some View {
        VStack(spacing: kit.space(.s4)) {
            if fillsHeight { Spacer(minLength: kit.space(.s4)) }
            finishedBadge(for: result)
            caption(title(result), font: .title3.weight(.semibold))
                .foregroundStyle(atum.color(.ink, scheme: scheme))
            if let detail = detail(result) {
                caption(detail, font: kit.font(.callout))
            }
            if fillsHeight { Spacer(minLength: kit.space(.s4)) }
        }
        .padding(.horizontal, kit.space(.s4))
        .frame(maxWidth: .infinity)
    }

    private func statusPill(text: String, dotColor: Color, textColor: Color, pulses: Bool) -> some View {
        HStack(spacing: kit.space(.s2)) {
            VoiceCaptureLiveDot(color: dotColor, side: kit.space(.s2), pulses: pulses)
            Text(text)
                .font(kit.font(.caption))
                .foregroundStyle(textColor)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, kit.space(.s3))
        .padding(.vertical, kit.space(.s2))
        .background(kit.color(.surface, scheme: scheme), in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(kit.color(.line, scheme: scheme), lineWidth: 1)
        }
    }

    private var routingHintStrip: some View {
        Text(copy.overlayRoutingHint(agent: exampleAgent))
            .font(kit.font(.caption))
            .foregroundStyle(atum.color(.soft, scheme: scheme))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 0.75 : 0.9)
            .padding(.horizontal, kit.space(.s3))
            .padding(.vertical, kit.space(.s2))
            .background(
                kit.color(.fillQuiet, scheme: scheme),
                in: RoundedRectangle(cornerRadius: kit.phoneRadius(.sm), style: .continuous)
            )
    }

    private var stopGuidance: some View {
        VStack(spacing: kit.space(.s2)) {
            HStack(spacing: kit.space(.s2)) {
                Image(design.symbol("StopFilled"))
                    .font(kit.font(.caption))
                    .foregroundStyle(kit.color(.danger, scheme: scheme))
                Text(copy.overlayInstruction)
                    .font(kit.font(.bodyStrong))
                    .foregroundStyle(kit.color(.onInk, scheme: scheme))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 0.75 : 0.9)
            }
            .padding(.horizontal, kit.space(.s5))
            .padding(.vertical, kit.space(.s3))
            .background(kit.color(.ink, scheme: scheme), in: Capsule())

            Text(copy.overlayActionButtonHint)
                .font(kit.font(.callout))
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 0.7 : 0.9)
        }
    }

    private var cancelBar: some View {
        Button {
            cancel?()
        } label: {
            Text(copy.cancel)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
        }
        .buttonStyle(AtumKitButtonStyle(kind: .secondary, height: .regular))
        .accessibilityIdentifier("capture.overlay.cancel")
        .padding(.top, kit.space(.s2))
        .padding(.bottom, kit.space(.s4))
    }

    private func finishedBadge(for result: CaptureActivityState.Phase) -> some View {
        let side = min(finishBadgeSide, dynamicTypeSize.isAccessibilitySize ? 96 : 120)
        let (glyph, fillRole, inkRole): (AtumGlyph, AtumKit.ColorRole, AtumKit.ColorRole) = switch result {
        case .sent: (.checkCircle, .okFill, .ok)
        case .savedOnPhone: (.clock, .fillQuiet, .ink)
        case .tooShort: (.alertCircle, .warnFill, .warn)
        case .micBusy, .failed: (.alertCircle, .dangerFill, .danger)
        case .recording, .saving: (.checkCircle, .fillQuiet, .ink)
        }
        return Circle()
            .fill(kit.color(fillRole, scheme: scheme))
            .frame(width: side, height: side)
            .overlay {
                Image(atum.symbol(glyph))
                    .resizable()
                    .scaledToFit()
                    .frame(width: side * 0.44, height: side * 0.44)
                    .foregroundStyle(kit.color(inkRole, scheme: scheme))
            }
    }

    private func timer(shown: TimeInterval, warns: Bool) -> some View {
        let cap: CGFloat = dynamicTypeSize.isAccessibilitySize ? 72 : 112
        return Text(Self.clock(shown))
            .font(.system(size: min(timerSize, cap), weight: .semibold)) // design-lint: allow §3.4 timer, 56 pt scaled by Dynamic Type
            .monospacedDigit()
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
        if isRecording { stop() }
    }

    private func title(_ phase: CaptureActivityState.Phase) -> String {
        switch phase {
        case .recording: copy.recording
        case .saving: copy.saving
        case .sent: copy.sent
        case .savedOnPhone: copy.savedOnPhone
        case .tooShort: copy.tooShort
        case .micBusy: copy.micBusy
        case .failed: copy.failed
        }
    }

    private func detail(_ phase: CaptureActivityState.Phase) -> String? {
        switch phase {
        case .sent: copy.sentDetail
        case .savedOnPhone: copy.savedOnPhoneDetail
        default: nil
        }
    }

    private var accessibilityLabel: String {
        switch phase {
        case .starting: copy.overlayStarting
        case .recording: copy.stopSend
        case .saving: copy.saving
        case let .finished(result): [title(result), detail(result)].compactMap { $0 }.joined(separator: ", ")
        }
    }

    private var accessibilityHint: String {
        switch phase {
        case .recording: copy.overlayInstruction + ", " + copy.overlayActionButtonHint
        default: copy.overlayInstruction
        }
    }

    private func announceTransition(from previous: Phase, to current: Phase) {
        guard previous != current else { return }
        let announcement: String? = switch current {
        case .starting: nil
        case .recording: copy.recording
        case .saving: copy.saving
        case let .finished(result): [title(result), detail(result)].compactMap { $0 }.joined(separator: ", ")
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

/// Full-screen notice shown when Action Button voice capture cannot start while
/// signed out (or when setup navigation is unavailable), so the user always
/// sees why recording did not begin and what to do next.
struct VoiceCaptureUnavailableOverlay: View {
    let design: LiveDesign
    let reason: CaptureController.StartUnavailable
    let onDismiss: () -> Void
    var onOpenSettings: (() -> Void)? = nil

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var kit: AtumKit { design.kit }
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var copy: CaptureCopy { CaptureCopy(design: design) }

    var body: some View {
        ZStack {
            atum.color(.cell, scheme: scheme)
                .ignoresSafeArea()
            ViewThatFits(in: .vertical) {
                bodyStack(fillsHeight: true)
                ScrollView(.vertical, showsIndicators: false) {
                    bodyStack(fillsHeight: false)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("capture.unavailable")
    }

    private func bodyStack(fillsHeight: Bool) -> some View {
        VStack(spacing: kit.space(.s5)) {
            if fillsHeight { Spacer(minLength: kit.space(.s4)) }
            VoiceCaptureMicBadge(design: design, size: .overlay)
            VStack(spacing: kit.space(.s2)) {
                Text(copy.title)
                    .font(kit.font(.title))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text(message)
                    .font(kit.font(.callout))
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("capture.unavailable.message")
            }
            VStack(spacing: kit.space(.s3)) {
                if reason == .microphoneDenied, let onOpenSettings {
                    Button {
                        onOpenSettings()
                    } label: {
                        Text(copy.openSettings)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                    }
                    .buttonStyle(AtumKitButtonStyle(kind: .primary, height: .primary))
                    .accessibilityIdentifier("capture.unavailable.openSettings")

                    Button {
                        onDismiss()
                    } label: {
                        Text(copy.dismiss)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    }
                    .buttonStyle(AtumKitButtonStyle(kind: .secondary, height: .regular))
                    .accessibilityIdentifier("capture.unavailable.dismiss")
                } else {
                    Button {
                        onDismiss()
                    } label: {
                        Text(copy.dismiss)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    }
                    .buttonStyle(AtumKitButtonStyle(kind: .primary, height: .primary))
                    .accessibilityIdentifier("capture.unavailable.dismiss")
                }
            }
            if fillsHeight { Spacer(minLength: kit.space(.s4)) }
        }
        .padding(.horizontal, kit.space(.s5))
        .padding(.vertical, kit.space(.s4))
        .frame(maxWidth: .infinity)
    }

    private var message: String {
        switch reason {
        case .signedOut: copy.signedOut
        case .microphoneDenied: copy.micDenied
        case .roomUnavailable: copy.roomUnavailable
        case .needsSetup: copy.intro(agent: nil)
        }
    }
}

/// The overlay's primary accessibility element on the tap-anywhere backdrop.
/// While recording it is a full-screen `Button` whose activate stops and sends;
/// in non-recording phases it is a plain status element without `.isButton`.
private struct OverlayAccessibility: ViewModifier {
    let isRecording: Bool
    let label: String
    let hint: String
    let stop: @MainActor () -> Void

    func body(content: Content) -> some View {
        content
            .accessibilityRepresentation {
                if isRecording {
                    Button(label) { stop() }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityHint(hint)
                        .accessibilityIdentifier("capture.overlay")
                } else {
                    Color.clear
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityElement()
                        .accessibilityLabel(label)
                        .accessibilityIdentifier("capture.overlay")
                }
            }
    }
}

/// The live audio-reactive halo and breathing ring around the mic badge while
/// recording. Under Reduce Motion it holds a calm steady ring without scaling.
private struct VoiceCaptureAudioHalo: View {
    let design: LiveDesign
    let audioLevel: Double
    let warns: Bool
    let reduceMotion: Bool

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var breathing = false
    @ScaledMetric(relativeTo: .largeTitle) private var side: CGFloat = 96

    private var clampedLevel: Double { min(1, max(0, audioLevel)) }
    private var quantizedLevel: Int { Int((clampedLevel * 20).rounded()) }
    private var baseSide: CGFloat { min(side, 144) }

    var body: some View {
        let accent = design.kit.color(warns ? .warn : .danger, scheme: scheme)
        ZStack {
            // Soft outer aura that responds smoothly to live voice amplitude.
            Circle()
                .fill(accent.opacity(reduceMotion ? 0.14 : (0.09 + clampedLevel * 0.18)))
                .frame(width: baseSide, height: baseSide)
                .scaleEffect(reduceMotion ? 1.24 : (1.16 + clampedLevel * 0.38))
                .motion(.quick, value: quantizedLevel)

            // Crisp ring that gently breathes at rest and lifts with speech.
            Circle()
                .stroke(accent, lineWidth: design.kit.space(.s1))
                .frame(width: baseSide, height: baseSide)
                .scaleEffect(reduceMotion ? 1.12 : ((breathing ? 1.24 : 1.10) + clampedLevel * 0.14))
                .opacity(reduceMotion ? (0.72 + clampedLevel * 0.28) : (breathing ? 0.45 : 0.95))
                .motion(.quick, value: quantizedLevel)
        }
        .accessibilityHidden(true)
        .onAppear { breathe(reduceMotion) }
        .onChange(of: reduceMotion) { _, reduced in breathe(reduced) }
    }

    private func breathe(_ reduced: Bool) {
        var settle = Transaction()
        settle.disablesAnimations = true
        withTransaction(settle) { breathing = false }
        guard !reduced else { return }
        withAnimation(.easeInOut(duration: 1).repeatForever(autoreverses: true)) { // design-lint: allow ambient recording pulse
            breathing = true
        }
    }
}

/// Live recording indicator dot in the top status pill.
private struct VoiceCaptureLiveDot: View {
    let color: Color
    let side: CGFloat
    let pulses: Bool

    @State private var dimmed = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: side, height: side)
            .opacity(pulses && dimmed ? 0.35 : 1)
            .onAppear { updatePulse(pulses) }
            .onChange(of: pulses) { _, active in updatePulse(active) }
    }

    private func updatePulse(_ active: Bool) {
        var settle = Transaction()
        settle.disablesAnimations = true
        withTransaction(settle) { dimmed = false }
        guard active else { return }
        withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { // design-lint: allow ambient recording pulse
            dimmed = true
        }
    }
}
