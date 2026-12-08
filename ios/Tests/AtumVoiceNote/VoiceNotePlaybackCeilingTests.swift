@testable import AtumVoiceNote
import AtumVoiceNoteOpus
import AVFoundation
import XCTest
import YbridOgg

final class VoiceNotePlaybackCeilingTests: XCTestCase {
    func testPlaybackAccepts1800SecondsAndRejects1801() throws {
        let atLimit = try makeOpus(seconds: 1_800)
        let playable = try VoiceNoteAudio.playbackFile(ogg: atLimit.url)
        let audio = try AVAudioFile(forReading: playable.url)
        XCTAssertEqual(Double(audio.length) / audio.processingFormat.sampleRate, 1_800, accuracy: 0.03)

        let overLimit = try makeOpus(seconds: 1_801)
        let bytes = try Data(contentsOf: overLimit.url)
        XCTAssertTrue(bytes.withUnsafeBytes {
            atum_voice_note_can_decode($0.bindMemory(to: UInt8.self).baseAddress, bytes.count, 1_801 * 48_000)
        }, "The over-limit Ogg must be structurally valid")
        XCTAssertThrowsError(try VoiceNoteAudio.playbackFile(ogg: overLimit.url)) {
            guard case VoiceNoteAudioError.invalidAudio = $0 else {
                return XCTFail("Unexpected playback error: \($0)")
            }
        }
    }

    /// Generate a valid inbound Ogg independently of the capped capture encoder.
    private func makeOpus(seconds: Int) throws -> VoiceNoteFile {
        let file = try VoiceNoteFile(extension: "ogg")
        var stream = ogg_stream_state()
        XCTAssertEqual(ogg_stream_init(&stream, 13), 0)
        defer { ogg_stream_clear(&stream) }
        var bytes = Data()
        var page = ogg_page()

        func append(_ payload: [UInt8], index: Int, frames: Int, flush: Bool = false, last: Bool = false) {
            payload.withUnsafeBufferPointer { buffer in
                var packet = ogg_packet(packet: UnsafeMutablePointer(mutating: buffer.baseAddress),
                                        bytes: buffer.count, b_o_s: index == 0 ? 1 : 0, e_o_s: last ? 1 : 0,
                                        granulepos: Int64(frames), packetno: Int64(index))
                XCTAssertEqual(ogg_stream_packetin(&stream, &packet), 0)
            }
            while (flush ? ogg_stream_flush(&stream, &page) : ogg_stream_pageout(&stream, &page)) != 0 {
                bytes.append(page.header, count: page.header_len)
                bytes.append(page.body, count: page.body_len)
            }
        }

        append(Array("OpusHead".utf8) + [1, 1, 0, 0, 128, 187, 0, 0, 0, 0, 0], index: 0, frames: 0, flush: true)
        append(Array("OpusTags".utf8) + Array(repeating: 0, count: 8), index: 1, frames: 0, flush: true)
        let silence: [UInt8] = [0xF8, 0xFF, 0xFE] // One 20 ms Opus packet.
        let packetCount = seconds * 50
        for index in 1...packetCount {
            append(silence, index: index + 1, frames: index * 960,
                   flush: index == packetCount, last: index == packetCount)
        }
        try bytes.write(to: file.url)
        return file
    }
}
