import AtumChat
import Foundation
import Observation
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
                await model()?.mediaThumbnail(sourceHandle: media.thumbnailSourceHandle ?? media.sourceHandle,
                                              pixelWidth: width, pixelHeight: height)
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
    var viewer: MediaViewerRequest?
    var quickLookFile: LiveMediaFile?
    var photoPickerPresented = false
    var fileImporterPresented = false
    /// The composer's voice-note ledge is up (recording, review or send):
    /// the chat takes no dropped media then (REQ-2026-12-06-04 Slice 2).
    /// The composer writes it; the chat screen's drop target reads it.
    var voiceNoteLedgeShown = false

    var covers: Bool {
        viewer != nil || quickLookFile != nil || photoPickerPresented || fileImporterPresented
    }

    func dismissAll() {
        viewer = nil
        quickLookFile = nil
        photoPickerPresented = false
        fileImporterPresented = false
    }
}

extension EnvironmentValues {
    @Entry var chatMediaAccess = ChatMediaAccess()
    /// What this chat's composer may stage, and why it greys out Photos or Files
    /// (REQ-BOT-API-PHOTOS-ONLY-01). A company DM or group DM has no protected-file
    /// audience yet; a Bot API app reads text and photos; a legacy-turn app, or an app
    /// chat whose app has not resolved yet, reads text only. The `+` shows the reason
    /// over its greyed choices; the drop target and the paste handler follow the scope.
    @Entry var chatAttachmentCapability: ChatAttachmentCapability = .all
    @Entry var chatMediaPresenter: ChatMediaPresenter?
    @Entry var chatLocalMediaFiles: [String: URL] = [:]
    @Entry var chatMediaRetryGeneration: UInt64 = 0
    @Entry var chatMediaNamespace: Namespace.ID?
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
            info.itemProviders(for: [.item]).map(\.registeredTypeIdentifiers), scope: scope)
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
        return importProviders(info.itemProviders(for: [.item]))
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

/// Photos and files pasted into the composer field (Paste in the edit menu,
/// or Command-V). The field stays SwiftUI's own vertical `TextField`, so its
/// growth, focus, Dynamic Type, dictation and `composer.field` identity are
/// unchanged; this non-interactive background finds the `UITextView` behind it
/// (iOS 16 to 26) and adopts UIKit's own paste route on it:
///
/// - `pasteConfiguration`: while the gate is open the text view also accepts
///   images, file URLs and documents, so iOS itself offers Paste for them.
///   The pasteboard is never read until the person pastes, so no paste
///   permission banner appears. While closed, the original configuration.
/// - `UITextPasteDelegate`: each pasted item goes to
///   `ChatMediaComposerState.importItemProviders`. A claimed item inserts
///   nothing; text, links and web clips (`.textOnly`) fall through to the
///   view's previous delegate or the default insertion into the draft.
///
/// If the text view cannot be found the field simply pastes text as before.
struct ComposerMediaPasteBridge: UIViewRepresentable {
    let accepts: Bool
    /// REQ-BOT-API-PHOTOS-ONLY-01: the media paste types follow the room.
    var scope: MediaAttachmentIntakeScope = .all
    let claim: @MainActor ([NSItemProvider]) -> Bool

    func makeUIView(context: Context) -> ComposerMediaPasteProbe { ComposerMediaPasteProbe() }

    func updateUIView(_ view: ComposerMediaPasteProbe, context: Context) {
        view.handler.claim = claim
        view.handler.scope = scope
        view.handler.accepts = accepts
        view.attachIfNeeded()
    }

    static func dismantleUIView(_ view: ComposerMediaPasteProbe, coordinator: ()) { view.detach() }
}

final class ComposerMediaPasteProbe: UIView {
    let handler = ComposerMediaPasteHandler()
    private weak var textView: UITextView?

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return detach() }
        // SwiftUI places the field's platform view in the same pass.
        Task { @MainActor [weak self] in self?.attachIfNeeded() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        attachIfNeeded()
    }

    func attachIfNeeded() {
        guard let window else { return }
        if let textView, textView.window === window {
            handler.apply(to: textView)
            return
        }
        if let textView { handler.uninstall(from: textView) }
        guard let found = Self.textView(near: self, in: window) else { return }
        textView = found
        handler.apply(to: found)
    }

    func detach() {
        if let textView { handler.uninstall(from: textView) }
        textView = nil
    }

    /// The editable text view under this probe: the nearest ancestor's
    /// subtree is searched first, and the one overlapping the probe most wins.
    static func textView(near probe: UIView, in window: UIWindow) -> UITextView? {
        let target = probe.convert(probe.bounds, to: window)
        guard target.width > 0, target.height > 0 else { return nil }
        var ancestor = probe.superview
        for _ in 0..<8 {
            guard let current = ancestor else { return nil }
            var best: (view: UITextView, area: CGFloat)?
            visit(current, skipping: probe) { view in
                guard let text = view as? UITextView, text.isEditable else { return }
                let overlap = text.convert(text.bounds, to: window).intersection(target)
                guard !overlap.isNull, overlap.width > 0, overlap.height > 0 else { return }
                let area = overlap.width * overlap.height
                if area > (best?.area ?? 0) { best = (text, area) }
            }
            if let best { return best.view }
            ancestor = current.superview
        }
        return nil
    }

    private static func visit(_ view: UIView, skipping: UIView, _ body: (UIView) -> Void) {
        guard view !== skipping else { return }
        body(view)
        for child in view.subviews { visit(child, skipping: skipping, body) }
    }
}

@MainActor
final class ComposerMediaPasteHandler: NSObject, UITextPasteDelegate {
    var accepts = false
    var scope: MediaAttachmentIntakeScope = .all
    var claim: @MainActor ([NSItemProvider]) -> Bool = { _ in false }
    /// The delegate the text view had before (SwiftUI's, if any): every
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
        if accepts, claim([item.itemProvider]) {
            item.setNoResult()
            return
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
