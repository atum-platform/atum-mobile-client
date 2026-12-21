import AtumDesign
import Foundation
import XCTest
@testable import AtumNativeAPI

/// B-S2 / B-S3 presentation: Settings › Connections › Google and the in-chat
/// Gmail / Calendar approval cards.
final class GooglePresentationTests: XCTestCase {
    private let digest = String(repeating: "a", count: 64)
    private let otherDigest = String(repeating: "b", count: 64)

    // MARK: Copy

    func testEveryPhraseIsVendoredInAllFiveLocales() throws {
        let copy = try AtumCopy()
        let phrases = GoogleCopy.allFixedPhrases + [
            GoogleCopy.disconnectTitle(GoogleCopy.brand),
            GoogleCopy.disconnectBody(GoogleCopy.brand),
            GoogleCopy.disconnectFailed(GoogleCopy.brand),
        ]
        XCTAssertEqual(Set(copy.locales), ["en", "vi", "ja", "zh", "zh-Hant"])
        for phrase in phrases {
            XCTAssertTrue(copy.contains(phrase.key), phrase.key)
            XCTAssertEqual(copy.parameterKinds(phrase.key)?.count, phrase.arguments.count, phrase.key)
            for locale in copy.locales {
                let text = try copy.text(phrase.key, locale: locale, arguments: phrase.arguments.map { .text($0) })
                XCTAssertFalse(text.isEmpty, "\(phrase.key) \(locale)")
            }
        }
        XCTAssertEqual(try copy.text(GoogleCopy.disconnectTitle(GoogleCopy.brand).key, locale: "en",
                                     arguments: [.text(GoogleCopy.brand)]), "Disconnect Google?")
        XCTAssertEqual(try copy.text(GoogleCopy.google.key, locale: "ja"), GoogleCopy.brand)
    }

    // MARK: Settings › Connections › Google

    private func row(_ status: GoogleConnectionStatus?, loading: Bool = false, connecting: Bool = false,
                     disconnecting: Bool = false, error: GoogleConnectionFailure? = nil,
                     attempt: GoogleConnectionAttempt? = .read) -> GoogleConnectionRow {
        GoogleConnectionPresentation.row(status: status, isLoading: loading, isConnecting: connecting,
                                         isDisconnecting: disconnecting, lastError: error, lastAttempt: attempt)
    }

    func testConnectionRowStates() {
        let checking = row(nil, loading: true)
        XCTAssertEqual(checking.phase, .checking)
        XCTAssertTrue(checking.busy)
        XCTAssertEqual(checking.actions, [])

        let failed = row(nil, error: .unavailable)
        XCTAssertEqual(failed.phase, .readFailed)
        XCTAssertEqual(failed.line, GoogleCopy.readFailed)
        XCTAssertEqual(failed.actions, [.retry])
        XCTAssertFalse(failed.busy)

        let connectFailed = row(nil, error: .unavailable, attempt: .connect)
        XCTAssertEqual(connectFailed.line, GoogleCopy.unreachable)

        let ready = row(GoogleConnectionStatus(revision: 3, state: .ready, googleEmail: "me@example.com"))
        XCTAssertEqual(ready.phase, .connected)
        XCTAssertEqual(ready.email, "me@example.com")
        XCTAssertEqual(ready.status, GoogleCopy.connected)
        XCTAssertEqual(ready.actions, [.disconnect])
        XCTAssertNil(ready.failure)

        let readyNoEmail = row(GoogleConnectionStatus(revision: 3, state: .ready, googleEmail: ""))
        XCTAssertNil(readyNoEmail.email)
        XCTAssertEqual(readyNoEmail.line, GoogleCopy.connected)

        let attention = row(GoogleConnectionStatus(revision: 4, state: .attention, googleEmail: "me@example.com"))
        XCTAssertEqual(attention.phase, .attention)
        XCTAssertEqual(attention.status, GoogleCopy.needsAttention)
        XCTAssertEqual(attention.actions, [.reconnect, .disconnect])
        XCTAssertNil(attention.email, "only a ready connection shows its account")

        let unknown = row(GoogleConnectionStatus(revision: 4, state: .unknown("suspended")))
        XCTAssertEqual(unknown.phase, .attention)

        let disconnected = row(GoogleConnectionStatus(revision: 0, state: .disconnected))
        XCTAssertEqual(disconnected.phase, .notConnected)
        XCTAssertEqual(disconnected.line, GoogleCopy.notConnected)
        XCTAssertEqual(disconnected.actions, [.connect])
        XCTAssertNil(disconnected.status)

        let pending = row(GoogleConnectionStatus(revision: 0, state: .authorizationRequired))
        XCTAssertEqual(pending.actions, [.connect])

        let revoking = row(GoogleConnectionStatus(revision: 5, state: .revoking))
        XCTAssertEqual(revoking.phase, .disconnecting)
        XCTAssertEqual(revoking.line, GoogleCopy.revoking)
        XCTAssertEqual(revoking.actions, [])
        XCTAssertTrue(revoking.busy)

        let inFlight = row(GoogleConnectionStatus(revision: 5, state: .ready), disconnecting: true)
        XCTAssertEqual(inFlight.phase, .disconnecting)
        XCTAssertEqual(inFlight.actions, [])
        XCTAssertTrue(inFlight.busy)

        let connectingRow = row(GoogleConnectionStatus(revision: 0, state: .disconnected), connecting: true)
        XCTAssertTrue(connectingRow.busy, "a second Connect tap is refused while one is in flight")
    }

