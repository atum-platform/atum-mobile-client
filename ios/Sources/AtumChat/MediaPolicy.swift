import Foundation
import UniformTypeIdentifiers

/// The visible classification for a media file.  This deliberately names
/// exported glyph aliases and copy keys, rather than platform symbols or
/// translated words, so the pure chat core remains independent of SwiftUI and
/// of the Matrix SDK.
public enum MediaKind: String, CaseIterable, Equatable, Hashable, Sendable {
    case pdf
    case document
    case spreadsheet
    case presentation
    case archive
    case video
    case audio
    case image
    case other

    /// S4's exported glyph alias. The app resolves this through the committed
    /// design bundle; it must never substitute a raw SF Symbol name.
    public var glyphAlias: String {
        switch self {
        case .pdf: "FileTypePdf"
        case .document: "FileText"
        case .spreadsheet: "FileSpreadsheet"
        case .presentation: "FileTypePpt"
        case .archive: "FileZip"
        case .video: "Movie"
        case .audio: "FileMusic"
        case .image: "FileImage"
        case .other: "File"
        }
    }

    /// The copy key for S4's kind word. File sizes are intentionally never a
    /// presentation fact.
    public var copyKey: ChatCopyKey {
        switch self {
        case .pdf: .mediaKindPDF
        case .document: .mediaKindDocument
        case .spreadsheet: .mediaKindSpreadsheet
        case .presentation: .mediaKindPresentation
        case .archive: .mediaKindArchive
        case .video: .mediaKindVideo
        case .audio: .mediaKindAudio
        case .image: .photo
        case .other: .file
        }
    }

    /// S4 classifies from a declared MIME type before consulting the filename.
    /// MIME parameters and case are transport details, not separate kinds.
    public init(mimetype: String?, filename: String?) {
        if let mimetype = Self.normalizedMimetype(mimetype), let kind = Self.kind(forMimetype: mimetype) {
            self = kind
        } else {
            self = Self.kind(forExtension: Self.fileExtension(filename)) ?? .other
        }
    }

    /// SVG is a file row even when Matrix carries it as `m.image`: homeservers
    /// do not reliably thumbnail it. Other image media use the image
    /// presentation. This retains the MIME fact that `MediaKind` deliberately
    /// normalizes away for its file-card classification.
    public static func usesImagePresentation(mimetype: String?, filename: String?) -> Bool {
        guard Self(mimetype: mimetype, filename: filename) == .image else { return false }
        return normalizedMimetype(mimetype) != "image/svg+xml"
    }

    private static func normalizedMimetype(_ value: String?) -> String? {
        guard let value else { return nil }
        let mediaType = value.split(separator: ";", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        return mediaType?.isEmpty == false ? mediaType : nil
    }

    private static func fileExtension(_ filename: String?) -> String? {
        guard let filename else { return nil }
        let name = filename.split(separator: "?", maxSplits: 1).first.map(String.init) ?? filename
        let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
        return ext.isEmpty ? nil : ext
    }

    private static func kind(forMimetype value: String) -> MediaKind? {
        if value == "application/pdf" { return .pdf }

        if value.contains("msword") || value.contains("wordprocessingml") ||
            ["application/rtf", "application/x-rtf", "text/rtf", "text/plain", "text/markdown"].contains(value) {
            return .document
        }

        if value.contains("ms-excel") || value.contains("spreadsheetml") || value == "text/csv" {
            return .spreadsheet
        }

        if value.contains("ms-powerpoint") || value.contains("presentationml") {
            return .presentation
        }

        if ["application/zip", "application/x-zip-compressed", "application/x-7z-compressed",
            "application/x-rar-compressed", "application/vnd.rar", "application/gzip",
            "application/x-gzip", "application/x-tar"].contains(value) {
            return .archive
        }

        if value.hasPrefix("video/") { return .video }
        if value.hasPrefix("audio/") { return .audio }
        if value.hasPrefix("image/") { return .image }
        return nil
    }

    private static func kind(forExtension value: String?) -> MediaKind? {
        guard let value else { return nil }
        return switch value {
        case "pdf": .pdf
        case "doc", "docx", "pages", "rtf", "txt", "md": .document
        case "xls", "xlsx", "csv", "numbers": .spreadsheet
        case "ppt", "pptx", "key": .presentation
        case "zip", "7z", "rar", "gz", "tar": .archive
        default: nil
        }
    }
}

/// Whether a picked attachment is a processed library photo or an exact file.
/// The picker/importer reports readability and byte length before an item can
/// enter the tray, so upload refusal is deterministic and has no UI imports.
public enum MediaAttachmentKind: Equatable, Hashable, Sendable {
    case photo
    case file
}

public struct MediaAttachmentCandidate: Equatable, Hashable, Sendable {
    public var kind: MediaAttachmentKind
    /// Nil means the importer could not establish a readable length.
    public var byteSize: UInt64?
    public var isReadable: Bool

