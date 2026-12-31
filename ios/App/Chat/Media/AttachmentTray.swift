import AtumChat
import AtumDesign
import ImageIO
import SwiftUI
import UIKit

struct AttachmentTray: View {
    let state: ChatMediaComposerState
    let design: LiveDesign
    @Environment(\.chatRowEnvironment.mediaPresenter) private var presenter
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if !state.items.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(Array(state.items.enumerated()), id: \.element.id) { index, item in
                        tile(item, number: index + 1)
                            .transition(.opacity)
                    }
                }
                .padding(.horizontal, 8)
            }
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(.trailing)
            .padding(.top, 8)
            .padding(.bottom, 4)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(copy(.attachmentsTitle))
            .accessibilityIdentifier(AccessibilityID.mediaTray)
        }
    }

    @ViewBuilder private func tile(_ item: StagedChatAttachment, number: Int) -> some View {
        switch item.hint {
        case .photo:
            PhotoAttachmentTile(item: item, number: number, design: design,
                                remove: { state.remove(id: item.id) },
                                preview: { preview(item) })
        case .file:
            FileAttachmentTile(item: item, design: design,
                               remove: { state.remove(id: item.id) },
                               preview: { preview(item) })
        }
    }

    private func preview(_ item: StagedChatAttachment) {
        guard let outgoing = item.outgoing else { return }
        _ = presenter?.presentQuickLook(LiveMediaFile(scriptedURL: URL(fileURLWithPath: outgoing.filePath)))
    }

    private func copy(_ key: ChatCopyKey, _ arguments: [AtumCopy.Argument] = []) -> String {
        ChatCopy.text(design, key, arguments)
    }
}

/// Bounded in-memory cache of downsampled composer tray thumbnails so typing or
/// reordering in the composer never hits disk or decodes images on MainActor.
@MainActor
private final class TrayThumbnailCache {
    static let shared = TrayThumbnailCache()
    private let cache: NSCache<NSString, UIImage> = {
        let value = NSCache<NSString, UIImage>()
        value.countLimit = 24
        return value
    }()

    func image(for key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    func store(_ image: UIImage, for key: String) {
        cache.setObject(image, forKey: key as NSString)
    }
}

private struct PhotoAttachmentTile: View {
    let item: StagedChatAttachment
    let number: Int
    let design: LiveDesign
    let remove: () -> Void
    let preview: () -> Void
    @ScaledMetric(relativeTo: .body) private var scaledSize = 64.0
    @Environment(\.colorScheme) private var scheme
    @State private var loadedThumbnail: (key: String, image: UIImage)?

    private var size: CGFloat { min(96, scaledSize) }
    private var pixelSide: Int { max(1, Int((size * 3).rounded())) }
    private var thumbnailPath: String? {
        guard let outgoing = item.outgoing else { return nil }
        return outgoing.thumbnailPath ?? outgoing.filePath
    }
    private var cacheKey: String? {
        thumbnailPath.map { "\($0)#\(pixelSide)" }
    }
    private var displayedImage: UIImage? {
        guard let cacheKey else { return nil }
        if let cached = TrayThumbnailCache.shared.image(for: cacheKey) { return cached }
        if let loadedThumbnail, loadedThumbnail.key == cacheKey { return loadedThumbnail.image }
        return nil
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: preview) {
                Group {
                    if let image = displayedImage {
                        Image(uiImage: image).resizable().scaledToFill()
                    } else {
                        ZStack {
                            design.color("cell", scheme: scheme)
                            if item.outgoing == nil {
                                AtomWait().frame(width: 18, height: 18)
                            } else {
                                Image(design.symbol("Photo"))
                                    .font(.body)
                                    .foregroundStyle(design.color("muted", scheme: scheme))
                            }
                        }
                    }
                }
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(item.outgoing == nil)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(copy(.mediaPhotoNumber, [.number(Int64(number))]))
            .accessibilityHint(copy(.mediaPreviewHint))
            .accessibilityIdentifier(AccessibilityID.mediaAttachment(id: item.id))

            removeButton(label: copy(.mediaRemovePhoto, [.number(Int64(number))]))
        }
        .frame(width: size, height: size)
        .task(id: cacheKey) {
            guard let cacheKey, let path = thumbnailPath,
                  TrayThumbnailCache.shared.image(for: cacheKey) == nil else { return }
            let targetPixels = pixelSide
            let fallbackPath = item.outgoing?.filePath
            let image = await Task.detached(priority: .userInitiated) {
                Self.decodeThumbnail(path: path, maxPixelSize: targetPixels)
                    ?? fallbackPath.flatMap { Self.decodeThumbnail(path: $0, maxPixelSize: targetPixels) }
            }.value
            guard !Task.isCancelled, let image else { return }
            TrayThumbnailCache.shared.store(image, for: cacheKey)
            loadedThumbnail = (cacheKey, image)
        }
    }

