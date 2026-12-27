import AtumChat
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum AttachmentPreparationFailure: Error, Equatable, Sendable {
    case tooLargePhoto
    case tooLargeFile
    case unreadable
    /// REQ-BOT-API-PHOTOS-ONLY-01: a dropped or pasted file that is not a
    /// photo, in a chat that reads only text and photos.
    case notAPhoto
}

/// One tile in the composer while its local bytes are being prepared.
struct StagedChatAttachment: Identifiable, Equatable, Sendable {
    enum Hint: Equatable, Sendable { case photo, file }
    enum State: Equatable, Sendable {
        case preparing
        case ready(OutgoingChatAttachment)
    }

    let id: String
    var hint: Hint
    var displayName: String
    var state: State

    var outgoing: OutgoingChatAttachment? {
        guard case let .ready(value) = state else { return nil }
        return value
    }
}

/// Turns picker/importer/paste results into bounded, metadata-free files staged
/// under `<folder>/<id>/<safeFilename>` so `MatrixRustSDK`'s `Timeline.sendAttachment`
/// preserves the exact user filename (`Path::file_name`) and local-echo matching
/// stays deterministic. Prepared files survive chat navigation and are wiped on launch.
actor AttachmentPreparer {
    static let shared = AttachmentPreparer()
    static let maximumItems = 10
    static let fallbackUploadLimit: UInt64 = 20 * 1_024 * 1_024
    /// Generous raw-input safety cap for pre-downsample photos (RAW/TIFF/PNG screenshots).
    /// GIFs and non-image files are checked directly against the room's `uploadLimit`.
    static let rawPhotoInputCeiling: UInt64 = 100 * 1_024 * 1_024
    private static let maximumPhotoLongSide = 2_560
    private static let maximumThumbnailLongSide = 800

    nonisolated static var viewerShareFolder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("atum-media-viewer", isDirectory: true)
    }

    private let folder: URL
    private var retiredEchoes = [OutgoingChatAttachment]()

    init(folder: URL? = nil) {
        self.folder = folder ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("atum-chat-attachments", isDirectory: true)
    }

    func cleanForLaunch() {
        retiredEchoes.removeAll()
        let fm = FileManager()
        // Old composer recovery files may contain Ogg bytes and media keys.
        // Keep their original seven-day expiry across an app upgrade.
        if let files = fm.enumerator(at: Self.legacyVoiceDirectory,
                                     includingPropertiesForKeys: [.contentModificationDateKey]) {
            let cutoff = Date().addingTimeInterval(-7 * 24 * 60 * 60)
            for case let file as URL in files where file.pathExtension == "json" {
                if let updated = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                   updated < cutoff { try? fm.removeItem(at: file) }
            }
        }
        try? fm.removeItem(at: folder)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try? fm.removeItem(at: Self.viewerShareFolder)
    }

    private static var legacyVoiceDirectory: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Atum/VoiceNoteSends", isDirectory: true)
    }

    static func purgeLegacyVoiceNotes(accountID: String? = nil) throws {
        var directory = legacyVoiceDirectory
        if let accountID {
            let digest = SHA256.hash(data: Data(accountID.utf8)).map { String(format: "%02x", $0) }.joined()
            directory.appendPathComponent(digest, isDirectory: true)
        }
        do { try FileManager.default.removeItem(at: directory) }
        catch CocoaError.fileNoSuchFile {}
    }

    func preparePhoto(data: Data, suggestedFilename: String?, type: UTType?,
                      uploadLimit: UInt64) async throws -> OutgoingChatAttachment {
        let folder = self.folder
        return try await Task.detached(priority: .userInitiated) {
            try Self.preparePhotoSync(data: data, suggestedFilename: suggestedFilename,
                                      type: type, uploadLimit: uploadLimit, folder: folder)
        }.value
    }

    /// Streams directly from disk via `CGImageSourceCreateWithURL` (`kCGImageSourceShouldCache: false`)
    /// so 48MP HEIC/RAW photos from PhotosUI never allocate a full-size uncompressed bitmap or Data buffer.
    func preparePhoto(url: URL, suggestedFilename: String?, type: UTType?,
                      uploadLimit: UInt64) async throws -> OutgoingChatAttachment {
        let folder = self.folder
        return try await Task.detached(priority: .userInitiated) {
            let secured = url.startAccessingSecurityScopedResource()
            defer { if secured { url.stopAccessingSecurityScopedResource() } }
            return try Self.coordinateRead(at: url) { readableURL in
                let info = try Self.inspectFile(readableURL)
                guard let source = CGImageSourceCreateWithURL(readableURL as CFURL, Self.sourceOptions) else {
                    throw AttachmentPreparationFailure.unreadable
                }
                return try Self.preparePhotoSync(source: source, sourceByteCount: UInt64(info.size),
                                                 suggestedFilename: suggestedFilename ?? info.name,
                                                 type: type ?? info.type, uploadLimit: uploadLimit,
                                                 folder: folder)
            }
        }.value
    }

    func prepareFile(url: URL, uploadLimit: UInt64, suggestedFilename: String? = nil,
                     type: UTType? = nil) async throws -> OutgoingChatAttachment {
        let folder = self.folder
        return try await Task.detached(priority: .userInitiated) {
            let secured = url.startAccessingSecurityScopedResource()
            defer { if secured { url.stopAccessingSecurityScopedResource() } }
            return try Self.coordinateRead(at: url) { readableURL in
                let info = try Self.inspectFile(readableURL)
                try Self.checkSize(info.size, uploadLimit: uploadLimit, tooLarge: .tooLargeFile)
                let fm = FileManager()
                return try Self.stageFileSync(suggestedFilename: suggestedFilename ?? info.name,
                                              type: type ?? info.type,
                                              uploadLimit: uploadLimit,
                                              folder: folder) { destination in
                    try fm.copyItem(at: readableURL, to: destination)
                }
            }
        }.value
    }

    func prepareFile(data: Data, suggestedFilename: String?, type: UTType?,
                     uploadLimit: UInt64) async throws -> OutgoingChatAttachment {
        let folder = self.folder
        return try await Task.detached(priority: .userInitiated) {
            try Self.checkSize(data.count, uploadLimit: uploadLimit, tooLarge: .tooLargeFile)
            return try Self.stageFileSync(suggestedFilename: suggestedFilename,
                                          type: type,
                                          uploadLimit: uploadLimit,
                                          folder: folder) { destination in
                try data.write(to: destination, options: .atomic)
            }
        }.value
    }

    func prepareVoiceNote(_ note: OutgoingVoiceNote,
                          extraContentJSON: String?) async throws -> OutgoingChatAttachment {
        let folder = self.folder
        return try await Task.detached(priority: .userInitiated) {
            let fm = FileManager()
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let id = UUID().uuidString.lowercased()
            let name = Self.safeFilename(note.filename, fallback: "Voice note.ogg", extension: "ogg")
            let itemFolder = folder.appendingPathComponent(id, isDirectory: true)
            try fm.createDirectory(at: itemFolder, withIntermediateDirectories: true)
            let destination = itemFolder.appendingPathComponent(name)
            do {
                try note.bytes.write(to: destination, options: [.atomic, .completeFileProtection])
            } catch {
                try? fm.removeItem(at: itemFolder)
                throw AttachmentPreparationFailure.unreadable
            }
            return OutgoingChatAttachment(
                id: id,
                kind: .voice(durationMilliseconds: note.metadata.duration,
                             waveform: note.metadata.waveform,
                             extraContentJSON: extraContentJSON),
                filePath: destination.path,
                filename: name,
                mimetype: VoiceNoteFormat.mimeType,
                byteSize: UInt64(note.bytes.count)
            )
        }.value
    }

    // Keep one recent batch through the Quick Look / viewer handoff.
    // Never evict drafts, in-flight uploads or echoes awaiting a remote row.
    func retireEcho(_ attachment: OutgoingChatAttachment) {
        retiredEchoes.append(attachment)
        while retiredEchoes.count > Self.maximumItems {
            remove(retiredEchoes.removeFirst())
        }
    }

    func remove(_ attachment: OutgoingChatAttachment) {
        guard let directory = ownedDirectory(for: attachment) else { return }
        // Delete only the UUID directory we created. Never follow a supplied
        // path into another directory, even for a scripted or restored draft.
        try? FileManager.default.removeItem(at: directory)
        removeThumbnail(attachment)
    }

    func removeThumbnail(_ attachment: OutgoingChatAttachment) {
        guard ownedDirectory(for: attachment) != nil, let path = attachment.thumbnailPath else { return }
        let thumbnail = folder.appendingPathComponent(attachment.id + "-thumbnail.jpg")
        guard path == thumbnail.path else { return }
        try? FileManager.default.removeItem(at: thumbnail)
    }

    private func ownedDirectory(for attachment: OutgoingChatAttachment) -> URL? {
        guard UUID(uuidString: attachment.id)?.uuidString.lowercased() == attachment.id else { return nil }
        let directory = folder.appendingPathComponent(attachment.id, isDirectory: true)
        let file = URL(fileURLWithPath: attachment.filePath)
        guard file.deletingLastPathComponent().path == directory.path,
              file.lastPathComponent == attachment.filename else { return nil }
        return directory
    }

    /// Coordinates reading a URL through `NSFileCoordinator` so dataless iCloud Drive
    /// and third-party FileProvider items materialize before inspection/copy.
    nonisolated static func coordinateRead<T>(at url: URL, read: (URL) throws -> T) throws -> T {
        var coordinationError: NSError?
        var outcome: Result<T, any Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [.withoutChanges], error: &coordinationError) { coordinatedURL in
            outcome = Result { try read(coordinatedURL) }
        }
        if let outcome { return try outcome.get() }
        if coordinationError != nil { throw AttachmentPreparationFailure.unreadable }
        return try read(url)
    }

    // Provider callbacks also use this while their source URL is accessible.
    nonisolated static func inspectFile(_ url: URL) throws -> (size: Int, name: String, type: UTType?) {
        guard url.isFileURL, !url.path.isEmpty,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .nameKey, .contentTypeKey]),
              values.isRegularFile == true, let size = values.fileSize, size > 0 else {
            throw AttachmentPreparationFailure.unreadable
        }
        let type = UTType(filenameExtension: url.pathExtension) ?? values.contentType
        return (size, values.name ?? url.lastPathComponent, type)
    }

    nonisolated static func checkSize(_ size: Int, uploadLimit: UInt64,
                                      tooLarge: AttachmentPreparationFailure) throws {
        guard size > 0 else { throw AttachmentPreparationFailure.unreadable }
        guard UInt64(size) <= uploadLimit else { throw tooLarge }
    }

    private nonisolated static var sourceOptions: CFDictionary {
        [kCGImageSourceShouldCache: false] as CFDictionary
    }

    private nonisolated static func preparePhotoSync(
        data: Data, suggestedFilename: String?, type: UTType?, uploadLimit: UInt64, folder: URL
    ) throws -> OutgoingChatAttachment {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else {
            throw AttachmentPreparationFailure.unreadable
        }
        return try preparePhotoSync(source: source, sourceByteCount: UInt64(data.count),
                                    suggestedFilename: suggestedFilename, type: type,
                                    uploadLimit: uploadLimit, folder: folder)
    }

    private nonisolated static func preparePhotoSync(
        source: CGImageSource, sourceByteCount: UInt64,
        suggestedFilename: String?, type: UTType?, uploadLimit: UInt64, folder: URL
    ) throws -> OutgoingChatAttachment {
        let fm = FileManager()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)

        let id = UUID().uuidString.lowercased()
        let sourceType = CGImageSourceGetType(source).flatMap { UTType($0 as String) } ?? type
        let isGIF = sourceType?.conforms(to: .gif) == true
        let filename: String
        let mimetype: String
        let output: Data
        let dimensions: (width: UInt64, height: UInt64)
        let thumbnailImage: CGImage

        if isGIF {
            // Re-encoding animated frames can temporarily consume far more memory
            // than the encoded input. Reject an already-oversize upload first.
            guard sourceByteCount <= uploadLimit else {
                throw AttachmentPreparationFailure.tooLargePhoto
            }
            guard let firstFrame = CGImageSourceCreateImageAtIndex(source, 0, sourceOptions) else {
                throw AttachmentPreparationFailure.unreadable
            }
            filename = safeFilename(suggestedFilename, fallback: id + ".gif", extension: "gif")
            mimetype = "image/gif"
            output = try sanitizedGIF(source)
            dimensions = (UInt64(firstFrame.width), UInt64(firstFrame.height))
            thumbnailImage = try subsampledImage(from: source, maximumLongSide: maximumThumbnailLongSide)
        } else {
            // Native ImageIO single-pass subsampled decode + EXIF orientation baking:
            // never materializes the full 48MP sensor bitmap in memory.
            let resized = try subsampledImage(from: source, maximumLongSide: maximumPhotoLongSide)
            dimensions = (UInt64(resized.width), UInt64(resized.height))
            if hasTranslucentPixels(resized) {
                guard let png = encode(resized, type: .png) else {
                    throw AttachmentPreparationFailure.unreadable
                }
                filename = safeFilename(suggestedFilename, fallback: id + ".png", extension: "png")
                mimetype = "image/png"
                output = png
            } else {
                filename = safeFilename(suggestedFilename, fallback: id + ".jpg", extension: "jpg")
                mimetype = "image/jpeg"
                output = try encodeBoundedJPEG(resized, uploadLimit: uploadLimit)
            }
            thumbnailImage = try subsampledImage(from: source, maximumLongSide: maximumThumbnailLongSide)
        }

        guard UInt64(output.count) <= uploadLimit else {
            throw AttachmentPreparationFailure.tooLargePhoto
        }

        let itemFolder = folder.appendingPathComponent(id, isDirectory: true)
        try fm.createDirectory(at: itemFolder, withIntermediateDirectories: true)
        let fileURL = itemFolder.appendingPathComponent(filename)
        let thumbnailURL = folder.appendingPathComponent(id + "-thumbnail.jpg")
        do {
            try output.write(to: fileURL, options: .atomic)
            guard let thumbnailData = encode(thumbnailImage, type: .jpeg, quality: 0.8) else {
                throw AttachmentPreparationFailure.unreadable
            }
            try thumbnailData.write(to: thumbnailURL, options: .atomic)
        } catch {
            try? fm.removeItem(at: itemFolder)
            try? fm.removeItem(at: thumbnailURL)
            throw (error as? AttachmentPreparationFailure) ?? .unreadable
        }

        return OutgoingChatAttachment(
            id: id,
            kind: .image(width: dimensions.width, height: dimensions.height, isAnimated: isGIF),
            filePath: fileURL.path,
            thumbnailPath: thumbnailURL.path,
            thumbnailWidth: UInt64(thumbnailImage.width),
            thumbnailHeight: UInt64(thumbnailImage.height),
            filename: filename,
            mimetype: mimetype,
            byteSize: UInt64(output.count)
        )
    }

    private nonisolated static func stageFileSync(
        suggestedFilename: String?, type: UTType?, uploadLimit: UInt64, folder: URL,
        write: (URL) throws -> Void
    ) throws -> OutgoingChatAttachment {
        let fm = FileManager()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let id = UUID().uuidString.lowercased()
        let proposedExtension = (cleanLeaf(suggestedFilename) as NSString).pathExtension
        let ext = proposedExtension.isEmpty ? (type?.preferredFilenameExtension ?? "") : proposedExtension
        let fallback = ext.isEmpty ? id : id + "." + ext
        let name = safeFilename(suggestedFilename, fallback: fallback, extension: ext)
        let itemFolder = folder.appendingPathComponent(id, isDirectory: true)
        try fm.createDirectory(at: itemFolder, withIntermediateDirectories: true)
        let destination = itemFolder.appendingPathComponent(name)
        let size: Int
        do {
            try write(destination)
            size = try inspectFile(destination).size
            try checkSize(size, uploadLimit: uploadLimit, tooLarge: .tooLargeFile)
        } catch {
            try? fm.removeItem(at: itemFolder)
            throw (error as? AttachmentPreparationFailure) ?? .unreadable
        }
        let mimetype = type?.preferredMIMEType ?? UTType(filenameExtension: ext)?.preferredMIMEType
            ?? "application/octet-stream"
        return OutgoingChatAttachment(id: id, kind: .file, filePath: destination.path,
                                      filename: name, mimetype: mimetype,
                                      byteSize: UInt64(size))
    }

    /// Single-pass native ImageIO decode: subsamples directly to `maximumLongSide`
    /// and bakes EXIF orientation into the pixels without ever allocating the full
    /// sensor bitmap.
    private nonisolated static func subsampledImage(from source: CGImageSource, maximumLongSide: Int) throws -> CGImage {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let rawWidth = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let rawHeight = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let targetSide: Int = if rawWidth > 0, rawHeight > 0 {
            min(max(rawWidth, rawHeight), maximumLongSide)
        } else {
            maximumLongSide
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, targetSide),
            kCGImageSourceShouldCacheImmediately: false,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw AttachmentPreparationFailure.unreadable
        }
        return image
    }

    /// Inspect every output pixel. Source metadata can omit alpha, and a
    /// reduced sample can miss thin transparent lines. Copy replaces the
    /// destination alpha instead of compositing onto an opaque background.
    private nonisolated static func hasTranslucentPixels(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: break
        }
        let width = image.width, height = image.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue |
                                          CGImageAlphaInfo.premultipliedFirst.rawValue),
              let bytes = context.data else { return true }
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return withExtendedLifetime(context) {
            let pixels = UnsafeBufferPointer(start: bytes.assumingMemoryBound(to: UInt32.self), count: width * height)
            return pixels.contains { $0 >> 24 != 255 }
        }
    }

    private nonisolated static func encodeBoundedJPEG(_ image: CGImage, uploadLimit: UInt64) throws -> Data {
        for quality in [0.8, 0.65, 0.5] {
            guard let data = encode(image, type: .jpeg, quality: quality) else {
                throw AttachmentPreparationFailure.unreadable
            }
            if UInt64(data.count) <= uploadLimit { return data }
        }
        throw AttachmentPreparationFailure.tooLargePhoto
    }

    private nonisolated static func encode(_ image: CGImage, type: UTType, quality: Double? = nil) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, type.identifier as CFString, 1, nil
        ) else { return nil }
        var options: [CFString: Any] = [:]
        if let quality { options[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    /// Re-encode frames and timing only. EXIF, GPS, XMP and every other
    /// source metadata dictionary are deliberately omitted.
    private nonisolated static func sanitizedGIF(_ source: CGImageSource) throws -> Data {
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { throw AttachmentPreparationFailure.unreadable }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, UTType.gif.identifier as CFString, count, nil
        ) else { throw AttachmentPreparationFailure.unreadable }
        let sourceProperties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
        let sourceGIF = sourceProperties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let loop = sourceGIF?[kCGImagePropertyGIFLoopCount] ?? 0
        CGImageDestinationSetProperties(destination, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: loop],
        ] as CFDictionary)
        for index in 0..<count {
            guard let image = CGImageSourceCreateImageAtIndex(source, index, sourceOptions) else {
                throw AttachmentPreparationFailure.unreadable
            }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let delay = gif?[kCGImagePropertyGIFUnclampedDelayTime]
                ?? gif?[kCGImagePropertyGIFDelayTime] ?? 0.1
            CGImageDestinationAddImage(destination, image, [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFUnclampedDelayTime: delay],
            ] as CFDictionary)
        }
        guard CGImageDestinationFinalize(destination) else {
            throw AttachmentPreparationFailure.unreadable
        }
        return output as Data
    }

    private nonisolated static func cleanLeaf(_ proposed: String?) -> String {
        let last = (proposed ?? "").split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        let clean = last.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.hasPrefix("."), clean.rangeOfCharacter(from: .controlCharacters) == nil else { return "" }
        return clean
    }

    private nonisolated static func safeFilename(_ proposed: String?, fallback: String, extension ext: String) -> String {
        let base = (cleanLeaf(proposed) as NSString).deletingPathExtension
        guard !base.isEmpty else { return fallback }
        return ext.isEmpty ? base : base + "." + ext
    }
}