    public init(kind: MediaAttachmentKind, byteSize: UInt64?, isReadable: Bool = true) {
        self.kind = kind
        self.byteSize = byteSize
        self.isReadable = isReadable
    }
}

/// The one S4 refusal line, expressed as a copy fact. The view resolves the
/// copy key and its argument; it never learns the homeserver byte limit.
public enum MediaAttachmentRefusal: Equatable, Hashable, Sendable {
    case tooMany(limit: Int)
    case tooLargePhoto
    case tooLargeFile
    case tooLargeSome(count: Int)
    case unreadable
    /// REQ-BOT-API-PHOTOS-ONLY-01: a dropped or pasted file that is not a
    /// photo, in a chat that reads only text and photos. Its words are the
    /// room's own reason (`pendingCopyKey`), not an export key.
    case photosOnly
    /// REQ-BOT-API-PHOTOS-ONLY-01: staged media blocked at send time because
    /// the room now resolves as a text-only (legacy-turn or unresolved) app chat.
    case textOnly
    /// Staged media blocked at send time because the room is a closed-files
    /// company conversation (`ConversationCopy.attachments`).
    case conversationClosed

    /// The export key. Pending/conversation cases use their own reason copy;
    /// this fallback is never shown for them.
    public var copyKey: ChatCopyKey {
        switch self {
        case .tooMany: .mediaTooMany
        case .tooLargePhoto: .mediaTooLargePhoto
        case .tooLargeFile: .mediaTooLargeFile
        case .tooLargeSome: .mediaTooLargeSome
        case .unreadable, .photosOnly, .textOnly, .conversationClosed: .mediaUnreadable
        }
    }

    /// The pending words that replace `copyKey`, when the export lacks them.
    public var pendingCopyKey: AppChatMediaPendingCopy.Key? {
        switch self {
        case .photosOnly: .readsTextAndPhotos
        case .textOnly: .readsTextOnly
        default: nil
        }
    }

    public var numberArgument: Int? {
        switch self {
        case let .tooMany(limit): limit
        case let .tooLargeSome(count): count
        case .tooLargePhoto, .tooLargeFile, .unreadable, .photosOnly, .textOnly, .conversationClosed: nil
        }
    }
}

public struct MediaAttachmentDecision: Equatable, Sendable {
    /// Indices into the input batch, in picker order, that the caller stages.
    public var acceptedIndices: [Int]
    /// S4 allows exactly one refusal line, resolved by its prescribed priority.
    public var refusal: MediaAttachmentRefusal?

    public init(acceptedIndices: [Int], refusal: MediaAttachmentRefusal?) {
        self.acceptedIndices = acceptedIndices
        self.refusal = refusal
    }
}

/// Pure S4 attachment admission. It enforces the ten-item tray, uses the
/// server's advertised max-upload size when available (20 MiB only when that
/// read fails), and keeps a valid subset in source order.
public enum MediaAttachmentPolicy {
    public static let maximumItems = 10
    public static let fallbackUploadLimit: UInt64 = 20 * 1024 * 1024

