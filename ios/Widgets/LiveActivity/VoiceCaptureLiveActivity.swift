import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

/// Capture limits (action-button-voice.md §3.3). The warning colour starts at 1,770 s (29:30).
enum VoiceCaptureTiming {
    static let limit: TimeInterval = 1_800
    static let warningAfter: TimeInterval = 1_770

    /// The app should request the activity with `staleDate = warningDate(startedAt:)`: WidgetKit
    /// re-renders a stale activity, which is how the timer turns to the warning colour with no
    /// push and no per-second update.
    static func warningDate(startedAt: Date) -> Date { startedAt.addingTimeInterval(warningAfter) }

    static func isWarning(_ state: VoiceCaptureAttributes.ContentState, isStale: Bool, now: Date) -> Bool {
        state.phase == .recording && (isStale || now >= warningDate(startedAt: state.startedAt))
    }

    /// `Text(timerInterval:)` needs an ordered range even if the app sends inconsistent dates.
    static func timerRange(_ state: VoiceCaptureAttributes.ContentState) -> ClosedRange<Date> {
        state.startedAt...max(state.startedAt, state.endsAt)
    }

    /// Compact and minimal Island taps: the app stops only the current recording with this ID.
    static func stopURL(captureID: String) -> URL? {
        guard let id = UUID(uuidString: captureID) else { return nil }
        return URL(string: "atum-capture://stop?id=\(id.uuidString.lowercased())")
    }

    /// Every other phase opens that recording's status in Settings › Voice capture,
    /// where a held recording's recovery controls live.
    static func statusURL(captureID: String) -> URL? {
        guard let id = UUID(uuidString: captureID) else { return nil }
        return URL(string: "atum-capture://status?id=\(id.uuidString.lowercased())")
    }

    static func url(captureID: String, stops: Bool) -> URL? {
        stops ? stopURL(captureID: captureID) : statusURL(captureID: captureID)
    }
}

/// Per-phase copy and affordances (action-button-voice.md §3.3 table).
struct VoiceCapturePresentation: Equatable {
    /// Gate V1 row 6 decides this: when iOS asks for Face ID/passcode before a Live Activity
    /// button runs on a locked phone, line 2 becomes `capture.la.tapToSendUnlock`.
    static let stopNeedsUnlock = false

    let title: LocalizedStringResource
    let detail: LocalizedStringResource?
    let showsTimer: Bool
    let glyph: WidgetGlyph
    /// Only a recording capture can be stopped; every other phase is a status card.
    let stops: Bool

    static func phase(_ phase: VoiceCaptureAttributes.ContentState.Phase) -> VoiceCapturePresentation {
        switch phase {
        case .recording:
            VoiceCapturePresentation(
                title: CaptureIntentCopy.recording,
                detail: stopNeedsUnlock ? CaptureIntentCopy.tapToSendUnlock : CaptureIntentCopy.tapToSend,
                showsTimer: true, glyph: .microphone, stops: true)
        case .saving:
            VoiceCapturePresentation(title: CaptureIntentCopy.saving, detail: nil, showsTimer: false,
                                     glyph: .microphone, stops: false)
        case .sent:
            VoiceCapturePresentation(title: CaptureIntentCopy.sent, detail: CaptureIntentCopy.sentDetail,
                                     showsTimer: false, glyph: .check, stops: false)
        case .savedOnPhone:
            VoiceCapturePresentation(title: CaptureIntentCopy.savedOnPhone, detail: CaptureIntentCopy.savedOnPhoneDetail,
                                     showsTimer: false, glyph: .clock, stops: false)
        case .sending:
            VoiceCapturePresentation(title: CaptureIntentCopy.sending, detail: CaptureIntentCopy.sendingDetail,
                                     showsTimer: false, glyph: .clock, stops: false)
        case .needsAction:
            VoiceCapturePresentation(title: CaptureIntentCopy.needsAction, detail: CaptureIntentCopy.needsActionDetail,
                                     showsTimer: false, glyph: .microphone, stops: false)
        case .tooShort:
            VoiceCapturePresentation(title: CaptureIntentCopy.tooShort, detail: nil, showsTimer: false,
                                     glyph: .microphone, stops: false)
        case .micBusy:
            VoiceCapturePresentation(title: CaptureIntentCopy.micBusy, detail: nil, showsTimer: false,
                                     glyph: .microphone, stops: false)
        case .failed:
            VoiceCapturePresentation(title: CaptureIntentCopy.failed, detail: nil, showsTimer: false,
                                     glyph: .microphone, stops: false)
        }
    }
}

