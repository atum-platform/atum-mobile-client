import XCTest
@testable import AtumChat

final class RosterPreviewTests: XCTestCase {
    private typealias Candidate = RowPreview.LatestEvent.Candidate
    private let room = "!room:example.test"
    private let assistant = "@assistant:example.test"

    private func message(_ id: String, _ body: String = "The answer", time: UInt64 = 10,
                         sender: String = "@assistant:example.test", notice: Bool = false,
                         originalJSON: String? = nil, editJSON: String? = nil) -> Candidate {
        Candidate(preview: .init(text: body, content: .text(body), senderID: sender,
                                 senderName: "Atum", isNotice: notice, timestamp: time),
                  originalJSON: originalJSON,
                  backingEventIDs: RosterPreview.backingEventIDs(originalID: id, latestEditJSON: editJSON))
    }

    func testVerifiedNativeSummariesReuseEvidenceWithoutReopeningATimeline() {
        var policy = RosterPreview()
        for (index, content) in [
            RowPreview.Content.text("Hello"), .image, .video, .audio,
            .file(name: "report.pdf"), .sticker, .undecryptable,
        ].enumerated() {
            let preview = RowPreview.LatestEvent(
                text: content == .text("Hello") ? "Hello" : nil,
                content: content, senderID: assistant, senderName: "Atum",
                timestamp: UInt64(20 + index)
            )
            XCTAssertFalse(preview.needsRawInspection)
            let summary = RosterPreview.NativeSummary(native: preview, local: false)
            if content != .undecryptable {
                XCTAssertTrue(summary.needsFallback)
                XCTAssertTrue(policy.resolve(roomID: room, joined: true, native: summary).needsFallback)
                let checked = Candidate(preview: preview, originalJSON: "{}", backingEventIDs: ["$event"])
                _ = policy.resolve(roomID: room, joined: true, window: .init(candidates: [checked]), native: summary)
            }
            let result = policy.resolve(roomID: room, joined: true, native: summary)
            XCTAssertEqual(result.state, .resolved)
            XCTAssertEqual(result.preview, preview)
            XCTAssertFalse(result.needsFallback)
        }

        // Local echo resolves natively without overwriting retained remote preview.
        let localPreview = RowPreview.LatestEvent(
            text: "Sending", content: .text("Sending"), senderID: "@me:example.test",
            isOwn: true, sendState: .sending, timestamp: 100
        )
        let localResult = policy.resolve(roomID: room, joined: true,
                                         native: .init(native: localPreview, local: true))
        XCTAssertEqual(localResult.preview, localPreview)
        XCTAssertEqual(localResult.stateWithoutLocalEcho, .resolved)
        XCTAssertFalse(localResult.needsFallback)
        XCTAssertNotEqual(policy.retainedEntry(for: room)?.preview, localPreview)
    }

    func testSuppressedNoticesRedactionsAndGreetingSeedsRequireBoundedFallback() {
        let delivery = RowPreview.LatestEvent(
            text: "Contact support@atumplatform.com",
            content: .text("Contact support@atumplatform.com"),
            senderID: assistant, isNotice: true, timestamp: 20
        )
        let voiceNotice = RowPreview.LatestEvent(
            text: "Voice transcript: Hi", content: .text("Voice transcript: Hi"),
            senderID: assistant, isNotice: true, timestamp: 21
        )
        let emptyFallback = RowPreview.LatestEvent(
            text: "", content: .text(""), senderID: assistant, isNotice: true, timestamp: 22
        )
        let redacted = RowPreview.LatestEvent(content: .redacted, senderID: assistant, timestamp: 23)
        let invisibleReceipt = RowPreview.LatestEvent(
            text: "\u{2063}", content: .text("\u{2063}"), senderID: "@me:example.test",
            isOwn: true, timestamp: 24
        )
        let greetingSeed = RowPreview.LatestEvent(
            text: "io.atum.first-run.greeting/1 vi Minh",
            content: .text("io.atum.first-run.greeting/1 vi Minh"),
            senderID: "@me:example.test", isOwn: true, isNotice: false, isTextMessage: true, timestamp: 25
        )
        for event in [delivery, voiceNotice, emptyFallback, redacted, invisibleReceipt, greetingSeed] {
            XCTAssertTrue(event.needsRawInspection)
            var policy = RosterPreview()
            let res = policy.resolve(roomID: room, joined: true, native: .init(native: event, local: false))
            XCTAssertNil(res.entry)
            XCTAssertTrue(res.needsFallback)
        }
        // Missing native event also requests bounded fallback.
        var emptyPolicy = RosterPreview()
        let missing = emptyPolicy.resolve(roomID: room, joined: true, native: .awaitingEvent)
        XCTAssertEqual(missing.state, .unresolved)
        XCTAssertTrue(missing.needsFallback)
    }

