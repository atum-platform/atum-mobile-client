@testable import AtumChat
import XCTest

/// Desktop `voice-note/composer.tsx` and `player.tsx` at `2ee373b7`.
final class VoiceNotePresentationTests: XCTestCase {
    typealias P = VoiceNotePresentation

    func testLedgeFollowsDesktopRecordReviewSendOrder() {
        XCTAssertFalse(P.ledge(.idle, available: true).isShown)

        let starting = P.ledge(.starting, available: true)
        XCTAssertTrue(starting.isShown)
        XCTAssertEqual(starting.middle, .status(.starting))
        XCTAssertEqual(starting.round, .none)
        XCTAssertTrue(starting.discardEnabled)

        let recording = P.ledge(.recording, available: true)
        XCTAssertEqual(recording.middle, .meter)
        XCTAssertEqual(recording.round, .stop)

        let finishing = P.ledge(.finishing, available: true)
        XCTAssertEqual(finishing.middle, .status(.preparing))
        XCTAssertEqual(finishing.round, .none)

        let review = P.ledge(.review(consent: nil), available: true)
        XCTAssertEqual(review.middle, .player)
        XCTAssertEqual(review.round, .send(enabled: true))
        XCTAssertTrue(review.discardEnabled)

        let sending = P.ledge(.sending, available: true)
        XCTAssertEqual(sending.middle, .player)
        XCTAssertEqual(sending.round, .send(enabled: false))
        XCTAssertFalse(sending.discardEnabled)
    }

    func testConsentHoldsSendUntilAnswered() {
        let ledge = P.ledge(.review(consent: .groq), available: true)
        XCTAssertEqual(ledge.consent, .groq)
        XCTAssertEqual(ledge.round, .send(enabled: false))
        XCTAssertEqual(VoiceNoteProvider.groq.displayNameKey,
                       "src.matrix.voice-note.copy.copies.transcriptionProvider.provider=groq")
        XCTAssertEqual(VoiceNoteProvider(rawValue: "local")?.displayNameKey,
                       "src.matrix.voice-note.copy.copies.transcriptionProvider.provider=local")
    }

    func testErrorsWithAndWithoutANote() {
        // Too short, record failed, microphone denied: no note, a status line,
        // and Record again in an admitted room.
        for failure in [P.Failure.tooShort, .recordFailed, .microphoneDenied] {
            let ledge = P.ledge(.failed(failure, hasDraft: false), available: true)
            XCTAssertEqual(ledge.middle, .status(failure.copy))
            XCTAssertNil(ledge.reviewError)
            XCTAssertTrue(ledge.showsRecordAgain)
            XCTAssertEqual(ledge.round, .none)
            XCTAssertFalse(P.ledge(.failed(failure, hasDraft: false), available: false).showsRecordAgain)
        }
        XCTAssertEqual(P.Failure.microphoneDenied.copy, .microphoneDeniedPhone)
        XCTAssertEqual(P.Failure.tooShort.copy.key, "src.matrix.voice-note.copy.copies.tooShort")
        XCTAssertEqual(P.Copy.notNow.key, "src.matrix.voice-note.copy.copies.notNow")

        // Send failed or transcription unavailable: the note stays for retry.
        for failure in [P.Failure.sendFailed, .transcriptionUnavailable] {
            let ledge = P.ledge(.failed(failure, hasDraft: true), available: true)
            XCTAssertEqual(ledge.middle, .player)
            XCTAssertEqual(ledge.reviewError, failure.copy)
            XCTAssertEqual(ledge.round, .send(enabled: true))
            XCTAssertFalse(ledge.showsRecordAgain)
        }
    }

    func testAnUnadmittedRoomKeepsTheNoteButCannotSendIt() {
        XCTAssertEqual(P.ledge(.review(consent: nil), available: false).round, .send(enabled: false))
        XCTAssertEqual(P.ledge(.failed(.sendFailed, hasDraft: true), available: false).round, .send(enabled: false))
        XCTAssertTrue(P.ledge(.review(consent: nil), available: false).discardEnabled)
        XCTAssertEqual(P.ledge(.recording, available: false).round, .stop)
    }

    func testStartSitsBesideSendOnlyWithNothingToSend() {
        func shows(available: Bool = true, draft: String = "", attachments: Bool = false, editing: Bool = false,
                   replying: Bool = false, stop: Bool = false, dictation: Bool = false,
                   sending: Bool = false) -> Bool {
            P.showsStart(available: available, draftHasText: ComposerRules.canSend(draft),
                         hasAttachments: attachments, isEditing: editing,
                         isReplying: replying, showsTurnStop: stop, dictationActive: dictation,
                         sending: sending)
        }
        XCTAssertTrue(shows())
        XCTAssertTrue(shows(draft: "  \n"))
        XCTAssertFalse(shows(available: false))
        XCTAssertFalse(shows(draft: "hi"))
        XCTAssertFalse(shows(attachments: true))
        XCTAssertFalse(shows(editing: true))
        XCTAssertFalse(shows(replying: true))
        XCTAssertFalse(shows(stop: true))
        XCTAssertFalse(shows(dictation: true))
        // Desktop `!sending`: Record hides while a message is on its way.
        XCTAssertFalse(shows(sending: true))
    }