    func testConnectionFailureLines() {
        let ready = GoogleConnectionStatus(revision: 3, state: .ready)
        XCTAssertNil(row(ready, error: .cancelled, attempt: .connect).failure, "a closed sheet is no error")
        XCTAssertEqual(row(ready, error: .unavailable, attempt: .disconnect).failure,
                       GoogleCopy.disconnectFailed(GoogleCopy.brand))
        XCTAssertEqual(row(ready, error: .unavailable, attempt: .connect).failure, GoogleCopy.unreachable)
        let readFailure = row(ready, error: .unavailable, attempt: .read)
        XCTAssertEqual(readFailure.failure, GoogleCopy.readFailed)
        XCTAssertEqual(readFailure.actions, [.disconnect, .retry])
    }

    func testCallbackStep() {
        let callback = URL(string: "atum://connections/google")!
        XCTAssertEqual(GoogleConnectionPresentation.callbackStep(for: callback), .verifyCallback(callback))
        XCTAssertEqual(GoogleConnectionPresentation.callbackStep(for: nil), .refreshOnly)
    }

    @MainActor
    func testCallbackRefreshMovesTheRowToConnected() async throws {
        guard #available(macOS 14.0, *) else { return }
        let api = PresentationConnectionAPI()
        let store = GoogleConnectionStore(client: api)
        store.bindAccount("@me:atum")
        await store.refresh()
        var current = GoogleConnectionPresentation.row(status: store.status, isLoading: store.isLoading,
                                                       isConnecting: store.isConnecting,
                                                       isDisconnecting: store.isDisconnecting,
                                                       lastError: store.lastError, lastAttempt: .read)
        XCTAssertEqual(current.phase, .notConnected)

        let url = try await store.beginConnect()
        XCTAssertTrue(GoogleConnectionContract.isValidAuthorizeURL(url))
        let operationID = try XCTUnwrap(store.pendingAuthorization?.operationId)
        api.status = GoogleConnectionStatus(revision: 1, state: .ready, googleEmail: "me@example.com")
        guard case let .verifyCallback(callback) = GoogleConnectionPresentation.callbackStep(
            for: URL(string: "atum://connections/google")) else { return XCTFail("callback") }
        _ = try await store.completeCallbackAndRefresh(url: callback, operationId: operationID)
        current = GoogleConnectionPresentation.row(status: store.status, isLoading: store.isLoading,
                                                   isConnecting: store.isConnecting,
                                                   isDisconnecting: store.isDisconnecting,
                                                   lastError: store.lastError, lastAttempt: .connect)
        XCTAssertEqual(current.phase, .connected)
        XCTAssertEqual(current.email, "me@example.com")
        XCTAssertEqual(api.statusCalls, 2)

        // A dismissed sheet only re-reads: no callback is verified.
        XCTAssertEqual(GoogleConnectionPresentation.callbackStep(for: nil), .refreshOnly)
        // Sign-out wipes what the row would show.
        store.reset()
        XCTAssertNil(store.status)
        XCTAssertEqual(GoogleConnectionPresentation.row(status: store.status, isLoading: false, isConnecting: false,
                                                        isDisconnecting: false, lastError: nil,
                                                        lastAttempt: nil).phase, .checking)
    }