enum VoiceCaptureMetrics {
    static let inset: CGFloat = 16
    static let badge: CGFloat = 36
    static let badgeGlyph: CGFloat = 18
    static let compactGlyph: CGFloat = 14
    static let dot: CGFloat = 8
    static let rowSpacing: CGFloat = 12
    static let lineSpacing: CGFloat = 2
    static let titleSpacing: CGFloat = 4
    static let compactTimerWidth: CGFloat = 56
    static let compactTimerScale: CGFloat = 0.75
}

struct VoiceCaptureLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: VoiceCaptureAttributes.self) { context in
            VoiceCaptureLockScreenView(captureID: context.attributes.captureID, state: context.state,
                                       isStale: context.isStale)
                .activityBackgroundTint(WidgetPalette.cell)
                .activitySystemActionForegroundColor(WidgetPalette.ink)
        } dynamicIsland: { context in
            let state = context.state
            let captureID = context.attributes.captureID
            let presentation = VoiceCapturePresentation.phase(state.phase)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VoiceCaptureStopButton(captureID: captureID, fromDynamicIsland: true, enabled: presentation.stops) {
                        VoiceCaptureBadge(phase: state.phase)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VoiceCaptureStopButton(captureID: captureID, fromDynamicIsland: true, enabled: presentation.stops) {
                        if presentation.showsTimer {
                            VoiceCaptureTimerText(state: state, isStale: context.isStale)
                        }
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VoiceCaptureStopButton(captureID: captureID, fromDynamicIsland: true, enabled: presentation.stops) {
                        VoiceCaptureLines(state: state, isStale: context.isStale, showsTimer: false)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } compactLeading: {
                VoiceCaptureCompactGlyph(phase: state.phase)
            } compactTrailing: {
                if presentation.showsTimer {
                    // `30:00` and larger Dynamic Type scale down rather than truncate.
                    VoiceCaptureTimerText(state: state, isStale: context.isStale)
                        .minimumScaleFactor(VoiceCaptureMetrics.compactTimerScale)
                        .frame(maxWidth: VoiceCaptureMetrics.compactTimerWidth)
                } else {
                    presentation.glyph.image(size: VoiceCaptureMetrics.compactGlyph)
                        .foregroundStyle(WidgetPalette.ink)
                }
            } minimal: {
                VoiceCaptureCompactGlyph(phase: state.phase)
            }
            .widgetURL(VoiceCaptureTiming.url(captureID: captureID, stops: presentation.stops))
            .keylineTint(WidgetPalette.danger)
        }
    }
}

/// Lock Screen / banner: one Stop-and-send button while recording, a status card otherwise.
struct VoiceCaptureLockScreenView: View {
    let captureID: String
    let state: VoiceCaptureAttributes.ContentState
    let isStale: Bool

    var body: some View {
        let presentation = VoiceCapturePresentation.phase(state.phase)
        VoiceCaptureStopButton(captureID: captureID, fromDynamicIsland: false, enabled: presentation.stops) {
            HStack(spacing: VoiceCaptureMetrics.rowSpacing) {
                VoiceCaptureBadge(phase: state.phase)
                VoiceCaptureLines(state: state, isStale: isStale, showsTimer: presentation.showsTimer)
                Spacer(minLength: 0)
            }
            .padding(VoiceCaptureMetrics.inset)
        }
        .widgetURL(presentation.stops ? nil : VoiceCaptureTiming.statusURL(captureID: captureID))
    }
}

