import AtumChat
import SwiftUI
import UIKit

// RD-3: tap records, hold picks where the recording goes. The hold is a UIKit
// long press on the bar (`VoiceMarkHold`; `TabContent.contextMenu` never fires
// on an iPhone bottom bar) and VoiceOver's "Choose destination" custom action;
// both open `VoiceMarkDestinationSheet` through `Router.presentVoiceMarkChooser`,
// which is personal-only. Both read and write only the personal capture
// destinations (A10: a company space draws no mark), through `LiveAppModel`'s
// space-scoped accessors.

/// The personal capture destinations as the mark offers them.
struct VoiceMarkDestinations {
    let destinations: [CaptureDestination]
    let selectedID: String?
    /// Makes `id` the destination of the next recording.
    let select: (String) -> Void
    /// Starts a recording to the selected destination (the tap's action).
    let record: () -> Void

    /// With one destination the hold adds nothing (plan RD-3).
    var offersChoice: Bool { destinations.count > 1 }
}

/// The destination list, from the mark's hold or VoiceOver's "Choose
/// destination" action: Record now, then every destination with the current
/// one checked and the primary marked Default.
struct VoiceMarkDestinationSheet: View {
    let design: LiveDesign
    let model: VoiceMarkDestinations

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        dismiss()
                        model.record()
                    } label: {
                        Label {
                            Text(verbatim: CaptureCopy(design: design).overlaySetupRecordNow)
                                .font(.body.weight(.semibold))
                        } icon: {
                            Image(design.symbol("Mic"))
                        }
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("voiceMark.sheet.record")
                }
                Section {
                    ForEach(model.destinations) { destination in
                        row(destination)
                    }
                } header: {
                    Text(verbatim: RedesignCopy.text(.voiceMarkMenuTitle, design: design))
                }
            }
            .phoneScreenName(RedesignCopy.text(.voiceMarkMenuTitle, design: design))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { atum.barIcon(.close) }
                        .accessibilityLabel(design.text("desktop.common.close"))
                        .accessibilityIdentifier("voiceMark.sheet.close")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("voiceMark.sheet")
    }

    private func row(_ destination: CaptureDestination) -> some View {
        let selected = destination.id == model.selectedID
        return Button {
            VoiceMarkAnnouncement.select(destination, in: model, design: design)
            dismiss()
        } label: {
            HStack(spacing: kit.space(.s3)) {
                VStack(alignment: .leading, spacing: kit.space(.s1)) {
                    Text(verbatim: destination.name)
                        .font(.body)
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                    if destination.isPrimary {
                        Text(verbatim: design.text("src.matrix.model-picker-copy.COPY.badgeDefault"))
                            .font(.footnote)
                            .foregroundStyle(atum.color(.muted, scheme: scheme))
                    }
                }
                Spacer(minLength: kit.space(.s2))
                Image(atum.symbol(.check))
                    .font(.body.weight(.semibold))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .opacity(selected ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("voiceMark.sheet.destination." + destination.id)
    }
}

@MainActor
enum VoiceMarkAnnouncement {
    /// Selects `destination` and says so ("Destination: …"), so the choice is
    /// heard even though nothing on screen moves.
    static func select(_ destination: CaptureDestination, in model: VoiceMarkDestinations, design: LiveDesign) {
        model.select(destination.id)
        AccessibilityNotification.Announcement(
            RedesignCopy.text(.voiceMarkDestinationSelected, design: design,
                              values: ["destination": destination.name])).post()
    }
}

/// RD-4 (D7): the mark's artwork with its live state drawn in. A ring around
/// the medallion only for the upload attempt the phone is measuring, in 5 %
/// steps so the bar item changes at most twenty times per upload; a small
/// danger dot while recordings need the person. Nothing for processing. The
/// plain medallion is returned untouched when there is nothing to draw.
@MainActor
enum VoiceMarkArtwork {
    private struct Key: Hashable {
        let base: ObjectIdentifier
        let step: Int?
        let dot: Bool
        let colors: [CGFloat]
    }

    private static var images: [Key: UIImage] = [:]

    static func image(base: UIImage, fraction: Double?, needsAction: Bool,
                      ring: UIColor, dot: UIColor, ground: UIColor) -> UIImage {
        let step = fraction.flatMap { $0.isFinite ? Int(($0 * 20).rounded()) : nil }.map { min(max($0, 0), 20) }
        guard step != nil || needsAction else { return base }
        let key = Key(base: ObjectIdentifier(base), step: step, dot: needsAction,
                      colors: [ring, dot, ground].flatMap(components))
        if let cached = images[key] { return cached }
        if images.count > 64 { images.removeAll() }
        let format = UIGraphicsImageRendererFormat()
        format.scale = base.scale
        let size = base.size
        let drawn = UIGraphicsImageRenderer(size: size, format: format).image { context in
            base.draw(at: .zero)
            let ctx = context.cgContext
            let side = min(size.width, size.height)
            let centre = CGPoint(x: size.width / 2, y: size.height / 2)
            if let step {
                let line = max(1.5, side * 0.06)
                let radius = side / 2 - line / 2
                ctx.setLineWidth(line)
                ctx.setLineCap(.round)
                ctx.setStrokeColor(ring.withAlphaComponent(0.18).cgColor)
                ctx.addArc(center: centre, radius: radius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
                ctx.strokePath()
                if step > 0 {
                    let start = -CGFloat.pi / 2
                    ctx.setStrokeColor(ring.cgColor)
                    ctx.addArc(center: centre, radius: radius, startAngle: start,
                               endAngle: start + .pi * 2 * CGFloat(step) / 20, clockwise: false)
                    ctx.strokePath()
                }
            }
            if needsAction {
                let radius = side * 0.13
                let rect = CGRect(x: size.width - radius * 2 - 1, y: 1, width: radius * 2, height: radius * 2)
                ctx.setFillColor(dot.cgColor)
                ctx.fillEllipse(in: rect)
                ctx.setStrokeColor(ground.cgColor)
                ctx.setLineWidth(1.5)
                ctx.strokeEllipse(in: rect)
            }
        }.withRenderingMode(.alwaysOriginal)
        images[key] = drawn
        return drawn
    }

    private static func components(_ color: UIColor) -> [CGFloat] {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return [r, g, b, a]
    }
}
