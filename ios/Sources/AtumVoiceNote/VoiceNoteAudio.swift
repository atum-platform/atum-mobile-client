import AtumChat
import AtumVoiceNoteOpus
import AVFoundation
import Foundation
import SwiftOGG

/// Owns an app-created temporary file for as long as preview or encoding uses it.
public final class VoiceNoteFile: Sendable {
    public let url: URL

    init(extension pathExtension: String) {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(pathExtension)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }
}

enum VoiceNoteAudioError: Error {
    case invalidAudio
    case tooShort
}

public enum VoiceNoteAudio {
    static let sampleRate = 48_000
    static let meterMilliseconds = 80
    private static let analyserFrames = 2048

    static var captureSettings: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16
        ]
    }

    /// Converts an SDK-downloaded Ogg file to a file AVFoundation can play.
    /// The caller retains the returned owner for the lifetime of its player.
    public static func playbackFile(ogg source: URL) throws -> VoiceNoteFile {
        let result = VoiceNoteFile(extension: "m4a")
        try OGGConverter.convertOpusOGGToM4aFile(src: source, dest: result.url)
        return result
    }

    static func finish(_ capture: VoiceNoteFile) throws -> VoiceNoteDraft {
        let file = try AVAudioFile(forReading: capture.url, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard file.processingFormat.sampleRate == Double(sampleRate),
              file.processingFormat.channelCount == 1 else { throw VoiceNoteAudioError.invalidAudio }

        let maximumFrames = VoiceNoteFormat.maximumMilliseconds * sampleRate / 1000
        let frameCount = Int(min(file.length, Int64(maximumFrames)))
        let duration = Int((Double(frameCount) * 1000 / Double(sampleRate)).rounded())
        guard frameCount >= VoiceNoteFormat.minimumMilliseconds * sampleRate / 1000 else {
            throw VoiceNoteAudioError.tooShort
        }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                            frameCapacity: AVAudioFrameCount(frameCount)) else {
            throw VoiceNoteAudioError.invalidAudio
        }
        try file.read(into: buffer)
        guard Int(buffer.frameLength) == frameCount, let channel = buffer.floatChannelData?[0] else {
            throw VoiceNoteAudioError.invalidAudio
        }

        let pcm = UnsafeBufferPointer(start: channel, count: frameCount)
        let waveform = VoiceNoteFormat.waveform(levels(pcm))
        guard let metadata = VoiceNoteMetadata(duration: duration, waveform: waveform) else {
            throw VoiceNoteAudioError.invalidAudio
        }

        let ogg = VoiceNoteFile(extension: "ogg")
        guard let output = fopen(ogg.url.path, "wb") else { throw VoiceNoteAudioError.invalidAudio }
        let status = atum_voice_note_encode(channel, Int32(frameCount), output)
        let closeStatus = fclose(output)
        guard status == 0, closeStatus == 0 else { throw VoiceNoteAudioError.invalidAudio }
        let bytes = try Data(contentsOf: ogg.url)
        guard VoiceNoteFormat.isOggOpus(bytes) else { throw VoiceNoteAudioError.invalidAudio }
        return VoiceNoteDraft(preview: capture, bytes: bytes, metadata: metadata)
    }

    /// Desktop samples the last 2048 PCM frames every 80 ms via Web Audio's
    /// byte-domain analyser. It groups those peaks by maximum before sending.
    private static func levels(_ pcm: UnsafeBufferPointer<Float>) -> [UInt16] {
        let step = meterMilliseconds * sampleRate / 1000
        var peaks: [UInt16] = []
        for end in stride(from: step, through: pcm.count, by: step) {
            var peak = 0
            for sample in pcm[(end - analyserFrames)..<end] {
                let scaled = Int((128 * (1 + max(-1, min(1, sample)))).rounded(.down))
                peak = max(peak, abs(min(255, scaled) - 128))
            }
            peaks.append(UInt16(peak * 8))
        }
        return peaks
    }
}