    func testFullTimelineScanSkipsNonPreviewEventsAndProtocolNotices() {
        XCTAssertEqual(RosterPreview.timelineLimit, 20)
        let ended = #"{"unsigned":{"redacted_because":{"sender":"@assistant:example.test","content":{"reason":"Turn ended"}}}}"#
        let fallback = #"{"type":"m.room.message","content":{"msgtype":"m.notice","body":"","m.relates_to":{"m.in_reply_to":{"event_id":"$answer"}},"io.atum.presentation":{"version":1,"code":"subscription_fallback","args":{"plan":"chatgpt","reason":"offline","servedBy":"atum-everyday"}}}}"#
        let learning = #"{"type":"m.room.message","content":{"msgtype":"m.text","body":"Learned it","io.atum.work_answer":{"learning":{"saved":true}}}}"#
        let clear = Candidate(preview: .init(content: .redacted, senderID: assistant),
                              originalJSON: ended, backingEventIDs: ["$working"])
        let deletion = Candidate(preview: .init(content: .redacted), originalJSON: nil, backingEventIDs: ["$deletion"])
        let nondisplayable = Candidate(preview: .init(), originalJSON: nil, backingEventIDs: [])
        let suppressed = message("$warning", "Please contact support@atumplatform.com", notice: true)
        let tail = [clear, deletion, nondisplayable, message("$fallback", "", notice: true, originalJSON: fallback),
                    message("$learning", "Learned it", originalJSON: learning),
                    message("$empty", " \n "), suppressed]
        let answer = message("$answer", time: 1)
        let events = [answer] + Array(repeating: tail, count: 20).flatMap { $0 }
        var policy = RosterPreview()
        let result = policy.resolve(roomID: room, joined: true, window: .init(candidates: events))
        XCTAssertEqual(result.entry, answer.entry)
        XCTAssertEqual(result.preview.timestamp, 1)
        XCTAssertFalse(result.isRetained)
        XCTAssertFalse(result.needsFallback)
    }

