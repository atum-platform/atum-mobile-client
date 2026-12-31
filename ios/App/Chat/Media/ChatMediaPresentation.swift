import AtumChat
import Foundation
import Observation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ChatMediaAccess: Sendable {
    var thumbnail: @MainActor @Sendable (_ media: ChatMedia, _ pixelWidth: Int, _ pixelHeight: Int) async -> Data?
    var content: @MainActor @Sendable (_ media: ChatMedia) async -> Data?
    var file: @MainActor @Sendable (_ media: ChatMedia) async -> LiveMediaFile?
    var uploadLimit: @MainActor @Sendable () async -> UInt64

    static func live(_ model: @escaping @MainActor @Sendable () -> LiveAppModel?) -> Self {
        Self(
            thumbnail: { media, width, height in
                guard let model = model() else { return nil }
                // Encrypted rooms carry `thumbnail_file` as an already-sized encrypted
                // blob; read it via `getMediaContent` rather than asking the homeserver
                // to thumbnail ciphertext. For unthumbnailed images, try server thumbnail
                // first and fall back to full `getMediaContent` (decrypt + local cache).
                if let thumb = media.thumbnailSourceHandle,
                   let data = await model.mediaContent(sourceHandle: thumb) {
                    return data
                }
                guard !Task.isCancelled else { return nil }
                if let data = await model.mediaThumbnail(sourceHandle: media.sourceHandle,
                                                         pixelWidth: width, pixelHeight: height) {
                    return data
                }
                guard !Task.isCancelled, media.thumbnailSourceHandle != media.sourceHandle else { return nil }
                return await model.mediaContent(sourceHandle: media.sourceHandle)
            },
            content: { media in await model()?.mediaContent(sourceHandle: media.sourceHandle) },
            file: { media in
                await model()?.mediaFile(sourceHandle: media.sourceHandle, filename: media.filename,
                                         mimetype: media.mimetype ?? "application/octet-stream")
            },
            uploadLimit: { await model()?.maximumMediaUploadSize() ?? MediaAttachmentPolicy.fallbackUploadLimit }
        )
    }

    init(
        thumbnail: @escaping @MainActor @Sendable (ChatMedia, Int, Int) async -> Data? = { _, _, _ in nil },
        content: @escaping @MainActor @Sendable (ChatMedia) async -> Data? = { _ in nil },
        file: @escaping @MainActor @Sendable (ChatMedia) async -> LiveMediaFile? = { _ in nil },
        uploadLimit: @escaping @MainActor @Sendable () async -> UInt64 = { MediaAttachmentPolicy.fallbackUploadLimit }
    ) {
        self.thumbnail = thumbnail
        self.content = content
        self.file = file
        self.uploadLimit = uploadLimit
    }
}

struct MediaViewerRequest: Identifiable, Equatable {
    let rowID: String
    let media: ChatMedia
    let sender: String
    let timestamp: Date
    let caption: String
    let localFileURL: URL?
    let initialImageData: Data?

    var id: String { rowID }

    static func == (left: MediaViewerRequest, right: MediaViewerRequest) -> Bool {
        left.rowID == right.rowID && left.media == right.media
            && left.sender == right.sender && left.timestamp == right.timestamp
            && left.caption == right.caption && left.localFileURL == right.localFileURL
            && left.initialImageData == right.initialImageData
    }
}

@MainActor
@Observable
final class ChatMediaPresenter {
    var viewer: MediaViewerRequest? {
        didSet { if viewer != nil { quickLookGate.invalidate() } }
    }
    var quickLookFile: LiveMediaFile? {
        didSet { quickLookGate.invalidate() }
    }
    enum Picker { case photos, files }
    struct PickerRequest: Equatable {
        let kind: Picker
        let owner: ObjectIdentifier
        let id = UUID()
    }

