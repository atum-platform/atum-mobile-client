import AtumChat
@testable import AtumVoiceNote
import AtumVoiceNoteOpus
import AVFoundation
import Darwin
import XCTest
import YbridOgg
import YbridOpus

@available(macOS 14.0, *)
final class VoiceNoteStreamingTests: XCTestCase {
    func test119SecondsWithPartialFinalBlockRoundTripsThroughBothPolicies() throws {
        let frames = 119 * 48_000 + 123
        let capture = try makeCapture(totalFrames: frames, toneEndingAt: frames)
        let ogg = try VoiceNoteFile(extension: "ogg")
        let streaming = try VoiceNoteAudio.finishStreaming(source: capture.url, maximumMilliseconds: 600_000,
                                                           output: ogg.url)
        let composer = try VoiceNoteAudio.finish(capture)
        XCTAssertEqual(streaming, composer.metadata)
        XCTAssertEqual(streaming.duration, 119_003)
        try assertDecodedTail(in: ogg.url, expectedFrames: frames)
    }

    @MainActor
    func test600SecondsRoundTripsThroughCaptureEngineAndComposerStillStopsAt120() async throws {
        let frames = 600 * 48_000
        let capture = try makeCapture(totalFrames: frames, toneEndingAt: frames)
        let ogg = capture.url.deletingPathExtension().appendingPathExtension("ogg")
        defer { try? FileManager.default.removeItem(at: ogg) }
        let recorder = PersistedCaptureRecorder(url: capture.url)
        let engine = VoiceNoteEngine(recorder: recorder, microphone: MicrophoneLease()) { _, _ in .sent }
        await engine.start()
        await engine.stop()
        guard case let .review(draft, _) = engine.state else { return XCTFail("Capture did not finalize") }
        XCTAssertEqual(draft.metadata.duration, 600_000)
        XCTAssertNil(VoiceNoteMetadata(duration: 121_000, waveform: []))
        XCTAssertEqual(try VoiceNoteAudio.finish(capture).metadata.duration, 120_000)
        try assertDecodedTail(in: ogg, expectedFrames: frames)
        engine.cancel()
        XCTAssertTrue(FileManager.default.fileExists(atPath: capture.url.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: ogg.path))
    }