    public static func decide(stagedCount: Int, candidates: [MediaAttachmentCandidate],
                              uploadLimit: UInt64?) -> MediaAttachmentDecision {
        let batch = MediaAttachmentIntakePolicy.planBatch(incomingCount: candidates.count,
                                                         existingCount: stagedCount)
        let considered = candidates.prefix(batch.admittedCount)
        let limit = uploadLimit ?? fallbackUploadLimit

        var accepted = [Int]()
        var tooLarge = [MediaAttachmentCandidate]()
        var hasUnreadable = false

        for (index, candidate) in considered.enumerated() {
            guard candidate.isReadable, let byteSize = candidate.byteSize, byteSize > 0 else {
                hasUnreadable = true
                continue
            }
            guard byteSize <= limit else {
                tooLarge.append(candidate)
                continue
            }
            accepted.append(index)
        }

        // The UI reports a cap first. Entries beyond the available slots are
        // deliberately not inspected: they were never admitted to this pick.
        if let refusal = batch.refusal {
            return MediaAttachmentDecision(acceptedIndices: accepted, refusal: refusal)
        }

        if tooLarge.count > 1 {
            return MediaAttachmentDecision(acceptedIndices: accepted,
                                           refusal: .tooLargeSome(count: tooLarge.count))
        }
        if let only = tooLarge.first {
            return MediaAttachmentDecision(acceptedIndices: accepted,
                                           refusal: only.kind == .photo ? .tooLargePhoto : .tooLargeFile)
        }
        if hasUnreadable {
            return MediaAttachmentDecision(acceptedIndices: accepted, refusal: .unreadable)
        }
        return MediaAttachmentDecision(acceptedIndices: accepted, refusal: nil)
    }
}

/// REQ-BOT-API-PHOTOS-ONLY-01: what a chat's composer may stage, one answer
/// for the `+` menu, a drop and a paste.
public enum MediaAttachmentIntakeScope: Equatable, Sendable {
    /// Photos and files.
    case all
    /// Photos only: a Bot API app host forwards `m.image` and drops every
    /// other media event without starting a turn.
    case photosOnly
    /// Text only.
    case none

    public var admitsPhotos: Bool { self != .none }
    public var admitsFiles: Bool { self == .all }

    /// Whether a classified item may be staged. In `.photosOnly`, a bare file
    /// URL is admitted only to be resolved: the loader stages it if the file
    /// on disk is a photo (`classifyFileURL`) and refuses it otherwise.
    public func admits(_ classification: MediaAttachmentIntakePolicy.Classification) -> Bool {
        switch (self, classification) {
        case (.all, .photo), (.all, .file), (.photosOnly, .photo): true
        case let (.photosOnly, .file(identifier)): UTType(identifier)?.conforms(to: .fileURL) == true
        default: false
        }
    }

    /// Whether a prepared outgoing attachment may be sent under this scope.
    public func admits(_ attachment: OutgoingChatAttachment) -> Bool {
        switch (self, attachment.kind) {
        case (.all, _), (.photosOnly, .image): true
        default: false
        }
    }
}

/// REQ-BOT-API-PHOTOS-ONLY-01: how an app bot's turns reach it
/// (`AppBotDescriptor.TransportMode`, which this pure core cannot import).
public enum AppChatTransport: Equatable, Sendable {
    case botAPI
    case legacyTurn
}

/// REQ-BOT-API-PHOTOS-ONLY-01: why a chat's `+` greys out some or all of
/// Photos and Files. The reason heads the section; nothing is hidden.
public enum ChatAttachmentReason: Equatable, Sendable {
    /// A company DM or group DM: no protected-file audience yet
    /// (`ConversationCopy.attachments`).
    case conversation
    /// A Bot API app chat (`AppChatMediaPendingCopy.Key.readsTextAndPhotos`).
    case appReadsTextAndPhotos
    /// A legacy-turn app chat, or one whose app is not resolved yet
    /// (`AppChatMediaPendingCopy.Key.readsTextOnly`).
    case appReadsTextOnly
}

/// REQ-BOT-API-PHOTOS-ONLY-01: the room's attachment capability, resolved
/// once and read by the `+`, the drop target and the paste handler.
public struct ChatAttachmentCapability: Equatable, Sendable {
    public let scope: MediaAttachmentIntakeScope
    public let reason: ChatAttachmentReason?