    // SwiftUI can lower isPresented before delivering the selection. Retain
    // its identity until the next request or a chat teardown.
    private(set) var pickerRequest: PickerRequest?
    private var pickerPresented = false
    @ObservationIgnored private var quickLookGate = MediaFileOpenGate()
    var quickLookRequest: MediaFileOpenGate.Request? { quickLookGate.pending }
    /// The composer's voice-note ledge is up (recording, review or send):
    /// the chat takes no dropped media then (REQ-2026-12-06-04 Slice 2).
    /// The composer writes it; the chat screen's drop target reads it.
    var voiceNoteLedgeShown = false
    /// REQ-COMPOSER-ATTACH-PASTE-FIX-01: bumped once a picker staged items,
    /// so the composer takes the keyboard back (`ChatMediaPickers`).
    private(set) var composerFocusRequest: UInt64 = 0

    func beginQuickLook(rowID: String, media: ChatMedia) -> MediaFileOpenGate.Request? {
        quickLookGate.begin(rowID: rowID, media: media, isCovered: covers)
    }

    @discardableResult
    func finishQuickLook(_ file: LiveMediaFile, for request: MediaFileOpenGate.Request) -> Bool {
        guard quickLookGate.complete(request, isCovered: covers) else { return false }
        quickLookFile = file
        return true
    }

    func cancelQuickLook(_ request: MediaFileOpenGate.Request) {
        quickLookGate.cancel(request)
    }

    @discardableResult
    func presentQuickLook(_ file: LiveMediaFile) -> Bool {
        quickLookGate.invalidate()
        guard !covers else { return false }
        quickLookFile = file
        return true
    }

    /// REQ-COMPOSER-ATTACH-PASTE-FIX-01: the `+` menu's Photos and Files.
    /// Leave the menu action before presenting. A later tap or teardown
    /// invalidates a queued action, and only one picker can be up.
    func openPicker(_ kind: Picker, for owner: ChatMediaComposerState) {
        guard !covers else { return }
        quickLookGate.invalidate()
        let request = PickerRequest(kind: kind, owner: ObjectIdentifier(owner))
        pickerRequest = request
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pickerRequest == request, !self.covers else { return }
            self.pickerPresented = true
        }
    }

    func presentation(_ kind: Picker, request: PickerRequest?) -> Binding<Bool> {
        Binding(get: {
            request?.kind == kind && self.pickerRequest == request && self.pickerPresented
        }, set: { shown in
            if !shown, request?.kind == kind, self.pickerRequest == request {
                self.pickerPresented = false
            }
        })
    }

    func requestComposerFocus() { composerFocusRequest &+= 1 }

    var covers: Bool {
        viewer != nil || quickLookFile != nil || pickerPresented
    }

    func dismissPicker() {
        pickerRequest = nil
        pickerPresented = false
    }

    func dismissAll() {
        quickLookGate.invalidate()
        viewer = nil
        quickLookFile = nil
        dismissPicker()
    }
}

/// REQ-COMPOSER-ATTACH-PASTE-FIX-01: the `+` menu's system photo picker and
/// file importer, hosted by the chat screen itself. They used to sit on the
/// composer, inside the screen's `.safeAreaBar(edge: .bottom)` and on one
/// view node together, where iOS 26 silently dropped the presentation:
/// Photos and Files did nothing on a phone. Here each has its own anchor on
/// the screen, apart from each other and from the screen's sheets and
/// covers. Every chat that draws a composer is a `ChatScreen` (people,
/// assistant, group, company channel, app chat, thread), so all of them
/// share this one host.
struct ChatMediaPickers: ViewModifier {
    let presenter: ChatMediaPresenter
    let mediaComposer: ChatMediaComposerState
    let scope: MediaAttachmentIntakeScope
    @State private var photoSelection = [PhotosPickerItem]()

