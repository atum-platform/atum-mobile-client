import XCTest
@testable import AtumChat

/// Audit F4 §2.3 and plan §4.4 "Phone bridge": the nine-check gate, the
/// own-send log and the replay guard.
final class AppleDeviceGateTests: XCTestCase {
    private let assistant = "@assistant:atum.chat"
    private let room = "!dm:atum.chat"
    private let owner = "$owner-turn"
    private let nonce = "7f3a9c"
    private let sentAt = Date(timeIntervalSince1970: 1_796_000_000)

    private var trusted: AppleDeviceTransportFacts {
        AppleDeviceTransportFacts(isEncrypted: true, attestedSenderID: assistant, senderDeviceID: "ASSISTDEV")
    }

    private func context(now: TimeInterval = 30, active: Bool = true, current: Bool = true,
                         provenRoom: String?? = .none,
                         sources: [AppleSource: AppleSourceUIState] = [.calendar: .on, .reminders: .on, .contacts: .limited],
                         aiConsent: Bool = true)
        -> AppleDeviceContextFacts {
        AppleDeviceContextFacts(ownAssistantIDs: [assistant, "@other-own:atum.chat"],
                                provenRoomAssistantID: provenRoom ?? assistant, now: sentAt.addingTimeInterval(now),
                                sceneIsActive: active, sessionIsCurrent: current, sources: sources,
                                aiConsentGranted: aiConsent)
    }

    private func gate() -> AppleDeviceGate {
        var gate = AppleDeviceGate()
        gate.ownSends.record(ownerEventID: owner, roomID: room, assistantID: assistant, nonce: nonce, sentAt: sentAt)
        return gate
    }

    private func request(id: String = "rq-1", args: AppleDeviceArgs = .calendarEvents(
        start: Date(timeIntervalSince1970: 1_796_000_000), end: Date(timeIntervalSince1970: 1_796_086_400), limit: 10),
                         room: String? = nil, ownerEvent: String? = nil, nonce: String? = nil,
                         expiresIn: TimeInterval = 120) -> String {
        AppleDeviceRequest(id: id, effectID: args.operation.isWrite ? "fx-\(id)" : nil, args: args,
                           roomID: room ?? self.room, ownerEventID: ownerEvent ?? owner, nonce: nonce ?? self.nonce,
                           expiresAtMillis: Int64((sentAt.timeIntervalSince1970 + expiresIn) * 1_000)).contentJSON
    }

    private func verdict(_ content: String, transport: AppleDeviceTransportFacts? = nil,
                         context: AppleDeviceContextFacts? = nil) -> AppleDeviceGateVerdict {
        var gate = gate()
        return gate.evaluate(content: content, transport: transport ?? trusted, context: context ?? self.context())
    }

    private func status(_ verdict: AppleDeviceGateVerdict) -> AppleDeviceStatus? {
        if case let .respond(_, status) = verdict { return status }
        return nil
    }

    // MARK: Happy path

    func testAllNineChecksPassedExecutesAndAddressesOnlyTheAttestedDevice() throws {
        guard case let .execute(admission) = verdict(request()) else { return XCTFail("expected execute") }
        XCTAssertEqual(admission.replyUserID, assistant)
        XCTAssertEqual(admission.replyDeviceID, "ASSISTDEV")
        XCTAssertEqual(admission.request.operation, .calendarEvents)
    }

    func testStatusNeedsNoSourceSwitch() {
        guard case .execute = verdict(request(args: .status), context: context(sources: [:])) else {
            return XCTFail("status reads only state")
        }
    }

    // MARK: 1–3 transport and identity

    func testCleartextIsDropped() {
        let cleartext = AppleDeviceTransportFacts(isEncrypted: false, attestedSenderID: assistant, senderDeviceID: "D")
        XCTAssertEqual(verdict(request(), transport: cleartext), .drop(.cleartext))
    }