    /// Fix r2: desktop's `sending` window is a message from this device the
    /// server has not accepted yet.
    func testASendInFlightIsALocalEchoStillSending() {
        func row(_ id: String, echo: Bool, _ delivery: ChatDelivery) -> ChatRow {
            ChatRow(item: ChatItem(id: id, kind: .message, sender: "@me:x", isOwn: true, isLocalEcho: echo,
                                   delivery: delivery, body: "hi"))
        }
        XCTAssertFalse(P.sendInFlight([]))
        XCTAssertTrue(P.sendInFlight([row("a", echo: true, .sending())]))
        XCTAssertTrue(P.sendInFlight([row("a", echo: true, .sending(progress: 0.4))]))
        XCTAssertFalse(P.sendInFlight([row("a", echo: true, .sent(eventID: "$a"))]))
        XCTAssertFalse(P.sendInFlight([row("a", echo: true, .failed(isRecoverable: true))]))
        XCTAssertFalse(P.sendInFlight([row("a", echo: false, .remote)]))
        // Mine from another device is never this phone's send.
        XCTAssertFalse(P.sendInFlight([row("a", echo: false, .sending())]))
    }

    /// Fix r2, finding 1: a closing ledge (the engine already idle, the
    /// composer removing it one update later) has no status line and says
    /// nothing, so Send and Discard never announce "Starting microphone…".
    func testIdleHasNoStatusAndNoAnnouncement() {
        let idle = P.ledge(.idle, available: true)
        XCTAssertFalse(idle.isShown)
        XCTAssertEqual(idle.middle, .empty)
        XCTAssertNil(idle.reviewError)
        XCTAssertNil(idle.consent)
        XCTAssertNil(P.announcement(idle))
        XCTAssertNil(P.announcement(P.ledge(.idle, available: false)))
    }

    func testAnnouncementsFollowDesktopStatusLines() {
        XCTAssertEqual(P.announcement(P.ledge(.starting, available: true)), .copy(.starting))
        XCTAssertNil(P.announcement(P.ledge(.recording, available: true)))
        XCTAssertEqual(P.announcement(P.ledge(.finishing, available: true)), .copy(.preparing))
        XCTAssertNil(P.announcement(P.ledge(.review(consent: nil), available: true)))
        XCTAssertNil(P.announcement(P.ledge(.sending, available: true)))
        XCTAssertEqual(P.announcement(P.ledge(.review(consent: .groq), available: true)), .transcribeWith(.groq))
        XCTAssertEqual(P.announcement(P.ledge(.failed(.sendFailed, hasDraft: true), available: true)),
                       .copy(.sendFailed))
        XCTAssertEqual(P.announcement(P.ledge(.failed(.tooShort, hasDraft: false), available: true)),
                       .copy(.tooShort))
    }

    func testClockIsDesktopVoiceTime() {
        XCTAssertEqual(P.clock(milliseconds: 0), "0:00")
        XCTAssertEqual(P.clock(milliseconds: 499), "0:00")
        XCTAssertEqual(P.clock(milliseconds: 500), "0:00")
        XCTAssertEqual(P.clock(milliseconds: 9_999), "0:09")
        XCTAssertEqual(P.clock(milliseconds: 61_000), "1:01")
        XCTAssertEqual(P.clock(milliseconds: 120_000), "2:00")
        XCTAssertEqual(P.clock(milliseconds: -5), "0:00")
        XCTAssertEqual(P.playerClock(playing: false, position: 3, length: 12.7), "0:12")
        XCTAssertEqual(P.playerClock(playing: true, position: 3.9, length: 12.7), "0:03")
    }

    func testWaveformDrawsThirtySampledBars() {
        XCTAssertEqual(P.bars([]), Array(repeating: 0, count: 30))
        let ramp = (0..<100).map { UInt16($0 * 10) }
        let bars = P.bars(ramp)
        XCTAssertEqual(bars.count, 30)
        XCTAssertEqual(bars.first, 0)
        XCTAssertEqual(bars[1], ramp[3])
        XCTAssertEqual(bars.last, ramp[29 * 100 / 30])
        // Fewer peaks than bars repeat (the live meter's first second).
        XCTAssertEqual(P.bars([900, 90]), Array(repeating: 900, count: 15) + Array(repeating: 90, count: 15))
        XCTAssertEqual(P.barHeight(0), 2)
        XCTAssertEqual(P.barHeight(1024), 1024.0 / 45, accuracy: 0.0001)
        XCTAssertTrue(P.isPlayed(bar: 0, progress: 0.01))
        XCTAssertFalse(P.isPlayed(bar: 0, progress: 0))
        XCTAssertTrue(P.isPlayed(bar: 14, progress: 0.5))
        XCTAssertFalse(P.isPlayed(bar: 15, progress: 0.5))
    }
}
