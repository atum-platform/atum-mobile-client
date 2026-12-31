import AtumChat
import AtumDesign
import CoreGraphics
import ImageIO
import SwiftUI
import UIKit

struct MediaImageContent: View {
    let row: ChatRow
    let width: CGFloat
    let height: CGFloat
    let fill: Color
    let shape: AnyShape
    let roomTitle: String
    let kind: RoomKind

    @Environment(\.chatRowEnvironment) private var chat
    @Environment(\.colorScheme) private var scheme
    @State private var phase = MediaImagePhase.loading
    @State private var retryGeneration = 0
    @State private var activeLoadID: LoadID?
    @State private var retainedImage: (rowID: String, scope: AtumAvatarArtMemo.Scope, image: UIImage)?

    private var theme: ChatTheme? { chat.theme }
    private var access: ChatMediaAccess { chat.mediaAccess }
    private var presenter: ChatMediaPresenter? { chat.mediaPresenter }
    private var actions: ChatActions { chat.actions }
    private var localMediaFiles: [String: URL] { chat.localMediaFiles }
    private var reconnectGeneration: UInt64 { chat.mediaRetryGeneration }
    private var namespace: Namespace.ID? { chat.mediaNamespace }
    private var reduceMotion: Bool { chat.reducesMotion }
    private var ownUserID: String { chat.ownUserID }

    private var loadID: LoadID {
        var identity = LoadID(rowID: row.id, media: row.item.media, localFileURL: localMediaFiles[row.id],
                              width: Int(width * 3), height: Int(height * 3), retry: retryGeneration,
                              reconnect: reconnectGeneration, scope: AtumAvatarArtMemo.shared.scope)
        // R16 L4-C (blip diagnosis, media): a reconnect retries what failed
        // or is still loading. Art this load already shows keeps its load,
        // so the bump never puts a loaded photo back to its placeholder.
        if case .loaded = phase, let active = activeLoadID, active.isSameAsset(as: identity) {
            identity.reconnect = active.reconnect
        }
        return identity
    }

    /// A row may be reused while its event/media changes. Until the task for the
    /// new identity starts, show loading rather than a prior event's result.
    private var presentationPhase: MediaImagePhase {
        activeLoadID == loadID ? phase : .loading
    }

    /// R16 lane C: this photo's decoded thumbnail when this account already
    /// showed it (a reopened chat, a row scrolled back): drawn on the first
    /// frame, before the load task runs, and kept while it refreshes.
    private var memoKey: String? {
        guard localMediaFiles[row.id] == nil, let media = row.item.media else { return nil }
        return ChatMediaDecodedMemo.key(account: ownUserID,
                                        handle: media.thumbnailSourceHandle ?? media.sourceHandle,
                                        width: Int(width * 3), height: Int(height * 3))
    }

    private var warmImage: UIImage? {
        memoKey.flatMap { ChatMediaDecodedMemo.shared.image(for: $0) }
    }

    /// The one image the box shows, if any: the memo's, else this load's, else
    /// the previously shown image for the exact same row during local-echo → remote
    /// handover (zero gray flicker while the remote handle warms).
    private var shownImage: UIImage? {
        if let warm = warmImage { return warm }
        if case let .loaded(media) = presentationPhase, let image = media.image { return image }
        if let retained = retainedImage, retained.rowID == row.id,
           retained.scope == AtumAvatarArtMemo.shared.scope { return retained.image }
        return nil
    }

    /// Failed with nothing to show: the retry glyph, its hint and words.
    private var showsFailure: Bool {
        presentationPhase == .failed && shownImage == nil
    }