    func body(content: Content) -> some View {
        let owner = ObjectIdentifier(mediaComposer)
        let request = presenter.pickerRequest.flatMap { $0.owner == owner ? $0 : nil }
        content
            .background {
                Self.anchor
                    .photosPicker(
                        isPresented: presenter.presentation(.photos, request: request),
                        selection: Binding(get: { photoSelection }, set: { values in
                            guard request?.kind == .photos, presenter.pickerRequest == request else { return }
                            photoSelection = values
                        }),
                        maxSelectionCount: max(1, MediaAttachmentPolicy.maximumItems - mediaComposer.items.count),
                        selectionBehavior: .ordered,
                        matching: .images,
                        preferredItemEncoding: .current
                    )
            }
            .background {
                Self.anchor
                    .fileImporter(
                        isPresented: presenter.presentation(.files, request: request),
                        allowedContentTypes: [.item],
                        allowsMultipleSelection: true,
                        onCompletion: { result in
                            guard request?.kind == .files, presenter.pickerRequest == request,
                                  scope.admitsFiles else { return }
                            importFiles(result)
                        }
                    )
            }
            .onChange(of: photoSelection) { _, items in
                guard !items.isEmpty else { return }
                photoSelection = []
                guard request?.kind == .photos, presenter.pickerRequest == request,
                      scope.admitsPhotos else { return }
                importPhotos(items)
            }
            .onChange(of: owner) { _, _ in
                photoSelection = []
                presenter.dismissPicker()
            }
            .onChange(of: scope) { _, next in
                if !next.admitsPhotos || (request?.kind == .files && !next.admitsFiles) {
                    presenter.dismissPicker()
                }
            }
    }

    /// An invisible view that only presents.
    private static var anchor: some View {
        Color.clear.allowsHitTesting(false).accessibilityHidden(true)
    }

    func importPhotos(_ values: [PhotosPickerItem]) {
        mediaComposer.beginSelection()
        let slots = max(0, MediaAttachmentPolicy.maximumItems - mediaComposer.items.count)
        if values.count > slots { mediaComposer.showTooMany() }
        // Reserve the entire ordered batch before awaiting iCloud. Removing
        // the tray while one photo loads must also remove the later photos.
        let jobs = values.prefix(slots).compactMap { item -> (String, PhotosPickerItem, String)? in
            let name = item.itemIdentifier ?? "photo"
            guard let id = mediaComposer.reserve(.photo, name: name) else { return nil }
            return (id, item, name)
        }
        guard !jobs.isEmpty else { return }
        ChatMediaComposerState.runImports(count: jobs.count) { [mediaComposer] index in
            let (id, item, name) = jobs[index]
            await Self.loadPickedPhoto(id: id, item: item, reservedName: name, into: mediaComposer)
        }
        presenter.requestComposerFocus()
    }

    private static func loadPickedPhoto(id: String, item: PhotosPickerItem, reservedName: String,
                                        into mediaComposer: ChatMediaComposerState) async {
        guard mediaComposer.items.contains(where: { $0.id == id }) else { return }
        if let picked = try? await item.loadTransferable(type: PickedPhotoFile.self) {
            defer { try? FileManager.default.removeItem(at: picked.url) }
            guard mediaComposer.items.contains(where: { $0.id == id }) else { return }
            await mediaComposer.finishPhoto(id: id, url: picked.url, filename: picked.filename,
                                            type: picked.type ?? item.supportedContentTypes.first)
            return
        }
        let data = (try? await item.loadTransferable(type: Data.self)) ?? Data()
        guard mediaComposer.items.contains(where: { $0.id == id }) else { return }
        // PHAsset local identifiers look like "<UUID>/L0/001" — never pass them as filenames.
        let cleanName = reservedName.contains("/") ? nil : reservedName
        await mediaComposer.finishPhoto(id: id, data: data, filename: cleanName, type: item.supportedContentTypes.first)
    }

    private func importFiles(_ result: Result<[URL], any Error>) {
        switch result {
        case let .failure(error):
            let nsError = error as NSError
            if error is CancellationError
                || (nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError) {
                return
            }
            mediaComposer.beginSelection()
            mediaComposer.showImportFailure(.unreadable)
        case let .success(urls):
            guard !urls.isEmpty else { return }
            mediaComposer.beginSelection()
            let slots = max(0, MediaAttachmentPolicy.maximumItems - mediaComposer.items.count)
            if urls.count > slots { mediaComposer.showTooMany() }
            // Acquire security-scoped grants synchronously before `onCompletion`
            // returns so FileProvider tokens cannot expire while queued.
            let jobs = urls.prefix(slots).compactMap { url -> (String, URL, Bool)? in
                guard let id = mediaComposer.reserve(.file, name: url.lastPathComponent) else { return nil }
                return (id, url, url.startAccessingSecurityScopedResource())
            }
            guard !jobs.isEmpty else { return }
            ChatMediaComposerState.runImports(count: jobs.count) { [mediaComposer] index in
                let (id, url, secured) = jobs[index]
                defer { if secured { url.stopAccessingSecurityScopedResource() } }
                guard mediaComposer.items.contains(where: { $0.id == id }) else { return }
                await mediaComposer.finishFile(id: id, url: url)
            }
            presenter.requestComposerFocus()
        }
    }
}