    func testANonAssistantSenderIsDropped() {
        for sender in ["@stranger:atum.chat", "", nil] as [String?] {
            let facts = AppleDeviceTransportFacts(isEncrypted: true, attestedSenderID: sender, senderDeviceID: "D")
            XCTAssertEqual(verdict(request(), transport: facts), .drop(.senderNotOwnAssistant))
        }
    }

    func testAMissingDeviceOrARedShieldIsDropped() {
        for device in ["", nil] as [String?] {
            let facts = AppleDeviceTransportFacts(isEncrypted: true, attestedSenderID: assistant, senderDeviceID: device)
            XCTAssertEqual(verdict(request(), transport: facts), .drop(.deviceNotTrusted))
        }
        for flag in [AppleShieldRedFlag.unknownDevice, .mismatchedSender] {
            let facts = AppleDeviceTransportFacts(isEncrypted: true, attestedSenderID: assistant,
                                                  senderDeviceID: "D", shieldRedFlag: flag)
            XCTAssertEqual(verdict(request(), transport: facts), .drop(.deviceNotTrusted))
        }
    }

    // MARK: 9 closed parse

    func testMalformedOrUnknownOperationIsDropped() {
        XCTAssertEqual(verdict("{}"), .drop(.malformed))
        let unknown = request().replacingOccurrences(of: "calendar.events", with: "calendar.update")
        XCTAssertEqual(verdict(unknown), .drop(.malformed))
    }

    func testScreenRunsOnlyStatelessChecks() {
        XCTAssertEqual(try AppleDeviceGate.screen(content: request(), transport: trusted,
                                                  ownAssistantIDs: [assistant]).get().id, "rq-1")
        XCTAssertEqual(AppleDeviceGate.screen(content: request(), transport: trusted, ownAssistantIDs: []),
                       .failure(.senderNotOwnAssistant))
    }

    // MARK: 4 room proof

    func testAWrongOrUnprovenRoomIsDropped() {
        XCTAssertEqual(verdict(request(), context: context(provenRoom: .some(nil))), .drop(.roomNotProven))
        XCTAssertEqual(verdict(request(), context: context(provenRoom: .some("@other-own:atum.chat"))),
                       .drop(.roomNotProven), "a group or another assistant's room")
        XCTAssertEqual(verdict(request(room: "!other:atum.chat")), .drop(.notOwnSend),
                       "the owner event was sent in a different room")
    }

    // MARK: 5 own send and nonce

    func testAnEventThisPhoneDidNotSendIsDropped() {
        XCTAssertEqual(verdict(request(ownerEvent: "$sent-by-phone-b")), .drop(.notOwnSend))
    }

    func testAnOwnSendToAnotherAssistantIsDropped() {
        var gate = AppleDeviceGate()
        gate.ownSends.record(ownerEventID: owner, roomID: room, assistantID: "@other-own:atum.chat", nonce: nonce,
                             sentAt: sentAt)
        XCTAssertEqual(gate.evaluate(content: request(), transport: trusted, context: context()), .drop(.notOwnSend))
    }

    func testAWrongOrMissingNonceIsDropped() {
        XCTAssertEqual(verdict(request(nonce: "7f3a9d")), .drop(.nonceMismatch))
        XCTAssertEqual(verdict(request(nonce: "7f3a9c0")), .drop(.nonceMismatch))
        XCTAssertEqual(verdict(request().replacingOccurrences(of: "\"nonce\":\"7f3a9c\",", with: "")), .drop(.malformed))
    }

    func testConstantTimeEqualityNeverMatchesEmpty() {
        XCTAssertTrue(AppleDeviceGate.constantTimeEqual("abc", "abc"))
        XCTAssertFalse(AppleDeviceGate.constantTimeEqual("", ""))
        XCTAssertFalse(AppleDeviceGate.constantTimeEqual("abc", "abd"))
        XCTAssertFalse(AppleDeviceGate.constantTimeEqual("abc", "ab"))
    }

