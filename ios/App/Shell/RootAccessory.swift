import AtumChat
import SwiftUI

// RD-4: the root bar's bottom accessory and the voice capture provider that
// fills it. Lane A mounts it (S1 settles `tabViewBottomAccessory` on 26.0 /
// `isEnabled:` on 26.1 / UIKit `bottomAccessory`); nothing here mounts itself,
// touches delivery, or changes what Recordings can do.
//
// Mount sketch (lane A, inside the shell where `\.voiceCaptureSettings` is set):
//
//     let providers: [any RootAccessoryProvider] = [CaptureTransferAccessory(
//         model: voiceCaptureSettings, design: design, personalSpace: scope == .personal)]
//     TimelineView(.explicit(RootAccessory.schedule(providers, now: .now))) { context in
//         if let item = RootAccessory.current(providers, now: context.date) {
//             RootAccessory(design: design, item: item) { route in
//                 if route == .recordings { router.presentSettings(<Settings › Voice capture>) }
//             }
//         }
//     }
//
// With no item the accessory is not drawn at all (never an empty capsule).

/// One accessory line: glyph, title, and in the expanded placement either the
/// measured bar or a one-line detail. The whole line is one button.
struct RootAccessory: View {
    let design: LiveDesign
    let item: RootAccessoryItem
    let open: (RootAccessoryItem.Route) -> Void

    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    /// The most urgent unexpired item across `providers` at `now`.
    @MainActor
    static func current(_ providers: [any RootAccessoryProvider], now: Date) -> RootAccessoryItem? {
        RootAccessoryItem.choose(providers.map { $0.accessoryItem(now: now) }, now: now)
    }

    /// Dates the choice can change by time alone (a brief report expiring);
    /// state changes re-render through observation.
    @MainActor
    static func schedule(_ providers: [any RootAccessoryProvider], now: Date) -> [Date] {
        RootAccessoryItem.nextExpiry(providers.map { $0.accessoryItem(now: now) }, after: now).map { [$0] } ?? []
    }

    var body: some View {
        let expanded = placement != .inline
        Button { open(item.route) } label: {
            HStack(spacing: design.kit.space(.s2)) {
                Image(design.symbol(item.glyph))
                    .font(.body.weight(.medium))
                    .foregroundStyle(item.priority == .attention ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: design.kit.space(.s1)) {
                    Text(item.title)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    if expanded, let fraction = item.fraction {
                        ProgressView(value: fraction)
                            .accessibilityHidden(true)
                    } else if expanded, let detail = item.detail {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, design.kit.space(.s3))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.detail.map { item.title + ", " + $0 } ?? item.title)
        .accessibilityValue(item.fraction.map { Text($0, format: .percent.precision(.fractionLength(0))) } ?? Text(""))
        .accessibilityAddTraits(.isButton)
        .accessibilityShowsLargeContentViewer {
            Label { Text(item.title) } icon: { Image(design.symbol(item.glyph)) }
        }
        .accessibilityIdentifier("root.accessory." + item.id)
    }
}

// MARK: - Voice capture provider

/// Voice recordings' line in the accessory, from the owner-bound Recordings
/// model the shell already carries (`\.voiceCaptureSettings`, built from
/// `LiveAppModel.voiceCaptureHistory`). Existing wording only.
@MainActor
struct CaptureTransferAccessory: RootAccessoryProvider {
    /// Nil when no account is resolved: nothing is shown.
    let model: VoiceCaptureSettingsModel?
    let design: LiveDesign
    /// Capture status is personal; a company space shows none (A10).
    let personalSpace: Bool
    /// The attempt delivery is uploading and its measured bytes (A7). Nil
    /// until the upload hook exists; then no fraction is ever drawn.
    var liveAttempt: CaptureUploadAttempt? = nil
    var measurement: CaptureUploadMeasurement? = nil

    func accessoryItem(now: Date) -> RootAccessoryItem? {
        guard personalSpace, let model,
              let status = CaptureTransferStatus.project(model.shownState, now: now,
                                                         cancelled: model.cancelled, liveAttempt: liveAttempt,
                                                         measurement: measurement) else { return nil }
        return Self.item(status, state: model.state, copy: CaptureCopy(design: design))
    }

    /// The mark's badge input for lane A (D7).
    var badge: CaptureMarkBadge {
        guard personalSpace, let model else { return .none }
        return CaptureTransferStatus.badge(model.state, liveAttempt: liveAttempt, measurement: measurement)
    }

    static func item(_ status: CaptureTransferStatus, state: VoiceCaptureSettingsState,
                     copy: CaptureCopy) -> RootAccessoryItem {
        let id = "capture." + status.kind
        switch status {
        case let .actionNeeded(count):
            return RootAccessoryItem(id: id, priority: .attention, glyph: AtumGlyph.alertCircle.rawValue,
                                     title: copy.statusNeedsAction(count), route: .recordings)
        case let .needsConfirmation(count):
            return RootAccessoryItem(id: id, priority: .attention, glyph: AtumGlyph.alertCircle.rawValue,
                                     title: copy.statusConfirm(count), route: .recordings)
        case let .uploading(_, fraction):
            return RootAccessoryItem(id: id, priority: .active, glyph: AtumGlyph.arrowUpRight.rawValue,
                                     title: copy.recordingSending, route: .recordings, fraction: fraction)
        case .confirming:
            return RootAccessoryItem(id: id, priority: .active, glyph: AtumGlyph.clock.rawValue,
                                     title: copy.recordingChecking, route: .recordings)
        case let .waiting(count, recovered):
            return RootAccessoryItem(id: id, priority: .pending, glyph: AtumGlyph.clock.rawValue,
                                     title: copy.statusWaiting(count),
                                     detail: recovered > 0 ? copy.recovered(recovered) : nil, route: .recordings)
        case .processing:
            return RootAccessoryItem(id: id, priority: .report, glyph: AtumGlyph.clock.rawValue,
                                     title: copy.recordingProcessing, route: .recordings,
                                     expiresAt: status.expiresAt)
        case let .delivered(assistant, result, _):
            let agent = assistant.map(state.agentName)
            let detail: String? = switch result {
            case .notReported: copy.recordingProcessingUnknown(agent)
            case .processed: copy.recordingProcessed
            case .failed: copy.recordingProcessingFailed
            case .needsConfirmation: copy.recordingNeedsConfirmation
            case .ended: nil
            }
            return RootAccessoryItem(id: id, priority: .report, glyph: AtumGlyph.checkCircle.rawValue,
                                     title: copy.recordingDelivered(agent), detail: detail, route: .recordings,
                                     expiresAt: status.expiresAt)
        }
    }
}

extension CaptureTransferStatus {
    /// Stable per case, for the accessibility identifier and UI tests.
    var kind: String {
        switch self {
        case .actionNeeded: "actionNeeded"
        case .needsConfirmation: "needsConfirmation"
        case .uploading: "uploading"
        case .confirming: "confirming"
        case .waiting: "waiting"
        case .processing: "processing"
        case .delivered: "delivered"
        }
    }
}

extension VoiceCaptureSettingsModel {
    /// The state as the page shows it: a confirmation answered here is gone
    /// before the next status poll agrees (as `summary` counts it).
    var shownState: VoiceCaptureSettingsState {
        var shown = state
        shown.confirmations = confirmations
        return shown
    }
}
