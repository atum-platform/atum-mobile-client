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

    func testFullTimelineScanSkipsLongTailOfNonPreviewEventsAndProtocolNotices() {
        XCTAssertEqual(RosterPreview.timelineLimit, 20)
        let ended = #"{"unsigned":{"redacted_because":{"sender":"@assistant:example.test","content":{"reason":"Turn ended"}}}}"#
        let fallback = #"{"type":"m.room.message","content":{"msgtype":"m.notice","body":"","m.relates_to":{"m.in_reply_to":{"event_id":"$answer"}},"io.atum.presentation":{"version":1,"code":"subscription_fallback","args":{"plan":"chatgpt","reason":"offline","servedBy":"atum-everyday"}}}}"#
        let learning = #"{"type":"m.room.message","content":{"msgtype":"m.text","body":"Learned it","io.atum.work_answer":{"learning":{"saved":true}}}}"#
        XCTAssertTrue(ClearedWorkingLine.matches(json: ended, originalSender: assistant))
        XCTAssertNotNil(ChatSubscriptionFallback.parse(json: fallback))
        XCTAssertTrue(WorkProtocolFilter.isHiddenLearningEvent(json: learning))
        let clear = Candidate(preview: .init(content: .redacted, senderID: assistant),
                              originalJSON: ended, backingEventIDs: ["$working"])
        let deletion = Candidate(preview: .init(content: .redacted), originalJSON: nil,
                                 backingEventIDs: ["$deletion"])
        let nondisplayable = Candidate(preview: .init(), originalJSON: nil, backingEventIDs: [])
        let suppressed = message("$warning", "Please contact support@atumplatform.com", notice: true)
        XCTAssertTrue(RowPreview.suppressesPreview(body: suppressed.preview.text ?? "", isOwn: false, isNotice: true))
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
        XCTAssertFalse(result.needsBackfill)
    }

    func testNewestDisplayableNonTextContentAndNoticeRemainEligible() {
        let oneLineNotice = message("$notice", "That is complete", notice: true)
        for content: RowPreview.Content in [.image, .file(name: "invoice.pdf"), .video, .audio,
                                            .sticker, .undecryptable, .text("Poll title")] {
            let media = Candidate(preview: .init(content: content, timestamp: 11), originalJSON: nil,
                                  backingEventIDs: ["$item"])
            var policy = RosterPreview()
            XCTAssertEqual(policy.resolve(roomID: room, joined: true,
                                          window: .init(candidates: [oneLineNotice, media])).preview.content, content)
            XCTAssertEqual(policy.resolve(roomID: room, joined: true,
                                          window: .init(candidates: [oneLineNotice])).entry, oneLineNotice.entry)
        }
    }

    func testTruncatedWindowRetainsPreviewSenderEditIDsAndOriginalTime() {
        var policy = RosterPreview()
        let answer = message("$original", editJSON: #"{"event_id":"$edit","content":{"m.relates_to":{"rel_type":"m.replace","event_id":"$original"}}}"#)
        let live = policy.resolve(roomID: room, joined: true, window: .init(candidates: [answer]))
        XCTAssertEqual(live.entry?.backingEventIDs, ["$original", "$edit"])
        let warning = message("$warning", "Uncertain\nContact support@atumplatform.com", time: 999)
        let truncated = policy.resolve(roomID: room, joined: true, window: .init(candidates: [warning]))
        XCTAssertTrue(truncated.isRetained)
        XCTAssertEqual(truncated.entry, live.entry)
        XCTAssertEqual(truncated.entry?.timestamp, 10)
        XCTAssertFalse(truncated.needsBackfill)
    }

    func testSuppressedDeliveryTailWithoutAnEntryPreservesTheCacheRestorationFlag() {
        var policy = RosterPreview()
        let notice = message("$notice", "Contact support@atumplatform.com", notice: true)
        let empty = message("$empty", " ")
        let tail = Array(repeating: [notice, empty], count: 20).flatMap { $0 }
        let result = policy.resolve(roomID: room, joined: true, window: .init(candidates: tail))
        XCTAssertNil(result.entry)
        XCTAssertTrue(result.latestWasDeliveryNotice)
        XCTAssertTrue(result.needsBackfill)

        let answer = message("$answer")
        let resolved = policy.resolve(roomID: room, joined: true, window: .init(candidates: [answer] + tail))
        XCTAssertEqual(resolved.entry, answer.entry)
        XCTAssertFalse(resolved.latestWasDeliveryNotice)
        let retained = policy.resolve(roomID: room, joined: true, window: .init(candidates: tail))
        XCTAssertEqual(retained.entry, answer.entry)
        XCTAssertFalse(retained.latestWasDeliveryNotice)
    }

    func testNewestFirstSelectionMatchesTheFullWindowAndSkipsOlderPayloads() {
        let oldest = message("$oldest", time: 200)
        let answer = message("$answer", time: 20)
        let ignored = message("$ignored", time: 30, sender: "@ignored:example.test")
        let edited = message("$edited", time: 40, editJSON: #"{"event_id":"$edit"}"#)
        let redacted = Candidate(preview: .init(content: .redacted), originalJSON: nil, backingEventIDs: ["$edit"])
        let local = Candidate(preview: .init(content: .text("Pending"), sendState: .sending, timestamp: 50),
                              originalJSON: nil, backingEventIDs: [], isLocalEcho: true)
        // SDK order chooses the candidate in each category before comparing
        // timestamps, even if the pending local echo appears earlier.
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

    func testStartupPreviewSurvivesTheFirstLimitedSyncWithoutOverridingLiveState() {
        let cached = message("$cached")
        let live = message("$live", time: 20)
        var policy = RosterPreview()
        policy.restoreStartupEntry(cached.entry, for: room)
        XCTAssertTrue(policy.resolve(roomID: room, joined: true, window: .init()).isRetained)
        _ = policy.resolve(roomID: room, joined: true, window: .init(candidates: [live]))
        policy.restoreStartupEntry(cached.entry, for: room)
        XCTAssertEqual(policy.resolve(roomID: room, joined: true, window: .init()).entry, live.entry)
        policy.recordRedactions(["$cached", "$live"], in: room)
        policy.restoreStartupEntry(cached.entry, for: room)
        XCTAssertNil(policy.resolve(roomID: room, joined: true, window: .init()).entry)
    }

    func testReachingRoomCreateKeepsANewFounderRoomEmpty() {
        var policy = RosterPreview()
        let createAtStart = RosterPreview.Window(reachesStart: true)
        let founder = policy.resolve(roomID: room, joined: true, window: createAtStart)
        XCTAssertNil(founder.preview.text)
        XCTAssertEqual(founder.preview.content, .none) // FounderRoomRuntimePort's .absent predicate
        XCTAssertNil(founder.preview.timestamp)
        XCTAssertNil(founder.entry)
        XCTAssertFalse(founder.needsBackfill)
        XCTAssertNil(policy.resolve(roomID: room, joined: true, window: .init()).entry)
    }

    func testMembershipDepartureAndRemovalForgetThePreview() {
        var policy = RosterPreview()
        let window = RosterPreview.Window(candidates: [message("$message")])
        _ = policy.resolve(roomID: room, joined: true, window: window)
        let left = policy.resolve(roomID: room, joined: false, window: window)
        XCTAssertNil(left.entry)
        XCTAssertFalse(left.needsBackfill)
        XCTAssertNil(policy.resolve(roomID: room, joined: true, window: .init()).entry)
        _ = policy.resolve(roomID: room, joined: true, window: window)
        policy.removeRoom(room)
        XCTAssertNil(policy.resolve(roomID: room, joined: true, window: .init()).entry)
    }

    func testIgnoredUsersEvictRetainedAndSkipTheSameSenderInLiveHistory() {
        var policy = RosterPreview()
        let answer = message("$answer")
        _ = policy.resolve(roomID: room, joined: true, window: .init(candidates: [answer]))
        policy.updateIgnored([assistant])
        XCTAssertNil(policy.resolve(roomID: room, joined: true, window: .init()).entry)
        let other = message("$other", sender: "@other:example.test")
        let window = RosterPreview.Window(candidates: [other, answer])
        XCTAssertEqual(policy.resolve(roomID: room, joined: true, window: window).entry, other.entry)
        policy.updateIgnored([])
        XCTAssertEqual(policy.resolve(roomID: room, joined: true, window: window).entry, answer.entry)
    }

    func testRawRedactionsAfterLimitedSyncEvictEitherBackingID() {
        let rawEvents = [
            #"{"type":"m.room.redaction","redacts":"$original","content":{}}"#,
            #"{"type":"m.room.redaction","content":{"redacts":"$edit"}}"#
        ]
        for (raw, id) in zip(rawEvents, ["$original", "$edit"]) {
            var policy = RosterPreview()
            let answer = message("$original", editJSON: #"{"event_id":"$edit"}"#)
            let old = RosterPreview.Window(candidates: [answer])
            _ = policy.resolve(roomID: room, joined: true, window: old)
            XCTAssertTrue(policy.resolve(roomID: room, joined: true, window: .init()).isRetained)
            guard let target = RosterPreview.redactionTarget(json: raw) else {
                XCTFail("Expected a redaction target")
                continue
            }
            XCTAssertEqual(target, id)
            policy.recordRedactions([target], in: room)
            let evicted = policy.resolve(roomID: room, joined: true, window: .init())
            XCTAssertNil(evicted.entry)
            XCTAssertTrue(evicted.needsBackfill)
            XCTAssertNil(policy.resolve(roomID: room, joined: true, window: old).entry,
                         "A stale SDK snapshot must not resurrect the backing event")
        }
        XCTAssertEqual(RosterPreview.redactionTarget(json: #"{"redacts":"$edit"}"#, contentOnly: true), "$edit")
        XCTAssertNil(RosterPreview.redactionTarget(json: #"{"type":"m.room.message","content":{"redacts":"$a"}}"#))
        XCTAssertNil(RosterPreview.redactionTarget(json: #"{"redacts":42}"#, contentOnly: true))
        XCTAssertEqual(RosterPreview.backingEventIDs(originalID: "$original", latestEditJSON: "invalid"), ["$original"])
    }

    func testUnresolvedRedactionEvictsOnlyThatRoomsRetainedEntry() {
        var policy = RosterPreview()
        let otherRoom = "!other:example.test"
        let answer = message("$answer")
        let window = RosterPreview.Window(candidates: [answer])
        _ = policy.resolve(roomID: room, joined: true, window: window)
        _ = policy.resolve(roomID: otherRoom, joined: true, window: window)
        policy.recordRedactions(["$known"], in: room)

        policy.evictRetained(for: room)
        let evicted = policy.resolve(roomID: room, joined: true, window: .init())
        XCTAssertNil(evicted.entry)
        XCTAssertTrue(evicted.needsBackfill)
        XCTAssertEqual(policy.retainedEntry(for: otherRoom), answer.entry)
        XCTAssertNil(policy.resolve(roomID: room, joined: true,
                                   window: .init(candidates: [message("$known")])).entry)
        XCTAssertEqual(policy.resolve(roomID: room, joined: true, window: window).entry, answer.entry)
    }

    func testRedactedTimelineItemMatchesBackingEditAndPreservesUnrelatedRooms() {
        var policy = RosterPreview()
        let answer = message("$original", editJSON: #"{"event_id":"$edit"}"#)
        let window = RosterPreview.Window(candidates: [answer])
        _ = policy.resolve(roomID: room, joined: true, window: window)
        _ = policy.resolve(roomID: "!other:example.test", joined: true, window: window)
        let redacted = Candidate(preview: .init(content: .redacted), originalJSON: nil, backingEventIDs: ["$edit"])
        XCTAssertNil(policy.resolve(roomID: room, joined: true, window: .init(candidates: [redacted])).entry)
        XCTAssertEqual(policy.resolve(roomID: "!other:example.test", joined: true, window: .init()).entry, answer.entry)
    }

    func testAnOlderUnredactedMessageCanReturnAfterItsLatestEditIsRemoved() {
        var policy = RosterPreview()
        let edited = message("$original", "A new version", editJSON: #"{"event_id":"$edit"}"#)
        _ = policy.resolve(roomID: room, joined: true, window: .init(candidates: [edited]))
        policy.recordRedactions(["$edit"], in: room)
        let original = message("$original", "The original version")
        XCTAssertEqual(policy.resolve(roomID: room, joined: true, window: .init(candidates: [original])).entry,
                       original.entry)
    }

    func testOpeningARoomCanRecoverPreviewAndRedactionCanClearIt() {
        var policy = RosterPreview()
        XCTAssertTrue(policy.resolve(roomID: room, joined: true, window: .init()).needsBackfill)
        let recovered = message("$recovered")
        let openWindow = RosterPreview.Window(candidates: [recovered])
        let result = policy.resolve(roomID: room, joined: true, window: .init(), openWindow: openWindow)
        XCTAssertEqual(result.entry, recovered.entry)
        XCTAssertFalse(result.needsBackfill)
        XCTAssertTrue(policy.resolve(roomID: room, joined: true, window: .init()).isRetained)
        let emptyOpenWindow = RosterPreview.Window(redactedIDs: ["$recovered"], reachesStart: true)
        let empty = policy.resolve(roomID: room, joined: true, window: .init(), openWindow: emptyOpenWindow)
        XCTAssertNil(empty.entry)
        XCTAssertFalse(empty.needsBackfill)
    }

    func testPendingLocalEchoDoesNotOverwriteRetainedRemoteEntry() {
        var policy = RosterPreview()
        let answer = message("$remote")
        let echo = Candidate(preview: .init(content: .text("Sending"), isOwn: true, sendState: .sending, timestamp: 11),
                             originalJSON: nil, backingEventIDs: [], isLocalEcho: true)
        let live = policy.resolve(roomID: room, joined: true, window: .init(candidates: [answer, echo]))
        XCTAssertEqual(live.preview.sendState, .sending)
        XCTAssertEqual(policy.resolve(roomID: room, joined: true, window: .init()).entry, answer.entry)
    }

    func testUnresolvedWindowsAndReplacementPreserveFiveQuietRoomsAndOneLiveRoom() {
        let ids = (1...6).map { "!quiet-\($0):example.test" }
        var policy = RosterPreview()
        for (index, id) in ids.enumerated() {
            let message = message("$answer-\(index)", time: UInt64(index + 10))
            _ = policy.resolve(roomID: id, joined: true, window: .init(candidates: [message]))
        }
        for phase in ["limited", "M_UNKNOWN_POS", "eviction", "failed restart", "same-account renewal"] {
            // The replacement session inherits evidence, independent of any closed
            // timeline watches. A transport gap does not prove the start of history.
            var replacement = policy
            let refreshed = message("$live-\(phase)", "Live room updated", time: 80)
            for (index, id) in ids.enumerated() {
                let candidates = index == 5 ? [refreshed] : []
                let result = replacement.resolve(roomID: id, joined: true, window: .init(candidates: candidates),
                                                 native: .awaitingEvent)
                XCTAssertEqual(result.state, .resolved, phase)
                XCTAssertEqual(result.entry?.timestamp, index == 5 ? 80 : UInt64(index + 10), phase)
                XCTAssertEqual(result.entry?.preview.text, index == 5 ? "Live room updated" : "The answer", phase)
            }
            policy = replacement
        }
    }

    func testPersistedIdentityMakesOnlyMatchingRedactionsAndIgnoreChangesConclusive() {
        let identity = message("$remembered", editJSON: #"{"event_id":"$edit"}"#).entry.identity
        var redacted = RosterPreview()
        redacted.restoreCachedIdentity(identity, for: room)
        redacted.recordRedactions(["$unrelated"], in: room)
        XCTAssertEqual(redacted.resolve(roomID: room, joined: true, window: .init()).state, .unresolved)
        redacted.recordRedactions(["$edit"], in: room)
        XCTAssertEqual(redacted.resolve(roomID: room, joined: true, window: .init()).state, .invalidated)
        XCTAssertTrue(redacted.invalidates(identity, in: room))
        XCTAssertFalse(redacted.invalidates(identity, in: "!another:example.test"))

        var ignored = RosterPreview()
        ignored.updateIgnored([assistant])
        ignored.restoreCachedIdentity(identity, for: room)
        XCTAssertEqual(ignored.resolve(roomID: room, joined: true, window: .init()).state, .invalidated)
        XCTAssertEqual(ignored.resolve(roomID: room, joined: false, window: .init()).state, .invalidated)
        ignored.deactivate()
        XCTAssertEqual(ignored.resolve(roomID: room, joined: true, window: .init()).state, .unresolved)

        var empty = RosterPreview()
        empty.restoreCachedIdentity(identity, for: room)
        XCTAssertEqual(empty.resolve(roomID: room, joined: true, window: .init(reachesStart: true)).state, .unresolved)
        XCTAssertEqual(empty.resolve(roomID: room, joined: true, window: .init()).state, .unresolved)
        empty.removeRoom(room)
        XCTAssertEqual(empty.resolve(roomID: room, joined: true, window: .init(reachesStart: true)).state, .confirmedEmpty)
    }

    func testReconnectKeepsPreviewAcrossEmptyWindowsButRedactionWalksBack() {
        let older = message("$older", "Before", time: 10)
        let latest = message("$latest", "After", time: 20)
        var policy = RosterPreview()
        _ = policy.resolve(roomID: room, joined: true, window: .init(candidates: [older, latest]))
        for window: RosterPreview.Window in [.init(reachesStart: true), .init()] {
            let retained = policy.resolve(roomID: room, joined: true, window: window, native: .awaitingEvent)
            XCTAssertEqual(retained.entry, latest.entry)
        }
        let walkback = policy.resolve(roomID: room, joined: true, window: .init(candidates: [older, latest],
                                             redactedIDs: ["$latest"], reachesStart: true))
        XCTAssertEqual(walkback.entry, older.entry)
        XCTAssertEqual(policy.resolve(roomID: room, joined: true, window: .init(candidates: [latest])).entry,
                       older.entry)
    }

    func testUnidentifiedCachedPreviewCannotSurviveRoomRedaction() {
        var policy = RosterPreview()
        let legacy = RosterPreview.Identity(senderID: nil, backingEventIDs: [])
        policy.restoreCachedIdentity(legacy, for: room)
        policy.recordRedactions(["$redacted"], in: room)
        XCTAssertTrue(policy.invalidates(legacy, in: room))
        XCTAssertEqual(policy.resolve(roomID: room, joined: true, window: .init()).state, .invalidated)
    }

    func testNativeNoneDefersToRustAndTypedCandidatesResolveWithoutAppPagination() {
        var policy = RosterPreview()
        let missing = policy.resolve(roomID: room, joined: true, window: .init(), native: .awaitingEvent)
        XCTAssertEqual(missing.state, .unresolved)
        XCTAssertFalse(missing.needsBackfill)

        for (index, content) in [RowPreview.Content.sticker, .undecryptable, .text("Poll question")].enumerated() {
            let remote = Candidate(preview: .init(content: content, timestamp: UInt64(20 + index)),
                                   originalJSON: nil, backingEventIDs: [])
            let result = policy.resolve(roomID: room, joined: true, window: .init(),
                                        native: .init(candidate: remote, requiresRawValidation: false))
            XCTAssertEqual(result.state, .resolved)
            XCTAssertEqual(result.entry, remote.entry)
            XCTAssertFalse(result.needsBackfill)
        }
        let local = Candidate(preview: .init(content: .sticker, isOwn: true, sendState: .sending, timestamp: 50),
                              originalJSON: nil, backingEventIDs: [], isLocalEcho: true)
        let result = policy.resolve(roomID: room, joined: true, window: .init(),
                                    native: .init(candidate: local, requiresRawValidation: false))
        XCTAssertEqual(result.entry, local.entry)
        XCTAssertEqual(result.stateWithoutLocalEcho, .resolved)
        XCTAssertNotEqual(policy.retainedEntry(for: room), local.entry)
    }

    func testRawSensitiveNativeMessagesUseTimelineVisibilityAndIdentity() {
        let learning = #"{"type":"m.room.message","content":{"msgtype":"m.text","body":"Learned","io.atum.work_answer":{"learning":{"saved":true}}}}"#
        let fallback = #"{"type":"m.room.message","content":{"msgtype":"m.notice","body":"","m.relates_to":{"m.in_reply_to":{"event_id":"$answer"}},"io.atum.presentation":{"version":1,"code":"subscription_fallback","args":{"plan":"chatgpt","reason":"offline","servedBy":"atum-everyday"}}}}"#
        let hidden = [
            message("$learning", "Learned", time: 20, originalJSON: learning),
            message("$fallback", "", time: 20, notice: true, originalJSON: fallback),
            message("$delivery", "Contact support@atumplatform.com", time: 20, notice: true)
        ]
        for item in hidden {
            var policy = RosterPreview()
            let native = Candidate(preview: item.preview, originalJSON: nil, backingEventIDs: [])
            let summary = RosterPreview.NativeSummary(candidate: native, requiresRawValidation: true)
            let unverified = policy.resolve(roomID: room, joined: true, window: .init(),
                                            native: summary)
            XCTAssertEqual(unverified.state, .unresolved)
            XCTAssertTrue(unverified.needsBackfill)
            let answer = message("$answer")
            let result = policy.resolve(roomID: room, joined: true, window: .init(candidates: [answer, item]),
                                        native: summary)
            XCTAssertEqual(result.entry, answer.entry)
            XCTAssertFalse(result.needsBackfill)
        }
        var policy = RosterPreview()
        let visible = Candidate(preview: .init(content: .image, senderID: assistant, timestamp: 20),
                                originalJSON: #"{"type":"m.room.message","content":{"msgtype":"m.image","body":"Photo"}}"#,
                                backingEventIDs: ["$photo"])
        let native = Candidate(preview: .init(content: .image, senderID: assistant,
                                               senderName: "Native profile", timestamp: 20),
                               originalJSON: nil, backingEventIDs: [])
        let result = policy.resolve(roomID: room, joined: true, window: .init(candidates: [visible]),
                                    native: .init(candidate: native, requiresRawValidation: true))
        XCTAssertEqual(result.preview, native.preview)
        XCTAssertEqual(result.entry?.backingEventIDs, visible.entry.backingEventIDs)
        XCTAssertFalse(result.needsBackfill)

        let pending = Candidate(preview: .init(text: "Sending", content: .text("Sending"), isOwn: true,
                                               sendState: .sending, timestamp: 30),
                                originalJSON: nil, backingEventIDs: [], isLocalEcho: true)
        let localSummary = RosterPreview.NativeSummary(candidate: pending, requiresRawValidation: true)
        XCTAssertEqual(policy.resolve(roomID: room, joined: true, window: .init(candidates: [pending]),
                                      native: localSummary).entry, pending.entry)
        XCTAssertEqual(policy.retainedEntry(for: room), result.entry)
    }

    func testSubscriptionsDeduplicateBoundAndPrioritizeTheOpenRoom() {
        let top = ["!first:test", "!first:test", "app:reader", "!second:test", "!third:test"]
        XCTAssertEqual(RosterPreview.subscriptionRoomIDs(top: top, openRoomID: "!open:test", limit: 3),
                       ["!open:test", "!first:test", "!second:test"])
        XCTAssertEqual(RosterPreview.subscriptionRoomIDs(top: top, openRoomID: "!second:test", limit: 2),
                       ["!second:test", "!first:test"])
        XCTAssertEqual(RosterPreview.subscriptionRoomIDs(top: top, openRoomID: "!open:test", limit: 1), ["!open:test"])
        XCTAssertEqual(RosterPreview.subscriptionRoomIDs(top: top, openRoomID: nil, limit: 0), [])
    }

    func testDeactivateClearsRetainedDecryptedTextAndRedactionHistory() {
        var policy = RosterPreview()
        let decrypted = message("$decrypted", "Decrypted in this native session")
        let window = RosterPreview.Window(candidates: [decrypted])
        _ = policy.resolve(roomID: room, joined: true, window: window)
        policy.recordRedactions(["$old"], in: room)
        XCTAssertTrue(policy.resolve(roomID: room, joined: true, window: .init()).isRetained)
        policy.deactivate()
        let nextSession = policy.resolve(roomID: room, joined: true, window: .init())
        XCTAssertNil(nextSession.entry)
        XCTAssertNil(nextSession.preview.text)
        XCTAssertNil(nextSession.preview.timestamp)
        XCTAssertTrue(nextSession.needsBackfill)
        XCTAssertNotNil(policy.resolve(roomID: room, joined: true, window: .init(candidates: [message("$old")])).entry)
    }

    func testFirstRunGreetingSeedIsHiddenInRosterPreviewsAndWalksBackToPreviousMessage() {
        let seedBody = "io.atum.first-run.greeting/1 vi Nguyễn Minh"
        let ownSeed = Candidate(
            preview: .init(text: seedBody, content: .text(seedBody),
                           senderID: "@me:example.test", isOwn: true, timestamp: 20),
            originalJSON: #"{"type":"m.room.message","content":{"msgtype":"m.text","body":"io.atum.first-run.greeting/1 vi Nguyễn Minh"}}"#,
            backingEventIDs: ["$seed"]
        )
        let nativeSeed = RosterPreview.NativeSummary(
            candidate: Candidate(preview: ownSeed.preview, originalJSON: nil, backingEventIDs: []),
            requiresRawValidation: true
        )

        // Seed as the sole event at room start -> confirmed empty preview (never leaks raw seed).
        var emptyPolicy = RosterPreview()
        let empty = emptyPolicy.resolve(roomID: room, joined: true,
                                        window: .init(candidates: [ownSeed], reachesStart: true),
                                        native: nativeSeed)
        XCTAssertNil(empty.entry)
        XCTAssertEqual(empty.preview.content, .none)
        XCTAssertEqual(empty.state, .confirmedEmpty)
        XCTAssertFalse(empty.needsBackfill)
        XCTAssertFalse(empty.latestWasDeliveryNotice)

        // SDK summary is the seed before the timeline loads -> unresolved, never displays raw seed.
        var unverifiedPolicy = RosterPreview()
        let unverified = unverifiedPolicy.resolve(roomID: room, joined: true,
                                                  window: .init(), native: nativeSeed)
        XCTAssertNil(unverified.entry)
        XCTAssertEqual(unverified.preview.content, .none)
        XCTAssertEqual(unverified.state, .unresolved)
        XCTAssertTrue(unverified.needsBackfill)

        // Seed after a real message -> walks back to the real message.
        let previous = message("$real", "How can I help?", time: 10)
        let walkedBack = unverifiedPolicy.resolve(roomID: room, joined: true,
                                                  window: .init(candidates: [previous, ownSeed]),
                                                  native: nativeSeed)
        XCTAssertEqual(walkedBack.entry, previous.entry)
        XCTAssertFalse(walkedBack.needsBackfill)

        // Edited own seed whose originalJSON was the seed stays hidden.
        let editedSeed = Candidate(
            preview: .init(text: "Edited", content: .text("Edited"),
                           senderID: "@me:example.test", isOwn: true, timestamp: 25),
            originalJSON: #"{"type":"m.room.message","content":{"msgtype":"m.text","body":"io.atum.first-run.greeting/1 en"}}"#,
            backingEventIDs: ["$seed", "$edit"]
        )
        var editedPolicy = RosterPreview()
        XCTAssertEqual(
            editedPolicy.resolve(roomID: room, joined: true,
                                 window: .init(candidates: [previous, editedSeed])).entry,
            previous.entry
        )

        // Startup restore rejects a non-displayable greeting seed.
        var startupPolicy = RosterPreview()
        startupPolicy.restoreStartupEntry(ownSeed.entry, for: room)
        XCTAssertNil(startupPolicy.retainedEntry(for: room))

        // Another person's text matching the pattern is NOT stripped.
        let peerSeed = Candidate(
            preview: .init(text: seedBody, content: .text(seedBody),
                           senderID: "@other:example.test", isOwn: false, timestamp: 30),
            originalJSON: nil, backingEventIDs: ["$peer"]
        )
        var peerPolicy = RosterPreview()
        XCTAssertEqual(
            peerPolicy.resolve(roomID: room, joined: true,
                               window: .init(candidates: [previous, peerSeed])).entry,
            peerSeed.entry
        )
    }
}

final class RosterPreviewBackfillTests: XCTestCase {
    func testDebounceIs150MillisecondsAndAtMostTwoRoomsRun() throws {
        var backfill = RosterPreviewBackfill()
        for room in ["a", "b", "c"] { backfill.update(roomID: room, needsBackfill: true, now: 100) }
        backfill.update(roomID: "a", needsBackfill: true, now: 200)
        XCTAssertEqual(backfill.nextDeadline, 250)
        XCTAssertNil(backfill.start(now: 249))
        let first = try XCTUnwrap(backfill.start(now: 250))
        let second = try XCTUnwrap(backfill.start(now: 250))
        XCTAssertEqual(Set([first.roomID, second.roomID]), ["a", "b"])
        XCTAssertNil(backfill.start(now: 1000))
        backfill.finish(first)
        XCTAssertEqual(backfill.start(now: 1000)?.roomID, "c")
    }

    func testThreePagesPerTimelineAndNoRetryUntilReset() throws {
        var backfill = RosterPreviewBackfill()
        backfill.update(roomID: "a", needsBackfill: true, now: 0)
        let attempt = try XCTUnwrap(backfill.start(now: 150))
        for _ in 0..<3 { XCTAssertTrue(backfill.beginPage(attempt)) }
        XCTAssertFalse(backfill.beginPage(attempt))
        backfill.finish(attempt)
        backfill.update(roomID: "a", needsBackfill: true, now: 160)
        XCTAssertNil(backfill.start(now: 1000))
        backfill.reset(roomID: "a")
        backfill.update(roomID: "a", needsBackfill: true, now: 1000)
        let next = try XCTUnwrap(backfill.start(now: 1150))
        XCTAssertNotEqual(next, attempt)
        XCTAssertTrue(backfill.beginPage(next))
    }

    func testSyncRecoveryRetriesFailedPageAndPreservesTheCompletedPageCap() throws {
        var backfill = RosterPreviewBackfill()
        for id in ["a", "b"] { backfill.update(roomID: id, needsBackfill: true, now: 0) }
        let failed = try XCTUnwrap(backfill.start(now: 150))
        let exhausted = try XCTUnwrap(backfill.start(now: 150))
        XCTAssertEqual(failed.roomID, "a")
        XCTAssertEqual(exhausted.roomID, "b")
        for _ in 0..<3 { XCTAssertTrue(backfill.beginPage(exhausted)) }
        backfill.finish(exhausted)

        XCTAssertTrue(backfill.beginPage(failed)) // completed
        XCTAssertTrue(backfill.beginPage(failed)) // threw
        backfill.fail(failed)
        backfill.update(roomID: "a", needsBackfill: true, now: 160)
        XCTAssertNil(backfill.start(now: 1000))
        backfill.retryFailed(now: 1000)
        XCTAssertNil(backfill.start(now: 1149))
        let retry = try XCTUnwrap(backfill.start(now: 1150))
        XCTAssertEqual(retry.roomID, "a")
        XCTAssertNotEqual(retry, failed)
        XCTAssertTrue(backfill.beginPage(retry))
        XCTAssertTrue(backfill.beginPage(retry))
        XCTAssertFalse(backfill.beginPage(retry))
        backfill.finish(retry)
        backfill.retryFailed(now: 1200)
        XCTAssertNil(backfill.start(now: 2000))
    }

    func testTimelineResetFencesResultsAndHoldsTheRoomSlotUntilCancellationFinishes() throws {
        var backfill = RosterPreviewBackfill()
        backfill.update(roomID: "a", needsBackfill: true, now: 0)
        let old = try XCTUnwrap(backfill.start(now: 150))
        XCTAssertTrue(backfill.beginPage(old))
        backfill.reset(roomID: "a")
        backfill.update(roomID: "a", needsBackfill: true, now: 151)
        XCTAssertFalse(backfill.isCurrent(old))
        XCTAssertFalse(backfill.beginPage(old))
        XCTAssertNil(backfill.start(now: 301))
        backfill.fail(old)
        XCTAssertNotNil(backfill.start(now: 301))
    }

    func testEmptyAtCreateSkipsAndStartOrFirstPreviewStopsAnInFlightAttempt() throws {
        let item = RowPreview.LatestEvent.Candidate(preview: .init(content: .text("Found it")),
                                                    originalJSON: nil, backingEventIDs: ["$found"])
        for finishedWindow in [RosterPreview.Window(reachesStart: true), .init(candidates: [item])] {
            var policy = RosterPreview()
            var backfill = RosterPreviewBackfill()
            let resolved = policy.resolve(roomID: "create", joined: true, window: .init(reachesStart: true))
            backfill.update(roomID: "create", needsBackfill: resolved.needsBackfill, now: 0)
            XCTAssertNil(backfill.start(now: 150))
            let truncated = policy.resolve(roomID: "a", joined: true, window: .init())
            backfill.update(roomID: "a", needsBackfill: truncated.needsBackfill, now: 0)
            let attempt = try XCTUnwrap(backfill.start(now: 150))
            XCTAssertTrue(backfill.beginPage(attempt))
            let page = policy.resolve(roomID: "a", joined: true, window: finishedWindow)
            backfill.update(roomID: "a", needsBackfill: page.needsBackfill, now: 160)
            XCTAssertFalse(backfill.beginPage(attempt))
            backfill.finish(attempt)
            XCTAssertNil(backfill.start(now: 1000))
        }
    }

    func testMembershipLossAndSessionEndCancelQueuedAndInFlightWork() throws {
        var backfill = RosterPreviewBackfill()
        backfill.update(roomID: "left", needsBackfill: true, now: 0)
        backfill.reset(roomID: "left")
        XCTAssertNil(backfill.start(now: 150))
        backfill.update(roomID: "running", needsBackfill: true, now: 150)
        let old = try XCTUnwrap(backfill.start(now: 300))
        backfill.update(roomID: "queued", needsBackfill: true, now: 300)
        backfill.deactivate()
        XCTAssertFalse(backfill.isCurrent(old))
        XCTAssertFalse(backfill.beginPage(old))
        XCTAssertNil(backfill.start(now: 1000))
        backfill.finish(old)
        backfill.update(roomID: "running", needsBackfill: true, now: 1000)
        let current = try XCTUnwrap(backfill.start(now: 1150))
        XCTAssertNotEqual(current, old)
        XCTAssertTrue(backfill.beginPage(current))
    }

    func testOwnEmoteMatchingSeedSyntaxRemainsDisplayableWhileTextSeedIsHidden() {
        let seedBody = "io.atum.first-run.greeting/1 en Minh"
        let emote = RowPreview.LatestEvent(text: seedBody, content: .text(seedBody),
                                           senderID: "@owner:example.test", isOwn: true,
                                           isNotice: false, isTextMessage: false, timestamp: 10)
        let textSeed = RowPreview.LatestEvent(text: seedBody, content: .text(seedBody),
                                              senderID: "@owner:example.test", isOwn: true,
                                              isNotice: false, isTextMessage: true, timestamp: 11)
        let emoteCandidate = RowPreview.LatestEvent.Candidate(preview: emote, originalJSON: nil,
                                                              backingEventIDs: ["$emote"])
        let textCandidate = RowPreview.LatestEvent.Candidate(preview: textSeed, originalJSON: nil,
                                                             backingEventIDs: ["$seed"])
        var policy = RosterPreview()
        let result = policy.resolve(roomID: "!room:example.test", joined: true,
                                    window: .init(candidates: [emoteCandidate, textCandidate]))
        XCTAssertEqual(result.entry, emoteCandidate.entry)
        XCTAssertEqual(result.preview.content, .text(seedBody))
    }

    // MARK: - Lean-Down Slice 2: Bounded Startup Fan-Out, Watch Cap & Fast Path

    func testStartupFallbackCapsToTopFifteenVisibleRoomsInPriorityOrder() async {
        XCTAssertEqual(RosterPreview.startupReadConcurrency, 4)
        XCTAssertEqual(RosterPreview.startupTimelineFallbackLimit, 15)

        // 60 rooms all lacking a valid native summary: only the top 15 visible rooms
        // may open a cold-start fallback Timeline, ordered by openRoomID -> cached order
        // -> favourite -> latestTimestamp desc -> roomID.
        let allNeedingFallback = (1...60).map { i in
            RosterPreview.StartupFallbackCandidate(
                roomID: String(format: "!r%02d:example.test", i),
                needsTimelineFallback: true,
                isFavourite: i == 50,
                latestTimestamp: UInt64(i * 10)
            )
        }
        let prioritized = ["!r03:example.test", "app:shortcut", "!r01:example.test"]
        let selected = RosterPreview.startupFallbackRoomIDs(
            candidates: allNeedingFallback,
            prioritizedRoomIDs: prioritized,
            openRoomID: "!r42:example.test"
        )
        XCTAssertEqual(selected.count, 15)
        XCTAssertEqual(Array(selected.prefix(4)), [
            "!r42:example.test", // openRoomID first
            "!r03:example.test", // prioritized cached order
            "!r01:example.test",
            "!r50:example.test", // favourite next
        ])
        XCTAssertEqual(selected[4], "!r60:example.test") // highest recency remaining

        // When 12 of the top 15 visible rooms resolve natively and only 3 need fallback,
        // rooms #16..#60 below the fold must NEVER open fallback timelines.
        let topNeedingFallback: Set<Int> = [60, 55, 50]
        let mixed = (1...60).map { i in
            RosterPreview.StartupFallbackCandidate(
                roomID: String(format: "!r%02d:example.test", i),
                needsTimelineFallback: i <= 45 || topNeedingFallback.contains(i),
                isFavourite: false,
                latestTimestamp: UInt64(i * 10)
            )
        }
        let filtered = RosterPreview.startupFallbackRoomIDs(candidates: mixed)
        XCTAssertEqual(filtered, ["!r60:example.test", "!r55:example.test", "!r50:example.test"])

        // BoundedConcurrency respects startupReadConcurrency == 4 and preserves order.
        actor Tracker {
            var active = 0
            var peak = 0
            func enter() { active += 1; if active > peak { peak = active } }
            func exit() { active -= 1 }
            func maxPeak() -> Int { peak }
        }
        let tracker = Tracker()
        let inputs = Array(0..<30)
        let outputs = await BoundedConcurrency.map(inputs, limit: RosterPreview.startupReadConcurrency) { value in
            await tracker.enter()
            try? await Task.sleep(for: .milliseconds(2))
            await tracker.exit()
            return value * 2
        }
        XCTAssertEqual(outputs, inputs.map { $0 * 2 })
        let peak = await tracker.maxPeak()
        XCTAssertLessThanOrEqual(peak, RosterPreview.startupReadConcurrency)
        XCTAssertGreaterThanOrEqual(peak, 2)
    }

    func testPreviewWatchRoomIDsCapsToTopTwentyPlusOpenRoomAndPrioritizesPush() {
        let ordered = (1...45).map { String(format: "!r%02d:example.test", $0) }
        // No open room: exact top 20.
        let top20 = RosterPreview.previewWatchRoomIDs(ordered: ordered, openRoomID: nil)
        XCTAssertEqual(top20.count, RosterPreview.subscriptionLimit)
        XCTAssertEqual(top20, Array(ordered.prefix(20)))

        // Open room already inside top 20: deduplicated, count stays 20.
        let openInside = RosterPreview.previewWatchRoomIDs(ordered: ordered, openRoomID: "!r05:example.test")
        XCTAssertEqual(openInside.count, 20)
        XCTAssertTrue(openInside.contains("!r05:example.test"))

        // Open room outside top 20: top 20 + openRoomID (count 21).
        let openOutside = RosterPreview.previewWatchRoomIDs(ordered: ordered, openRoomID: "!r35:example.test")
        XCTAssertEqual(openOutside.count, 21)
        XCTAssertEqual(Array(openOutside.prefix(20)), Array(ordered.prefix(20)))
        XCTAssertEqual(openOutside.last, "!r35:example.test")

        // Push-tapped room outside top 20 enters the active watch set immediately within the cap.
        let pushed = RosterPreview.previewWatchRoomIDs(
            ordered: ordered, openRoomID: nil, pushedRoomIDs: ["!r40:example.test"]
        )
        XCTAssertEqual(pushed.count, 20)
        XCTAssertEqual(pushed.first, "!r40:example.test")
        XCTAssertFalse(pushed.contains("!r20:example.test"))

        // Non-Matrix IDs and duplicates are ignored; limit == 0 keeps only openRoomID.
        XCTAssertEqual(
            RosterPreview.previewWatchRoomIDs(
                ordered: ["app:reader", "!a:example.test", "!a:example.test"],
                openRoomID: "!open:example.test", limit: 0
            ),
            ["!open:example.test"]
        )
        XCTAssertEqual(RosterPreview.previewWatchRoomIDs(ordered: ordered, openRoomID: nil, limit: 0), [])
    }

    func testWatchEvictionPreservesQuietRoomPreviewAndResetsBackfillSlot() throws {
        var policy = RosterPreview()
        var backfill = RosterPreviewBackfill()
        let quietRoom = "!quiet:example.test"
        let verified = RowPreview.LatestEvent.Candidate(
            preview: .init(text: "Saved answer", content: .text("Saved answer"),
                           senderID: "@assistant:example.test", timestamp: 500),
            originalJSON: nil, backingEventIDs: ["$saved"]
        )
        _ = policy.resolve(roomID: quietRoom, joined: true, window: .init(candidates: [verified]))

        // After watch eviction, the room has no live Timeline window; quiet room must NOT go blank.
        let offscreen = policy.resolve(roomID: quietRoom, joined: true, window: .init(), native: .awaitingEvent)
        XCTAssertEqual(offscreen.state, .resolved)
        XCTAssertEqual(offscreen.entry, verified.entry)
        XCTAssertTrue(offscreen.isRetained)
        XCTAssertFalse(offscreen.needsBackfill)

        // Eviction resets backfill pending/page state cleanly so re-entering top-20 can backfill fresh.
        let evictedRoom = "!evicted:example.test"
        backfill.update(roomID: evictedRoom, needsBackfill: true, now: 0)
        let attempt = try XCTUnwrap(backfill.start(now: 150))
        XCTAssertTrue(backfill.beginPage(attempt))
        backfill.reset(roomID: evictedRoom)
        XCTAssertFalse(backfill.isCurrent(attempt))
        XCTAssertFalse(backfill.beginPage(attempt))
        backfill.finish(attempt)
        backfill.update(roomID: evictedRoom, needsBackfill: true, now: 200)
        XCTAssertNil(backfill.start(now: 349))
        let reentered = try XCTUnwrap(backfill.start(now: 350))
        XCTAssertTrue(backfill.beginPage(reentered))
    }

    func testOrdinaryCleanMsgLikeEventsResolveDirectlyWithoutFallbackTimeline() {
        let sender = "@alice:example.test"
        let room = "!clean:example.test"
        let contents: [RowPreview.Content] = [
            .text("Good morning!"),
            .image,
            .video,
            .audio,
            .file(name: "report.pdf"),
            .sticker,
            .undecryptable,
        ]
        for (index, content) in contents.enumerated() {
            let preview = RowPreview.LatestEvent(
                text: content == .text("Good morning!") ? "Good morning!" : nil,
                content: content,
                senderID: sender,
                senderName: "Alice",
                isOwn: false,
                isNotice: false,
                isTextMessage: content == .text("Good morning!"),
                sendState: .sent,
                timestamp: UInt64(1_000 + index)
            )
            XCTAssertFalse(
                RosterPreview.requiresRawValidation(preview: preview, isEdited: false, isCustomMessageType: false),
                "Clean \(content) should use native fast path"
            )
            var policy = RosterPreview()
            let native = RosterPreview.NativeSummary(
                candidate: .init(preview: preview, originalJSON: nil, backingEventIDs: []),
                requiresRawValidation: false
            )
            // Empty window proves zero fallback Timeline open was needed.
            let resolved = policy.resolve(roomID: room, joined: true, window: .init(), native: native)
            XCTAssertEqual(resolved.state, .resolved)
            XCTAssertEqual(resolved.preview, preview)
            XCTAssertFalse(resolved.needsBackfill)

            // When a live watched timeline later arrives at the same timestamp, it upgrades backingEventIDs.
            let timelineCandidate = RowPreview.LatestEvent.Candidate(
                preview: preview, originalJSON: nil, backingEventIDs: ["$evt-\(index)"]
            )
            let upgraded = policy.resolve(
                roomID: room, joined: true,
                window: .init(candidates: [timelineCandidate]),
                native: native
            )
            XCTAssertEqual(upgraded.entry?.backingEventIDs, ["$evt-\(index)"])
        }
    }

    func testSidecarsNoticesEditsRedactionsAndProtocolEventsStillRequireRawValidation() {
        let sender = "@assistant:example.test"
        let notice = RowPreview.LatestEvent(
            text: "Voice transcript: hi", content: .text("Voice transcript: hi"),
            senderID: sender, isNotice: true, isTextMessage: false, timestamp: 100
        )
        let emptyFallback = RowPreview.LatestEvent(
            text: "", content: .text(""), senderID: sender, isNotice: true, isTextMessage: false, timestamp: 101
        )
        let deliveryNotice = RowPreview.LatestEvent(
            text: "Uncertain\nContact support@atumplatform.com",
            content: .text("Uncertain\nContact support@atumplatform.com"),
            senderID: sender, isNotice: true, isTextMessage: false, timestamp: 102
        )
        let redacted = RowPreview.LatestEvent(content: .redacted, senderID: sender, timestamp: 103)
        let invisibleReceipt = RowPreview.LatestEvent(
            text: "\u{2063}", content: .text("\u{2063}"), senderID: sender, isTextMessage: true, timestamp: 104
        )
        let greetingSeed = RowPreview.LatestEvent(
            text: "io.atum.first-run.greeting/1 en Minh",
            content: .text("io.atum.first-run.greeting/1 en Minh"),
            senderID: "@owner:example.test", isOwn: true, isTextMessage: true, timestamp: 105
        )
        let plainText = RowPreview.LatestEvent(
            text: "Edited body", content: .text("Edited body"), senderID: sender, isTextMessage: true, timestamp: 106
        )
        let missingSender = RowPreview.LatestEvent(
            text: "Hello", content: .text("Hello"), senderID: nil, isTextMessage: true, timestamp: 107
        )
        let missingTimestamp = RowPreview.LatestEvent(
            text: "Hello", content: .text("Hello"), senderID: sender, isTextMessage: true, timestamp: nil
        )

        XCTAssertTrue(RosterPreview.requiresRawValidation(preview: notice))
        XCTAssertTrue(RosterPreview.requiresRawValidation(preview: emptyFallback))
        XCTAssertTrue(RosterPreview.requiresRawValidation(preview: deliveryNotice))
        XCTAssertTrue(RosterPreview.requiresRawValidation(preview: redacted))
        XCTAssertTrue(RosterPreview.requiresRawValidation(preview: invisibleReceipt))
        XCTAssertTrue(RosterPreview.requiresRawValidation(preview: greetingSeed))
        XCTAssertTrue(RosterPreview.requiresRawValidation(preview: plainText, isEdited: true))
        XCTAssertTrue(RosterPreview.requiresRawValidation(preview: plainText, isCustomMessageType: true))
        XCTAssertTrue(RosterPreview.requiresRawValidation(preview: missingSender))
        XCTAssertTrue(RosterPreview.requiresRawValidation(preview: missingTimestamp))
    }

    func testTimelineVetoSuppressesHiddenTextEvenWhenNativeUsedFastPathAndRespectsRedactions() {
        let room = "!proto:example.test"
        let prior = RowPreview.LatestEvent.Candidate(
            preview: .init(text: "Real answer", content: .text("Real answer"),
                           senderID: "@assistant:example.test", timestamp: 10),
            originalJSON: nil, backingEventIDs: ["$real"]
        )
        let hiddenLearningJSON = #"{"type":"m.room.message","content":{"msgtype":"m.text","body":"Learned it","io.atum.work_answer":{"learning":{"saved":true}}}}"#
        let hiddenLearningPreview = RowPreview.LatestEvent(
            text: "Learned it", content: .text("Learned it"),
            senderID: "@assistant:example.test", isTextMessage: true, timestamp: 20
        )
        let hiddenCandidate = RowPreview.LatestEvent.Candidate(
            preview: hiddenLearningPreview, originalJSON: hiddenLearningJSON, backingEventIDs: ["$learn"]
        )
        let fastNative = RosterPreview.NativeSummary(
            candidate: .init(preview: hiddenLearningPreview, originalJSON: nil, backingEventIDs: []),
            requiresRawValidation: false
        )

        // Loaded timeline vetoes hidden text even if native used fast path, walking back to prior answer.
        var policy = RosterPreview()
        let walkedBack = policy.resolve(
            roomID: room, joined: true,
            window: .init(candidates: [prior, hiddenCandidate]),
            native: fastNative
        )
        XCTAssertEqual(walkedBack.entry, prior.entry)

        // If hidden text was temporarily retained before timeline loaded and is the sole event at room start,
        // the loaded timeline evicts it cleanly to confirmedEmpty.
        var solePolicy = RosterPreview()
        _ = solePolicy.resolve(roomID: room, joined: true, window: .init(), native: fastNative)
        let cleared = solePolicy.resolve(
            roomID: room, joined: true,
            window: .init(candidates: [hiddenCandidate], reachesStart: true),
            native: fastNative
        )
        XCTAssertNil(cleared.entry)
        XCTAssertEqual(cleared.state, .confirmedEmpty)

        // Once a redaction is observed in the room, an un-ID'd fast-path native summary is never trusted blindly.
        var redactedPolicy = RosterPreview()
        redactedPolicy.recordRedactions(["$redacted"], in: room)
        let cleanPreview = RowPreview.LatestEvent(
            text: "Might be redacted", content: .text("Might be redacted"),
            senderID: "@alice:example.test", isTextMessage: true, timestamp: 30
        )
        let unverified = redactedPolicy.resolve(
            roomID: room, joined: true, window: .init(),
            native: .init(candidate: .init(preview: cleanPreview, originalJSON: nil, backingEventIDs: []),
                          requiresRawValidation: false)
        )
        XCTAssertNil(unverified.entry)
        XCTAssertEqual(unverified.state, .unresolved)
        XCTAssertTrue(unverified.needsBackfill)
    }
}