    // MARK: 6 expiry and clock

    func testTheOwnerEventExpiresAfterTenMinutes() {
        XCTAssertEqual(verdict(request(expiresIn: 3_600), context: context(now: 599)).isExecute, true)
        XCTAssertEqual(verdict(request(expiresIn: 3_600), context: context(now: 600)), .drop(.notOwnSend))
        XCTAssertEqual(verdict(request(expiresIn: 3_600), context: context(now: 660)), .drop(.notOwnSend),
                       "an 11-minute-old turn")
    }

    func testAnExpiredRequestIsDroppedOnThePhonesClock() {
        XCTAssertEqual(verdict(request(expiresIn: 60), context: context(now: 60)), .drop(.expired))
        XCTAssertEqual(verdict(request(expiresIn: 60), context: context(now: 59)).isExecute, true)
    }

    func testAnOwnSendStampedInTheFutureDoesNotAnswer() {
        XCTAssertEqual(verdict(request(), context: context(now: -1)), .drop(.notOwnSend),
                       "the clock moved back past the send")
    }

    // MARK: 7 replay and cap

    func testAReplayedRequestIDIsDropped() {
        var gate = gate()
        XCTAssertTrue(gate.evaluate(content: request(), transport: trusted, context: context()).isExecute)
        XCTAssertEqual(gate.evaluate(content: request(), transport: trusted, context: context()), .drop(.replay))
    }

    func testTheTwentyFirstRequestForOneMessageGetsLimitReached() {
        var gate = gate()
        for index in 1...20 {
            XCTAssertTrue(gate.evaluate(content: request(id: "rq-\(index)"), transport: trusted,
                                        context: context()).isExecute, "request \(index)")
        }
        XCTAssertEqual(status(gate.evaluate(content: request(id: "rq-21"), transport: trusted, context: context())),
                       .limitReached)
        XCTAssertEqual(status(gate.evaluate(content: request(id: "rq-21"), transport: trusted, context: context())),
                       .limitReached, "a refused ID is not remembered, so a repeat is refused the same way")
        XCTAssertFalse(gate.replay.hasSeen(requestID: "rq-21", now: context().now))
        XCTAssertEqual(gate.replay.servedCount(ownerEventID: owner), 20)
    }

    // MARK: Sol R1 P1 #3: the replay guard never forgets a live admitted ID

    func testOverLimitRequestsNeitherTakeASlotNorEvictAdmittedIDs() {
        var gate = gate()
        for index in 1...20 {
            XCTAssertTrue(gate.evaluate(content: request(id: "rq-\(index)"), transport: trusted, context: context()).isExecute)
        }
        for index in 21...(20 + RequestReplayGuard.seenCapacity + 50) {
            XCTAssertEqual(status(gate.evaluate(content: request(id: "rq-\(index)"), transport: trusted,
                                                context: context())), .limitReached)
        }
        XCTAssertEqual(gate.replay.seen.count, 20, "only admitted IDs are remembered")
        for index in 1...20 {
            XCTAssertEqual(gate.evaluate(content: request(id: "rq-\(index)"), transport: trusted, context: context(now: 100)),
                           .drop(.replay), "admitted rq-\(index) is still refused as a replay")
        }
    }