    public init(scope: MediaAttachmentIntakeScope, reason: ChatAttachmentReason?) {
        self.scope = scope
        self.reason = reason
    }

    public static let all = ChatAttachmentCapability(scope: .all, reason: nil)

    /// A company conversation stays closed for its own reason. An app chat
    /// (by room kind, or by resolved app metadata) reads photos only over the
    /// Bot API; a legacy-turn app, or one whose app has not resolved yet,
    /// reads text only (fail closed). Every other chat takes photos and files.
    public static func resolve(kind: RoomKind, isConversation: Bool,
                               appTransport: AppChatTransport?) -> ChatAttachmentCapability {
        if isConversation { return ChatAttachmentCapability(scope: .none, reason: .conversation) }
        guard kind == .appBot || appTransport != nil else { return .all }
        return appTransport == .botAPI
            ? ChatAttachmentCapability(scope: .photosOnly, reason: .appReadsTextAndPhotos)
            : ChatAttachmentCapability(scope: .none, reason: .appReadsTextOnly)
    }

    /// Refusal shown when this capability rejects staged media at send time.
    public var mediaRefusal: MediaAttachmentRefusal? {
        switch reason {
        case .appReadsTextAndPhotos: .photosOnly
        case .appReadsTextOnly: .textOnly
        case .conversation: .conversationClosed
        case nil:
            switch scope {
            case .all: nil
            case .photosOnly: .photosOnly
            case .none: .textOnly
            }
        }
    }

    /// Returns a refusal if any prepared outgoing attachment violates this
    /// capability at send time (e.g., a PDF staged before catalog refresh
    /// reclassified the room as an app bot).
    public func sendRefusal(for attachments: [OutgoingChatAttachment]) -> MediaAttachmentRefusal? {
        guard attachments.contains(where: { !scope.admits($0) }) else { return nil }
        return mediaRefusal
    }
}

public enum MediaAttachmentIntakePolicy {
    public enum Classification: Equatable, Sendable {
        case photo(typeIdentifier: String)
        case file(typeIdentifier: String)
        case textOnly
        case unsupported
    }

    public static func canAcceptDroppedOrPastedMedia(attachmentsClosed: Bool, isEditing: Bool,
                                                    aiConsentBlocked: Bool, isCovered: Bool,
                                                    isVoiceNoteLedgeShown: Bool) -> Bool {
        !(attachmentsClosed || isEditing || aiConsentBlocked || isCovered || isVoiceNoteLedgeShown)
    }

    /// Slice 2: whether this room's attachments are closed for a drop or a
    /// paste, by the same rules as the `+`: a room whose capability stages
    /// nothing (company DMs, legacy-turn or unresolved app chats), a read-only
    /// room, a composer the search bar replaced, or a room whose `+` offers no
    /// Photos or Files. A Bot API app chat stays open for photos
    /// (REQ-BOT-API-PHOTOS-ONLY-01); `hasAttachableItem` and the loader narrow it.
    public static func attachmentsClosed(kind: RoomKind, scope: MediaAttachmentIntakeScope,
                                         isReadOnly: Bool, isComposerHidden: Bool) -> Bool {
        scope == .none || isReadOnly || isComposerHidden || !ComposerRules.addMenuOffersFiles(kind: kind)
    }

    /// Slice 2: whether a drag carries at least one item the composer can
    /// stage in `scope` (one type-identifier list per item). Text, links and
    /// web clips alone never light the drop target; in a photos-only chat a
    /// PDF, movie, audio or archive does not either.
    public static func hasAttachableItem(_ items: [[String]], scope: MediaAttachmentIntakeScope = .all) -> Bool {
        items.contains { scope.admits(classify(typeIdentifiers: $0)) }
    }