    var body: some View {
        let image = shownImage
        ZStack {
            shape.fill(fill)
            // The box keeps the event's dimensions whatever is inside it, so
            // a cache miss never moves the rows around it.
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: width, height: height)
                    .clipped()
                    .transition(.opacity)
            } else if presentationPhase == .loading {
                placeholder("Photo")
            } else {
                placeholder("Refresh")
            }
            if row.item.isOwn, case .sending = row.item.delivery {
                fill.opacity(0.35)
                MediaUploadRing(delivery: row.item.delivery) { actions.deleteSend(row.id) }
                    .frame(width: 44, height: 44)
            }
        }
        .frame(width: width, height: height)
        .clipShape(shape)
        .contentShape(shape)
        .onTapGesture { tapped() }
        .task(id: loadID) {
            let identity = loadID
            if activeLoadID?.rowID != identity.rowID || activeLoadID?.scope != identity.scope {
                retainedImage = nil
            }
            phase = .loading
            activeLoadID = identity
            await load(identity)
        }
        .animation(reduceMotion || image == nil ? nil : .easeInOut(duration: 0.15), value: image != nil)
        .accessibilityElement()
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint(showsFailure ? "" : copy(.mediaOpenPhotoHint))
        .accessibilityAddTraits([.isImage, .isButton])
        .accessibilityIdentifier(AccessibilityID.mediaImage(id: row.id))
        .modifier(MediaTransitionSource(id: row.id, namespace: namespace))
    }

    @ViewBuilder private func placeholder(_ glyph: String) -> some View {
        Image(theme?.design.symbol(glyph) ?? (glyph == "Refresh" ? "ph.arrow-clockwise" : "ph.image"))
            .font(.title2)
            .foregroundStyle(theme?.color(glyph == "Refresh" ? "ink" : "muted", scheme) ?? .secondary)
    }

    private func tapped() {
        if showsFailure {
            phase = .loading
            retryGeneration &+= 1
            return
        }
        guard let media = row.item.media, let theme else { return }
        let data: Data? = if case let .loaded(value) = presentationPhase { value.data } else { nil }
        presenter?.viewer = MediaViewerRequest(
            rowID: row.id,
            media: media,
            sender: ChatRowText.senderName(row, roomTitle: roomTitle, copy: theme.copy),
            timestamp: row.item.timestamp,
            caption: row.item.body,
            localFileURL: localMediaFiles[row.id],
            initialImageData: data
        )
    }

    private func load(_ identity: LoadID) async {
        let pixelWidth = identity.width
        let pixelHeight = identity.height
        if let local = identity.localFileURL {
            let decoded = await Task.detached(priority: .userInitiated) { () -> (Data, UIImage?)? in
                guard let data = try? Data(contentsOf: local, options: [.mappedIfSafe]) else { return nil }
                return (data, Self.decode(data: data, pixelWidth: pixelWidth, pixelHeight: pixelHeight))
            }.value
            guard isCurrent(identity) else { return }
            if let (data, image) = decoded {
                if let image { retainedImage = (identity.rowID, identity.scope, image) }
                phase = .loaded(DecodedMedia(data: data, image: image))
                return
            }
        }
        guard let media = identity.media else {
            guard isCurrent(identity) else { return }
            phase = .failed
            return
        }
        // Read bytes through the current session’s SDK media repository.
        guard let data = await access.thumbnail(media, pixelWidth, pixelHeight) else {
            if isCurrent(identity) { phase = .failed }
            return
        }
        guard isCurrent(identity) else { return }
        let image = await Task.detached(priority: .userInitiated) {
            Self.decode(data: data, pixelWidth: pixelWidth, pixelHeight: pixelHeight)
        }.value
        guard isCurrent(identity) else { return }
        if let image {
            retainedImage = (identity.rowID, identity.scope, image)
            remember(image, identity: identity)
        }
        phase = .loaded(DecodedMedia(data: data, image: image))
    }

    /// Decodes once into the account's memo, fenced to the account scope the
    /// load began under, so the next open of this chat paints it at once.
    private func remember(_ image: UIImage, identity: LoadID) {
        guard identity.localFileURL == nil, let media = identity.media else { return }
        let key = ChatMediaDecodedMemo.key(account: ownUserID,
                                           handle: media.thumbnailSourceHandle ?? media.sourceHandle,
                                           width: identity.width, height: identity.height)
        ChatMediaDecodedMemo.shared.store(image, for: key, scope: identity.scope)
    }

    private func isCurrent(_ identity: LoadID) -> Bool {
        !Task.isCancelled && activeLoadID == identity
    }

    private var accessibilityLabel: String {
        guard let theme else { return "" }
        let speech = ChatRowText.speech(row, kind: kind, roomTitle: roomTitle, theme: theme)
        var parts = [speech.sender, speech.time, speech.body].compactMap { $0 }
        if !row.item.body.isEmpty { parts.append(row.item.body) }
        parts += [speech.edited, speech.delivery, speech.noAnswer].compactMap { $0 }
        if showsFailure { parts.append(copy(.mediaLoadFailed)) }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private func copy(_ key: ChatCopyKey) -> String {
        guard let theme else { return "" }
        return ChatCopy.text(theme.design, key)
    }

    nonisolated private static func decode(data: Data, pixelWidth: Int, pixelHeight: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData,
                                                       [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(1, max(pixelWidth, pixelHeight)),
                kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    private struct LoadID: Equatable {
        let rowID: String
        let media: ChatMedia?
        let localFileURL: URL?
        let width: Int
        let height: Int
        let retry: Int
        var reconnect: UInt64
        /// The account scope the load began under (`AtumAvatarArtMemo`).
        let scope: AtumAvatarArtMemo.Scope

        /// The same image request but for the reconnect generation.
        func isSameAsset(as other: LoadID) -> Bool {
            var other = other
            other.reconnect = reconnect
            return other == self
        }
    }
}

private struct MediaTransitionSource: ViewModifier {
    let id: String
    let namespace: Namespace.ID?

    @ViewBuilder func body(content: Content) -> some View {
        if let namespace { content.matchedTransitionSource(id: id, in: namespace) }
        else { content }
    }
}

/// R16 lane C: decoded transcript thumbnails, read synchronously so a photo
/// this account already showed is on a reopened chat's first frame (Element
/// X keeps a decoded memory cache in front of its media loader; behaviour
/// matched, not code). Bounded by count and decoded bytes. Entries belong to
/// one account: keys carry the Matrix user ID, and the memo follows
/// `AtumAvatarArtMemo`'s account scope, which `LiveAppModel` begins and ends
/// on every sign-in and sign-out, so a change of scope empties it and a decode
/// from an ended scope is dropped. Thumbnail bytes stay in the SDK store.
@MainActor
final class ChatMediaDecodedMemo {
    static let shared = ChatMediaDecodedMemo(capacity: 40, maximumBytes: 48 * 1_024 * 1_024)

    private let capacity: Int
    private let maximumBytes: Int
    private var images = [String: UIImage]()
    /// Oldest first.
    private var order = [String]()
    private var bytes = 0
    private var scope: AtumAvatarArtMemo.Scope?

    init(capacity: Int, maximumBytes: Int) {
        self.capacity = max(1, capacity)
        self.maximumBytes = max(1, maximumBytes)
    }

    nonisolated static func key(account: String, handle: String, width: Int, height: Int) -> String {
        [account, handle, String(width), String(height)].joined(separator: "\u{1F}")
    }

    var count: Int { images.count }

    /// Reads without reordering: a view's body calls it on every update.
    func image(for key: String) -> UIImage? {
        followScope()
        return images[key]
    }

    func store(_ image: UIImage, for key: String, scope loadScope: AtumAvatarArtMemo.Scope) {
        followScope()
        guard loadScope == scope else { return }
        if let previous = images.updateValue(image, forKey: key) {
            bytes -= Self.cost(previous)
            order.removeAll { $0 == key }
        }
        order.append(key)
        bytes += Self.cost(image)
        while order.count > capacity || bytes > maximumBytes, let oldest = order.first {
            order.removeFirst()
            if let evicted = images.removeValue(forKey: oldest) { bytes -= Self.cost(evicted) }
        }
    }

    func removeAll() {
        images.removeAll()
        order.removeAll()
        bytes = 0
    }

    private func followScope() {
        let current = AtumAvatarArtMemo.shared.scope
        guard current != scope else { return }
        removeAll()
        scope = current
    }

    private static func cost(_ image: UIImage) -> Int {
        guard let cg = image.cgImage else { return 1 }
        return max(1, cg.bytesPerRow * cg.height)
    }
}

private struct DecodedMedia: Equatable {
    let data: Data
    let image: UIImage?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.data == rhs.data && (lhs.image == nil) == (rhs.image == nil)
    }
}

private enum MediaImagePhase: Equatable {
    case loading
    case loaded(DecodedMedia)
    case failed

    var isLoaded: Bool { if case .loaded = self { true } else { false } }
}

struct MediaFileContent: View {
    let row: ChatRow
    let fill: Color
    let tileFill: Color
    let shape: AnyShape
    let roomTitle: String
    let roomKind: RoomKind
    var answerStyle = false
    /// The bubble's corner (`BubbleMeta`), at the far end of the card's
    /// second line, as desktop's `MatrixFileCard` puts it on the size line.
    var meta: BubbleMeta? = nil

    @Environment(\.chatRowEnvironment) private var chat
    @Environment(\.colorScheme) private var scheme
    @State private var state = FileDownloadState.idle
    @State private var activeFileID: FileLoadID?
    @State private var activeDownloadID: UUID?
    @State private var activeQuickLookRequest: MediaFileOpenGate.Request?
    @State private var downloadTask: Task<Void, Never>?

    private var theme: ChatTheme? { chat.theme }
    private var access: ChatMediaAccess { chat.mediaAccess }
    private var presenter: ChatMediaPresenter? { chat.mediaPresenter }
    private var actions: ChatActions { chat.actions }
    private var localMediaFiles: [String: URL] { chat.localMediaFiles }
    private var reconnectGeneration: UInt64 { chat.mediaRetryGeneration }

    private var fileLoadID: FileLoadID {
        FileLoadID(rowID: row.id, media: row.item.media, localFileURL: localMediaFiles[row.id])
    }

    /// Do not render a reused row's former download result while its new
    /// identity is waiting for a user action or a fresh download.
    private var presentationState: FileDownloadState {
        activeFileID == fileLoadID ? state : .idle
    }

    private var mediaKind: MediaKind {
        row.item.media?.presentationKind(fallbackFilename: row.item.fileName) ?? MediaKind(mimetype: nil, filename: row.item.fileName)
    }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(tileFill)
                switch presentationState {
                case .loading:
                    AtomWait().frame(width: 20, height: 20)
                case .failed:
                    glyph("Refresh")
                case .idle:
                    if row.item.isOwn, case .sending = row.item.delivery {
                        MediaUploadRing(delivery: row.item.delivery, style: .file) {
                            actions.deleteSend(row.id)
                        }
                            .frame(width: 40, height: 40)
                    } else {
                        glyph(mediaKind.glyphAlias)
                    }
                }
            }
            .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: displayName)
                    .font(.body)
                    .lineLimit(3)
                    .truncationMode(.middle)
                HStack(alignment: .lastTextBaseline, spacing: theme?.design.kit.space(.s2) ?? 8) {
                    Text(presentationState == .failed ? copy(.mediaLoadFailed) : copy(mediaKind.copyKey))
                        .font(.footnote)
                        .foregroundStyle(theme?.color("soft", scheme) ?? .secondary)
                        .lineLimit(presentationState == .failed ? 2 : 1)
                    if let meta {
                        Spacer(minLength: 0)
                        meta
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: answerStyle ? 320 : 264, alignment: .leading)
        .background(fill, in: shape)
        .contentShape(shape)
        .onTapGesture { open() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint(presentationState == .loading ? "" : copy(.mediaOpenFileHint))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(AccessibilityID.mediaFile(id: row.id))
        .onChange(of: fileLoadID) { _, _ in
            cancelDownload()
            state = .idle
        }
        .onChange(of: reconnectGeneration) { _, _ in
            if presentationState == .failed { download(openWhenReady: false) }
        }
        .onDisappear { cancelDownload() }
    }

    @ViewBuilder private func glyph(_ alias: String) -> some View {
        Image(theme?.design.symbol(alias) ?? "ph.file")
            .font(.title3)
            .foregroundStyle(theme?.color("ink", scheme) ?? .primary)
    }

    private func open() {
        guard presentationState != .loading, row.item.media != nil else { return }
        if let local = localMediaFiles[row.id], FileManager.default.fileExists(atPath: local.path) {
            _ = presenter?.presentQuickLook(LiveMediaFile(scriptedURL: local))
            return
        }
        download(openWhenReady: true)
    }

    private func download(openWhenReady: Bool) {
        guard presentationState != .loading, let media = row.item.media else { return }
        if openWhenReady, presenter?.covers == true { return }
        cancelDownload()
        let quickLookRequest = openWhenReady ? presenter?.beginQuickLook(rowID: row.id, media: media) : nil
        if openWhenReady, presenter != nil, quickLookRequest == nil { return }
        let identity = fileLoadID
        let downloadID = UUID()
        activeFileID = identity
        activeDownloadID = downloadID
        activeQuickLookRequest = quickLookRequest
        state = .loading
        downloadTask = Task { @MainActor in
            let file = await access.file(media)
            guard isActiveDownload(downloadID, for: identity) else {
                if let quickLookRequest { presenter?.cancelQuickLook(quickLookRequest) }
                return
            }
            activeQuickLookRequest = nil
            guard let file else {
                if let quickLookRequest { presenter?.cancelQuickLook(quickLookRequest) }
                state = .failed
                downloadTask = nil
                return
            }
            state = .idle
            downloadTask = nil
            if let quickLookRequest { _ = presenter?.finishQuickLook(file, for: quickLookRequest) }
        }
    }

    private func cancelDownload() {
        if let request = activeQuickLookRequest {
            presenter?.cancelQuickLook(request)
            activeQuickLookRequest = nil
        }
        downloadTask?.cancel()
        downloadTask = nil
        activeDownloadID = nil
        activeFileID = nil
    }

    private func isActiveDownload(_ downloadID: UUID, for identity: FileLoadID) -> Bool {
        !Task.isCancelled && activeDownloadID == downloadID && activeFileID == identity && fileLoadID == identity
    }

    private var displayName: String {
        let value = row.item.media?.filename ?? row.item.fileName
        return value.isEmpty ? copy(.file) : value
    }

    private var accessibilityLabel: String {
        guard let theme else { return "" }
        let speech = ChatRowText.speech(row, kind: roomKind, roomTitle: roomTitle, theme: theme)
        var parts = [speech.sender, speech.time, speech.body].compactMap { $0 }
        parts.append(copy(mediaKind.copyKey))
        if !row.item.body.isEmpty { parts.append(row.item.body) }
        parts += [speech.edited, speech.delivery, speech.noAnswer].compactMap { $0 }
        if presentationState == .failed { parts.append(copy(.mediaLoadFailed)) }
        return parts.joined(separator: ", ")
    }

    private func copy(_ key: ChatCopyKey) -> String {
        guard let theme else { return "" }
        return ChatCopy.text(theme.design, key)
    }
}