    private nonisolated static func decodeThumbnail(path: String, maxPixelSize: Int) -> UIImage? {
        let url = URL(fileURLWithPath: path)
        guard let source = CGImageSourceCreateWithURL(url as CFURL,
                                                      [kCGImageSourceShouldCache: false] as CFDictionary),
              let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    private func removeButton(label: String) -> some View {
        Button(action: remove) {
            Image(design.symbol("X"))
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(design.color("onInk", scheme: scheme))
                .frame(width: 24, height: 24)
                .background(design.color("ink", scheme: scheme).opacity(0.85), in: Circle())
                .frame(width: 44, height: 44, alignment: .topTrailing)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(AccessibilityID.mediaRemove(id: item.id))
    }

    private func copy(_ key: ChatCopyKey, _ arguments: [AtumCopy.Argument] = []) -> String {
        ChatCopy.text(design, key, arguments)
    }
}

private struct FileAttachmentTile: View {
    let item: StagedChatAttachment
    let design: LiveDesign
    let remove: () -> Void
    let preview: () -> Void
    @ScaledMetric(relativeTo: .body) private var scaledHeight = 64.0
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var height: CGFloat { min(96, scaledHeight) }
    private var width: CGFloat { min(240, 168 * height / 64) }
    private var exactHeight: CGFloat? { dynamicTypeSize.isAccessibilitySize ? nil : height }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: preview) {
                HStack(spacing: 8) {
                    let kind = MediaKind(mimetype: item.outgoing?.mimetype,
                                         filename: item.displayName)
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(design.color("bubble", scheme: scheme))
                        if item.outgoing == nil {
                            AtomWait().frame(width: 18, height: 18)
                        } else {
                            Image(design.symbol(kind.glyphAlias)).font(.body)
                        }
                    }
                    .frame(width: 32, height: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: item.displayName)
                            .font(.footnote)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                            .truncationMode(.middle)
                        Text(copy(kind.copyKey))
                            .font(.caption)
                            .foregroundStyle(design.color("soft", scheme: scheme))
                    }
                    Spacer(minLength: 0)
                }
                .padding(10)
                .frame(width: width, height: exactHeight)
                .frame(minHeight: height)
                .background(design.color("cell", scheme: scheme),
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(item.outgoing == nil)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(copy(.file) + ": " + item.displayName)
            .accessibilityHint(copy(.mediaPreviewHint))
            .accessibilityIdentifier(AccessibilityID.mediaAttachment(id: item.id))

            Button(action: remove) {
                Image(design.symbol("X"))
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(design.color("onInk", scheme: scheme))
                    .frame(width: 24, height: 24)
                    .background(design.color("ink", scheme: scheme).opacity(0.85), in: Circle())
                    .frame(width: 44, height: 44, alignment: .topTrailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(copy(.removeFile, [.text(item.displayName)]))
            .accessibilityIdentifier(AccessibilityID.mediaRemove(id: item.id))
        }
        .frame(width: width, height: exactHeight)
        .frame(minHeight: height)
    }

    private func copy(_ key: ChatCopyKey, _ arguments: [AtumCopy.Argument] = []) -> String {
        ChatCopy.text(design, key, arguments)
    }
}
