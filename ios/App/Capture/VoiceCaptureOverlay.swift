import AtumChat
import SwiftUI

/// The full-screen voice capture screen (`REQ-W5A-ACTION-BUTTON-FULLSCREEN-01` /
/// `REQ-W5A-NAV-HERO-FABLE-UX-01`). One screen serves the Action Button, nav
/// hero, Control Center / Lock Screen control, and Siri shortcut.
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
///   exact `captureID` from 10 s onwards.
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

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .largeTitle) private var timerSize: CGFloat = 56
    @ScaledMetric(relativeTo: .largeTitle) private var finishBadgeSide: CGFloat = 88
    @ScaledMetric(relativeTo: .largeTitle) private var startingRingSide: CGFloat = 112
    @State private var pendingDiscardCaptureID: UUID?
    @State private var announcedWarningCaptureID: UUID?

    private var kit: AtumKit { design.kit }
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var copy: CaptureCopy { CaptureCopy(design: design) }
    private var canDiscard: Bool { cancel != nil && phase.activeCaptureID != nil }
    private var activeDestination: CaptureDestination? {
        selectedDestination ?? destinations.first
    }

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
                    Text(copy.overlayDiscard)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                }
                .buttonStyle(AtumKitButtonStyle(kind: .glass, height: .regular))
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

    private func recordingBody(shown: TimeInterval, warns: Bool, showOrb: Bool,
                               fillsHeight: Bool) -> some View {
        let spacing = dynamicTypeSize.isAccessibilitySize ? kit.space(.s3) : kit.space(.s5)
        return VStack(spacing: spacing) {
            if fillsHeight { Spacer(minLength: kit.space(.s2)) }
            VStack(spacing: dynamicTypeSize.isAccessibilitySize ? kit.space(.s3) : kit.space(.s4)) {
                if showOrb {
                    ZStack {
                        VoiceCaptureAudioHalo(design: design, audioLevel: audioLevel,
                                              warns: warns, reduceMotion: reduceMotion)
                        VoiceCaptureMicBadge(design: design, size: .overlay)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                VStack(spacing: kit.space(.s2)) {
                    timer(shown: shown, warns: warns)
                    Text(warns ? copy.overlayWarning : copy.overlayLimit)
                        .font(kit.font(.callout))
                        .foregroundStyle(warns ? kit.color(.warn, scheme: scheme) : atum.color(.soft, scheme: scheme))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("capture.overlay.caption")
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            if fillsHeight { Spacer(minLength: kit.space(.s3)) }
            stopControls
        }
        .padding(.horizontal, kit.space(.s4))
        .padding(.bottom, kit.space(.s5))
        .frame(maxWidth: .infinity)
    }

    private var startingView: some View {
        ViewThatFits(in: .vertical) {
            startingBody(showOrb: true, fillsHeight: true)
            ScrollView(.vertical, showsIndicators: false) {
                startingBody(showOrb: false, fillsHeight: false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func startingBody(showOrb: Bool, fillsHeight: Bool) -> some View {
        let spacing = dynamicTypeSize.isAccessibilitySize ? kit.space(.s3) : kit.space(.s5)
        return VStack(spacing: spacing) {
            if fillsHeight { Spacer(minLength: kit.space(.s2)) }
            VStack(spacing: dynamicTypeSize.isAccessibilitySize ? kit.space(.s3) : kit.space(.s4)) {
                if showOrb {
                    ZStack {
                        Circle()
                            .stroke(kit.color(.line2, scheme: scheme), lineWidth: kit.space(.s1))
                            .frame(width: min(startingRingSide, 160), height: min(startingRingSide, 160))
                        VoiceCaptureMicBadge(design: design, size: .overlay)
                    }
                    .accessibilityHidden(true)
                }
                VStack(spacing: kit.space(.s2)) {
                    timer(shown: 0, warns: false)
                    Text(copy.overlayStarting)
                        .font(kit.font(.callout))
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("capture.overlay.status")
                }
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
            .accessibilityHidden(true)
        }
        .padding(.horizontal, kit.space(.s4))
        .padding(.bottom, kit.space(.s5))
        .frame(maxWidth: .infinity)
    }

    private var savingView: some View {
        VStack(spacing: kit.space(.s5)) {
            Spacer(minLength: kit.space(.s4))
            VoiceCaptureMicBadge(design: design, size: .overlay)
                .opacity(0.85)
            ProgressView()
            caption(copy.saving, font: .title3.weight(.semibold))
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .accessibilityIdentifier("capture.overlay.status")
            Spacer(minLength: kit.space(.s4))
        }
        .padding(.horizontal, kit.space(.s4))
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
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(summaryLabel)
            .accessibilityIdentifier("capture.overlay.status")

            if !phase.autoDismisses {
                VStack(spacing: kit.space(.s3)) {
                    if (result == .failed && hasLocalCopy) || [.sent, .savedOnPhone, .sending, .needsAction].contains(result),
                       let onOpenVoiceCaptureSettings {
                        Button {
                            onOpenVoiceCaptureSettings()
                        } label: {
                            Text(copy.overlayFailedOpenVoiceCapture)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                        }
                        .buttonStyle(AtumKitButtonStyle(kind: .primary, height: .primary))
                        .accessibilityIdentifier("capture.overlay.openVoiceCapture")
                    } else if [.micBusy, .failed].contains(result), let onRetry {
                        Button {
                            onRetry()
                        } label: {
                            Text(copy.overlayTryAgain)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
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
                            }
                            .buttonStyle(AtumKitButtonStyle(kind: .plain, height: .regular))
                            .accessibilityIdentifier("capture.overlay.openRecordings")
                        }
                    }

                    Button {
                        onFinished()
                    } label: {
                        Text(copy.dismiss)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    }
                    .buttonStyle(AtumKitButtonStyle(kind: .secondary, height: .regular))
                    .accessibilityIdentifier("capture.overlay.dismiss")
                }
                .padding(.top, kit.space(.s2))
            }
            if fillsHeight { Spacer(minLength: kit.space(.s4)) }
        }
        .padding(.horizontal, kit.space(.s5))
        .padding(.bottom, kit.space(.s5))
        .frame(maxWidth: .infinity)
    }

    private var stopControls: some View {
        VStack(spacing: kit.space(.s2)) {
            Button {
                stopIfRecording()
            } label: {
                HStack(spacing: kit.space(.s2)) {
                    Image(design.symbol("StopFilled"))
                        .font(kit.font(.caption))
                        .foregroundStyle(kit.color(.danger, scheme: scheme))
                        .accessibilityHidden(true)
                    Text(copy.overlayInstruction)
                        .font(kit.font(.bodyStrong))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .buttonStyle(AtumKitButtonStyle(kind: .primary, height: .primary))
            .accessibilityLabel(copy.stopSend)
            .accessibilityHint(stopAccessibilityHint)
            .accessibilityIdentifier("capture.overlay.stop")
            .accessibilitySortPriority(3)

            if showsActionButtonHint {
                Text(copy.overlayActionButtonHint)
                    .font(kit.font(.callout))
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private func finishedBadge(for result: CaptureActivityState.Phase) -> some View {
        let side = min(finishBadgeSide, dynamicTypeSize.isAccessibilitySize ? 96 : 120)
        let (glyph, fillRole, inkRole): (AtumGlyph, AtumKit.ColorRole, AtumKit.ColorRole) = switch result {
        case .sent: (.checkCircle, .okFill, .ok)
        case .savedOnPhone, .sending: (.clock, .fillQuiet, .ink)
        case .tooShort, .needsAction: (.alertCircle, .warnFill, .warn)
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
            return copy.overlayInstruction + ", " + copy.overlayActionButtonHint
        }
        return copy.overlayInstruction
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

/// In-place setup and blocked states mounted directly inside the single
/// scene-local capture window so the user resolves permissions, consent, or
/// Live Activity requirements without being redirected to Settings.
struct VoiceCaptureAttentionOverlay: View {
    struct Actions {
        var allowMicrophone: (@MainActor () async -> Void)?
        var completeSetup: (@MainActor () async -> Bool)?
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
    @State private var isBusy = false
    @State private var setupFailed = false

    private var kit: AtumKit { design.kit }
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var copy: CaptureCopy { CaptureCopy(design: design) }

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
        .onChange(of: attention.id) { _, _ in
            isBusy = false
            setupFailed = false
        }
    }

    private func bodyStack(fillsHeight: Bool) -> some View {
        VStack(spacing: kit.space(.s5)) {
            if fillsHeight { Spacer(minLength: kit.space(.s4)) }
            VoiceCaptureMicBadge(design: design, size: .overlay)
            VStack(spacing: kit.space(.s2)) {
                Text(heading)
                    .font(kit.font(.title))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text(message)
                    .font(kit.font(.callout))
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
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
            actionButtons
            if fillsHeight { Spacer(minLength: kit.space(.s4)) }
        }
        .padding(.horizontal, kit.space(.s5))
        .padding(.vertical, kit.space(.s4))
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var actionButtons: some View {
        VStack(spacing: kit.space(.s3)) {
            switch attention.reason {
            case .microphoneUndetermined:
                if let allowMicrophone = actions.allowMicrophone {
                    asyncPrimaryButton(copy.micAllow, id: "capture.attention.allowMic") {
                        await allowMicrophone()
                    }
                }
                dismissButton(kind: .secondary)

            case .needsSetup:
                if let completeSetup = actions.completeSetup {
                    asyncPrimaryButton(setupFailed ? copy.overlayTryAgain : copy.overlaySetupAllowAndStart,
                                       id: "capture.attention.allowAndStart") {
                        setupFailed = false
                        let ok = await completeSetup()
                        if !ok { setupFailed = true }
                    }
                }
                dismissButton(kind: .secondary)

            case .microphoneDenied:
                if let openSettings = actions.openSystemSettings {
                    Button {
                        openSettings()
                    } label: {
                        Text(copy.openSettings)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                    }
                    .buttonStyle(AtumKitButtonStyle(kind: .primary, height: .primary))
                    .accessibilityIdentifier("capture.attention.openSettings")
                }
                dismissButton(kind: .secondary)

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
                    }
                    .buttonStyle(AtumKitButtonStyle(kind: .secondary, height: .regular))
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
                }
                .buttonStyle(AtumKitButtonStyle(kind: .plain, height: .regular))
                .accessibilityIdentifier("capture.attention.openRecordings")
            }
        }
    }

    private func asyncPrimaryButton(_ title: String, id: String,
                                    action: @escaping @MainActor () async -> Void) -> some View {
        Button {
            guard !isBusy else { return }
            isBusy = true
            Task {
                await action()
                isBusy = false
            }
        } label: {
            HStack(spacing: kit.space(.s2)) {
                if isBusy { ProgressView().controlSize(.small) }
                Text(title)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
            }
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
        }
        .buttonStyle(AtumKitButtonStyle(kind: kind, height: kind == .primary ? .primary : .regular))
        .accessibilityIdentifier("capture.attention.dismiss")
    }

    private var heading: String {
        switch attention.reason {
        case .needsSetup: copy.overlaySetupTranscriptionTitle
        case .roomUnavailable: copy.roomUnavailable
        default: copy.title
        }
    }

    private var message: String {
        switch attention.reason {
        case .signedOut: copy.signedOut
        case .microphoneUndetermined: copy.overlaySetupMicPrompt
        case .microphoneDenied: copy.micDenied
        case .needsSetup: copy.overlaySetupTranscriptionBody
        case .roomUnavailable: copy.overlaySetupNoCloudAssistant
        case .liveActivitiesDisabled, .activityStartFailed: copy.overlaySetupLiveActivities
        }
    }
}

/// Level-reactive ring and soft aura around the mic badge while recording.
/// Under Reduce Motion, the ring keeps a fixed size and only its opacity
/// tracks the live microphone level.
private struct VoiceCaptureAudioHalo: View {
    let design: LiveDesign
    let audioLevel: Double
    let warns: Bool
    let reduceMotion: Bool

    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .largeTitle) private var side: CGFloat = 96

    private var clampedLevel: Double { min(1, max(0, audioLevel)) }
    private var quantizedLevel: Int { Int((clampedLevel * 20).rounded()) }
    private var baseSide: CGFloat { min(side, 144) }

    var body: some View {
        let accent = design.kit.color(warns ? .warn : .danger, scheme: scheme)
        ZStack {
            Circle()
                .fill(accent.opacity(0.08 + clampedLevel * 0.22))
                .frame(width: baseSide, height: baseSide)
                .scaleEffect(reduceMotion ? 1.24 : (1.14 + clampedLevel * 0.42))
                .motion(.quick, value: quantizedLevel)

            Circle()
                .stroke(accent, lineWidth: design.kit.space(.s1))
                .frame(width: baseSide, height: baseSide)
                .scaleEffect(reduceMotion ? 1.12 : (1.08 + clampedLevel * 0.22))
                .opacity(0.45 + clampedLevel * 0.55)
                .motion(.quick, value: quantizedLevel)
        }
        .accessibilityHidden(true)
    }
}
