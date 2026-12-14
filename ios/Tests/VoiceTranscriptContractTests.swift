import CryptoKit
import Foundation
import XCTest
@testable import AtumChat

final class VoiceTranscriptContractTests: XCTestCase {
    private var packURL: URL {
        get throws {
            try XCTUnwrap(Bundle.module.url(forResource: "voice-transcript-v1", withExtension: nil))
        }
    }

    private func packFile(_ relativePath: String) throws -> Data {
        try Data(contentsOf: packURL.appendingPathComponent(relativePath))
    }

    private static func canonicalPackSHA256(at pack: URL) throws -> String {
        let contractData = try Data(contentsOf: pack.appendingPathComponent("contract.json"))
        let contract = try XCTUnwrap(JSONSerialization.jsonObject(with: contractData) as? [String: Any])
        let files = try XCTUnwrap(contract["pack_files"] as? [String])

        var hasher = SHA256()
        for relative in files {
            let encoded = Data(relative.utf8)
            let body = try Data(contentsOf: pack.appendingPathComponent(relative))
            var pathLength = UInt32(encoded.count).bigEndian
            var bodyLength = UInt64(body.count).bigEndian
            hasher.update(data: withUnsafeBytes(of: &pathLength) { Data($0) })
            hasher.update(data: encoded)
            hasher.update(data: withUnsafeBytes(of: &bodyLength) { Data($0) })
            hasher.update(data: body)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 1. Frozen Pack Digest Pin

    func testVendoredVoiceTranscriptV1PackMatchesCanonicalPinnedSHA256() throws {
        let pack = try packURL
        let pin = try String(contentsOf: pack.appendingPathComponent("PINNED-SHA256"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(pin, VoiceTranscriptContract.pinnedSHA256)
        let computed = try Self.canonicalPackSHA256(at: pack)
        XCTAssertEqual(computed, pin, "Canonical SHA-256 over contract.json pack_files must match PINNED-SHA256")
    }

    // MARK: - 2. All 26 Frozen Spec Fixtures

    func testAll26FrozenVoiceTranscriptV1Fixtures() throws {
        let contractData = try packFile("contract.json")
        let contract = try XCTUnwrap(JSONSerialization.jsonObject(with: contractData) as? [String: Any])
        XCTAssertEqual(contract["contract_id"] as? String, VoiceTranscriptContract.contractID)
        XCTAssertEqual(contract["version"] as? Int, VoiceTranscriptContract.version)
        XCTAssertEqual(contract["pack"] as? String, VoiceTranscriptContract.pack)

        let fixtures = try XCTUnwrap(contract["fixtures"] as? [[String: Any]])
        XCTAssertEqual(fixtures.count, 26, "voice-transcript/v1 must declare 26 fixtures")

        var acceptCount = 0
        var rejectCount = 0

        for entry in fixtures {
            let file = try XCTUnwrap(entry["file"] as? String)
            let message = try XCTUnwrap(entry["message"] as? String)
            let expect = try XCTUnwrap(entry["expect"] as? String)
            let data = try packFile(file)

            switch (message, expect) {
            case ("voice_transcript.payload", "accept"):
                acceptCount += 1
                XCTAssertNotNil(VoiceTranscriptContract.parsePayload(data: data), "Expected accept: \(file)")
            case ("voice_transcript.payload", "reject"):
                rejectCount += 1
                XCTAssertNil(VoiceTranscriptContract.parsePayload(data: data), "Expected reject: \(file)")

            case ("voice_transcript.content", "accept"):
                acceptCount += 1
                let parsed = try XCTUnwrap(VoiceTranscriptContract.parseContent(data: data), "Expected accept: \(file)")
                let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                XCTAssertTrue(VoiceTranscriptContract.shouldSuppress(contentObject: raw), "Valid content must suppress: \(file)")
                if file.contains("astral-32000") {
                    XCTAssertEqual(parsed.payload.state.plainText?.unicodeScalars.count, 32_000)
                }
            case ("voice_transcript.content", "reject"):
                rejectCount += 1
                XCTAssertNil(VoiceTranscriptContract.parseContent(data: data), "Expected reject: \(file)")
                // Fail-closed suppression: even rejected contents carrying io.atum.voice_transcript MUST suppress!
                let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                XCTAssertTrue(VoiceTranscriptContract.shouldSuppress(contentObject: raw), "Malformed content must still suppress: \(file)")

            case ("voice_transcript.event", "accept"):
                acceptCount += 1
                let parsed = try XCTUnwrap(VoiceTranscriptContract.parseEvent(data: data), "Expected accept: \(file)")
                let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                XCTAssertTrue(VoiceTranscriptContract.shouldSuppress(eventObject: raw), "Valid event must suppress: \(file)")
                XCTAssertEqual(parsed.eventID, "$transcript_notice_001")
                XCTAssertEqual(parsed.targetEventID, "$audio_voice_001")
            case ("voice_transcript.event", "reject"):
                rejectCount += 1
                XCTAssertNil(VoiceTranscriptContract.parseEvent(data: data), "Expected reject: \(file)")
                let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                XCTAssertTrue(VoiceTranscriptContract.shouldSuppress(eventObject: raw), "Malformed event must still suppress: \(file)")

            case ("voice_transcript.winner_vector", "accept"):
                acceptCount += 1
                try verifyWinnerVector(data: data, file: file)

            default:
                XCTFail("Unexpected fixture entry: \(file) (\(message) / \(expect))")
            }
        }

        XCTAssertEqual(acceptCount, 12)
        XCTAssertEqual(rejectCount, 14)
    }

    private func verifyWinnerVector(data: Data, file: String) throws {
        let vector = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let targetEventID = try XCTUnwrap(vector["target_event_id"] as? String)
        let candidates = try XCTUnwrap(vector["candidates"] as? [[String: Any]])
        let expectedWinnerID = vector["expected_winner_event_id"] as? String
        let expectedStatus = (vector["expected_winner_status"] as? String).flatMap(VoiceTranscriptStatus.init(rawValue:))
        let expectedText = vector["expected_winner_text"] as? String
        let expectedSuppressed = try XCTUnwrap(vector["expected_suppressed_event_ids"] as? [String])

        let resolution = VoiceTranscriptContract.evaluate(targetEventID: targetEventID, rawEvents: candidates)
        XCTAssertEqual(resolution.winner?.eventID, expectedWinnerID, file)
        XCTAssertEqual(resolution.winner?.state.status, expectedStatus, file)
        XCTAssertEqual(resolution.winner?.state.plainText, expectedText, file)
        XCTAssertEqual(resolution.suppressedEventIDs, expectedSuppressed, file)

        // Winner selection must be completely independent of input ordering.
        let reversed = VoiceTranscriptContract.evaluate(targetEventID: targetEventID, rawEvents: candidates.reversed())
        XCTAssertEqual(reversed.winner, resolution.winner, "Order-independence failed for \(file)")
        XCTAssertEqual(Set(reversed.suppressedEventIDs), Set(expectedSuppressed), file)
    }

    // MARK: - 3. Strict Numeric / Type Guards & Encrypted originalJson Resolution

    func testRejectsBooleanAndFloatVersionOrTimestampAndResolvesEncryptedOriginalJson() throws {
        // Bool `true` bridges to NSNumber(1) in Foundation; strict parser must reject it!
        let boolVersion = #"{"v":true,"status":"empty"}"#
        XCTAssertNil(VoiceTranscriptContract.parsePayload(data: Data(boolVersion.utf8)))

        let floatVersion = #"{"v":1.0,"status":"empty"}"#
        XCTAssertNil(VoiceTranscriptContract.parsePayload(data: Data(floatVersion.utf8)))

        let floatTS = """
        {
          "type": "m.room.message",
          "event_id": "$ev1",
          "origin_server_ts": 1797228000000.5,
          "content": {
            "msgtype": "m.notice",
            "body": "Fallback",
            "m.relates_to": {"rel_type": "m.reference", "event_id": "$audio1"},
            "io.atum.voice_transcript": {"v": 1, "status": "empty"}
          }
        }
        """
        XCTAssertNil(VoiceTranscriptContract.parseEvent(json: floatTS))
        XCTAssertTrue(VoiceTranscriptContract.shouldSuppress(json: floatTS))

        // Decrypted E2EE inner originalJson may omit outer event_id / origin_server_ts
        // while preserving decrypted m.relates_to + io.atum.voice_transcript.
        let decryptedInnerJSON = """
        {
          "type": "m.room.message",
          "room_id": "!encrypted:matrix.atum.example",
          "sender": "@assistant:matrix.atum.example",
          "content": {
            "msgtype": "m.notice",
            "body": "Voice transcript: **Literal** <b>plain</b> text",
            "m.relates_to": {"rel_type": "m.reference", "event_id": "$audio_e2ee_1"},
            "io.atum.voice_transcript": {
              "v": 1,
              "status": "ready",
              "text": "**Literal** <b>plain</b> text"
            }
          }
        }
        """
        XCTAssertTrue(VoiceTranscriptContract.shouldSuppress(json: decryptedInnerJSON))
        XCTAssertTrue(WorkProtocolFilter.isHiddenVoiceTranscriptEvent(json: decryptedInnerJSON))
        let notice = try XCTUnwrap(VoiceTranscriptContract.parseEvent(
            json: decryptedInnerJSON,
            fallbackEventID: "$decrypted_notice_1",
            fallbackOriginServerTS: 1_797_228_999_000
        ))
        XCTAssertEqual(notice.eventID, "$decrypted_notice_1")
        XCTAssertEqual(notice.targetEventID, "$audio_e2ee_1")
        XCTAssertEqual(notice.state, .ready("**Literal** <b>plain</b> text"))
        XCTAssertEqual(notice.state.plainText, "**Literal** <b>plain</b> text")
    }

    // MARK: - 4. Timeline Projection Attachment, Suppression, Unread & Read Receipt Folding

    func testSidecarSelectionChecksBothSDKRepresentationsAndKeepsMalformedOriginalHidden() throws {
        let encrypted = #"{"type":"m.room.encrypted","content":{"ciphertext":"opaque"}}"#
        let clear = String(decoding: try packFile("fixtures/event-ready.accept.json"), as: UTF8.self)
        let malformed = #"{"content":{"msgtype":"m.text","io.atum.voice_transcript":null}}"#
        for (original, latest) in [(clear, encrypted), (encrypted, clear)] {
            let selected = VoiceTranscriptContract.sidecarJSON(original: original, latest: latest)
            XCTAssertEqual(VoiceTranscriptContract.parseEvent(json: selected)?.targetEventID, "$audio_voice_001")
        }
        XCTAssertEqual(VoiceTranscriptContract.sidecarJSON(original: malformed, latest: clear), malformed)
        XCTAssertEqual(VoiceTranscriptContract.sidecarJSON(original: encrypted, latest: malformed), malformed)
        XCTAssertNil(VoiceTranscriptContract.sidecarJSON(original: encrypted, latest: nil))
    }

    func testAdjacentHiddenNoticesCarryLatestReceiptAndPlainAudioGetsLiteralCopy() throws {
        let audio = ChatItem(id: "$audio_voice_001", kind: .file(name: "clip.ogg"),
                             eventOrTransactionId: .event("$audio_voice_001"),
                             media: ChatMedia(sourceHandle: "mxc://test/clip", nativeKind: .audio))
        var fallback = ChatItem(id: "$fallback", kind: .notice, eventOrTransactionId: .event("$fallback"))
        fallback.subscriptionFallback = .init(plan: .claude, reason: .offline, servedBy: "model")
        var transcript = ChatItem(id: "$sidecar", kind: .roomState, eventOrTransactionId: .event("$sidecar"))
        transcript.isSuppressedVoiceTranscript = true
        transcript.voiceTranscriptNotice = try XCTUnwrap(VoiceTranscriptContract.parseEvent(
            data: packFile("fixtures/event-ready.accept.json")))
        let rows = Projection.rows([audio, fallback, transcript],
                                   context: RoomContext(kind: .group, ownUserID: "@owner:test", isJoined: true))
        let item = try XCTUnwrap(rows.first?.item)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(ReadPolicy.latestSettledEventID(in: [item]), "$sidecar")
        XCTAssertEqual(VoiceTranscriptPresentation.copyText(item), transcript.voiceTranscriptNotice?.state.plainText)
    }

    func testProjectionAttachesWinningTranscriptAndSuppressesAllSidecarsFromTimelineAndUnread() throws {
        let context = RoomContext(kind: .assistant, ownUserID: "@owner:test",
                                  agentUserIDs: ["@assistant:test"], isJoined: true)
        let audioMedia = ChatMedia(sourceHandle: "mxc://test/voice1", mimetype: "audio/ogg",
                                   filename: "voice.ogg", nativeKind: .audio, isVoice: true,
                                   voiceDurationMilliseconds: 4_200, voiceWaveform: [120, 420])
        let voiceRow = ChatItem(
            id: "$audio_1",
            kind: .file(name: "voice.ogg"),
            sender: "@owner:test",
            isOwn: true,
            timestamp: Date(timeIntervalSince1970: 100),
            delivery: .remote,
            eventOrTransactionId: .event("$audio_1"),
            body: "voice.ogg",
            media: audioMedia
        )

        let olderNotice = try XCTUnwrap(VoiceTranscriptContract.parseEvent([
            "type": "m.room.message",
            "event_id": "$t_old",
            "origin_server_ts": 100_001,
            "content": [
                "msgtype": "m.notice",
                "body": "Unavailable",
                "m.relates_to": ["rel_type": "m.reference", "event_id": "$audio_1"],
                "io.atum.voice_transcript": ["v": 1, "status": "failed"],
            ],
        ]))
        let tieZ = try XCTUnwrap(VoiceTranscriptContract.parseEvent([
            "type": "m.room.message",
            "event_id": "$t_Z",
            "origin_server_ts": 100_005,
            "content": [
                "msgtype": "m.notice",
                "body": "Z wins?",
                "m.relates_to": ["rel_type": "m.reference", "event_id": "$audio_1"],
                "io.atum.voice_transcript": ["v": 1, "status": "ready", "text": "Z text"],
            ],
        ]))
        let tieLowerA = try XCTUnwrap(VoiceTranscriptContract.parseEvent([
            "type": "m.room.message",
            "event_id": "$t_a",
            "origin_server_ts": 100_005,
            "content": [
                "msgtype": "m.notice",
                "body": "a wins in UTF-8",
                "m.relates_to": ["rel_type": "m.reference", "event_id": "$audio_1"],
                "io.atum.voice_transcript": ["v": 1, "status": "ready", "text": "# Not Markdown\n<script>literal</script>"],
            ],
        ]))

        var oldItem = ChatItem(id: "$t_old", kind: .roomState, sender: "@assistant:test",
                               eventOrTransactionId: .event("$t_old"))
        oldItem.isSuppressedVoiceTranscript = true
        oldItem.voiceTranscriptNotice = olderNotice

        var tieZItem = ChatItem(id: "$t_Z", kind: .roomState, sender: "@assistant:test",
                                eventOrTransactionId: .event("$t_Z"))
        tieZItem.isSuppressedVoiceTranscript = true
        tieZItem.voiceTranscriptNotice = tieZ

        var tieAItem = ChatItem(id: "$t_a", kind: .roomState, sender: "@assistant:test",
                                eventOrTransactionId: .event("$t_a"))
        tieAItem.isSuppressedVoiceTranscript = true
        tieAItem.voiceTranscriptNotice = tieLowerA

        // Malformed / future v2 event carrying io.atum.voice_transcript even if mapped as .message
        var futureV2Item = ChatItem(id: "$t_v2", kind: .message, sender: "@assistant:test",
                                    eventOrTransactionId: .event("$t_v2"), body: "Future v2 leak")
        futureV2Item.isSuppressedVoiceTranscript = true

        XCTAssertFalse(oldItem.countsAsNewMessage)
        XCTAssertFalse(futureV2Item.countsAsNewMessage)

        var buffer = TimelineBuffer()
        let change = try buffer.apply([.append([voiceRow, oldItem, tieZItem, tieAItem, futureV2Item])])
        XCTAssertEqual(change, .appendedAtEnd(count: 1, localEcho: false), "Only the voice row counts as a new message")

        let rows = Projection.rows(buffer.items, context: context, options: .s1,
                                   now: Date(timeIntervalSince1970: 300))
        XCTAssertEqual(rows.map(\.id), ["$audio_1"], "All valid and malformed transcript sidecars must be suppressed")
        XCTAssertEqual(rows[0].item.voiceTranscript, .ready("# Not Markdown\n<script>literal</script>"))
        // ReadPolicy receipt advances past the latest suppressed sidecar event so unread count clears.
        XCTAssertEqual(rows[0].item.foldedNoticeEventID, "$t_v2")
        XCTAssertEqual(ReadPolicy.latestSettledEventID(in: rows.map(\.item)), "$t_v2")
        // Suppressed sidecars must not count as an assistant answer to clear no-answer detection.
        XCTAssertTrue(rows[0].showsNoAnswer)
    }

    func testProjectionIgnoresTranscriptAttachmentOnThreadedAudioAndNonAudioRows() throws {
        let context = RoomContext(kind: .group, ownUserID: "@owner:test", isJoined: true)
        let textRow = ChatItem(id: "$text_1", kind: .message, sender: "@owner:test",
                               isOwn: true, eventOrTransactionId: .event("$text_1"), body: "Hello")
        let threadedAudio = ChatItem(
            id: "$thread_audio",
            kind: .file(name: "clip.ogg"),
            sender: "@owner:test",
            isOwn: true,
            eventOrTransactionId: .event("$thread_audio"),
            body: "clip.ogg",
            media: ChatMedia(sourceHandle: "mxc://test/t", nativeKind: .audio, isVoice: true),
            threadRoot: "$root"
        )
        let noticeForText = try XCTUnwrap(VoiceTranscriptContract.parseEvent([
            "type": "m.room.message", "event_id": "$nt1", "origin_server_ts": 10,
            "content": [
                "msgtype": "m.notice", "body": "x",
                "m.relates_to": ["rel_type": "m.reference", "event_id": "$text_1"],
                "io.atum.voice_transcript": ["v": 1, "status": "ready", "text": "Should not attach to text"],
            ],
        ]))
        let noticeForThread = try XCTUnwrap(VoiceTranscriptContract.parseEvent([
            "type": "m.room.message", "event_id": "$nt2", "origin_server_ts": 10,
            "content": [
                "msgtype": "m.notice", "body": "x",
                "m.relates_to": ["rel_type": "m.reference", "event_id": "$thread_audio"],
                "io.atum.voice_transcript": ["v": 1, "status": "ready", "text": "Should not attach to thread"],
            ],
        ]))
        var n1 = ChatItem(id: "$nt1", kind: .roomState, eventOrTransactionId: .event("$nt1"))
        n1.isSuppressedVoiceTranscript = true
        n1.voiceTranscriptNotice = noticeForText
        var n2 = ChatItem(id: "$nt2", kind: .roomState, eventOrTransactionId: .event("$nt2"))
        n2.isSuppressedVoiceTranscript = true
        n2.voiceTranscriptNotice = noticeForThread

        let rows = Projection.rows([textRow, threadedAudio, n1, n2], context: context)
        XCTAssertEqual(rows.map(\.id), ["$text_1", "$thread_audio"])
        XCTAssertNil(rows[0].item.voiceTranscript)
        XCTAssertNil(rows[1].item.voiceTranscript)
    }

    // MARK: - 5. Room-List / LatestEvent Preview Walk-Back

    func testRoomListPreviewWalksBackPastValidMalformedAndFutureV2VoiceTranscriptNotices() {
        let priorAudio = RowPreview.LatestEvent(
            text: "voice.ogg", content: .audio, senderID: "@owner:test",
            isOwn: true, isNotice: false, isTextMessage: false, timestamp: 1_000
        )
        let validNotice = RowPreview.LatestEvent(
            text: "Voice transcript: Hello", content: .text("Voice transcript: Hello"),
            senderID: "@assistant:test", isOwn: false, isNotice: true, isTextMessage: false, timestamp: 1_001
        )
        let futureV2Notice = RowPreview.LatestEvent(
            text: "Future v2 transcript", content: .text("Future v2 transcript"),
            senderID: "@assistant:test", isOwn: false, isNotice: false, isTextMessage: true, timestamp: 1_002
        )

        let validJSON = """
        {"type":"m.room.message","event_id":"$n1","origin_server_ts":1001,"content":{"msgtype":"m.notice","body":"Voice transcript: Hello","m.relates_to":{"rel_type":"m.reference","event_id":"$a1"},"io.atum.voice_transcript":{"v":1,"status":"ready","text":"Hello"}}}
        """
        let v2JSON = """
        {"type":"m.room.message","event_id":"$n2","origin_server_ts":1002,"content":{"msgtype":"m.text","body":"Future v2 transcript","io.atum.voice_transcript":{"v":2,"status":"ready","text":"Future"}}}
        """

        let candidates: [RowPreview.LatestEvent.Candidate] = [
            .init(preview: priorAudio, originalJSON: #"{"type":"m.room.message","content":{"msgtype":"m.audio"}}"#, backingEventIDs: ["$a1"]),
            .init(preview: validNotice, originalJSON: validJSON, backingEventIDs: ["$n1"]),
            .init(preview: futureV2Notice, originalJSON: v2JSON, backingEventIDs: ["$n2"]),
        ]

        // Direct LatestEvent walkback
        XCTAssertEqual(futureV2Notice.replacingClearedWorkingLine(in: candidates), priorAudio)
        XCTAssertEqual(validNotice.replacingClearedWorkingLine(in: candidates), priorAudio)

        // Full RosterPreview resolution walkback
        var roster = RosterPreview()
        let window = RosterPreview.Window(candidates: candidates, reachesStart: true)
        XCTAssertEqual(window.suppressedUnread(0), 0)
        XCTAssertEqual(window.suppressedUnread(1), 1)
        XCTAssertEqual(window.suppressedUnread(2), 2)
        let visible = RowPreview.LatestEvent.Candidate(preview: .init(content: .text("new")),
                                                       originalJSON: nil, backingEventIDs: ["$visible"])
        XCTAssertEqual(RosterPreview.Window(candidates: candidates + [visible]).suppressedUnread(1), 0)
        let native = RosterPreview.NativeSummary(
            candidate: .init(preview: futureV2Notice, originalJSON: nil, backingEventIDs: []),
            requiresRawValidation: true
        )
        let resolved = roster.resolve(roomID: "!room:test", joined: true, window: window, native: native)
        XCTAssertEqual(resolved.state, .resolved)
        XCTAssertEqual(resolved.preview, priorAudio)
    }

    // MARK: - 6. 5-Locale Muted Caption Copy for .failed

    func testFailedCaptionCopyCoversAllFiveLocales() {
        XCTAssertEqual(VoiceTranscriptPendingCopy.locales, ["en", "vi", "ja", "zh", "zh-Hant"])
        XCTAssertEqual(
            VoiceTranscriptPendingCopy.Key.transcriptUnavailable.exportKey,
            "src.matrix.voice-note.copy.copies.transcriptUnavailable"
        )
        var values = Set<String>()
        for locale in VoiceTranscriptPendingCopy.locales {
            let text = VoiceTranscriptPendingCopy.text(.transcriptUnavailable, locale: locale)
            XCTAssertFalse(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty copy for \(locale)")
            values.insert(text)
        }
        XCTAssertEqual(values.count, 5, "All 5 locales must provide localized failed captions")
        // Unknown locale falls back cleanly to English.
        XCTAssertEqual(
            VoiceTranscriptPendingCopy.text(.transcriptUnavailable, locale: "fr-FR"),
            VoiceTranscriptPendingCopy.text(.transcriptUnavailable, locale: "en")
        )
    }
}