    /// Slice 2: the composer field's paste types while the gate is open: the
    /// text a text view always pastes, plus photos, file URLs and documents.
    /// Matching is by conformance, so `public.data` covers the document
    /// families `classify` stages; anything it refuses pastes as before.
    public static let pasteTextTypeIdentifiers: [String] = [
        UTType.text, .plainText, .utf8PlainText, .utf16PlainText, .rtf, .rtfd, .flatRTFD, .html, .url,
    ].map(\.identifier)

    public static let pasteMediaTypeIdentifiers: [String] = [
        UTType.image, .fileURL, .pdf, .movie, .audiovisualContent, .audio, .archive, .data,
    ].map(\.identifier)

    /// REQ-BOT-API-PHOTOS-ONLY-01: the media paste types `scope` advertises.
    /// A photos-only chat takes images and file URLs (a file URL is staged
    /// only if it resolves to a photo); a closed chat adds none.
    public static func pasteMediaTypeIdentifiers(for scope: MediaAttachmentIntakeScope) -> [String] {
        switch scope {
        case .all: pasteMediaTypeIdentifiers
        case .photosOnly: [UTType.image, .fileURL].map(\.identifier)
        case .none: []
        }
    }

    /// REQ-COMPOSER-ATTACH-PASTE-FIX-01: where a Paste in the composer field
    /// goes (edit menu, Command-V or a paste control).
    public enum PasteRoute: Equatable, Sendable {
        /// The pasteboard carries a photo or a file: the field offers Paste
        /// even when it holds no text, and the items go to the tray.
        case media
        /// Text, links and web clips paste into the draft as before.
        case text
    }

    /// REQ-COMPOSER-ATTACH-PASTE-FIX-01: the route for a pasteboard described
    /// only by its type metadata (one identifier list per item), so deciding
    /// never reads the pasteboard's contents and never raises the paste
    /// banner. Any photo or file takes the media route while the gate is
    /// open, even one `scope` refuses: a photos-only chat then shows its
    /// honest refusal instead of pasting nothing. `hasImages` covers a
    /// pasteboard whose item types could not be listed.
    public static func pasteRoute(itemTypes: [[String]], hasImages: Bool = false, accepts: Bool,
                                  scope: MediaAttachmentIntakeScope) -> PasteRoute {
        guard accepts, scope != .none else { return .text }
        if itemTypes.isEmpty { return hasImages ? .media : .text }
        let carriesMedia = itemTypes.contains { types in
            switch classify(typeIdentifiers: types) {
            case .photo, .file: true
            case .textOnly, .unsupported: false
            }
        }
        if carriesMedia { return .media }
        // UIKit can report images even when no listed type declares an image.
        if hasImages, !itemTypes.contains(where: { classify(typeIdentifiers: $0) == .textOnly }) {
            return .media
        }
        return .text
    }

    public static let uiKitImageIdentifier = "com.apple.uikit.image"

    public static func classify(typeIdentifiers: [String]) -> Classification {
        let types = typeIdentifiers.compactMap { UTType($0) }
        if types.contains(where: { $0.conforms(to: .directory) || $0.conforms(to: .package) || $0.conforms(to: .volume) }) {
            return .unsupported
        }
        // Providers can advertise a still preview before the original GIF.
        if let gif = types.first(where: { $0.conforms(to: .gif) }) {
            return .photo(typeIdentifier: gif.identifier)
        }
        if let image = types.first(where: { $0 != .image && isPhotoRepresentation($0) }) {
            return .photo(typeIdentifier: image.identifier)
        }
        // A mixed paste must not drop a UIKit-only photo just because
        // another provider in the batch has a public image representation.
        if typeIdentifiers.contains(uiKitImageIdentifier) {
            return .photo(typeIdentifier: uiKitImageIdentifier)
        }
        if let file = types.first(where: isExplicitDocument) {
            return .file(typeIdentifier: file.identifier)
        }
        if let fileURL = types.first(where: { $0.conforms(to: .fileURL) }) {
            return .file(typeIdentifier: fileURL.identifier)
        }
        if types.contains(where: isClipboardText) { return .textOnly }
        if types.contains(.image) { return .photo(typeIdentifier: UTType.image.identifier) }

        let generic: [UTType] = [.item, .data, .content]
        if let file = types.first(where: { !generic.contains($0) && isFileRepresentation($0) })
            ?? types.first(where: isFileRepresentation) {
            return .file(typeIdentifier: file.identifier)
        }
        return .unsupported
    }