    func testAFullReplayGuardOfLiveTurnsRefusesNewAdmissionsInsteadOfEvicting() {
        var guardrail = RequestReplayGuard()
        let turnEnd = sentAt.addingTimeInterval(OwnSendLog.window)
        for index in 0..<RequestReplayGuard.seenCapacity {
            XCTAssertEqual(guardrail.admit(requestID: "live-\(index)", ownerEventID: "$turn\(index / 20)",
                                           turnExpiresAt: turnEnd, now: sentAt), .admitted)
        }
        XCTAssertEqual(guardrail.admit(requestID: "new", ownerEventID: "$fresh", turnExpiresAt: turnEnd,
                                       now: sentAt.addingTimeInterval(599)), .unavailable)
        XCTAssertEqual(guardrail.seen.count, RequestReplayGuard.seenCapacity)
        XCTAssertEqual(guardrail.servedCount(ownerEventID: "$fresh"), 0, "a refused admission is not counted")
        for index in 0..<RequestReplayGuard.seenCapacity {
            XCTAssertEqual(guardrail.admit(requestID: "live-\(index)", ownerEventID: "$turn\(index / 20)",
                                           turnExpiresAt: turnEnd, now: sentAt.addingTimeInterval(599)), .replay)
        }

        // Through the gate: a full guard answers `unavailable`, never runs.
        var gate = gate()
        gate.replay = guardrail
        XCTAssertEqual(status(gate.evaluate(content: request(), transport: trusted, context: context())), .unavailable)
        XCTAssertFalse(gate.replay.hasSeen(requestID: "rq-1", now: context().now))
    }

    func testExpiredReplayEntriesAreReclaimedOnceTheirTurnEnds() {
        var guardrail = RequestReplayGuard()
        let early = sentAt.addingTimeInterval(OwnSendLog.window)
        let late = sentAt.addingTimeInterval(OwnSendLog.window + 120)
        for index in 0..<(RequestReplayGuard.seenCapacity / 2) {
            _ = guardrail.admit(requestID: "early-\(index)", ownerEventID: "$early\(index / 20)", turnExpiresAt: early,
                                now: sentAt)
            _ = guardrail.admit(requestID: "late-\(index)", ownerEventID: "$late\(index / 20)", turnExpiresAt: late,
                                now: sentAt)
        }
        XCTAssertEqual(guardrail.admit(requestID: "new", ownerEventID: "$new", turnExpiresAt: late,
                                       now: early.addingTimeInterval(-1)), .unavailable, "one second before the end")
        XCTAssertEqual(guardrail.admit(requestID: "new", ownerEventID: "$new", turnExpiresAt: late, now: early), .admitted,
                       "at turnExpiresAt the early turn's entries are reclaimed")
        XCTAssertEqual(guardrail.seen.count, RequestReplayGuard.seenCapacity / 2 + 1)
        XCTAssertEqual(guardrail.servedCount(ownerEventID: "$early0"), 0)
        XCTAssertEqual(guardrail.servedCount(ownerEventID: "$late0"), 20)
        XCTAssertTrue(guardrail.hasSeen(requestID: "late-0", now: early))
        XCTAssertEqual(guardrail.admit(requestID: "late-0", ownerEventID: "$late0", turnExpiresAt: late, now: early),
                       .replay, "the live turn's IDs survive")
    }

    func testRejectedRequestsBeforeAdmissionDoNotConsumeTheID() {
        var gate = gate()
        XCTAssertEqual(gate.evaluate(content: request(nonce: "bad"), transport: trusted, context: context()),
                       .drop(.nonceMismatch))
        XCTAssertTrue(gate.evaluate(content: request(), transport: trusted, context: context()).isExecute)
    }

    // MARK: 8 foreground, switch, grant

    func testBackgroundOrAStaleSessionAnswersPhoneNotOpen() {
        XCTAssertEqual(status(verdict(request(), context: context(active: false))), .phoneNotOpen)
        XCTAssertEqual(status(verdict(request(), context: context(current: false))), .phoneNotOpen)
    }

    func testASwitchThatIsOffAnswersSourceOff() {
        XCTAssertEqual(status(verdict(request(), context: context(sources: [.calendar: .off]))), .sourceOff)
        XCTAssertEqual(status(verdict(request(), context: context(sources: [:]))), .sourceOff, "missing reads as off")
    }