/// Streams a `PhotosPickerItem` directly to a disposable temp file via PhotosUI's
/// native `FileRepresentation` so large HEIC/RAW/iCloud photos never buffer full
/// uncompressed bytes into Swift `Data` heap memory.
private struct PickedPhotoFile: Transferable, Sendable {
    let url: URL
    let filename: String?
    let type: UTType?

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            let fm = FileManager()
            let ext = received.file.pathExtension
            let copy = fm.temporaryDirectory.appendingPathComponent(
                "atum-picked-" + UUID().uuidString + (ext.isEmpty ? "" : "." + ext)
            )
            try fm.copyItem(at: received.file, to: copy)
            let name = received.file.lastPathComponent
            let cleanName = name.isEmpty ? nil : name
            let utType = ext.isEmpty ? nil : UTType(filenameExtension: ext)
            return PickedPhotoFile(url: copy, filename: cleanName, type: utType)
        }
    }
}

/// The words over a chat's greyed `+` choices (REQ-BOT-API-PHOTOS-ONLY-01):
/// a conversation's own reason, else the app chat's pending reason (the
/// pinned export first, once it carries the keys).
@MainActor
enum ChatAttachmentCopy {
    static func reason(_ design: LiveDesign, _ reason: ChatAttachmentReason) -> String {
        switch reason {
        case .conversation: ConversationCopy(design: design).attachments
        case .appReadsTextAndPhotos: text(design, .readsTextAndPhotos)
        case .appReadsTextOnly: text(design, .readsTextOnly)
        }
    }

    static func text(_ design: LiveDesign, _ key: AppChatMediaPendingCopy.Key) -> String {
        // PENDING-COPY: src.matrix.mobile-copy.mobileChatCopy.appMedia.readsTextAndPhotos / readsTextOnly
        if design.copy.contains(key.exportKey) { return design.text(key.exportKey) }
        return AppChatMediaPendingCopy.text(key, locale: design.locale)
    }
}

// MARK: - Drop and paste (REQ-2026-12-06-04 Slice 2)

/// The drop overlay's words: the pinned export first, then the phone's
/// pending table (`MediaDropPendingCopy`).
@MainActor
enum ChatMediaDropCopy {
    static func text(_ design: LiveDesign, _ key: MediaDropPendingCopy.Key) -> String {
        // PENDING-COPY: src.matrix.mobile-copy.mobileChatCopy.dropToAttach / dropToAttachHint
        if design.copy.contains(key.exportKey) { return design.text(key.exportKey) }
        return MediaDropPendingCopy.text(key, locale: design.locale)
    }
}

/// The chat screen as a drop target for photos and files. It takes drops
/// only while `accepts` (the `+`'s own room rules, decided by the screen
/// with `MediaAttachmentIntakePolicy`): otherwise it registers no types, so
/// a drag over a closed, read-only, editing, consent-gated or covered chat
/// shows no badge and no overlay. A drag of text alone never lights it.
struct ChatMediaDropTarget: ViewModifier {
    let accepts: Bool
    /// REQ-BOT-API-PHOTOS-ONLY-01: what the room stages; a photos-only chat
    /// lights only for photos and file URLs.
    let scope: MediaAttachmentIntakeScope
    let design: LiveDesign
    /// The chat column's scheme (a look's ground tone, or the system's).
    let scheme: ColorScheme
    let importProviders: @MainActor ([NSItemProvider]) -> Bool
    @State private var targeted = false

    init(accepts: Bool, scope: MediaAttachmentIntakeScope = .all, design: LiveDesign, scheme: ColorScheme,
         importProviders: @escaping @MainActor ([NSItemProvider]) -> Bool) {
        self.accepts = accepts
        self.scope = scope
        self.design = design
        self.scheme = scheme
        self.importProviders = importProviders
    }

    static let types: [UTType] = [.image, .fileURL, .item]