    func testTruncatedWindowRetainsPreviewAndDeliveryNoticePreservesFlag() {
        var policy = RosterPreview()
        let answer = message("$original", editJSON: #"{"event_id":"$edit"}"#)
        let live = policy.resolve(roomID: room, joined: true, window: .init(candidates: [answer]))
        XCTAssertEqual(live.entry?.backingEventIDs, ["$original", "$edit"])

        let warning = message("$warning", "Uncertain\nContact support@atumplatform.com", time: 999, notice: true)
        let truncated = policy.resolve(roomID: room, joined: true, window: .init(candidates: [warning]))
        XCTAssertTrue(truncated.isRetained)
        XCTAssertEqual(truncated.entry, live.entry)
        XCTAssertEqual(truncated.entry?.timestamp, 10)

        var fresh = RosterPreview()
        let onlyWarning = fresh.resolve(roomID: room, joined: true, window: .init(candidates: [warning]))
        XCTAssertNil(onlyWarning.entry)
        XCTAssertTrue(onlyWarning.latestWasDeliveryNotice)
        XCTAssertTrue(onlyWarning.needsFallback)
    }

    func testNewestFirstSelectionSkipsOlderPayloads() {
        let oldest = message("$oldest", time: 200)
        let answer = message("$answer", time: 20)
        let ignored = message("$ignored", time: 30, sender: "@ignored:example.test")
        let edited = message("$edited", time: 40, editJSON: #"{"event_id":"$edit"}"#)
        let redacted = Candidate(preview: .init(content: .redacted), originalJSON: nil, backingEventIDs: ["$edit"])
        let local = Candidate(preview: .init(content: .text("Pending"), sendState: .sending, timestamp: 50),
                              originalJSON: nil, backingEventIDs: [], isLocalEcho: true)
        let events = [oldest, redacted, local, answer, ignored, edited]
        let eager = RosterPreview.Window(candidates: events)
        let lazy = RosterPreview.Window(events: events, redactedIDs: ["$edit"], reachesStart: false,
                                        isLocalEcho: { $0.isLocalEcho }) { item in
            XCTAssertNotEqual(item.entry, oldest.entry, "Older remote payloads should not be decoded")
            return item
        }
        var policy = RosterPreview()
        policy.updateIgnored(["@ignored:example.test"])
        var reference = policy
        let result = policy.resolve(roomID: room, joined: true, window: lazy)
        XCTAssertEqual(result, reference.resolve(roomID: room, joined: true, window: eager))
        XCTAssertEqual(result.entry, local.entry)
        XCTAssertEqual(policy.retainedEntry(for: room), answer.entry)
    }

    func testStartupPreviewReachingStartAndMembershipDeparture() {
        let cached = message("$cached")
        let live = message("$live", time: 20)
        var policy = RosterPreview()
        policy.restoreStartupEntry(cached.entry, for: room)
        XCTAssertTrue(policy.resolve(roomID: room, joined: true).isRetained)
        _ = policy.resolve(roomID: room, joined: true, window: .init(candidates: [live]))
        policy.restoreStartupEntry(cached.entry, for: room)
        XCTAssertEqual(policy.resolve(roomID: room, joined: true).entry, live.entry)

        let left = policy.resolve(roomID: room, joined: false, window: .init(candidates: [live]))
        XCTAssertNil(left.entry)
        XCTAssertFalse(left.needsFallback)

        var founder = RosterPreview()
        let empty = founder.resolve(roomID: room, joined: true, window: .init(reachesStart: true))
        XCTAssertEqual(empty.state, .confirmedEmpty)
        XCTAssertEqual(empty.preview.content, .none)
        XCTAssertFalse(empty.needsFallback)
    }

    func testIgnoredUsersAndRedactionsEvictRetainedAndPersistedIdentities() {
        var policy = RosterPreview()
        let answer = message("$original", editJSON: #"{"event_id":"$edit"}"#)
        _ = policy.resolve(roomID: room, joined: true, window: .init(candidates: [answer]))
        policy.updateIgnored([assistant])
        XCTAssertNil(policy.resolve(roomID: room, joined: true).entry)
        policy.updateIgnored([])
        _ = policy.resolve(roomID: room, joined: true, window: .init(candidates: [answer]))

        let raw = #"{"type":"m.room.redaction","content":{"redacts":"$edit"}}"#
        XCTAssertEqual(RosterPreview.redactionTarget(json: raw), "$edit")
        policy.recordRedactions(["$edit"], in: room)
        XCTAssertNil(policy.resolve(roomID: room, joined: true).entry)
        XCTAssertNil(policy.resolve(roomID: room, joined: true, window: .init(candidates: [answer])).entry)

        // Legacy unidentified persisted identity cannot survive a room redaction.
        var legacy = RosterPreview()
        let unknown = RosterPreview.Identity(senderID: nil, backingEventIDs: [])
        legacy.restoreCachedIdentity(unknown, for: room)
        legacy.recordRedactions(["$any"], in: room)
        XCTAssertTrue(legacy.invalidates(unknown, in: room))
        XCTAssertEqual(legacy.resolve(roomID: room, joined: true).state, .invalidated)
    }

    func testFirstRunGreetingSeedNeverLeaksAndWalksBackToRealMessage() {
        let seedBody = "io.atum.first-run.greeting/1 vi Nguyễn Minh"
        let ownSeed = Candidate(
            preview: .init(text: seedBody, content: .text(seedBody),
                           senderID: "@me:example.test", isOwn: true, timestamp: 20),
            originalJSON: #"{"type":"m.room.message","content":{"msgtype":"m.text","body":"io.atum.first-run.greeting/1 vi Nguyễn Minh"}}"#,
            backingEventIDs: ["$seed"]
        )
        let nativeSeed = RosterPreview.NativeSummary(native: ownSeed.preview, local: false)
        XCTAssertTrue(nativeSeed.needsFallback)

        var emptyPolicy = RosterPreview()
        let empty = emptyPolicy.resolve(roomID: room, joined: true,
                                        window: .init(candidates: [ownSeed], reachesStart: true),
                                        native: nativeSeed)
        XCTAssertNil(empty.entry)
        XCTAssertEqual(empty.state, .confirmedEmpty)
        XCTAssertFalse(empty.needsFallback)

        let previous = message("$real", "How can I help?", time: 10)
        var walkbackPolicy = RosterPreview()
        let walkedBack = walkbackPolicy.resolve(roomID: room, joined: true,
                                                window: .init(candidates: [previous, ownSeed]),
                                                native: nativeSeed)
        XCTAssertEqual(walkedBack.entry, previous.entry)
        XCTAssertFalse(walkedBack.needsFallback)

        // Startup restore rejects greeting seed.
        walkbackPolicy.removeRoom(room)
        walkbackPolicy.restoreStartupEntry(ownSeed.entry, for: room)
        XCTAssertNil(walkbackPolicy.retainedEntry(for: room))

        // Own emote matching seed syntax remains displayable.
        let emote = RowPreview.LatestEvent(text: seedBody, content: .text(seedBody),
                                           senderID: "@me:example.test", isOwn: true,
                                           isNotice: false, isTextMessage: false, timestamp: 30)
        XCTAssertFalse(emote.needsRawInspection)
        var emotePolicy = RosterPreview()
        XCTAssertEqual(emotePolicy.resolve(roomID: room, joined: true,
                                           native: .init(native: emote, local: true)).preview, emote)
    }

    func testSubscriptionsAndFallbackRoomIDsAreStrictlyBounded() {
        let ordered = (1...45).map { String(format: "!r%02d:example.test", $0) }

        // Subscriptions stay capped at 20 with openRoomID prioritized.
        let subs = RosterPreview.subscriptionRoomIDs(top: ["app:skip"] + ordered, openRoomID: "!r35:example.test")
        XCTAssertEqual(subs.count, RosterPreview.subscriptionLimit)
        XCTAssertEqual(subs.first, "!r35:example.test")

        // Fallback rooms stay strictly capped at 15 with openRoomID & pushedRoomIDs prioritized.
        XCTAssertEqual(RosterPreview.fallbackLimit, 15)
        let top15 = RosterPreview.fallbackRoomIDs(ordered: ordered, openRoomID: nil)
        XCTAssertEqual(top15.count, 15)
        XCTAssertEqual(top15, Array(ordered.prefix(15)))
        XCTAssertEqual(RosterPreview.fallbackRoomIDs(ordered: ordered, openRoomID: nil, limit: 100), top15)

        let prioritized = RosterPreview.fallbackRoomIDs(
            ordered: ordered, openRoomID: "!r40:example.test", pushedRoomIDs: ["!r44:example.test"]
        )
        XCTAssertEqual(prioritized.count, 15)
        XCTAssertEqual(Array(prioritized.prefix(2)), ["!r40:example.test", "!r44:example.test"])
        XCTAssertFalse(prioritized.contains("!r15:example.test"))
        XCTAssertEqual(RosterPreview.fallbackRoomIDs(ordered: ordered, openRoomID: nil, limit: 0), [])
    }

    func testShieldTransitionRejectsUnverifiedNativeAndPreviouslyPlainText() throws {
        let plain = message("$event", "plain")
        let native = RosterPreview.NativeSummary(native: plain.preview, local: false)
        var policy = RosterPreview()
        policy.restoreStartupEntry(plain.entry, for: room)
        let protected = policy.resolve(roomID: room, joined: true, window: .init(candidates: [plain]),
                                       native: native, requiresShield: true)
        XCTAssertNil(protected.entry)
        XCTAssertEqual(protected.state, .invalidated)
        XCTAssertTrue(protected.needsFallback)
        let verified = try XCTUnwrap(RosterPreview.timelineCandidate(
            preview: plain.preview, original: "{}", latest: nil,
            backingEventIDs: ["$event"], local: false, shieldChecked: true))
        let result = policy.resolve(roomID: room, joined: true, window: .init(candidates: [verified]),
                                    native: native, requiresShield: true)
        XCTAssertEqual(result.entry, verified.entry)
        XCTAssertFalse(policy.resolve(roomID: room, joined: true, native: native, requiresShield: true).needsFallback)
        policy.recordRedactions(["$event"], in: room)
        XCTAssertNil(policy.resolve(roomID: room, joined: true, native: native, requiresShield: true).entry)
    }

    func testOrdinaryLookingRemoteSidecarsNeverPublishBeforeOrAfterInspection() throws {
        let hidden = [
            #"{"content":{"msgtype":"m.image","io.atum.voice_transcript":null}}"#,
            #"{"content":{"msgtype":"m.text","io.atum.work_request":{"intent":"learning"}}}"#
        ]
        for raw in hidden {
            for content in [RowPreview.Content.text("Private"), .image, .sticker, .file(name: "Private")] {
                var policy = RosterPreview()
                let preview = RowPreview.LatestEvent(content: content, senderID: assistant, timestamp: 10)
                let native = RosterPreview.NativeSummary(native: preview, local: false)
                XCTAssertNil(policy.resolve(roomID: room, joined: true, native: native).entry)
                let item = try XCTUnwrap(RosterPreview.timelineCandidate(
                    preview: preview, original: raw, latest: nil, backingEventIDs: ["$hidden"], local: false))
                XCTAssertNil(policy.resolve(roomID: room, joined: true, window: .init(candidates: [item]),
                                            native: native).entry)
                XCTAssertNil(policy.resolve(roomID: room, joined: true, native: native).entry)
            }
        }
    }

    func testHiddenEditInvalidatesRetainedAndDeactivateClearsEvidence() throws {
        let preview = RowPreview.LatestEvent(content: .text("Update"), senderID: "@a:test", timestamp: 20)
        let original = #"{"type":"m.room.message","content":{"msgtype":"m.text","body":"Update"}}"#
        let edit = #"{"type":"m.room.message","content":{"msgtype":"m.text","io.atum.voice_transcript":null}}"#
        let visible = try XCTUnwrap(RosterPreview.timelineCandidate(
            preview: preview, original: original, latest: nil, backingEventIDs: ["$original"], local: false))
        let hidden = try XCTUnwrap(RosterPreview.timelineCandidate(
            preview: preview, original: original, latest: edit, backingEventIDs: ["$original", "$edit"], local: false))
        var policy = RosterPreview()
        policy.restoreStartupEntry(visible.entry, for: "!r:test")
        let resolution = policy.resolve(roomID: "!r:test", joined: true,
                                        window: .init(candidates: [hidden]),
                                        openWindow: .init(candidates: [visible]))
        XCTAssertNil(resolution.entry)
        XCTAssertEqual(resolution.state, .invalidated)

        policy.updateIgnored(["@a:test"])
        policy.clearDisplayEvidence()
        XCTAssertNil(policy.resolve(roomID: "!r:test", joined: true, window: .init(candidates: [visible])).entry)
        policy.deactivate()
        XCTAssertEqual(policy.resolve(roomID: "!r:test", joined: true, window: .init(candidates: [visible])).entry,
                       visible.entry)
    }
}
