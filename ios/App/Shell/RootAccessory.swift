import AtumChat
import SwiftUI

// RD-4: the root bar's bottom accessory and the voice capture provider that
// fills it. `RootTabs` mounts it through `RootAccessoryMount`; nothing here
// touches delivery or changes what Recordings can do. With no item the
// accessory is not drawn at all (never an empty capsule).

/// Mounts the bar's bottom accessory (`tabViewBottomAccessory(isEnabled:)`,
/// iOS 26.1) only while a provider has an item, and re-chooses when a brief
/// report expires. On iOS 26.0 the only form has no `isEnabled`, so it would
/// always draw a capsule or, attached conditionally, rebuild the `TabView`
/// and lose every tab's state; 26.0 therefore shows no accessory, and the
/// mark's badge still carries the waiting count and the upload ring.
struct RootAccessoryMount: ViewModifier {
    let design: LiveDesign
    let providers: [any RootAccessoryProvider]
    /// Sol R2 P1: hide the bottom accessory whenever the active tab's pushed
    /// route hides the root tab bar (such as inside an open chat), matching S1.
    var isSuppressed: Bool = false
    let open: (RootAccessoryItem.Route) -> Void

    /// Bumped when the next expiry passes, so the enablement is chosen again.
    @State private var expiries = 0

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            let _ = expiries
            let now = Date()
            let next = isSuppressed ? nil : RootAccessory.schedule(providers, now: now).first
            content
                .tabViewBottomAccessory(isEnabled: !isSuppressed && RootAccessory.current(providers, now: now) != nil) {
                    TimelineView(.explicit(isSuppressed ? [] : RootAccessory.schedule(providers, now: now))) { context in
                        if !isSuppressed, let item = RootAccessory.current(providers, now: context.date) {
                            RootAccessory(design: design, item: item, open: open)
                        }
                    }
                }
                .task(id: next) {
                    guard let next else { return }
                    do { try await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow))) } catch { return }
                    expiries &+= 1
                }
        } else {
            content
        }
    }
}

/// One accessory line: glyph, title, and in the expanded placement either the
/// measured bar or a one-line detail. The whole line is one button.
struct RootAccessory: View {
    let design: LiveDesign
    let item: RootAccessoryItem
    let open: (RootAccessoryItem.Route) -> Void

    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Unmeasured running work (sending, confirming, a reported processing
    /// job) draws a live spinner in the glyph's place, so it never looks
    /// frozen (REQ-VOICE-CAPTURE-VISUAL-STATUS-UX-01). A measured upload
    /// keeps its glyph beside the real bar.
    static func showsSpinner(_ item: RootAccessoryItem) -> Bool {
        item.fraction == nil && (item.priority == .active || item.id == "capture.processing")
    }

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
                if Self.showsSpinner(item), !reduceMotion {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityHidden(true)
                } else {
                    Image(design.symbol(item.glyph))
                        .font(.body.weight(.medium))
                        .foregroundStyle(item.priority == .attention ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: design.kit.space(.s1)) {
                    HStack(spacing: design.kit.space(.s2)) {
                        Text(item.title)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        // A measured upload: "{sent} of {total}" beside the
                        // title, the bar under it.
                        if expanded, item.fraction != nil, let detail = item.detail {
                            Spacer(minLength: 0)
                            Text(detail)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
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
        .accessibilityHint(item.route == .recordings
                           ? Text(verbatim: RedesignCopy.text(.captureAccessoryOpenRecordingsHint, design: design))
                           : Text(""))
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
        return Self.item(status, state: model.state, copy: CaptureCopy(design: design), design: design,
                         measurement: measurement)
    }

    /// The mark's badge input for lane A (D7).
    var badge: CaptureMarkBadge {
        guard personalSpace, let model else { return .none }
        return CaptureTransferStatus.badge(model.state, liveAttempt: liveAttempt, measurement: measurement)
    }

    /// The locked RD-4 words (`RedesignCopy`) where the redesign added them,
    /// Recordings' own words (`CaptureCopy`) everywhere else. Byte counts are
    /// said only beside a measured fraction, which exists only for the live
    /// attempt (A7).
    static func item(_ status: CaptureTransferStatus, state: VoiceCaptureSettingsState,
                     copy: CaptureCopy, design: LiveDesign,
                     measurement: CaptureUploadMeasurement? = nil) -> RootAccessoryItem {
        let id = "capture." + status.kind
        switch status {
        case let .actionNeeded(count):
            return RootAccessoryItem(id: id, priority: .attention, glyph: AtumGlyph.alertCircle.rawValue,
                                     title: RedesignCopy.count(.captureAccessoryHeldOne, .captureAccessoryHeldCount,
                                                               count, design: design),
                                     route: .recordings)
        case let .needsConfirmation(count):
            return RootAccessoryItem(id: id, priority: .attention, glyph: AtumGlyph.alertCircle.rawValue,
                                     title: copy.statusConfirm(count), route: .recordings)
        case let .uploading(count, fraction):
            let bytes: String? = if fraction != nil, let measurement {
                RedesignCopy.byteProgress(sent: measurement.sentBytes, total: measurement.totalBytes, design: design)
            } else {
                nil
            }
            return RootAccessoryItem(id: id, priority: .active, glyph: AtumGlyph.arrowUpRight.rawValue,
                                     title: RedesignCopy.count(.captureAccessorySendingOne,
                                                               .captureAccessorySendingCount, count, design: design),
                                     detail: bytes, route: .recordings, fraction: fraction)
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
            // An unreported result says nothing: "Sent to {agent}" is the
            // whole news (REQ-VOICE-CAPTURE-VISUAL-STATUS-UX-01).
            let detail: String? = switch result {
            case .notReported: nil
            case .processed: copy.recordingProcessed
            case .failed: copy.recordingProcessingFailed
            case .needsConfirmation: copy.recordingNeedsConfirmation
            case .ended: nil
            }
            let title = agent.map {
                RedesignCopy.text(.captureAccessorySentTo, design: design, values: ["destination": $0])
            } ?? copy.recordingDelivered(nil)
            return RootAccessoryItem(id: id, priority: .report, glyph: AtumGlyph.checkCircle.rawValue,
                                     title: title, detail: detail, route: .recordings,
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