    func body(content: Content) -> some View {
        let shown = targeted && accepts
        content
            .overlay {
                ZStack {
                    if shown {
                        ChatMediaDropOverlay(design: design, scheme: scheme)
                            .chatMotionTransition(.opacity)
                    }
                }
                .allowsHitTesting(false)
                .chatMotion(.quick, value: shown)
            }
            .onDrop(of: accepts ? Self.types : [],
                    delegate: ChatMediaDropDelegate(accepts: accepts, scope: scope, targeted: $targeted,
                                                    importProviders: importProviders))
            .onChange(of: accepts) { _, open in
                if !open { targeted = false }
            }
            .onChange(of: shown) { _, isShown in
                if isShown {
                    AccessibilityNotification.Announcement(ChatMediaDropCopy.text(design, .dropToAttach)).post()
                }
            }
    }
}

@MainActor
private struct ChatMediaDropDelegate: DropDelegate {
    let accepts: Bool
    let scope: MediaAttachmentIntakeScope
    @Binding var targeted: Bool
    let importProviders: @MainActor ([NSItemProvider]) -> Bool

    func validateDrop(info: DropInfo) -> Bool {
        accepts && MediaAttachmentIntakePolicy.hasAttachableItem(
            info.itemProviders(for: ChatMediaDropTarget.types).map(\.registeredTypeIdentifiers), scope: scope)
    }

    func dropEntered(info: DropInfo) { targeted = validateDrop(info: info) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let valid = validateDrop(info: info)
        if targeted != valid { targeted = valid }
        return DropProposal(operation: valid ? .copy : .cancel)
    }

    func dropExited(info: DropInfo) { targeted = false }

    func performDrop(info: DropInfo) -> Bool {
        targeted = false
        guard accepts else { return false }
        return importProviders(info.itemProviders(for: ChatMediaDropTarget.types))
    }
}

/// What a drag over the chat shows: the column's ground veils the
/// transcript, a quiet dashed outline marks the whole chat as the target,
/// and one glass card says what happens. Kit colours, spacing and radii
/// only; the chat's motion flag (Reduce Motion) turns it into a plain fade.
struct ChatMediaDropOverlay: View {
    let design: LiveDesign
    let scheme: ColorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .title2) private var badge: CGFloat = 44

    var body: some View {
        let kit = design.kit
        let ink = design.color("ink", scheme: scheme)
        let radius = kit.phoneRadius(.lg)
        let increased = contrast == .increased
        ZStack {
            Rectangle()
                .fill(design.color("ground", scheme: scheme).opacity(increased ? 0.9 : 0.72))
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(ink.opacity(increased ? 0.7 : 0.3),
                              style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                .padding(kit.space(.s3))
            VStack(spacing: kit.space(.s2)) {
                Image(design.symbol("Plus"))
                    .font(.title2.weight(.light))
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .foregroundStyle(ink)
                    .frame(width: badge, height: badge)
                    .background(Circle().fill(ink.opacity(0.08)))
                    .accessibilityHidden(true)
                Text(ChatMediaDropCopy.text(design, .dropToAttach))
                    .font(.headline)
                    .foregroundStyle(ink)
                Text(ChatMediaDropCopy.text(design, .dropToAttachHint))
                    .font(.footnote)
                    .foregroundStyle(design.color("muted", scheme: scheme))
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, kit.space(.s6))
            .padding(.vertical, kit.space(.s5))
            .modifier(LiveGlass(design: design, radius: Double(radius)))
            .padding(kit.space(.s6))
        }
        .environment(\.colorScheme, scheme)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(Self.accessibilityID)
    }

    static let accessibilityID = "chat.drop.overlay"
}

