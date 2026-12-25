import AtumChat
import AtumVoiceNoteOpus
import AVFoundation
import Foundation

/// Owns an app-created temporary file for as long as preview or encoding uses it.
public final class VoiceNoteFile: Sendable {
    static var stagingRoot: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("atum-voice-notes", isDirectory: true)
    }

    private static let staging = stagingRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)

    public let url: URL
    let policy: FilePolicy

    enum FilePolicy {
        case temporary
        case durableCapture
    }

    init(extension pathExtension: String) throws {
        try FileManager.default.createDirectory(at: Self.staging, withIntermediateDirectories: true)
        url = Self.staging
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(pathExtension)
        policy = .temporary
    }

    init(captureURL: URL) {
        url = captureURL
        policy = .durableCapture
    }

    /// Deferred cleanup must never delete a recording started by this process.
    public static func cleanForLaunch() {
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(at: stagingRoot, includingPropertiesForKeys: nil) else { return }
        for file in files where file.lastPathComponent != staging.lastPathComponent {
            try? manager.removeItem(at: file)
        }
    }

    deinit {
        if policy == .temporary {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

public enum VoiceNoteAudioError: Error {
    case invalidAudio
    case tooShort
    case encodingFailed
}

public enum VoiceNoteAudio {
    static let sampleRate = 48_000
    static let meterMilliseconds = 80
    private static let analyserFrames = 2048
    private static let maximumOggBytes = 16 * 1_024 * 1_024
    private static func frameLimit(forMilliseconds milliseconds: Int) -> Int64 {
        Int64(milliseconds) * Int64(sampleRate) / 1000
    }

    private static let maximumFrames = Int(frameLimit(forMilliseconds: VoiceNoteFormat.maximumMilliseconds))
    static let streamingBlockFrames = sampleRate

    static var captureSettings: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16
        ]
    }

    /// Stages a playable copy of an SDK-downloaded Ogg file. Use the system
    /// Ogg reader when available, otherwise stream to seekable PCM.
    /// The caller retains the returned owner for the lifetime of its player.
    public static func playbackFile(ogg source: URL) throws -> VoiceNoteFile {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let playbackFrames64 = frameLimit(forMilliseconds: VoiceCaptureFormat.maximumMilliseconds)
        guard let playbackFrames = Int32(exactly: playbackFrames64) else {
            throw VoiceNoteAudioError.invalidAudio
        }
        guard let bytes = try input.read(upToCount: maximumOggBytes + 1), bytes.count <= maximumOggBytes,
              bytes.withUnsafeBytes({ buffer in
                  atum_voice_note_can_decode(buffer.bindMemory(to: UInt8.self).baseAddress, bytes.count,
                                             playbackFrames)
              }) else {
            throw VoiceNoteAudioError.invalidAudio
        }
        // Give both decoders exactly the bytes that passed the metadata checks.
        let validated = try VoiceNoteFile(extension: "ogg")
        try bytes.write(to: validated.url)
        if let file = try? AVAudioFile(forReading: validated.url), file.length > 0 {
            return validated
        }
        let result = try VoiceNoteFile(extension: "caf")
        guard bytes.withUnsafeBytes({ buffer in
            atum_voice_note_decode_to_caf(buffer.bindMemory(to: UInt8.self).baseAddress, bytes.count,
                                         playbackFrames, result.url.path)
        }) else { throw VoiceNoteAudioError.invalidAudio }
        return result
    }

    static func finishCapture(_ capture: VoiceNoteFile) throws -> VoiceNoteDraft {
        let ogg = capture.url.deletingPathExtension().appendingPathExtension("ogg")
        let metadata = try finishStreaming(source: capture.url,
                                           maximumMilliseconds: VoiceCaptureFormat.maximumMilliseconds,
                                           output: ogg)
        let bytes = try Data(contentsOf: ogg, options: .mappedIfSafe)
        return VoiceNoteDraft(preview: capture, bytes: bytes, metadata: metadata)
    }

    static func finish(_ capture: VoiceNoteFile) throws -> VoiceNoteDraft {
        let file = try AVAudioFile(forReading: capture.url, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard file.processingFormat.sampleRate == Double(sampleRate),
              file.processingFormat.channelCount == 1 else { throw VoiceNoteAudioError.invalidAudio }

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

        let ogg = try VoiceNoteFile(extension: "ogg")
        guard let output = fopen(ogg.url.path, "wb") else { throw VoiceNoteAudioError.invalidAudio }
        let status = atum_voice_note_encode(channel, Int32(frameCount), output)
        let closeStatus = fclose(output)
        guard status == 0, closeStatus == 0 else { throw VoiceNoteAudioError.invalidAudio }
        let bytes = try Data(contentsOf: ogg.url)
        guard VoiceNoteFormat.isOggOpus(bytes) else { throw VoiceNoteAudioError.invalidAudio }
        return VoiceNoteDraft(preview: capture, bytes: bytes, metadata: metadata)
    }

    /// Encodes local 48 kHz mono CAF audio with one reusable PCM buffer.
    /// A failed encode may leave a partial output. Publish the file only on success.
    public static func finishStreaming(source: URL, maximumMilliseconds: Int, output: URL) throws -> VoiceNoteMetadata {
        guard maximumMilliseconds >= VoiceNoteFormat.minimumMilliseconds,
              maximumMilliseconds <= VoiceCaptureFormat.maximumMilliseconds,
              source.standardizedFileURL != output.standardizedFileURL else {
            throw VoiceNoteAudioError.invalidAudio
        }
        // Preserve files that are temporarily inaccessible (e.g. protected storage).
        let input = try FileHandle(forReadingFrom: source)
        try input.close()
        guard let file = try? AVAudioFile(forReading: source, commonFormat: .pcmFormatFloat32, interleaved: false),
              file.processingFormat.sampleRate == Double(sampleRate),
              file.processingFormat.channelCount == 1 else { throw VoiceNoteAudioError.invalidAudio }

        let limit64 = frameLimit(forMilliseconds: maximumMilliseconds)
        guard let limit32 = Int32(exactly: limit64) else {
            throw VoiceNoteAudioError.invalidAudio
        }
        let frameCount = Int(min(file.length, limit64))
        guard frameCount >= Int(frameLimit(forMilliseconds: VoiceNoteFormat.minimumMilliseconds)) else {
            throw VoiceNoteAudioError.tooShort
        }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                            frameCapacity: AVAudioFrameCount(streamingBlockFrames)),
              let destination = fopen(output.path, "wb") else { throw VoiceNoteAudioError.encodingFailed }
        var destinationOpen = true
        defer { if destinationOpen { fclose(destination) } }
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
                                               .posixPermissions: 0o600], ofItemAtPath: output.path)
        #endif
        guard let stream = atum_voice_note_stream_open(destination, limit32) else {
            throw VoiceNoteAudioError.encodingFailed
        }
        var streamOpen = true
        defer { if streamOpen { atum_voice_note_stream_abort(stream) } }

        var waveform = StreamingWaveform(frameCount: frameCount)
        var frame = 0
        while frame < frameCount {
            let count = min(streamingBlockFrames, frameCount - frame)
            try file.read(into: buffer, frameCount: AVAudioFrameCount(count))
            guard buffer.frameLength == count, let channel = buffer.floatChannelData?[0] else {
                throw VoiceNoteAudioError.invalidAudio
            }
            guard atum_voice_note_stream_append(stream, channel, Int32(count)) == 0 else {
                throw VoiceNoteAudioError.encodingFailed
            }
            waveform.append(UnsafeBufferPointer(start: channel, count: count), at: frame)
            frame += count
        }
        let status = atum_voice_note_stream_finish(stream)
        streamOpen = false
        let byteCount = ftell(destination)
        let closeStatus = fclose(destination)
        destinationOpen = false
        guard status == 0, closeStatus == 0, byteCount > 0, byteCount <= maximumOggBytes else {
            throw VoiceNoteAudioError.encodingFailed
        }
        let duration = Int((Double(frameCount) * 1000 / Double(sampleRate)).rounded())
        guard let metadata = VoiceNoteMetadata(duration: duration, waveform: waveform.peaks,
                                               maximumMilliseconds: maximumMilliseconds) else {
            throw VoiceNoteAudioError.invalidAudio
        }
        return metadata
    }

    private struct StreamingWaveform {
        private static let step = meterMilliseconds * sampleRate / 1000
        private let levelCount: Int
        private var nextLevel = 0
        private(set) var peaks: [UInt16]

        init(frameCount: Int) {
            levelCount = frameCount / Self.step
            peaks = Array(repeating: 0, count: min(levelCount, VoiceNoteFormat.maximumWaveformSamples))
        }

        mutating func append(_ pcm: UnsafeBufferPointer<Float>, at firstFrame: Int) {
            let endFrame = firstFrame + pcm.count
            while nextLevel < levelCount {
                let end = (nextLevel + 1) * Self.step
                let first = max(firstFrame, end - analyserFrames)
                guard first < endFrame else { break }
                let bin = ((nextLevel + 1) * peaks.count - 1) / levelCount
                var peak = peaks[bin]
                for index in (first - firstFrame)..<(min(end, endFrame) - firstFrame) {
                    peak = max(peak, VoiceNoteAudio.peak(pcm[index]))
                }
                peaks[bin] = peak
                guard end <= endFrame else { break }
                nextLevel += 1
            }
        }
    }

    private static func peak(_ sample: Float) -> UInt16 {
        let scaled = Int((128 * (1 + max(-1, min(1, sample)))).rounded(.down))
        return UInt16(abs(min(255, scaled) - 128) * 8)
    }

    /// Desktop samples the last 2048 PCM frames every 80 ms via Web Audio's
    /// byte-domain analyser. It groups those peaks by maximum before sending.
    private static func levels(_ pcm: UnsafeBufferPointer<Float>) -> [UInt16] {
        let step = meterMilliseconds * sampleRate / 1000
        var peaks: [UInt16] = []
        for end in stride(from: step, through: pcm.count, by: step) {
            var level: UInt16 = 0
            for sample in pcm[(end - analyserFrames)..<end] {
                level = max(level, peak(sample))
            }
            peaks.append(level)
        }
        return peaks
    }
}
