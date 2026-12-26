#if DEBUG
import AtumChat
import AVFoundation
import Foundation

/// VN2 UI hook (debug builds only): an engine whose recorder writes a tone
/// instead of opening the microphone, so the scripted chat host and UI tests
/// drive the real engine through start, the live meter, stop, encoding,
/// review, send and discard. Permission, capture length, the half-second
/// minimum and Ogg Opus encoding are the production paths.
@available(macOS 14.0, *)
public extension VoiceNoteEngine {
    static func scripted(send: @escaping Send) -> VoiceNoteEngine {
        // The shared lease, as in production: the playback coordinator and
        // dictation see the scripted recording hold the microphone.
        VoiceNoteEngine(recorder: ScriptedVoiceNoteRecorder(), microphone: .shared, send: send)
    }
}

@MainActor
final class ScriptedVoiceNoteRecorder: VoiceNoteRecording {
    private var update: (@MainActor (VoiceNoteCaptureUpdate) -> Void)?
    private var meter: Task<Void, Never>?
    private var began = ContinuousClock.now

    func requestPermission() async -> Bool { true }

    func start(update: @escaping @MainActor (VoiceNoteCaptureUpdate) -> Void) throws {
        self.update = update
        began = .now
        meter = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(VoiceNoteAudio.meterMilliseconds))
                guard !Task.isCancelled, let self else { return }
                tick += 1
                let peak = UInt16(256 + abs((tick * 97) % 640 - 320) * 2)
                self.update?(.meter(milliseconds: self.elapsed, peak: min(peak, VoiceNoteFormat.maximumPeak)))
            }
        }
    }

    func stop() {
        guard let update else { return }
        let milliseconds = elapsed
        cancelMeter()
        do {
            update(.stopped(try Self.tone(milliseconds: milliseconds)))
        } catch {
            update(.failed)
        }
    }

    func cancel() {
        cancelMeter()
        update = nil
    }

    private var elapsed: Int {
        let duration = ContinuousClock.now - began
        let milliseconds = duration.components.seconds * 1000 + duration.components.attoseconds / 1_000_000_000_000_000
        return min(Int(milliseconds), VoiceNoteFormat.maximumMilliseconds)
    }

    private func cancelMeter() {
        meter?.cancel()
        meter = nil
    }

    /// A 440 Hz tone with a slow swell, in the capture format.
    private static func tone(milliseconds: Int) throws -> VoiceNoteFile {
        let file = try VoiceNoteFile(extension: "caf")
        let output = try AVAudioFile(forWriting: file.url, settings: VoiceNoteAudio.captureSettings,
                                     commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = milliseconds * VoiceNoteAudio.sampleRate / 1000
        guard frames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: output.processingFormat,
                                            frameCapacity: AVAudioFrameCount(frames)),
              let channel = buffer.floatChannelData?[0] else { return file }
        let rate = Double(VoiceNoteAudio.sampleRate)
        for frame in 0..<frames {
            let time = Double(frame) / rate
            let swell = 0.25 + 0.2 * sin(2 * .pi * 1.3 * time)
            channel[frame] = Float(swell * sin(2 * .pi * 440 * time))
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        try output.write(from: buffer)
        return file
    }
}
#endif