/// REQ-COMPOSER-ATTACH-PASTE-FIX-01: the composer field's own text view.
/// Photos and files pasted into it (Paste in the edit menu, Command-V or a
/// paste control) go to the tray; text keeps pasting into the draft.
///
/// The field used to be SwiftUI's vertical `TextField` with a probe that
/// walked the superviews to find a `UITextView` and adopt its paste route.
/// On iOS 26 that text view is not reliably a findable `UITextView` (the
/// field reports itself as a text field), and even when found its
/// `canPerformAction(paste:)` is UIKit's plain-text answer, so a pasteboard
/// holding only a screenshot, a copied photo or a Files item offered no
/// Paste at all. Owning the text view lets it answer for itself:
///
/// - `canPerformAction(paste:)` offers Paste when the pasteboard's type
///   metadata carries a photo or a file (`MediaAttachmentIntakePolicy
///   .pasteRoute`). Only type metadata is read, so opening the edit menu never
///   raises the paste banner.
/// - `paste(_:)` and `paste(itemProviders:)` hand such items to the tray
///   (`ChatMediaComposerState.importItemProviders`, which also refuses files
///   honestly in a photos-only chat) and leave text to UIKit.
/// - The paste handler (`UITextPasteDelegate` + `pasteConfiguration`) still
///   serves drops onto the field itself, which UIKit routes through it.
final class ComposerTextView: UITextView {
    let pasteHandler = ComposerMediaPasteHandler()
    /// The composer wants the keyboard; honoured once the view is in a window.
    var wantsFocus = false
    /// The last draft shared with the store, including edits sent by the delegate.
    var synchronizedDraft = ""

    func applyDraft(_ draft: String) {
        // A render during composition must leave the input method alone. An
        // explicit replacement (Send, an @ pick, another draft) supersedes it.
        guard markedTextRange == nil || draft != synchronizedDraft else { return }
        synchronizedDraft = draft
        guard text != draft else { return }
        let previous = text as NSString? ?? ""
        let selection = selectedRange
        text = draft
        let length = (draft as NSString).length
        let location = selection.location >= previous.length ? length : min(selection.location, length)
        selectedRange = NSRange(location: location, length: 0)
        invalidateIntrinsicContentSize()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, wantsFocus, !isFirstResponder { becomeFirstResponder() }
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(UIResponderStandardEditActions.paste(_:)), pasteRoute(for: .general) == .media {
            return true
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        // A user paste: reading the providers here raises no banner.
        if pasteRoute(for: .general) == .media {
            let board = UIPasteboard.general
            let providers = board.itemProviders
            // UIKit may expose an opaque object instead of image bytes. For
            // an all-private board ask UIKit for the images directly.
            if board.hasImages, providers.allSatisfy({
                MediaAttachmentIntakePolicy.classify(typeIdentifiers: $0.registeredTypeIdentifiers)
                    == .photo(typeIdentifier: MediaAttachmentIntakePolicy.uiKitImageIdentifier)
            }), let images = board.images, pasteHandler.claimImages(images) { return }
            if pasteHandler.claim(providers) { return }
            if board.hasImages, let images = board.images, pasteHandler.claimImages(images) { return }
        }
        super.paste(sender)
    }

    override func canPaste(_ itemProviders: [NSItemProvider]) -> Bool {
        pasteRoute(for: itemProviders) == .media || super.canPaste(itemProviders)
    }

    override func paste(itemProviders: [NSItemProvider]) {
        if pasteRoute(for: itemProviders) == .media, pasteHandler.claim(itemProviders) { return }
        super.paste(itemProviders: itemProviders)
    }

    private func pasteRoute(for pasteboard: UIPasteboard) -> MediaAttachmentIntakePolicy.PasteRoute {
        guard pasteHandler.accepts, pasteboard.numberOfItems > 0 else { return .text }
        // Type metadata only (`types(forItemSet:)`, `hasImages`): never the contents.
        return MediaAttachmentIntakePolicy.pasteRoute(itemTypes: pasteboard.types(forItemSet: nil) ?? [],
                                                      hasImages: pasteboard.hasImages,
                                                      accepts: true, scope: pasteHandler.scope)
    }

    private func pasteRoute(for providers: [NSItemProvider]) -> MediaAttachmentIntakePolicy.PasteRoute {
        MediaAttachmentIntakePolicy.pasteRoute(itemTypes: providers.map(\.registeredTypeIdentifiers),
                                               accepts: pasteHandler.accepts, scope: pasteHandler.scope)
    }
}

/// The composer text view's paste delegate (`ComposerTextView`): while the
/// gate is open its `pasteConfiguration` also admits photos and files, and
/// each such item UIKit routes through it (a drop onto the field, a paste
/// UIKit coordinates itself) goes to the tray; text keeps its default result.
@MainActor
final class ComposerMediaPasteHandler: NSObject, UITextPasteDelegate {
    var accepts = false
    var scope: MediaAttachmentIntakeScope = .all
    var claim: @MainActor ([NSItemProvider]) -> Bool = { _ in false }
    var claimTransform: (@MainActor (NSItemProvider, Bool) -> Bool)?
    var claimImages: @MainActor ([UIImage]) -> Bool = { _ in false }
    private var transformBatchActive = false
    /// The delegate the text view had before (none on the composer's own): every
    /// method this handler does not implement is forwarded to it.
    nonisolated(unsafe) private weak var forwarded: AnyObject?
    private var original: UIPasteConfiguration?
    private var media: UIPasteConfiguration?
    private weak var installedOn: UITextView?
    private var appliedAccepts = false
    private var appliedScope: MediaAttachmentIntakeScope = .all

