import Foundation

public enum VoiceNoteFormat {
    public static let minimumMilliseconds = 500
    public static let maximumMilliseconds = 120_000
    public static let mimeType = "audio/ogg"
    public static let providerKey = "io.atum.voice_transcription_provider"
    public static let consentPrefix = "io.atum.voice_transcription_consent."
    public static let maximumWaveformSamples = 100
    public static let maximumPeak: UInt16 = 1024

    public static func waveform(_ levels: [UInt16]) -> [UInt16] {
        let count = min(levels.count, maximumWaveformSamples)
        return (0..<count).map { index in
            let start = index * levels.count / count
            let end = (index + 1) * levels.count / count
            return levels[start..<end].max() ?? 0
        }
    }

    public static func isOggOpus(_ bytes: Data) -> Bool {
        bytes.count > 46 && bytes.starts(with: "OggS".utf8)
            && bytes[bytes.startIndex + 26] == 1 && bytes.dropFirst(28).starts(with: "OpusHead".utf8)
    }
}

/// The assistant's advertised `io.atum.voice_transcription_provider`. A raw
/// value outside this list decodes to nil, which `VoiceNoteTranscription`
/// answers `.unavailable`: an unfamiliar provider is never read as another
/// one (never `.local`), and each provider needs its own per-assistant grant.
public enum VoiceNoteProvider: String, Codable, CaseIterable, Sendable {
    case deepinfra, elevenlabs, groq, local, mistral, nous, openai, openrouter, xai
}

public enum VoiceCaptureFormat {
    public static let maximumMilliseconds = 1_800_000
}

/// The same metadata as desktop's MSC1767 audio object.
public struct VoiceNoteMetadata: Encodable, Equatable, Sendable {
    public let duration: Int
    public let waveform: [UInt16]

    public init?(duration: Int, waveform: [UInt16]) {
        self.init(duration: duration, waveform: waveform, maximumMilliseconds: VoiceNoteFormat.maximumMilliseconds)
    }

    public init?(duration: Int, waveform: [UInt16], maximumMilliseconds: Int) {
        guard duration >= VoiceNoteFormat.minimumMilliseconds,
              duration <= min(maximumMilliseconds, VoiceCaptureFormat.maximumMilliseconds),
              waveform.count <= VoiceNoteFormat.maximumWaveformSamples,
              waveform.allSatisfy({ $0 <= VoiceNoteFormat.maximumPeak }) else { return nil }
        self.duration = duration
        self.waveform = waveform
    }
}

public struct OutgoingVoiceNote: Sendable {
    public let bytes: Data
    public let metadata: VoiceNoteMetadata
    public let filename: String

    public init?(bytes: Data, metadata: VoiceNoteMetadata, filename: String) {
        guard VoiceNoteFormat.isOggOpus(bytes), !filename.isEmpty else { return nil }
        self.bytes = bytes
        self.metadata = metadata
        self.filename = filename
    }
}