/// Wraps content in `Button(intent: VoiceCaptureStopIntent)` only while recording.
struct VoiceCaptureStopButton<Label: View>: View {
    let captureID: String
    let fromDynamicIsland: Bool
    let enabled: Bool
    @ViewBuilder var label: Label

    var body: some View {
        if enabled {
            Button(intent: VoiceCaptureStopIntent(captureID: captureID, fromDynamicIsland: fromDynamicIsland)) {
                label.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(CaptureIntentCopy.stopSend))
        } else {
            label
        }
    }
}

struct VoiceCaptureLines: View {
    let state: VoiceCaptureAttributes.ContentState
    let isStale: Bool
    let showsTimer: Bool

    var body: some View {
        let presentation = VoiceCapturePresentation.phase(state.phase)
        VStack(alignment: .leading, spacing: VoiceCaptureMetrics.lineSpacing) {
            HStack(spacing: VoiceCaptureMetrics.titleSpacing) {
                Text(presentation.title)
                    .font(.headline)
                    .foregroundStyle(WidgetPalette.ink)
                    .lineLimit(1)
                if showsTimer {
                    Text(verbatim: "·").font(.headline).foregroundStyle(WidgetPalette.muted)
                    VoiceCaptureTimerText(state: state, isStale: isStale)
                }
            }
            if let detail = presentation.detail {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(WidgetPalette.muted)
                    .lineLimit(1)
            }
        }
    }
}

struct VoiceCaptureTimerText: View {
    let state: VoiceCaptureAttributes.ContentState
    let isStale: Bool

    var body: some View {
        Text(timerInterval: VoiceCaptureTiming.timerRange(state), countsDown: false)
            .font(.headline.monospacedDigit())
            .foregroundStyle(VoiceCaptureTiming.isWarning(state, isStale: isStale, now: Date())
                             ? WidgetPalette.danger : WidgetPalette.ink)
            .multilineTextAlignment(.trailing)
            .lineLimit(1)
    }
}

/// The 36 pt accent circle with the phase glyph, and the recording dot.
struct VoiceCaptureBadge: View {
    let phase: VoiceCaptureAttributes.ContentState.Phase

    var body: some View {
        let glyph = VoiceCapturePresentation.phase(phase).glyph
        Circle()
            .fill(WidgetPalette.ink)
            .frame(width: VoiceCaptureMetrics.badge, height: VoiceCaptureMetrics.badge)
            .overlay {
                glyph.image(size: VoiceCaptureMetrics.badgeGlyph).foregroundStyle(WidgetPalette.onInk)
            }
            .overlay(alignment: .topTrailing) {
                if phase == .recording { VoiceCaptureRecordingDot() }
            }
            .accessibilityHidden(true)
    }
}

/// Compact leading and minimal: red dot + mic while recording, the phase glyph otherwise.
struct VoiceCaptureCompactGlyph: View {
    let phase: VoiceCaptureAttributes.ContentState.Phase

    var body: some View {
        HStack(spacing: VoiceCaptureMetrics.titleSpacing) {
            if phase == .recording { VoiceCaptureRecordingDot() }
            // Only recording is red; `.sent` (check) and `.savedOnPhone` (clock) are not alarms.
            VoiceCapturePresentation.phase(phase).glyph.image(size: VoiceCaptureMetrics.compactGlyph)
                .foregroundStyle(phase == .recording ? WidgetPalette.danger : WidgetPalette.ink)
        }
        .accessibilityHidden(true)
    }
}

/// 8 pt red dot that pulses while recording; static with Reduce Motion.
struct VoiceCaptureRecordingDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: "circle.fill")
            .resizable()
            .frame(width: VoiceCaptureMetrics.dot, height: VoiceCaptureMetrics.dot)
            .foregroundStyle(WidgetPalette.danger)
            .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
            .accessibilityHidden(true)
    }
}