    func test600SecondCutoffRoundTripsWithBoundedResidentMemory() throws {
        let frames = 600 * 48_000
        // One extra second of silence must not enter the encoded file.
        let capture = try makeCapture(totalFrames: frames + 48_000, toneEndingAt: frames)
        let ogg = try VoiceNoteFile(extension: "ogg")
        XCTAssertEqual(VoiceNoteAudio.streamingBlockFrames, 48_000)
        let resident = ResidentMemorySample()
        let metadata = try resident.sampleWhile {
            try VoiceNoteAudio.finishStreaming(source: capture.url, maximumMilliseconds: 600_000, output: ogg.url)
        }
        XCTAssertEqual(metadata.duration, 600_000)
        XCTAssertEqual(metadata.waveform.count, 100)
        XCTAssertEqual(metadata.waveform.dropLast().max(), 0)
        XCTAssertGreaterThan(metadata.waveform.last ?? 0, 150)
        XCTAssertLessThan(resident.peakIncrease, 20 * 1024 * 1024)
        try assertDecodedTail(in: ogg.url, expectedFrames: frames)

        let received = try VoiceNoteAudio.playbackFile(ogg: ogg.url)
        let audio = try AVAudioFile(forReading: received.url, commonFormat: .pcmFormatFloat32, interleaved: false)
        XCTAssertEqual(Double(audio.length) / audio.processingFormat.sampleRate, 600, accuracy: 0.03)
        let tailFrames = AVAudioFrameCount(audio.processingFormat.sampleRate / 10)
        audio.framePosition = audio.length - AVAudioFramePosition(tailFrames)
        let tail = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: tailFrames))
        try audio.read(into: tail)
        let channel = try XCTUnwrap(tail.floatChannelData?[0])
        XCTAssertEqual(tail.frameLength, tailFrames)
        XCTAssertGreaterThan(UnsafeBufferPointer(start: channel, count: Int(tail.frameLength)).map(abs).max() ?? 0, 0.1)
    }

    func testStreamRejectsFrameLimitExceededAcrossAppends() throws {
        let file = try XCTUnwrap(tmpfile())
        defer { fclose(file) }
        XCTAssertNil(atum_voice_note_stream_open(file, 1_800 * 48_000 + 1))
        let maxStream = try XCTUnwrap(atum_voice_note_stream_open(file, 1_800 * 48_000))
        atum_voice_note_stream_abort(maxStream)
        let stream = try XCTUnwrap(atum_voice_note_stream_open(file, 960))
        let pcm = Array(repeating: Float(0), count: 960)
        pcm.withUnsafeBufferPointer { pointer in
            XCTAssertEqual(atum_voice_note_stream_append(stream, pointer.baseAddress, 960), 0)
            XCTAssertNotEqual(atum_voice_note_stream_append(stream, pointer.baseAddress, 1), 0)
        }
        XCTAssertNotEqual(atum_voice_note_stream_finish(stream), 0)
    }

    func testStreamingFinalizesOpenEndedCAFAfterItsLastFrameWasLost() throws {
        let frames = 49_000
        let capture = try makeCapture(totalFrames: frames, toneEndingAt: frames)
        var bytes = try Data(contentsOf: capture.url)
        let header = try XCTUnwrap(bytes.range(of: Data("data".utf8)))
        let sizeField = header.upperBound..<(header.upperBound + 8)
        let chunkSize = bytes[sizeField].reduce(0) { ($0 << 8) | UInt64($1) }
        // CAF allows an unknown audio-data size for a recorder that never finalized the header.
        bytes.replaceSubrange(sizeField, with: Array(repeating: UInt8.max, count: 8))
        bytes = Data(bytes.prefix(sizeField.upperBound + Int(chunkSize) - 2))
        try bytes.write(to: capture.url)

        let ogg = try VoiceNoteFile(extension: "ogg")
        let metadata = try VoiceNoteAudio.finishStreaming(source: capture.url, maximumMilliseconds: 600_000,
                                                          output: ogg.url)
        XCTAssertEqual(metadata.duration, 1_021)
        try assertDecodedTail(in: ogg.url, expectedFrames: frames - 1)
        XCTAssertEqual(try Data(contentsOf: capture.url), bytes)
    }

    func testPoliciesKeepTheirOwnDurationAndBackgroundBehavior() {
        let capture = VoiceNoteRecordingPolicy.capture(url: URL(fileURLWithPath: "/capture.caf"))
        XCTAssertEqual(capture.maximumMilliseconds, 1_800_000)
        XCTAssertFalse(capture.stopsOnBackground)
        XCTAssertEqual(VoiceNoteRecordingPolicy.composer.maximumMilliseconds, 120_000)
        XCTAssertTrue(VoiceNoteRecordingPolicy.composer.stopsOnBackground)
        XCTAssertNotNil(VoiceNoteMetadata(duration: 1_800_000, waveform: [], maximumMilliseconds: 1_800_000))
        XCTAssertNil(VoiceNoteMetadata(duration: 1_800_001, waveform: [], maximumMilliseconds: 1_800_000))
        XCTAssertNil(VoiceNoteMetadata(duration: 120_001, waveform: []))
    }

    private func makeCapture(totalFrames: Int, toneEndingAt toneEnd: Int) throws -> VoiceNoteFile {
        let capture = try VoiceNoteFile(extension: "caf")
        let file = try AVAudioFile(forWriting: capture.url, settings: VoiceNoteAudio.captureSettings)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 48_000))
        let channel = try XCTUnwrap(buffer.floatChannelData?[0])
        for frame in stride(from: 0, to: totalFrames, by: 48_000) {
            let count = min(48_000, totalFrames - frame)
            channel.update(repeating: 0, count: count)
            let start = max(frame, toneEnd - 24_000)
            let end = min(frame + count, toneEnd)
            if start < end {
                for sample in start..<end {
                    channel[sample - frame] = 0.35 * sin(2 * .pi * Float(sample % 100) / 100)
                }
            }
            buffer.frameLength = AVAudioFrameCount(count)
            try file.write(from: buffer)
        }
        return capture
    }

    /// Decode successive libopus packets and apply the Ogg granule's end trim.
    private func assertDecodedTail(in ogg: URL, expectedFrames: Int) throws {
        let bytes = try Data(contentsOf: ogg, options: .mappedIfSafe)
        XCTAssertTrue(bytes.withUnsafeBytes {
            atum_voice_note_can_decode($0.bindMemory(to: UInt8.self).baseAddress, bytes.count, Int32(expectedFrames))
        })
        XCTAssertFalse(bytes.withUnsafeBytes {
            atum_voice_note_can_decode($0.bindMemory(to: UInt8.self).baseAddress, bytes.count, Int32(expectedFrames - 1))
        })
        var sync = ogg_sync_state()
        XCTAssertEqual(ogg_sync_init(&sync), 0)
        defer { ogg_sync_clear(&sync) }
        let input = try XCTUnwrap(ogg_sync_buffer(&sync, bytes.count))
        _ = bytes.copyBytes(to: UnsafeMutableRawBufferPointer(start: input, count: bytes.count))
        XCTAssertEqual(ogg_sync_wrote(&sync, bytes.count), 0)
        var page = ogg_page()
        XCTAssertEqual(ogg_sync_pageout(&sync, &page), 1)
        var stream = ogg_stream_state()
        XCTAssertEqual(ogg_stream_init(&stream, ogg_page_serialno(&page)), 0)
        defer { ogg_stream_clear(&stream) }
        var status: Int32 = 0
        let decoder = try XCTUnwrap(opus_decoder_create(48_000, 1, &status))
        defer { opus_decoder_destroy(decoder) }
        var pcm = Array(repeating: Float(0), count: 960)
        var packet = ogg_packet()
        var preSkip = 0
        var frames = 0
        var lastPeak: Float = 0
        var end: Int64 = -1
        repeat {
            XCTAssertEqual(ogg_stream_pagein(&stream, &page), 0)
            while ogg_stream_packetout(&stream, &packet) == 1 {
                switch packet.packetno {
                case 0:
                    preSkip = Int(packet.packet[10]) + 256 * Int(packet.packet[11])
                case 1:
                    break
                default:
                    let count = opus_decode_float(decoder, packet.packet, Int32(packet.bytes), &pcm, 960, 0)
                    guard count == 960 else { return XCTFail("Opus decode returned \(count)") }
                    // Audio in the final 100 ms must survive, with padding excluded.
                    let tailStart = max(0, preSkip + expectedFrames - 4_800 - frames)
                    let tailEnd = min(Int(count), preSkip + expectedFrames - frames)
                    if tailStart < tailEnd {
                        lastPeak = max(lastPeak, pcm[tailStart..<tailEnd].map(abs).max() ?? 0)
                    }
                    frames += Int(count)
                }
            }
            if ogg_page_eos(&page) != 0 { end = ogg_page_granulepos(&page) }
        } while ogg_sync_pageout(&sync, &page) == 1
        XCTAssertEqual(end - Int64(preSkip), Int64(expectedFrames))
        XCTAssertTrue((0..<960).contains(frames - Int(end)))
        XCTAssertGreaterThan(lastPeak, 0.1)
    }
}