    // MARK: Proposal cards

    private func proposal(_ id: String = "3f2b8c1e-9d4a-4b6f-8e2a-1c5d7e9f0a3b", room: String = "!room:atum",
                          digest: String? = nil, preview: GoogleProposalDraft.Preview,
                          raw: [String: GoogleJSONValue] = [:]) -> GoogleWriteProposal {
        GoogleWriteProposal(proposalId: id, operationId: "20a315b4-c6d7-4e8f-9a0b-1c2d3e4f5a62",
                            agent: "@assistant:atum", room: room,
                            draft: GoogleProposalDraft(action: nil, preview: preview, rawFields: raw),
                            digest: digest ?? self.digest)
    }

    func testEmailCardPreview() {
        let email = GoogleEmailDraftPreview(to: ["a@example.com", "b@example.com"], cc: ["c@example.com"],
                                            subject: "Lunch", body: "See you at noon.", threadId: "t1",
                                            attachments: [GoogleProposalAttachment(filename: "menu.pdf",
                                                                                   mimeType: "application/pdf",
                                                                                   size: 10)])
        let card = GoogleProposalPresentation.card(proposal(preview: .email(email)))
        XCTAssertEqual(card.kind, .email)
        XCTAssertEqual(card.question, GoogleCopy.sendEmail)
        XCTAssertTrue(card.canApprove)
        XCTAssertEqual(card.fields, [
            GoogleProposalField(label: GoogleCopy.to, value: .verbatim("a@example.com, b@example.com")),
            GoogleProposalField(label: GoogleCopy.cc, value: .verbatim("c@example.com")),
            GoogleProposalField(label: GoogleCopy.subject, value: .verbatim("Lunch")),
            GoogleProposalField(label: nil, value: .verbatim("See you at noon."), isLong: true),
            GoogleProposalField(label: GoogleCopy.attachments, value: .verbatim("menu.pdf")),
        ])
        XCTAssertEqual(card.notes, [GoogleCopy.inReplyTo])

        let draft = GoogleProposalPresentation.card(proposal(preview: .email(
            GoogleEmailDraftPreview(mode: .createDraft, to: [], subject: "S", body: ""))))
        XCTAssertEqual(draft.question, GoogleCopy.createDraft)
        XCTAssertTrue(draft.canApprove)
        XCTAssertFalse(draft.fields.contains(where: \.isLong), "an empty body draws no body line")

        let noRecipients = GoogleProposalPresentation.card(proposal(preview: .email(
            GoogleEmailDraftPreview(to: [], subject: "S", body: "B"))))
        XCTAssertFalse(GoogleProposalPresentation.card(proposal(preview: .email(
            GoogleEmailDraftPreview(to: [" "], subject: "S", body: "B")))).canApprove)
        XCTAssertFalse(noRecipients.canApprove, "an email with no recipient is never sendable from the card")
    }

    func testCalendarCardPreviewAndTimes() {
        let event = GoogleCalendarEventDraftPreview(mode: .updateEvent, eventId: "e1", title: "Standup",
                                                    start: "2026-12-22T09:00:00Z", end: "2026-12-22",
                                                    location: "Room 4", description: "Agenda")
        let card = GoogleProposalPresentation.card(
            proposal(preview: .calendarEvent(event),
                     raw: ["attendees": .array([.string("x@example.com"), .object(["email": .string("y@example.com")])])]),
            formatTime: { "<\($0)>" })
        XCTAssertEqual(card.question, GoogleCopy.updateEvent)
        XCTAssertEqual(card.fields.map(\.label), [GoogleCopy.title, GoogleCopy.start, GoogleCopy.end,
                                                  GoogleCopy.location, GoogleCopy.people, nil])
        XCTAssertEqual(card.fields[1].value, .verbatim("<2026-12-22T09:00:00Z>"))
        XCTAssertEqual(card.fields[4].value, .verbatim("x@example.com, y@example.com"))

        let partial = GoogleProposalPresentation.card(
            proposal(preview: .calendarEvent(event), raw: ["attendees": .array([.string("x@example.com"), .int(3)])]))
        XCTAssertFalse(partial.canApprove)
        for invalid in [GoogleJSONValue.string("hidden"), .array([.object(["email": .string(" ")])])] {
            XCTAssertFalse(GoogleProposalPresentation.card(
                proposal(preview: .calendarEvent(event), raw: ["attendees": invalid])).canApprove)
        }
        XCTAssertTrue(GoogleProposalPresentation.card(
            proposal(preview: .calendarEvent(event), raw: ["attendees": .array([])])).canApprove)
        XCTAssertFalse(partial.fields.contains { $0.label == GoogleCopy.people }, "a partial attendee list is not shown")

        let utc = TimeZone(identifier: "UTC")!
        let locale = Locale(identifier: "en_US")
        let instant = GoogleProposalPresentation.eventTime("2026-12-22T09:00:00Z", locale: locale, timeZone: utc)
        XCTAssertTrue(instant.contains("9:00"), instant)
        XCTAssertTrue(instant.contains("Dec"), instant)
        let day = GoogleProposalPresentation.eventTime("2026-12-22", locale: locale, timeZone: utc)
        XCTAssertTrue(day.contains("December 22"), day)
        XCTAssertEqual(GoogleProposalPresentation.eventTime("next tuesday", locale: locale), "next tuesday")
    }

