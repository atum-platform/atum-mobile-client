import AtumChat
@testable import AtumVoiceNote
import AVFoundation
import XCTest

final class VoiceNoteFormatTests: XCTestCase {
    func testEncoderWritesDesktopHeadersMonoAndExactEndGranule() throws {
        let draft = try VoiceNoteAudio.finish(makeCapture(frames: 24_123))
        let bytes = draft.bytes
        XCTAssertTrue(VoiceNoteFormat.isOggOpus(bytes))
        XCTAssertEqual(Array(bytes[36..<46]), [1, 1, bytes[38], bytes[39], 128, 187, 0, 0, 0, 0])
        let preSkip = Int(bytes[38]) + Int(bytes[39]) * 256
        XCTAssertGreaterThan(preSkip, 0)
        XCTAssertEqual(draft.metadata, VoiceNoteMetadata(duration: 503, waveform: Array(repeating: 256, count: 6)))

        var position = 0
        var finalGranule: UInt64 = 0
        while position < bytes.count {
            XCTAssertEqual(String(decoding: bytes[position..<(position + 4)], as: UTF8.self), "OggS")
            finalGranule = (0..<8).reduce(0) { result, offset in
                result | (UInt64(bytes[position + 6 + offset]) << (offset * 8))
            }
            let isEndOfStream = bytes[position + 5] & 4 != 0
            let segmentCount = Int(bytes[position + 26])
            let pageEnd = position + 27 + segmentCount
            let packetLength = bytes[(position + 27)..<pageEnd].reduce(0) { $0 + Int($1) }
            position = pageEnd + packetLength
            XCTAssertEqual(isEndOfStream, position == bytes.count)
        }
        XCTAssertEqual(finalGranule, UInt64(preSkip + 24_123))

        let source = VoiceNoteFile(extension: "ogg")
        try bytes.write(to: source.url)
        let preview = try VoiceNoteAudio.playbackFile(ogg: source.url)
        let file = try AVAudioFile(forReading: preview.url)
        XCTAssertEqual(Double(file.length) / file.processingFormat.sampleRate, 24_123.0 / 48_000, accuracy: 0.03)
    }

    func testDesktopBucketBoundariesAndMetadataLimits() {
        let samples = Array(UInt16(0)..<UInt16(201))
        let expected: [UInt16] = (0..<100).map { index in
            let bucketEnd = (index + 1) * samples.count / 100
            return samples[bucketEnd - 1]
        }
        XCTAssertEqual(VoiceNoteFormat.waveform(samples), expected)
        XCTAssertEqual(VoiceNoteFormat.waveform([]), [])
        XCTAssertNil(VoiceNoteMetadata(duration: 499, waveform: []))
        XCTAssertNotNil(VoiceNoteMetadata(duration: 120_000, waveform: [1024]))
        XCTAssertNil(VoiceNoteMetadata(duration: 120_001, waveform: []))
        XCTAssertNil(VoiceNoteMetadata(duration: 500, waveform: [1025]))
        XCTAssertNil(VoiceNoteMetadata(duration: 500, waveform: Array(repeating: 0, count: 101)))
        XCTAssertFalse(VoiceNoteFormat.isOggOpus(Data([26, 69, 223, 163])))
    }

    @MainActor
    func testDesktopConsentKeyGrantAndProviderMismatch() async throws {
        let assistant = "@agent:test"
        let type = try VoiceNoteTranscription.accountDataType(assistantID: assistant, provider: .groq)
        XCTAssertEqual(type, "io.atum.voice_transcription_consent.1de505c3e36e4e22ad51d4bd3fccc074e1ef759bfaef4bb4e53870b3bc6b604c")
        var grants: [String: String] = [:]
        var reads = [String]()
        let read: (String) async throws -> String? = { key in
            reads.append(key)
            return grants[key]
        }
        let write: (String) async throws -> Void = { grants[$0] = VoiceNoteTranscription.grantJSON }
        let cases: [(VoiceNoteProvider?, VoiceNoteProvider?, VoiceNoteTranscription.Decision)] = [
            (.groq, nil, .required(.groq)),
            (.groq, .groq, .allowed(.groq)), (.groq, nil, .allowed(.groq)),
            (.openai, .groq, .required(.openai)), (nil, nil, .unavailable)
        ]
        for (provider, confirmed, expected) in cases {
            let decision = try await VoiceNoteTranscription.decide(
                assistantID: assistant, currentProvider: provider, confirmed: confirmed, read: read, writeGrant: write
            )
            XCTAssertEqual(decision, expected)
        }
        XCTAssertEqual(grants, [type: #"{"allowed":true}"#])
        XCTAssertEqual(reads, [type, type])
        XCTAssertFalse(VoiceNoteTranscription.hasGrant(#"{"allowed":"true"}"#))
    }
}