private struct FileLoadID: Equatable {
    let rowID: String
    let media: ChatMedia?
    let localFileURL: URL?
}

private enum FileDownloadState { case idle, loading, failed }

struct MediaUploadRing: View {
    enum Style { case photo, file }
    let delivery: ChatDelivery
    var style: Style = .photo
    let cancel: () -> Void
    @Environment(\.chatRowEnvironment) private var chat
    @Environment(\.colorScheme) private var scheme

    private var theme: ChatTheme? { chat.theme }
    private var reduceMotion: Bool { chat.reducesMotion }

    var body: some View {
        Button(action: cancel) {
            ZStack {
                Circle().stroke(trackColor, lineWidth: 3)
                if let progress = delivery.uploadProgress {
                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(strokeColor,
                                style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(reduceMotion ? nil : .linear(duration: 0.2), value: progress)
                }
                Image(theme?.design.symbol("X") ?? "ph.x")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(strokeColor)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(copy(.mediaCancelUpload))
        .accessibilityValue(progressValue)
        .messageControl()
    }

    private var strokeColor: Color {
        switch style {
        case .photo: theme?.color("viewerInk", scheme) ?? .white
        case .file: theme?.color("ink", scheme) ?? .primary
        }
    }

    private var trackColor: Color {
        switch style {
        case .photo: strokeColor.opacity(0.3)
        case .file: theme?.color("frame", scheme) ?? .gray.opacity(0.4)
        }
    }

    private var progressValue: String {
        guard let progress = delivery.uploadProgress else { return "" }
        return copy(.mediaUploadProgress, [.number(Int64((progress * 100).rounded()))])
    }

    private func copy(_ key: ChatCopyKey, _ arguments: [AtumCopy.Argument] = []) -> String {
        guard let theme else { return "" }
        return ChatCopy.text(theme.design, key, arguments)
    }
}

private extension ChatItem {
    var fileName: String {
        guard case let .file(name) = kind else { return "" }
        return name
    }
}