@MainActor
private final class PersistedCaptureRecorder: VoiceNoteRecording {
    private let url: URL
    private var update: (@MainActor (VoiceNoteCaptureUpdate) -> Void)?

    init(url: URL) { self.url = url }
    func requestPermission() async -> Bool { true }
    func start(update: @escaping @MainActor (VoiceNoteCaptureUpdate) -> Void) throws { self.update = update }
    func stop() { update?(.stopped(VoiceNoteFile(captureURL: url))) }
    func cancel() { update = nil }
}

private final class ResidentMemorySample: @unchecked Sendable {
    private let lock = NSLock()
    private var baseline: UInt64 = 0
    private var peak: UInt64 = 0

    func sampleWhile<T>(_ work: () throws -> T) rethrows -> T {
        baseline = Self.residentBytes()
        peak = baseline
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "voice-note-resident-memory"))
        timer.setEventHandler { [self] in
            lock.withLock { peak = max(peak, Self.residentBytes()) }
        }
        timer.schedule(deadline: .now(), repeating: .milliseconds(5))
        timer.resume()
        defer { timer.cancel() }
        return try work()
    }

    var peakIncrease: UInt64 { lock.withLock { peak - baseline } }

    private static func residentBytes() -> UInt64 {
        var result = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.stride / MemoryLayout<integer_t>.stride)
        let status = withUnsafeMutablePointer(to: &result) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        XCTAssertEqual(status, KERN_SUCCESS)
        return result.resident_size
    }
}
