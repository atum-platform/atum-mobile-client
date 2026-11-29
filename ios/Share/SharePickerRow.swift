import AtumChat
import AtumNativeAPI
import SwiftUI
import UIKit

/// One chat: Home's face and name, and the Kit's selection mark (ink carries it).
struct SharePickerRow: View {
    let chat: ShareChat
    let isSelected: Bool
    let avatars: ShareAvatarSource
    let toggle: () -> Void

    @Environment(\.atumKit) private var kit
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: toggle) {
            if let kit {
                HStack(spacing: kit.space(.s3)) {
                    ShareChatAvatar(chat: chat, size: 40, avatars: avatars)
                    Text(verbatim: chat.name)
                        .font(kit.font(.body))
                        .foregroundStyle(kit.color(.ink, scheme: scheme))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    SharePickerCheck(isSelected: isSelected)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .opacity(isEnabled ? 1 : 0.38)
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: chat.name))
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("share.chat.\(chat.id)")
    }
}

/// An empty ring, or an ink disc with a check: the Kit's selected state.
struct SharePickerCheck: View {
    let isSelected: Bool

    @ScaledMetric(relativeTo: .body) private var scaled = 24.0
    @Environment(\.atumKit) private var kit
    @Environment(\.colorScheme) private var scheme

    private var side: CGFloat { min(scaled, 24 * 1.35) }

    var body: some View {
        if let kit {
            ZStack {
                if isSelected {
                    Circle().fill(kit.color(.ink, scheme: scheme))
                    Image(share: .check)
                        .font(.system(size: side * 0.6, weight: .semibold))
                        .foregroundStyle(kit.color(.onInk, scheme: scheme))
                } else {
                    Circle().strokeBorder(kit.color(.ink4, scheme: scheme), lineWidth: 1.5)
                }
            }
            .frame(width: side, height: side)
            .accessibilityHidden(true)
        }
    }
}

/// Cached notification art and the Kit monogram for uncached faces.
struct ShareChatAvatar: View {
    let chat: ShareChat
    let size: CGFloat
    let avatars: ShareAvatarSource

    @State private var image: UIImage?
    @Environment(\.atumKit) private var kit
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let kind = SharePickerDesign.avatarKind(chat)
        let tile = AvatarShapePolicy.frame(for: kind) == .squircle
        let mask = RoundedRectangle(
            cornerRadius: CGFloat(AvatarShapePolicy.cornerRadius(for: kind, side: Double(size))),
            style: tile ? .continuous : .circular)
        ZStack {
            if let kit { kit.monogram(scheme: scheme) }
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                AtumMonogramAvatar(name: chat.name, size: size)
            }
        }
            .frame(width: size, height: size)
            .clipShape(mask)
            .accessibilityHidden(true)
            .task(id: chat.avatarURI) {
                image = nil
                guard let uri = chat.avatarURI, !uri.isEmpty else { return }
                let source = avatars
                let art = await Task.detached(priority: .userInitiated) {
                    source.data(uri).flatMap { ShareThumbnail.still(data: $0, pixelSide: ShareAvatarSource.pixelSide) }
                }.value
                guard !Task.isCancelled else { return }
                image = art
            }
    }
}
