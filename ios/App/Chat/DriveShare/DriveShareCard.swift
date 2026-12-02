import AtumChat
import AtumNativeAPI
import SwiftUI

/// One Drive share in the transcript (identity-forward/1). The event carries
/// only the grant ID; the name and the state come from the authenticated
/// receipt (`DriveShareHost.load`), never from the event. The recipient gets
/// Open (→ ranged download → Quick Look); the grantor gets Stop sharing.
/// States: active, revoked ("Access was removed"), unavailable.
struct DriveShareCard: View {
    let marker: ChatDriveShare
    let host: DriveShareHost
    let design: LiveDesign
    let isOwn: Bool
    let fill: Color
    let shape: AnyShape

    @Environment(\.colorScheme) private var scheme
    @State private var confirmingStop = false

    private var copy: DriveShareCopy { DriveShareCopy(design: design) }
    private var kit: AtumKit { design.kit }
    private var state: DriveShareCardState { host.state(marker.grantID) }
    private var ink: Color { kit.color(isOwn ? .onBubbleOwn : .ink, scheme: scheme) }
    private var quiet: Color { isOwn ? kit.color(.onBubbleOwn, scheme: scheme).opacity(0.75) : kit.color(.ink3, scheme: scheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: kit.space(.s2)) {
            HStack(alignment: .center, spacing: kit.space(.s3)) {
                Image(design.symbol("File"))
                    .foregroundStyle(ink)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: kit.space(.s1)) {
                    Text(verbatim: state.name ?? copy.sharedFile)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(ink)
                        .lineLimit(2)
                    Text(verbatim: subtitle)
                        .font(.footnote)
                        .foregroundStyle(quiet)
                }
            }
            action
            if state.allowsOpen {
                Text(verbatim: copy.keepNote)
                    .font(.caption)
                    .foregroundStyle(quiet)
            }
        }
        .padding(.horizontal, kit.space(.s4))
        .padding(.vertical, kit.space(.s3))
        .frame(minWidth: 200, maxWidth: 280, alignment: .leading)
        .background(fill, in: shape)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("driveShare.card." + marker.grantID)
        .task(id: marker.grantID) { await host.load(marker.grantID) }
        .confirmationDialog(copy.stopSharingTitle, isPresented: $confirmingStop, titleVisibility: .visible) {
            Button(copy.stopSharing, role: .destructive) { Task { await host.stopSharing(marker.grantID) } }
            Button(copy.cancel, role: .cancel) {}
        } message: {
            Text(verbatim: copy.stopSharingBody)
        }
    }

    private var subtitle: String {
        switch state {
        case .loading: copy.sharedWithYou
        case .active(_, .recipient): copy.sharedWithYou
        case .active(_, .grantor): copy.sharedByYou
        case .pending: copy.pendingDelivery
        case .revoked: copy.revoked
        case .unavailable: copy.unavailable
        case .failed: copy.failed
        }
    }

    @ViewBuilder private var action: some View {
        if state.allowsOpen {
            let busy = host.opening.contains(marker.grantID)
            Button { Task { await host.open(marker.grantID) } } label: {
                Text(verbatim: busy ? copy.opening : copy.open)
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.borderless)
            .disabled(busy)
            .accessibilityIdentifier("driveShare.open." + marker.grantID)
        } else if state.allowsStopSharing {
            Button(role: .destructive) { confirmingStop = true } label: {
                Text(verbatim: copy.stopSharing)
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.borderless)
            .disabled(host.stopping.contains(marker.grantID))
            .accessibilityIdentifier("driveShare.stop." + marker.grantID)
        } else if state == .failed {
            Button { Task { await host.load(marker.grantID, force: true) } } label: {
                Text(verbatim: copy.retry)
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.borderless)
        }
    }
}
