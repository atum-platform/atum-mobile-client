import AtumChat
import SwiftUI

/// The in-app recording overlay (action-button-voice §3.4; lane C3). While a
/// capture records with Atum in the foreground, AppRoot (I1) presents it as a
/// full-screen cover above every presentation. The whole screen is one button
/// and one accessibility element: a tap anywhere, or VoiceOver's activate,
/// stops and sends through `CaptureController.stopAndSend(_, .inAppOverlay)`.
/// After the stop it shows saving, then sent or saved on iPhone for 1.5 s,
/// then asks to be dismissed. Opening Atum never starts or sends anything.
struct VoiceCaptureOverlay: View {
    /// What the overlay draws, from the controller's state.
    enum Phase: Equatable, Sendable {
        case recording(startedAt: Date)
        case saving
        case finished(CaptureActivityState.Phase)

        /// The controller's state as an overlay phase; nil when there is no
        /// capture to show (idle, or still starting).
        @MainActor init?(_ state: CaptureController.State) {
            switch state {
            case .idle, .starting: return nil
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
    /// Stops and sends the current capture; the controller ignores a stale or second stop.
    let stop: () -> Void
    /// Called once a finished phase has been shown for `finishedHold`.
    var onFinished: () -> Void = {}

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .largeTitle) private var timerSize: CGFloat = 56

    private var kit: AtumKit { design.kit }
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var copy: CaptureCopy { CaptureCopy(design: design) }
    private var isRecording: Bool { if case .recording = phase { true } else { false } }

    var body: some View {
        // Not a SwiftUI `Button`: a Button keeps `.isButton` in every phase
        // and its label's texts stay visible to accessibility under
        // `.ignore`. One plain element is a button only while there is
        // something to stop (`OverlayAccessibility`). The tap belongs
        // to the backdrop, which fills the safe areas too, so a touch under
        // the status bar or by the home indicator still stops: the whole
        // screen is the control (§3.4). The words and the mic hold no
        // controls, so touches on them fall through to the backdrop.
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
            .background {
                atum.color(.cell, scheme: scheme).opacity(0.96)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture(perform: stopIfRecording)
            }
            .modifier(OverlayAccessibility(isRecording: isRecording, label: accessibilityLabel,
                                           hint: copy.overlayInstruction, stop: { stopIfRecording() }))
            .task(id: phase) {
                guard case .finished = phase else { return }
                try? await Task.sleep(for: Self.finishedHold)
                guard !Task.isCancelled else { return }
                onFinished()
            }
    }

    private func stopIfRecording() {
        if isRecording { stop() }
    }

    private var content: some View {
        VStack(spacing: kit.space(.s5)) {
            Spacer(minLength: kit.space(.s4))
            ZStack {
                if isRecording { VoiceCaptureOverlayPulse(design: design, reduceMotion: reduceMotion) }
                VoiceCaptureMicBadge(design: design, size: .overlay)
            }
            switch phase {
            case let .recording(startedAt):
                TimelineView(.periodic(from: startedAt, by: 1)) { context in
                    timer(elapsed: max(0, context.date.timeIntervalSince(startedAt)))
                }
                // A TimelineView's content escapes the overlay's `.ignore`
                // and surfaced as its own element; the time is on the screen,
                // VoiceOver reads the one "Stop and send" element.
                .accessibilityHidden(true)
                caption(copy.overlayLimit, font: kit.font(.callout))
                    .accessibilityIdentifier("capture.overlay.limit")
                caption(copy.overlayInstruction, font: .title3)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .accessibilityIdentifier("capture.overlay.instruction")
            case .saving:
                ProgressView()
                caption(copy.saving, font: .title3)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
            case let .finished(result):
                caption(title(result), font: .title3.weight(.semibold))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                if let detail = detail(result) { caption(detail, font: kit.font(.callout)) }
            }
            Spacer(minLength: kit.space(.s4))
        }
        .padding(.horizontal, kit.space(.s4))
        .frame(maxWidth: .infinity)
    }

    private func timer(elapsed: TimeInterval) -> some View {
        let shown = min(elapsed, Self.maximumSeconds)
        let warns = shown >= Self.warningSeconds
        return Text(Self.clock(shown))
            .font(.system(size: min(timerSize, 112), weight: .semibold)) // design-lint: allow §3.4 timer, 56 pt scaled by Dynamic Type
            .monospacedDigit()
            .foregroundStyle(warns ? kit.color(.warn, scheme: scheme) : atum.color(.ink, scheme: scheme))
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .accessibilityIdentifier("capture.overlay.timer")
            .accessibilityHidden(true)
    }

    private func caption(_ text: String, font: Font) -> some View {
        Text(text)
            .font(font)
            .foregroundStyle(atum.color(.soft, scheme: scheme))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 0.7 : 1)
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
        case .recording: copy.stopSend
        case .saving: copy.saving
        case let .finished(result): [title(result), detail(result)].compactMap { $0 }.joined(separator: ", ")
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

/// The overlay's one accessibility element. While recording it is a button
/// whose activate stops; after the stop it is a different, plain element that
/// only announces saving or sent. Toggling the trait on one element is not
/// enough: `accessibilityAddTraits([])` after `.isButton` leaves XCTest and
/// VoiceOver with a button, so the two phases are two branches.
private struct OverlayAccessibility: ViewModifier {
    let isRecording: Bool
    let label: String
    let hint: String
    let stop: @MainActor () -> Void

    func body(content: Content) -> some View {
        if isRecording {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
                .accessibilityHint(hint)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { stop() }
                .accessibilityIdentifier("capture.overlay")
        } else {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(label)
                .accessibilityRemoveTraits(.isButton)
                .accessibilityIdentifier("capture.overlay")
        }
    }
}

/// The ring around the mic while recording. It breathes once a second; under
/// Reduce Motion it stays still.
private struct VoiceCaptureOverlayPulse: View {
    let design: LiveDesign
    let reduceMotion: Bool

    @Environment(\.colorScheme) private var scheme
    @State private var expanded = false
    @ScaledMetric(relativeTo: .largeTitle) private var side: CGFloat = 96

    var body: some View {
        Circle()
            .stroke(design.kit.color(.danger, scheme: scheme), lineWidth: design.kit.space(.s1))
            .frame(width: min(side, 144), height: min(side, 144))
            .scaleEffect(expanded ? 1.28 : 1.12)
            .opacity(expanded ? 0.35 : 1)
            .accessibilityHidden(true)
            .onAppear { breathe(reduceMotion) }
            .onChange(of: reduceMotion) { _, reduced in breathe(reduced) }
    }

    private func breathe(_ reduced: Bool) {
        // Settle at rest without animating, so turning Reduce Motion on mid-
        // recording stops the repeating loop instead of easing back into it.
        var settle = Transaction()
        settle.disablesAnimations = true
        withTransaction(settle) { expanded = false }
        guard !reduced else { return }
        // An ambient loop, not a state change, so it has no motion token (§3.3: 1 ↔ 0.35, 1.0 s).
        withAnimation(.easeInOut(duration: 1).repeatForever(autoreverses: true)) { // design-lint: allow ambient recording pulse
            expanded = true
        }
    }
}
