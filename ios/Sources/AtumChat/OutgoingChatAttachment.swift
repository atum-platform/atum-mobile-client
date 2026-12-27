import Foundation

/// One prepared local attachment handed across the pure timeline-source seam.
/// Paths are opaque to AtumChat; only the app's SDK adapter reads them.
public struct OutgoingChatAttachment: Identifiable, Equatable, Hashable, Sendable {
    public enum Kind: Equatable, Hashable, Sendable {
        case image(width: UInt64, height: UInt64, isAnimated: Bool)
        case file
        case voice(durationMilliseconds: Int, waveform: [UInt16], extraContentJSON: String?)
    }

    /// Encodes top-level `m.audio` fields merged by `MatrixRustSDK`'s
    /// `UploadParameters.extraContentJson` for composer voice notes.
    public static func voiceExtraContentJSON(provider: VoiceNoteProvider?, encrypted: Bool,
                                             filename: String) throws -> String? {
        var extra: [String: String] = [:]
        if let provider { extra[VoiceNoteFormat.providerKey] = provider.rawValue }
        // Desktop's plaintext event declares filename alongside the body. The
        // SDK uses the filename as the body for an attachment without a caption.
        if !encrypted { extra["filename"] = filename }
        guard !extra.isEmpty else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(extra), as: UTF8.self)
    }

    public let id: String
    public let kind: Kind
    public let filePath: String
    public let thumbnailPath: String?
    public let thumbnailWidth: UInt64?
    public let thumbnailHeight: UInt64?
    public let filename: String
    public let mimetype: String
    public let byteSize: UInt64

    public init(id: String, kind: Kind, filePath: String,
                thumbnailPath: String? = nil,
                thumbnailWidth: UInt64? = nil,
                thumbnailHeight: UInt64? = nil,
                filename: String,
                mimetype: String, byteSize: UInt64) {
        self.id = id
        self.kind = kind
        self.filePath = filePath
        self.thumbnailPath = thumbnailPath
        self.thumbnailWidth = thumbnailWidth
        self.thumbnailHeight = thumbnailHeight
        self.filename = filename
        self.mimetype = mimetype
        self.byteSize = byteSize
    }
}