    /// A file URL carries a filename and disk metadata, so even a plain-text
    /// file is an attachment. A directory has no file contents to attach.
    public static func classifyFileURL(contentType: UTType?, isRegularFile: Bool) -> Classification {
        guard isRegularFile else { return .unsupported }
        guard let contentType else { return .file(typeIdentifier: UTType.data.identifier) }
        return isPhotoRepresentation(contentType)
            ? .photo(typeIdentifier: contentType.identifier)
            : .file(typeIdentifier: contentType.identifier)
    }

    public static func planBatch(incomingCount: Int, existingCount: Int,
                                 maximumItems: Int = MediaAttachmentPolicy.maximumItems)
        -> (admittedCount: Int, refusal: MediaAttachmentRefusal?) {
        let limit = max(0, maximumItems)
        let slots = max(0, limit - max(0, existingCount))
        return (min(max(0, incomingCount), slots), incomingCount > slots ? .tooMany(limit: limit) : nil)
    }

    private static func isClipboardText(_ type: UTType) -> Bool {
        type.conforms(to: .text) || type.conforms(to: .flatRTFD) || type.conforms(to: .url)
    }

    private static func isPhotoRepresentation(_ type: UTType) -> Bool {
        type.conforms(to: .image) && !type.conforms(to: .svg)
    }

    private static func isExplicitDocument(_ type: UTType) -> Bool {
        // Text copies can carry web archives, link previews and app metadata.
        let families: [UTType] = [.pdf, .svg, .archive, .audio, .audiovisualContent, .spreadsheet,
                                  .presentation, .delimitedText, .json, .epub, .vCard, .calendarEvent, .database]
        return families.contains { type.conforms(to: $0) }
    }

    private static func isFileRepresentation(_ type: UTType) -> Bool {
        type.conforms(to: .data) || type.conforms(to: .content) || type.conforms(to: .item)
    }
}

/// Single-owner open fence for file Quick Look presentation.
///
/// Each file row owns an independent asynchronous download task while the chat
/// owns one Quick Look slot. A slower download from an earlier tap must not
/// replace a newer file, a local preview, a photo viewer, or a dismissed cover.
public struct MediaFileOpenGate: Equatable, Sendable {
    public struct Request: Equatable, Hashable, Sendable {
        public let rowID: String
        public let media: ChatMedia
        public let token: UUID

        public init(rowID: String, media: ChatMedia, token: UUID = UUID()) {
            self.rowID = rowID
            self.media = media
            self.token = token
        }
    }

    public private(set) var pending: Request?

    public init() {}

    /// Begins an asynchronous file open for `rowID` and `media`, superseding
    /// any earlier pending request. Refuses when another cover is active.
    public mutating func begin(rowID: String, media: ChatMedia, isCovered: Bool,
                               token: UUID = UUID()) -> Request? {
        guard !isCovered else { return nil }
        let request = Request(rowID: rowID, media: media, token: token)
        pending = request
        return request
    }

    /// Admits presenting the downloaded file only when `request` is still the
    /// latest pending request and no cover has opened in the meantime.
    public mutating func complete(_ request: Request, isCovered: Bool) -> Bool {
        guard pending == request, !isCovered else { return false }
        pending = nil
        return true
    }

    /// Clears `request` only if it is still active; cancelling a superseded
    /// row never cancels a newer row's open.
    public mutating func cancel(_ request: Request) {
        if pending == request { pending = nil }
    }

    /// Invalidates any in-flight file open when another presentation starts
    /// or presentations are dismissed.
    public mutating func invalidate() {
        pending = nil
    }
}