    func apply(to view: UITextView) {
        if installedOn !== view {
            guard !(view.pasteDelegate is ComposerMediaPasteHandler) else { return }
            original = view.pasteConfiguration
            media = Self.mediaConfiguration(extending: original, scope: scope)
            appliedScope = scope
            installedOn = view
            appliedAccepts = false
        } else if appliedScope != scope {
            // The room's capability changed (an app resolved): rebuild the media types.
            media = Self.mediaConfiguration(extending: original, scope: scope)
            appliedScope = scope
            if appliedAccepts {
                view.pasteConfiguration = original
                appliedAccepts = false
            }
        }
        if accepts {
            if view.pasteDelegate !== self {
                guard !(view.pasteDelegate is ComposerMediaPasteHandler) else { return }
                forwarded = view.pasteDelegate
                view.pasteDelegate = self
            }
        } else if view.pasteDelegate === self {
            view.pasteDelegate = forwarded as? any UITextPasteDelegate
            forwarded = nil
        }
        // UIResponder.pasteConfiguration copies on assignment, so gate on the
        // applied state rather than object identity to avoid per-keystroke churn.
        if appliedAccepts != accepts {
            view.pasteConfiguration = accepts ? media : original
            appliedAccepts = accepts
        }
    }

    func uninstall(from view: UITextView) {
        guard installedOn === view else { return }
        if view.pasteDelegate === self { view.pasteDelegate = forwarded as? any UITextPasteDelegate }
        if appliedAccepts { view.pasteConfiguration = original }
        installedOn = nil
        forwarded = nil
        appliedAccepts = false
    }

    static func mediaConfiguration(extending base: UIPasteConfiguration?,
                                   scope: MediaAttachmentIntakeScope = .all) -> UIPasteConfiguration {
        var identifiers = base?.acceptableTypeIdentifiers ?? []
        for identifier in MediaAttachmentIntakePolicy.pasteTextTypeIdentifiers
            + MediaAttachmentIntakePolicy.pasteMediaTypeIdentifiers(for: scope) where !identifiers.contains(identifier) {
            identifiers.append(identifier)
        }
        return UIPasteConfiguration(acceptableTypeIdentifiers: identifiers)
    }

    func textPasteConfigurationSupporting(_ textPasteConfigurationSupporting: any UITextPasteConfigurationSupporting,
                                          transform item: any UITextPasteItem) {
        if accepts {
            let isFirstInTurn = !transformBatchActive
            if isFirstInTurn {
                transformBatchActive = true
                DispatchQueue.main.async { [weak self] in self?.transformBatchActive = false }
            }
            let claimed = claimTransform?(item.itemProvider, isFirstInTurn) ?? claim([item.itemProvider])
            if claimed {
                item.setNoResult()
                return
            }
        }
        let transform = #selector(UITextPasteDelegate.textPasteConfigurationSupporting(_:transform:))
        if let next = forwarded as? any UITextPasteDelegate, next.responds(to: transform) {
            next.textPasteConfigurationSupporting?(textPasteConfigurationSupporting, transform: item)
        } else {
            item.setDefaultResult()
        }
    }

    nonisolated override func responds(to aSelector: Selector!) -> Bool {
        super.responds(to: aSelector) || (forwarded?.responds(to: aSelector) ?? false)
    }

    nonisolated override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if let forwarded, forwarded.responds(to: aSelector) { return forwarded }
        return super.forwardingTarget(for: aSelector)
    }
}