    func testMailboxLabelAndUnknownCards() {
        let archive = GoogleProposalPresentation.card(proposal(preview: .mailbox(
            GoogleMailboxDraftPreview(operation: "archive", threadId: "t1"))))
        XCTAssertEqual(archive.question?.key, "src.matrix.google-write-card-copy.copies.mailbox.archive")
        XCTAssertEqual(archive.fields, [GoogleProposalField(label: GoogleCopy.appliesTo,
                                                            value: .phrase(GoogleCopy.wholeConversation))])
        let labels = GoogleProposalPresentation.card(proposal(preview: .mailbox(
            GoogleMailboxDraftPreview(operation: "add_labels", messageId: "m1", labels: ["Work", "Later"]))))
        XCTAssertEqual(labels.fields.last, GoogleProposalField(label: GoogleCopy.labels, value: .verbatim("Work, Later")))
        XCTAssertEqual(labels.fields.first?.value, .phrase(GoogleCopy.oneEmail))

        let futureOperation = GoogleProposalPresentation.card(proposal(preview: .mailbox(
            GoogleMailboxDraftPreview(operation: "snooze", threadId: "t1"))))
        XCTAssertFalse(futureOperation.canApprove)
        XCTAssertNil(futureOperation.question)

        let label = GoogleProposalPresentation.card(proposal(preview: .createLabel(.init(name: "Receipts"))))
        XCTAssertEqual(label.question, GoogleCopy.createLabel)
        XCTAssertEqual(label.fields, [GoogleProposalField(label: GoogleCopy.name, value: .verbatim("Receipts"))])

        let unknown = GoogleProposalPresentation.card(proposal(preview: .unknown(action: "delete_everything")))
        XCTAssertEqual(unknown.kind, .unknown)
        XCTAssertFalse(unknown.canApprove)
        XCTAssertEqual(unknown.notes, [GoogleCopy.changed])
    }

    func testVisibleProposalFilteringAndRefreshThrottle() {
        let preview = GoogleProposalDraft.Preview.createLabel(.init(name: "L"))
        let first = proposal("3f2b8c1e-9d4a-4b6f-8e2a-1c5d7e9f0a3b", room: "!other:atum", preview: preview)
        let second = proposal("4f2b8c1e-9d4a-4b6f-8e2a-1c5d7e9f0a3b", preview: preview)
        let third = proposal("5f2b8c1e-9d4a-4b6f-8e2a-1c5d7e9f0a3b", preview: preview)
        XCTAssertEqual(GoogleProposalPresentation.visibleProposal([first, second, third], roomID: "!room:atum"), second)
        XCTAssertNil(GoogleProposalPresentation.visibleProposal([first], roomID: "!room:atum"))
        XCTAssertNil(GoogleProposalPresentation.visibleProposal([second], roomID: ""))

        let now = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(GoogleProposalPresentation.remainingThrottle(now: now, lastRefresh: nil), 0)
        XCTAssertEqual(GoogleProposalPresentation.remainingThrottle(now: now, lastRefresh: now.addingTimeInterval(-2)), 3)
        XCTAssertEqual(GoogleProposalPresentation.remainingThrottle(now: now, lastRefresh: now.addingTimeInterval(-5)), 0)
        XCTAssertTrue(GoogleProposalPresentation.shouldRefresh(now: now, lastRefresh: nil, forced: false))
        XCTAssertFalse(GoogleProposalPresentation.shouldRefresh(now: now, lastRefresh: now.addingTimeInterval(-2),
                                                                forced: false))
        XCTAssertTrue(GoogleProposalPresentation.shouldRefresh(now: now, lastRefresh: now.addingTimeInterval(-2),
                                                               forced: true))
        XCTAssertTrue(GoogleProposalPresentation.shouldRefresh(now: now, lastRefresh: now.addingTimeInterval(-6),
                                                               forced: false))
    }

