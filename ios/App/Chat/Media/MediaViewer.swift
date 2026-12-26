import AtumChat
import AtumDesign
import ImageIO
import SwiftUI
import UIKit

struct MediaViewer: View {
    let request: MediaViewerRequest
    let design: LiveDesign
    let access: ChatMediaAccess
    let namespace: Namespace.ID
    let dismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var decoder = ViewerImageDecoder()
    private struct DecodeRequest: Equatable {
        let id: String
        let data: Data?
        let animated: Bool
    }
    @State private var decoded: (request: DecodeRequest, image: UIImage)?
    @State private var imageData: Data?
    private var decodeRequest: DecodeRequest {
        DecodeRequest(id: request.id, data: imageData ?? request.initialImageData,
                      animated: request.media.isAnimated && !reduceMotion)
    }
    @State private var shareFile: LiveMediaFile?
    @State private var ownedShareDirectory: URL?
    @State private var failed = false
    @State private var controlsVisible = true
    @State private var zoomScale = 1.0
    @State private var viewerHeight: CGFloat = 0

    private var kit: AtumKit { design.kit }
    private var showsFailureBanner: Bool {
        failed && (imageData != nil || request.initialImageData != nil)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                design.color("viewerGround", scheme: .dark).ignoresSafeArea()
                content
            }
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { _, height in
                viewerHeight = height
            }
            .overlay(alignment: .bottom) {
                if showsFailureBanner || controlsVisible {
                    VStack(spacing: kit.space(.s3)) {
                        if showsFailureBanner {
                            failureBanner
                                .padding(.bottom, controlsVisible ? 0 : kit.space(.s6))
                        }
                        if controlsVisible { details }
                    }
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar(controlsVisible ? .visible : .hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { close() }
                        .accessibilityLabel(copy(.dismiss))
                }
                ToolbarItem(placement: .primaryAction) {
                    if let shareFile {
                        ShareLink(item: shareFile.url) {
                            design.barIcon("Share")
                                .foregroundStyle(design.color("viewerInk", scheme: .dark))
                        }
                        .accessibilityLabel(copy(.mediaShare))
                        .accessibilityIdentifier(AccessibilityID.mediaShare)
                    } else {
                        Button {} label: {
                            design.barIcon("Share")
                                .foregroundStyle(design.color("viewerInk", scheme: .dark))
                        }
                            .disabled(true)
                            .opacity(0.4)
                            .accessibilityLabel(copy(.mediaShare))
                            .accessibilityIdentifier(AccessibilityID.mediaShare)
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(design.color("viewerInk", scheme: .dark))
        .navigationTransition(.zoom(sourceID: request.rowID, in: namespace))
        .statusBarHidden(!controlsVisible)
        .interactiveDismissDisabled(zoomScale > 1.001)
        .accessibilityIdentifier(AccessibilityID.mediaViewer)
        .accessibilityAction(.escape) { close() }
        .task(id: request.id) { await load() }
        .task(id: decodeRequest) {
            let key = decodeRequest
            if decoded?.request.id != key.id { decoded = nil }
            guard let data = key.data,
                  let image = await decoder.image(for: data, animated: key.animated),
                  !Task.isCancelled, key == decodeRequest else { return }
            decoded = (key, image)
        }
        .onDisappear { removeOwnedShareFile() }
    }

    @ViewBuilder private var content: some View {
        if let decoded, decoded.request.id == decodeRequest.id {
            ZoomableMediaImage(image: decoded.image, zoomScale: $zoomScale,
                               controlsVisible: $controlsVisible)
                .ignoresSafeArea()
                .simultaneousGesture(
                    DragGesture().onEnded { value in
                        if zoomScale <= 1.001, value.translation.height > 120,
                           abs(value.translation.width) < value.translation.height { close() }
                    }
                )
                .accessibilityElement()
                .accessibilityLabel(photoLabel)
                .accessibilityAddTraits(.isImage)
                .accessibilityIdentifier(AccessibilityID.mediaViewerPhoto)
        } else if failed {
            VStack(spacing: 12) {
                Text(copy(.mediaOriginalFailed))
                    .font(.footnote)
                    .foregroundStyle(design.color("viewerInk", scheme: .dark))
                Button(copy(.retry)) {
                    failed = false
                    Task { await load() }
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .tint(design.color("viewerInk", scheme: .dark))
                .frame(minHeight: 44)
            }
        } else {
            AtomWait()
                .frame(width: 32, height: 32)
                .foregroundStyle(design.color("viewerInk", scheme: .dark))
                .accessibilityHidden(true)
        }
    }

    private var details: some View {
        let maxCaptionHeight = viewerHeight > 0 ? viewerHeight * 0.35 : 220
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: request.sender).font(.subheadline.weight(.semibold))
                Spacer()
                Text(request.timestamp.formatted(Date.FormatStyle(date: .omitted, time: .shortened)
                    .locale(Locale(identifier: design.locale))))
                    .font(.footnote)
                    .opacity(0.7)
            }
            .allowsHitTesting(false)
            if !request.caption.isEmpty {
                ViewThatFits(in: .vertical) {
                    Text(verbatim: request.caption)
                        .font(.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                    ScrollView {
                        Text(verbatim: request.caption)
                            .font(.body)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: maxCaptionHeight)
                }
                .frame(maxHeight: maxCaptionHeight)
            }
        }
        .foregroundStyle(design.color("viewerInk", scheme: .dark))
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        .padding(.top, 48)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: [.clear, design.color("mediaScrim", scheme: .dark)],
                           startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
        )
    }

    private var failureBanner: some View {
        VStack(spacing: kit.space(.s2)) {
            Text(copy(.mediaOriginalFailed))
                .font(.footnote)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                failed = false
                Task { await load() }
            } label: {
                Text(copy(.retry))
                    .padding(.horizontal, kit.space(.s2))
                    .frame(minHeight: 44)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .tint(design.color("viewerInk", scheme: .dark))
            .contentShape(Capsule())
        }
        .foregroundStyle(design.color("viewerInk", scheme: .dark))
        .padding(.horizontal, kit.space(.s4))
        .padding(.vertical, kit.space(.s3))
        .background(
            RoundedRectangle(cornerRadius: kit.phoneRadius(.lg), style: .continuous)
                .fill(design.color("viewerGround", scheme: .dark).opacity(0.84))
        )
        .padding(.horizontal, kit.space(.s4))
    }

    private func load() async {
        if let local = request.localFileURL,
           let data = await Task.detached(priority: .userInitiated, operation: {
               try? Data(contentsOf: local, options: [.mappedIfSafe])
           }).value {
            guard !Task.isCancelled else { return }
            imageData = data
            if let retained = await Self.retainedShareFile(data: data, sourceURL: local) {
                guard !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: retained.directory)
                    return
                }
                removeOwnedShareFile()
                ownedShareDirectory = retained.directory
                shareFile = LiveMediaFile(scriptedURL: retained.file)
                return
            }
        }