    func testAMissingOSGrantAnswersNeedsPermission() {
        XCTAssertEqual(status(verdict(request(), context: context(sources: [.calendar: .needsPermission]))),
                       .needsPermission)
        XCTAssertEqual(status(verdict(request(), context: context(sources: [.calendar: .restricted]))),
                       .needsPermission)
    }

    func testLimitedContactsAccessIsHonouredAsReady() {
        XCTAssertTrue(verdict(request(args: .contactsSearch(query: "Linh", limit: 3))).isExecute)
    }

    // MARK: Sol R1 P1 #4: AI consent is a prerequisite for every execution

    func testAnEnabledAuthorizedSourceIsBlockedWhileAIConsentIsOff() {
        let ready: [AppleSource: AppleSourceUIState] = [.calendar: .on, .reminders: .on, .contacts: .on]
        let operations: [AppleDeviceArgs] = [
            .calendarEvents(start: sentAt, end: sentAt.addingTimeInterval(86_400), limit: 10),
            .remindersCreate(.init(title: "Milk", externalContentReadInTurn: false)),
            .remindersComplete(reminderID: "R1", externalContentReadInTurn: false),
            .contactsSearch(query: "Linh", limit: 3),
            .status
        ]
        for (index, args) in operations.enumerated() {
            let blocked = verdict(request(id: "rq-\(index)", args: args), context: context(sources: ready, aiConsent: false))
            XCTAssertEqual(status(blocked), .sourceOff, "\(args.operation): no execution, no Apple data")
            XCTAssertFalse(blocked.isExecute)
            XCTAssertTrue(verdict(request(id: "rq-\(index)", args: args), context: context(sources: ready)).isExecute,
                          "\(args.operation) runs once consent is on")
        }
        XCTAssertEqual(status(verdict(request(), context: context(active: false, sources: ready, aiConsent: false))),
                       .phoneNotOpen, "foreground is checked first")
    }

    func testAWriteNeedsItsOwnSourceOnly() {
        let create = AppleDeviceArgs.remindersCreate(.init(title: "Milk", externalContentReadInTurn: false))
        XCTAssertTrue(verdict(request(args: create), context: context(sources: [.reminders: .on])).isExecute)
        XCTAssertEqual(status(verdict(request(args: create), context: context(sources: [.calendar: .on]))), .sourceOff)
    }

    // MARK: Cancel

    private func screenCancel(_ content: String, transport: AppleDeviceTransportFacts? = nil,
                              ownAssistantIDs: Set<String>? = nil, expectedSender: String? = nil,
                              expectedDevice: String = "ASSISTDEV") -> Result<AppleDeviceCancel, AppleDeviceGateDrop> {
        AppleDeviceGate.screenCancel(content: content, transport: transport ?? trusted,
                                     ownAssistantIDs: ownAssistantIDs ?? [assistant, "@other-own:atum.chat"],
                                     expectedSenderID: expectedSender ?? assistant, expectedDeviceID: expectedDevice)
    }

    func testCancelPassesTheSameTransportChecks() {
        let cancel = AppleDeviceCancel(id: "rq-1").contentJSON
        XCTAssertEqual(screenCancel(cancel), .success(AppleDeviceCancel(id: "rq-1")))
        let cleartext = AppleDeviceTransportFacts(isEncrypted: false, attestedSenderID: assistant, senderDeviceID: "ASSISTDEV")
        XCTAssertEqual(screenCancel(cancel, transport: cleartext), .failure(.cleartext))
        XCTAssertEqual(screenCancel(cancel, ownAssistantIDs: []), .failure(.senderNotOwnAssistant))
        XCTAssertEqual(screenCancel("{}"), .failure(.malformed))
    }

