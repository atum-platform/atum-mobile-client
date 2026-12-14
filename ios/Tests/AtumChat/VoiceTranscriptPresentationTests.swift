import XCTest
@testable import AtumChat

/// `REQ-VOICE-CAPTURE-STREAMLINE-01` Wave V2b: what a voice-note bubble draws
/// for its folded `atum.voice-transcript/1` state, its fold threshold, the
/// `.failed` caption's copy and the message menu's transcript Copy.
final class VoiceTranscriptPresentationTests: XCTestCase {
    private func voiceItem(_ transcript: VoiceTranscriptState?) -> ChatItem {
        var item = ChatItem(
            id: "$audio_1",
            kind: .file(name: "voice.ogg"),
            sender: "@owner:test",
            isOwn: true,
            delivery: .remote,
            eventOrTransactionId: .event("$audio_1"),
            body: "voice.ogg",
            media: ChatMedia(sourceHandle: "mxc://test/voice1", mimetype: "audio/ogg", filename: "voice.ogg",
                             nativeKind: .audio, isVoice: true, voiceDurationMilliseconds: 4_200,
                             voiceWaveform: [120, 420])
        )
        item.voiceTranscript = transcript
        return item
    }

    // MARK: Lines

    func testReadyKeepsMarkdownLikeTextLiteral() {
        let raw = "**not bold** [link](https://example.com) <b>tag</b> `code`\n# not a heading"
        XCTAssertEqual(VoiceTranscriptPresentation.line(.ready(raw)), .transcript(raw))
        XCTAssertEqual(VoiceTranscriptPresentation.line(for: voiceItem(.ready(raw))), .transcript(raw))
        XCTAssertEqual(VoiceTranscriptPresentation.copyText(voiceItem(.ready(raw))), raw)
    }

    func testEmptyAndMissingDrawNothing() {
        XCTAssertNil(VoiceTranscriptPresentation.line(.empty))
        XCTAssertNil(VoiceTranscriptPresentation.line(nil))
        XCTAssertNil(VoiceTranscriptPresentation.line(for: voiceItem(.empty)))
        XCTAssertNil(VoiceTranscriptPresentation.line(for: voiceItem(nil)))
        XCTAssertNil(VoiceTranscriptPresentation.copyText(voiceItem(.empty)))
    }

    func testFailedDrawsUnavailableCaptionAndCopiesNothing() {
        XCTAssertEqual(VoiceTranscriptPresentation.line(.failed), .unavailable)
        XCTAssertEqual(VoiceTranscriptPresentation.line(for: voiceItem(.failed)), .unavailable)
        XCTAssertNil(VoiceTranscriptPresentation.copyText(voiceItem(.failed)))
    }

    func testOnlyAudioRowsCarryALine() {
        var text = ChatItem(id: "$t", kind: .message, body: "hello")
        text.voiceTranscript = .ready("hello")
        XCTAssertNil(VoiceTranscriptPresentation.line(for: text))
        XCTAssertNil(VoiceTranscriptPresentation.copyText(text))
    }

    // MARK: Fold

    func testShortTranscriptsReadInFullAndLongOnesFoldAfterSixLines() {
        XCTAssertEqual(VoiceTranscriptPresentation.collapsedLines, 6)
        for lines in 0...6 { XCTAssertFalse(VoiceTranscriptPresentation.folds(lines: lines), "\(lines) lines") }
        XCTAssertTrue(VoiceTranscriptPresentation.folds(lines: 7))
        XCTAssertTrue(VoiceTranscriptPresentation.folds(lines: 2_000))
        // Measured heights round to whole lines (`MessageFold.lines`).
        XCTAssertFalse(VoiceTranscriptPresentation.folds(height: 6 * 20, lineHeight: 20))
        XCTAssertFalse(VoiceTranscriptPresentation.folds(height: 6.4 * 20, lineHeight: 20))
        XCTAssertTrue(VoiceTranscriptPresentation.folds(height: 7 * 20, lineHeight: 20))
        XCTAssertFalse(VoiceTranscriptPresentation.folds(height: 0, lineHeight: 20))
    }

    func testFoldKeyIsApartFromTheMessageFold() {
        XCTAssertNotEqual(VoiceTranscriptPresentation.foldID(rowID: "$audio_1"), "$audio_1")
        var book = MessageFoldBook()
        let id = VoiceTranscriptPresentation.foldID(rowID: "$audio_1")
        XCTAssertTrue(book.isFolded(id, isLong: true, isGrowing: false))
        book.toggle(id, wasFolded: true)
        XCTAssertFalse(book.isFolded(id, isLong: true, isGrowing: false))
        XCTAssertTrue(book.isFolded("$audio_1", isLong: true, isGrowing: false))
    }

    // MARK: Copy

    func testUnavailableCaptionResolvesFiveLocalesFromThePendingTable() {
        let expected = [
            "en": "Transcript unavailable",
            "vi": "Không có bản chép lời",
            "ja": "文字起こしを利用できません",
            "zh": "无法获取转写内容",
            "zh-Hant": "無法取得逐字稿",
        ]
        XCTAssertEqual(Set(VoiceTranscriptPendingCopy.locales), Set(expected.keys))
        for (locale, word) in expected {
            XCTAssertEqual(VoiceTranscriptPresentation.unavailableText(locale: locale) { _ in nil }, word, locale)
        }
        XCTAssertEqual(VoiceTranscriptPresentation.unavailableText(locale: "fr") { _ in nil }, expected["en"])
    }

    func testUnavailableCaptionPrefersThePinnedExport() {
        let key = VoiceTranscriptPendingCopy.Key.transcriptUnavailable.exportKey
        XCTAssertEqual(key, "src.matrix.voice-note.copy.copies.transcriptUnavailable")
        let word = VoiceTranscriptPresentation.unavailableText(locale: "vi") { $0 == key ? "Pinned word" : nil }
        XCTAssertEqual(word, "Pinned word")
    }

    // MARK: Menu

    func testMenuOffersCopyForAReadyTranscriptOnly() {
        XCTAssertTrue(MessageMenuRules.items(for: voiceItem(.ready("hello")), in: .group).contains(.copy))
        XCTAssertFalse(MessageMenuRules.items(for: voiceItem(.failed), in: .group).contains(.copy))
        XCTAssertFalse(MessageMenuRules.items(for: voiceItem(.empty), in: .group).contains(.copy))
        XCTAssertFalse(MessageMenuRules.items(for: voiceItem(nil), in: .group).contains(.copy))
    }
}