        if let mediaFile = await access.file(request.media), !Task.isCancelled {
            let url = mediaFile.url
            if let data = await Task.detached(priority: .userInitiated, operation: {
                try? Data(contentsOf: url, options: [.mappedIfSafe])
            }).value, !Task.isCancelled {
                shareFile = mediaFile
                imageData = data
                failed = false
                return
            }
        }
        guard !Task.isCancelled else { return }
        if let data = await access.content(request.media), !Task.isCancelled {
            imageData = data
            failed = false
            if shareFile == nil {
                let fallbackURL = URL(fileURLWithPath: request.media.filename ?? "photo.jpg")
                if let retained = await Self.retainedShareFile(data: data, sourceURL: fallbackURL) {
                    guard !Task.isCancelled else {
                        try? FileManager.default.removeItem(at: retained.directory)
                        return
                    }
                    removeOwnedShareFile()
                    ownedShareDirectory = retained.directory
                    shareFile = LiveMediaFile(scriptedURL: retained.file)
                }
            }
            return
        }
        if !Task.isCancelled { failed = imageData == nil }
    }

    private var photoLabel: String {
        [request.sender,
         request.timestamp.formatted(Date.FormatStyle(date: .omitted, time: .shortened)
            .locale(Locale(identifier: design.locale))),
         copy(.photo), request.caption].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private func close() {
        dismiss()
    }

    private func removeOwnedShareFile() {
        guard let ownedShareDirectory else { return }
        try? FileManager.default.removeItem(at: ownedShareDirectory)
        self.ownedShareDirectory = nil
    }

    static func retainedShareFile(data: Data, sourceURL: URL) async
        -> (file: URL, directory: URL)? {
        await Task.detached(priority: .utility) {
            let directory = AttachmentPreparer.viewerShareFolder
                .appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let fallback = sourceURL.pathExtension.isEmpty ? "photo" : "photo." + sourceURL.pathExtension
                let name = sourceURL.lastPathComponent.isEmpty ? fallback : sourceURL.lastPathComponent
                let file = directory.appendingPathComponent(name)
                try data.write(to: file, options: [.atomic])
                return (file, directory)
            } catch {
                try? FileManager.default.removeItem(at: directory)
                return nil
            }
        }.value
    }

    private func copy(_ key: ChatCopyKey) -> String { ChatCopy.text(design, key) }

}