    func testCancelFromAnotherSenderOrDeviceIsDropped() {
        let cancel = AppleDeviceCancel(id: "rq-1").contentJSON
        let otherAssistant = AppleDeviceTransportFacts(isEncrypted: true, attestedSenderID: "@other-own:atum.chat",
                                                       senderDeviceID: "ASSISTDEV")
        XCTAssertEqual(screenCancel(cancel, transport: otherAssistant), .failure(.cancelMismatch),
                       "another of the owner's own assistants may not cancel this request")
        let otherDevice = AppleDeviceTransportFacts(isEncrypted: true, attestedSenderID: assistant,
                                                    senderDeviceID: "OTHERDEV")
        XCTAssertEqual(screenCancel(cancel, transport: otherDevice), .failure(.cancelMismatch),
                       "the same assistant on another device may not cancel it either")
        XCTAssertEqual(screenCancel(cancel, expectedDevice: ""), .failure(.cancelMismatch), "empty never matches")

        // The pending request's admission names the only valid canceller.
        var gate = gate()
        guard case let .execute(admission) = gate.evaluate(content: request(), transport: trusted, context: context()) else {
            return XCTFail("expected execute")
        }
        XCTAssertEqual(screenCancel(cancel, expectedSender: admission.replyUserID, expectedDevice: admission.replyDeviceID),
                       .success(AppleDeviceCancel(id: admission.request.id)))
    }

    // MARK: Own-send log and replay guard

    func testOwnSendLogIsBoundedPrunesAndClears() {
        var log = OwnSendLog()
        for index in 0..<(OwnSendLog.capacity + 10) {
            log.record(ownerEventID: "$e\(index)", roomID: room, assistantID: assistant, nonce: "n",
                       sentAt: sentAt.addingTimeInterval(Double(index) / 1_000))
        }
        XCTAssertEqual(log.entries.count, OwnSendLog.capacity)
        XCTAssertNil(log.entries["$e0"], "the oldest is evicted")
        log.record(ownerEventID: "$late", roomID: room, assistantID: assistant, nonce: "n",
                   sentAt: sentAt.addingTimeInterval(700))
        XCTAssertEqual(log.entries.count, 1, "expired entries are pruned on write")
        XCTAssertTrue(log.contains(ownerEventID: "$late", now: sentAt.addingTimeInterval(701)))
        log.record(ownerEventID: "$blank", roomID: room, assistantID: assistant, nonce: "", sentAt: sentAt)
        XCTAssertNil(log.entries["$blank"], "an empty nonce is never recorded")
        log.clear()
        XCTAssertTrue(log.entries.isEmpty)
    }

    func testClearForgetsOwnSendsAndSeenRequestsOnSignOut() {
        var gate = gate()
        XCTAssertTrue(gate.evaluate(content: request(), transport: trusted, context: context()).isExecute)
        gate.clear()
        XCTAssertEqual(gate.evaluate(content: request(id: "rq-2"), transport: trusted, context: context()),
                       .drop(.notOwnSend))
        XCTAssertEqual(gate.replay.servedCount(ownerEventID: owner), 0)
    }

    func testReplayGuardPrunesWhenTheTurnEnds() {
        var guardrail = RequestReplayGuard()
        let turnEnd = sentAt.addingTimeInterval(OwnSendLog.window)
        XCTAssertEqual(guardrail.admit(requestID: "a", ownerEventID: owner, turnExpiresAt: turnEnd, now: sentAt), .admitted)
        XCTAssertEqual(guardrail.admit(requestID: "a", ownerEventID: owner, turnExpiresAt: turnEnd,
                                       now: sentAt.addingTimeInterval(60)), .replay)
        guardrail.prune(now: turnEnd.addingTimeInterval(-1))
        XCTAssertEqual(guardrail.servedCount(ownerEventID: owner), 1, "kept while the turn is live")
        guardrail.prune(now: turnEnd)
        XCTAssertEqual(guardrail.servedCount(ownerEventID: owner), 0)
        XCTAssertFalse(guardrail.hasSeen(requestID: "a", now: turnEnd))
    }
}

private extension AppleDeviceGateVerdict {
    var isExecute: Bool {
        if case .execute = self { return true }
        return false
    }
}