    func testCardPhases() {
        XCTAssertEqual(GoogleProposalPresentation.phase(inFlight: nil, resolution: nil, failed: false), .awaiting)
        XCTAssertEqual(GoogleProposalPresentation.phase(inFlight: .approve, resolution: nil, failed: false), .approving)
        XCTAssertEqual(GoogleProposalPresentation.phase(inFlight: .decline, resolution: nil, failed: true), .declining)
        XCTAssertEqual(GoogleProposalPresentation.phase(inFlight: nil, resolution: nil, failed: true), .failed)
        XCTAssertEqual(GoogleProposalPresentation.phase(inFlight: nil, resolution: .confirmed, failed: false), .confirmed)
        XCTAssertTrue(GoogleProposalCardPhase.approving.isInFlight)
        XCTAssertFalse(GoogleProposalCardPhase.failed.isSettled)
        XCTAssertEqual(GoogleProposalCardPhase.failed.message, GoogleCopy.retry)
        XCTAssertEqual(GoogleProposalCardPhase.confirmed.message, GoogleCopy.approved)
        XCTAssertEqual(GoogleProposalCardPhase.declined.message, GoogleCopy.declined)

        XCTAssertEqual(GoogleProposalPresentation.conflictPhrase(statusCode: 404, reason: nil), GoogleCopy.closed)
        XCTAssertEqual(GoogleProposalPresentation.conflictPhrase(statusCode: 409, reason: "superseded"),
                       GoogleCopy.superseded)
        XCTAssertEqual(GoogleProposalPresentation.conflictPhrase(statusCode: 409, reason: "digest_mismatch"),
                       GoogleCopy.changed)
        XCTAssertEqual(GoogleProposalPresentation.conflictPhrase(statusCode: 409, reason: "expired"), GoogleCopy.closed)

        let receipt = GoogleProposalReceipt(proposalId: "3f2b8c1e-9d4a-4b6f-8e2a-1c5d7e9f0a3b", digest: digest,
                                            status: .confirmed)
        XCTAssertEqual(GoogleProposalPresentation.phase(.confirmed(receipt)), .confirmed)
        XCTAssertEqual(GoogleProposalPresentation.phase(.failed(.unavailable)), .failed)
        XCTAssertEqual(GoogleProposalPresentation.phase(.proposalNotFound), .closed(GoogleCopy.closed))
        XCTAssertNil(GoogleProposalPresentation.phase(.alreadyInFlight))
        XCTAssertNil(GoogleProposalPresentation.phase(.cancelled))
    }