/// A viewer owns one decoded image. Zoom and toolbar updates must hand UIKit the same object.
actor ViewerImageDecoder {
    private var previous: (data: Data, animated: Bool, image: UIImage?)?

    func image(for data: Data, animated: Bool) -> UIImage? {
        guard !Task.isCancelled else { return nil }
        if let previous, previous.animated == animated, previous.data == data { return previous.image }
        previous = nil
        let image = Self.decode(data, animated: animated)
        guard !Task.isCancelled else { return nil }
        previous = (data, animated, image)
        return image
    }

    private static func decode(_ data: Data, animated: Bool) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData,
                                                       [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard animated, count > 1, animatedDecodeIsBounded(source: source, count: count) else {
            return thumbnail(source: source, maximumPixelSize: 4_096)
        }
        var frames = [UIImage]()
        var duration = 0.0
        for index in 0..<count {
            guard !Task.isCancelled else { return nil }
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2_048,
                kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary) else { continue }
            frames.append(UIImage(cgImage: image))
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let frameDuration = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
                ?? (gif?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
            duration += max(frameDuration, 0.02)
        }
        guard !frames.isEmpty else { return nil }
        return UIImage.animatedImage(with: frames, duration: max(duration, 0.1))
    }

    private static func thumbnail(source: CGImageSource, maximumPixelSize: Int) -> UIImage? {
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    /// `UIImage.animatedImage` retains decoded frames. Keep that allocation
    /// below roughly 96 MiB; oversized animations still show their first
    /// frame instead of risking a process-killing decode.
    private static func animatedDecodeIsBounded(source: CGImageSource, count: Int) -> Bool {
        guard count <= 500,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.uint64Value,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.uint64Value else {
            return false
        }
        let (framePixels, firstOverflow) = width.multipliedReportingOverflow(by: height)
        let (totalPixels, secondOverflow) = framePixels.multipliedReportingOverflow(by: UInt64(count))
        return !firstOverflow && !secondOverflow && totalPixels <= 24_000_000
    }
}

/// Shared with Drive's gallery (`DriveGalleryView`).
struct ZoomableMediaImage: UIViewRepresentable {
    let image: UIImage
    @Binding var zoomScale: Double
    @Binding var controlsVisible: Bool
    /// In a pager (Drive's gallery) the picture pans only while zoomed, so a
    /// swipe at 1× turns the page.
    var pansOnlyWhenZoomed = false

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.delegate = context.coordinator
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 4
        scroll.bouncesZoom = true
        scroll.backgroundColor = .clear
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.panGestureRecognizer.isEnabled = !pansOnlyWhenZoomed
        // HDR2: a UIKit scroll view under the viewer's bar; the SwiftUI edge
        // style does not reach it.
        scroll.atumSoftScrollEdges()

        let view = UIImageView(image: image)
        view.contentMode = .scaleAspectFit
        view.isUserInteractionEnabled = true
        view.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            view.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            view.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            view.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            view.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])
        context.coordinator.imageView = view
        scroll.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator,
                                                           action: #selector(Coordinator.singleTap)))
        let double = UITapGestureRecognizer(target: context.coordinator,
                                            action: #selector(Coordinator.doubleTap(_:)))
        double.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(double)
        scroll.gestureRecognizers?.first(where: { ($0 as? UITapGestureRecognizer)?.numberOfTapsRequired == 1 })?
            .require(toFail: double)
        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.imageView?.image !== image {
            scroll.setZoomScale(1, animated: false)
            context.coordinator.imageView?.image = image
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var parent: ZoomableMediaImage
        weak var imageView: UIImageView?

        init(parent: ZoomableMediaImage) { self.parent = parent }

        func viewForZooming(in _: UIScrollView) -> UIView? { imageView }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            parent.zoomScale = scrollView.zoomScale
            if parent.pansOnlyWhenZoomed {
                scrollView.panGestureRecognizer.isEnabled = scrollView.zoomScale > 1.01
            }
        }

        @objc func singleTap() { parent.controlsVisible.toggle() }

        @objc func doubleTap(_ recognizer: UITapGestureRecognizer) {
            guard let scroll = recognizer.view as? UIScrollView else { return }
            if scroll.zoomScale > 1.01 {
                scroll.setZoomScale(1, animated: true)
                return
            }
            let point = recognizer.location(in: imageView)
            let target: CGFloat = 2.5
            let size = CGSize(width: scroll.bounds.width / target,
                              height: scroll.bounds.height / target)
            scroll.zoom(to: CGRect(x: point.x - size.width / 2,
                                   y: point.y - size.height / 2,
                                   width: size.width, height: size.height), animated: true)
        }
    }
}