    @MainActor
    func testStoreDrivenCardTransitions() async {
        guard #available(macOS 14.0, *) else { return }
        let api = PresentationProposalsAPI()
        let store = GoogleProposalsStore(client: api)
        store.bindAccount("@me:atum")
        let preview = GoogleProposalDraft.Preview.createLabel(.init(name: "L"))
        let first = proposal("3f2b8c1e-9d4a-4b6f-8e2a-1c5d7e9f0a3b", preview: preview)
        let second = proposal("4f2b8c1e-9d4a-4b6f-8e2a-1c5d7e9f0a3b", digest: otherDigest, preview: preview)
        api.list = [first, second]
        await store.refresh()
        XCTAssertEqual(GoogleProposalPresentation.visibleProposal(store.proposals, roomID: "!room:atum"), first)

        // The card's appearance marks it delivered exactly once.
        await store.markDelivered(first)
        await store.markDelivered(first)
        XCTAssertEqual(api.delivered, 1)

        // Approve settles the card and the next one takes its place.
        let outcome = await store.approve(first)
        XCTAssertEqual(GoogleProposalPresentation.phase(outcome), .confirmed)
        XCTAssertEqual(GoogleProposalPresentation.visibleProposal(store.proposals, roomID: "!room:atum"), second)

        // A failed decline keeps the card, with its retry line, and can be tried again.
        api.declineError = .unavailable
        let failed = await store.decline(second)
        XCTAssertEqual(GoogleProposalPresentation.phase(failed), .failed)
        XCTAssertEqual(GoogleProposalPresentation.visibleProposal(store.proposals, roomID: "!room:atum"), second)
        let declined = await store.decline(second)
        XCTAssertEqual(GoogleProposalPresentation.phase(declined), .declined)
        XCTAssertNil(GoogleProposalPresentation.visibleProposal(store.proposals, roomID: "!room:atum"))

        // A conflict closes the card with the platform's reason.
        let third = proposal("5f2b8c1e-9d4a-4b6f-8e2a-1c5d7e9f0a3b", preview: preview)
        api.list = [third]
        await store.refresh()
        api.approveError = .conflict(statusCode: 409, reason: "superseded")
        let conflict = await store.approve(third)
        XCTAssertEqual(GoogleProposalPresentation.phase(conflict), .closed(GoogleCopy.superseded))
        XCTAssertNil(GoogleProposalPresentation.visibleProposal(store.proposals, roomID: "!room:atum"))

        // An unreadable draft is never approved, even if a tap got through.
        let unknown = proposal("6f2b8c1e-9d4a-4b6f-8e2a-1c5d7e9f0a3b", preview: .unknown(action: "x"))
        api.list = [unknown]
        await store.refresh()
        let refused = await store.approve(unknown)
        XCTAssertEqual(refused, .failed(.invalidRequest))
        XCTAssertEqual(api.approved, 2)

        store.reset()
        XCTAssertTrue(store.proposals.isEmpty)
    }
}

@MainActor
private final class PresentationConnectionAPI: GoogleConnectionAPI {
    var status = GoogleConnectionStatus(revision: 0, state: .disconnected)
    var statusCalls = 0

    func googleConnectionStatus(isCurrent: @escaping NativeDispatchGate) async throws -> GoogleConnectionStatus {
        statusCalls += 1
        return status
    }

    func beginGoogleConnection(requestID: NativeID,
                               isCurrent: @escaping NativeDispatchGate) async throws -> GoogleConnectAuthorization {
        try GoogleConnectAuthorization(operationId: "20a315b4-c6d7-4e8f-9a0b-1c2d3e4f5a62",
                                       authorizeUrl: URL(string: "https://accounts.google.com/o/oauth2/v2/auth?state=s")!,
                                       expiresAt: 1_791_101_400_000)
    }

    func disconnectGoogleConnection(requestID: NativeID, expectedRevision: Int,
                                    isCurrent: @escaping NativeDispatchGate) async throws -> GoogleDisconnectResponse {
        GoogleDisconnectResponse(state: .revoking, operationId: requestID.rawValue, revision: expectedRevision + 1)
    }
}

@MainActor
private final class PresentationProposalsAPI: GoogleProposalsAPI {
    var list: [GoogleWriteProposal] = []
    var delivered = 0
    var approved = 0
    var approveError: GoogleProposalsFailure?
    var declineError: GoogleProposalsFailure?

    func googleProposals(isCurrent: @escaping NativeDispatchGate) async throws -> GoogleProposalsResponse {
        GoogleProposalsResponse(proposals: list)
    }

    func markGoogleProposalDelivered(proposalId: String, digest: String,
                                     isCurrent: @escaping NativeDispatchGate) async throws -> GoogleProposalReceipt {
        delivered += 1
        return GoogleProposalReceipt(proposalId: proposalId, digest: digest, status: .delivered)
    }

    func approveGoogleProposal(proposalId: String, digest: String,
                               isCurrent: @escaping NativeDispatchGate) async throws -> GoogleProposalReceipt {
        approved += 1
        if let error = approveError { approveError = nil; throw error }
        return GoogleProposalReceipt(proposalId: proposalId, digest: digest, status: .confirmed)
    }

    func declineGoogleProposal(proposalId: String, digest: String,
                               isCurrent: @escaping NativeDispatchGate) async throws -> GoogleProposalReceipt {
        if let error = declineError { declineError = nil; throw error }
        return GoogleProposalReceipt(proposalId: proposalId, digest: digest, status: .declined)
    }
}
