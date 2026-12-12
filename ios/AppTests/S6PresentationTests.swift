@testable import AtumMobile
import AtumChat
import AtumNativeAPI
import Foundation
import XCTest

final class S6PresentationTests: XCTestCase {
    @MainActor
    func testSignInFailureIsVisibleUnlessThePersonCancels() {
        let classifications: [(any Error, LiveSignInNotice, String)] = [
            (MASWebAuthFailure.cancelled, .cancelled, "browser_cancelled"),
            (OIDCFailure.authorizationDenied, .refused, "oidc_authorization_denied"),
            (MASHTTPFailure.authenticationRefused, .refused, "http_authentication_refused"),
            (MASHTTPFailure.rateLimited(retryAfterSeconds: 89), .rateLimited(retryAfterSeconds: 89), "http_rate_limited"),
            (URLError(.notConnectedToInternet), .network, "url_unavailable"),
            (OIDCFailure.invalidToken, .schema, "oidc_invalid_token"),
            (OIDCGrantFailure.storageUnavailable, .storage, "grant_storage_unavailable"),
            (ContractViolation.unknownField, .schema, "contract_unknown_field"),
            (DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "synthetic secret")),
             .schema, "decode_invalid_data")
        ]
        for (error, notice, code) in classifications {
            XCTAssertEqual(LiveAppModel.initialNotice(error), notice)
            XCTAssertEqual(LiveAppModel.domainNotice(error), notice)
            XCTAssertEqual(LiveAuthDiagnostics.code(error), code)
        }
        XCTAssertEqual(LiveAppModel.initialNotice(OIDCFailure.browserUnavailable), .failed)
        XCTAssertEqual(LiveSignInNotice.failed.welcomePresentation, .failed)
        XCTAssertEqual(LiveSignInNotice.cancelled.welcomePresentation, .cancelled)
    }

    @MainActor
    func testMessageActionsOverlayCoversTheChat() {
        let presenter = MessageActionsPresenter()
        XCTAssertFalse(presenter.covers)

        let row = ChatRow(item: ChatItem(id: "m1", kind: .message, sender: "@ann:atum.test", body: "Hi"))
        presenter.actionsOverlay = MessageOverlayRequest(row: row, kind: .person, roomTitle: "Ann",
                                                         ownUserID: nil, parsedBody: nil,
                                                         items: [.react, .reply, .copy])
        XCTAssertTrue(presenter.covers)

        presenter.actionsOverlay = nil
        XCTAssertFalse(presenter.covers)
    }

    /// Desktop #89 (owner 2026-11-19): one read signal. A settled message
    /// nobody has read says nothing after its time, in words or on its line;
    /// the clock, the failure and the readers' faces keep theirs.
    @MainActor
    func testABubbleSaysReadOnlyThroughItsReadersFaces() throws {
        let copy = ChatCopy(design: try LiveDesign())
        XCTAssertNil(ChatRowText.delivery(.none, kind: .assistant, copy: copy), "no Sent receipt in the label")
        XCTAssertNil(ChatRowText.delivery(.none, kind: .group, copy: copy))
        XCTAssertEqual(ChatRowText.delivery(.sending, kind: .person, copy: copy), copy.text(.pending))
        XCTAssertEqual(ChatRowText.delivery(.failed, kind: .person, copy: copy), copy.text(.notSent))
        XCTAssertEqual(ChatRowText.delivery(.seen(readerCount: 1), kind: .assistant, copy: copy), copy.text(.seen))
        XCTAssertEqual(ChatRowText.delivery(.seen(readerCount: 2), kind: .group, copy: copy),
                       copy.text(.seenBy, .number(2)))
        // Desktop's faces say "Seen" only in an assistant's chat (`room.assistant`) and
        // "Seen by N" everywhere else, a person's and an app's chat included; the row says
        // it the same way as its faces (`ReaderAvatarMarks`).
        XCTAssertEqual(ChatRowText.delivery(.seen(readerCount: 1), kind: .person, copy: copy),
                       copy.text(.seenBy, .number(1)))
        XCTAssertEqual(ChatRowText.delivery(.seen(readerCount: 1), kind: .appBot, copy: copy),
                       copy.text(.seenBy, .number(1)))

        let item = ChatItem(id: "q", kind: .message, sender: "@me:atum.test", isOwn: true, body: "Hi")
        let settled = Projection.rows([item], context: RoomContext(kind: .person, ownUserID: "@me:atum.test"),
                                      options: .s1)
        XCTAssertEqual(settled.first { $0.id == "q" }?.delivery, DeliveryMark.none,
                       "my newest settled message carries no mark")
        // Polish P7: the line holds only the failed mark and the faces (and,
        // in a flat run, "đã sửa" and the sending clock), so a message that
        // sends and settles unread draws no line at all; its time and its
        // sending clock are in the bubble's corner.
        XCTAssertFalse(DeliveryLine.shows(ChatRow(item: item), flat: true))
        XCTAssertFalse(DeliveryLine.shows(ChatRow(item: item, grouping: RowGrouping(showsTime: true)), flat: false),
                       "the run's time sits in the bubble's corner, not in a line under it")
        XCTAssertTrue(BubbleMeta.shows(ChatRow(item: item, grouping: RowGrouping(showsTime: true))))
        XCTAssertFalse(DeliveryLine.shows(ChatRow(item: item, grouping: RowGrouping(showsEdited: true)), flat: false),
                       "a bubble's đã sửa is in its corner")
        XCTAssertTrue(DeliveryLine.shows(ChatRow(item: item, grouping: RowGrouping(showsEdited: true)), flat: true),
                      "a flat run has no bubble: đã sửa stays in its line")
        XCTAssertTrue(DeliveryLine.shows(ChatRow(item: item, delivery: .seen(readerCount: 1)), flat: true),
                      "the faces still show")
        XCTAssertFalse(DeliveryLine.shows(ChatRow(item: item, delivery: .sending), flat: false),
                       "a bubble's sending clock is in its corner (desktop app.tsx bubbleMeta)")
        XCTAssertTrue(DeliveryLine.shows(ChatRow(item: item, delivery: .sending), flat: true),
                      "a flat run has no corner: its clock stays under it")
        XCTAssertTrue(DeliveryLine.shows(ChatRow(item: item, delivery: .failed), flat: false))
        // Sending, the corner draws the time with the clock after it, so it
        // keeps its size when the message settles (only the clock goes).
        let sending = ChatRow(item: item, delivery: .sending, grouping: RowGrouping(position: .first))
        XCTAssertTrue(BubbleMeta.shows(sending), "inside a run too")
        XCTAssertTrue(BubbleMeta.showsClock(sending))
        XCTAssertTrue(BubbleMeta.isSending(sending))
        XCTAssertFalse(BubbleMeta.shows(ChatRow(item: item, delivery: .failed, grouping: RowGrouping(position: .single))),
                       "a failed message has no corner time (desktop timeEligible)")
        // The room at the end of the last line is the corner's characters,
        // glued, in the corner's type and cleared.
        XCTAssertTrue(BubbleMeta.endsRightToLeft("שלום עולם"))
        XCTAssertTrue(BubbleMeta.endsRightToLeft("hello\nمرحبا بالعالم"))
        XCTAssertFalse(BubbleMeta.endsRightToLeft("مرحبا\nhello"))
        XCTAssertFalse(BubbleMeta.endsRightToLeft("你好，世界"))
    }

    /// Polish P7 r4 (hosted `Wave2MediaBotUITests`): the room is drawn but
    /// never read. The text element's label is the message alone, so the
    /// time is said once (by the bubble's label) and a message's words still
    /// find its text; with no room the system keeps its own label.
    @MainActor
    func testTheCornersRoomIsDrawnButNotRead() throws {
        let theme = ChatTheme(design: try LiveDesign())
        let edited = ChatItem(id: "e", kind: .message, sender: "@moon:atum.test", body: "Moon đã sẵn sàng trò chuyện.",
                              isEdited: true)
        let mine = ChatItem(id: "s", kind: .message, sender: "@me:atum.test", isOwn: true, body: "Ok")
        let rows = [
            ChatRow(item: edited, grouping: RowGrouping(showsTime: true, showsEdited: true)),
            ChatRow(item: mine, delivery: .sending, grouping: RowGrouping(position: .single)),
        ]
        for row in rows {
            let room = try XCTUnwrap(BubbleMeta.room(row, theme: theme))
            var link = AttributedString(" xem")
            link.link = URL(string: "https://atum.test")
            let message = AttributedString(row.item.body) + link
            let text = CornerRoomText(message, room: room)
            XCTAssertEqual(text.shown, message + room, "drawn with the room at its end")
            XCTAssertTrue(String(text.shown.characters).contains(theme.time(row.item.timestamp)))
            let spoken = try XCTUnwrap(text.spoken)
            XCTAssertEqual(String(spoken.characters), row.item.body + " xem", "read as the message alone")
            XCTAssertFalse(String(spoken.characters).contains(theme.time(row.item.timestamp)))
            XCTAssertFalse(String(spoken.characters).contains(theme.copy.text(.edited)))
            XCTAssertTrue(spoken.runs.contains { $0.link != nil }, "the label keeps the links")
        }
        let plain = CornerRoomText(AttributedString("Ok"), room: nil)
        XCTAssertNil(plain.spoken, "no room: the system's own label")
        XCTAssertEqual(plain.shown, AttributedString("Ok"))
    }

    func testRecoveryKeyGroupsOnlyWhileActiveAndRedactsEveryCharacterOtherwise() {
        let key = "SYNTH ETIC RECO VERY KEY1"
        XCTAssertEqual(RecoveryKeyDisplay.value(key, sceneIsActive: true),
                       "SYNT HETI CREC OVER YKEY 1")
        let hidden = RecoveryKeyDisplay.value(key, sceneIsActive: false)
        XCTAssertEqual(hidden, "•••• •••• •••• •••• •••• •")
        XCTAssertFalse(hidden.contains("S"))
        XCTAssertFalse(hidden.contains("1"))
    }

    // MARK: Public handle change (spec/public-handles/v1)

    private func aliasFailure(_ status: Int, _ body: String, retryAfter: String = "60") throws -> Error {
        NativeDomainClientFailure.http(try NativeHTTPFailure(
            status: status, headers: ["Retry-After": retryAfter], body: Data(body.utf8)))
    }

    /// A rename's cooldown names the day (now + Retry-After); a spent check
    /// budget is "limit"; claims not open yet is "closed", not a permission.
    func testHandleNoticeSeparatesTheRenameCooldownFromRateAndClosed() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let tooSoon = try aliasFailure(429, #"{"error":"matrix_429","details":{"reason":"alias_rename_too_soon"}}"#,
                                       retryAfter: "86400")
        XCTAssertEqual(AccountHandleNotice.after(tooSoon, renaming: true, now: now),
                       .tooSoon(now.addingTimeInterval(86_400)))
        XCTAssertEqual(AccountHandleNotice.after(try aliasFailure(429, #"{"error":"matrix_429"}"#),
                                                 renaming: true, now: now), .copy("limit"))
        XCTAssertEqual(AccountHandleNotice.after(try aliasFailure(429, #"{"error":"matrix_429"}"#),
                                                 renaming: false, now: now), .copy("limit"))
        XCTAssertEqual(AccountHandleNotice.after(
            try aliasFailure(403, #"{"error":"matrix_403","details":{"reason":"alias_claims_closed"}}"#),
            renaming: false, now: now), .copy("closed"))
        XCTAssertEqual(AccountHandleNotice.after(try aliasFailure(403, #"{"error":"matrix_403"}"#),
                                                 renaming: true, now: now), .copy("denied"))
        XCTAssertEqual(AccountHandleNotice.after(try aliasFailure(409, #"{"error":"matrix_409"}"#),
                                                 renaming: true, now: now), .copy("conflict"))
        // A person has no assistant to lose: a Shell without the route reads as failed.
        XCTAssertEqual(AccountHandleNotice.after(try aliasFailure(404, #"{"error":"matrix_404"}"#),
                                                 renaming: true, now: now), .copy("failed"))
        XCTAssertEqual(AccountHandleNotice.after(NativeDomainClientFailure.cancelled, renaming: true, now: now),
                       .copy("cancelled"))
    }

    /// Only a lost answer keeps the change to resend with the same request ID
    /// and body; every refusal is the platform's answer.
    func testHandleChangeIsKeptOnlyWhenItsAnswerIsUnknown() throws {
        XCTAssertTrue(AccountHandleNotice.leavesChangeUnanswered(NativeDomainClientFailure.transportUnavailable))
        XCTAssertTrue(AccountHandleNotice.leavesChangeUnanswered(NativeDomainClientFailure.invalidResponse))
        XCTAssertTrue(AccountHandleNotice.leavesChangeUnanswered(NativeDomainClientFailure.cancelled))
        XCTAssertTrue(AccountHandleNotice.leavesChangeUnanswered(try aliasFailure(503, #"{"error":"matrix_503"}"#)))
        for (status, body) in [(409, #"{"error":"matrix_409"}"#), (400, #"{"error":"matrix_400"}"#),
                               (403, #"{"error":"matrix_403"}"#), (404, #"{"error":"matrix_404"}"#),
                               (429, #"{"error":"matrix_429","details":{"reason":"alias_rename_too_soon"}}"#)] {
            XCTAssertFalse(AccountHandleNotice.leavesChangeUnanswered(try aliasFailure(status, body)), String(status))
        }
    }

    func testASpentCheckBudgetPausesChecksForItsWait() throws {
        XCTAssertEqual(AccountHandleNotice.checkPause(after: try aliasFailure(429, #"{"error":"matrix_429"}"#,
                                                                              retryAfter: "540")), 540)
        XCTAssertNil(AccountHandleNotice.checkPause(after: try aliasFailure(409, #"{"error":"matrix_409"}"#)))
        XCTAssertNil(AccountHandleNotice.checkPause(after: NativeDomainClientFailure.transportUnavailable))
    }

    private func account(_ userID: String, name: String?, handle: String? = nil) -> AccountPresentation {
        AccountPresentation(
            matrixUserID: userID, displayName: name,
            offersHistoryRecovery: false, holdsRecoveryKey: false,
            recoveryKeySavedOnThisPhone: false, signOutInProgress: false,
            signOutFailureToken: 0, version: "1.0", directoryHandle: handle
        )
    }

    /// AC-1: a real directory handle shows as the @handle line under the name.
    func testAccountShowsTheDirectoryHandleUnderTheName() {
        let value = account("@user-0123456789abcdef0123456789abcdef:atum.invalid", name: "Minh", handle: "minh")
        XCTAssertEqual(value.name(unnamed: "Atum user"), "Minh")
        XCTAssertEqual(value.publicHandle, "@minh")
        XCTAssertEqual(value.handleLine(unnamed: "Atum user"), "@minh")
    }

    /// AC-1: no directory handle (or one that is not a handle) means no handle
    /// line and no Public handle row; the Matrix ID's localpart never stands in.
    func testAccountNeverShowsTheMatrixIDAsAHandle() {
        let opaque = "@user-0123456789abcdef0123456789abcdef:atum.invalid"
        for handle in [nil, "", "user-0123456789abcdef0123456789abcdef", "@minh", "Minh", "mi"] as [String?] {
            let value = account(opaque, name: "Minh", handle: handle)
            XCTAssertNil(value.publicHandle, String(describing: handle))
            XCTAssertNil(value.handleLine(unnamed: "Atum user"), String(describing: handle))
        }
        // A readable early ID is not a handle either: the directory may give it to someone else.
        XCTAssertNil(account("@an:atum.invalid", name: "An").publicHandle)
    }

    /// AC-1: with no name, the handle is the name (and is not repeated under
    /// it); with neither, the desktop's word for someone unnamed. Never an ID.
    func testAccountWithNoNameFallsBackToTheHandleThenTheUnnamedWord() {
        let opaque = "@user-0123456789abcdef0123456789abcdef:atum.invalid"
        let named = account(opaque, name: nil, handle: "minh")
        XCTAssertEqual(named.name(unnamed: "Atum user"), "@minh")
        XCTAssertNil(named.handleLine(unnamed: "Atum user"))

        for name in [nil, "", "  ", opaque, "user-0123456789abcdef0123456789abcdef",
                     "\(opaque), \(opaque)"] as [String?] {
            let value = account(opaque, name: name)
            XCTAssertEqual(value.name(unnamed: "Atum user"), "Atum user", String(describing: name))
            XCTAssertNil(value.profileName, String(describing: name))
            XCTAssertNil(value.handleLine(unnamed: "Atum user"))
        }
        // An early readable ID still reads as a name, without the server or an "@".
        XCTAssertEqual(account("@an:atum.invalid", name: nil).name(unnamed: "Atum user"), "an")
        // The SDK's " (@id)" disambiguation suffix is not part of the name.
        XCTAssertEqual(account(opaque, name: "Minh (\(opaque))").name(unnamed: "Atum user"), "Minh")
    }

    func testContextlessStatusEscapeCannotOrphanAnUnsavedRecoveryKey() {
        XCTAssertTrue(StatusRecoverySignOutPolicy.requiresSave(hasRecoveryKey: true,
                                                               saved: false))
        XCTAssertFalse(StatusRecoverySignOutPolicy.authorizesArchive(
            hasRecoveryKey: true, saved: false, confirmedSaved: false
        ))
        XCTAssertTrue(StatusRecoverySignOutPolicy.authorizesArchive(
            hasRecoveryKey: true, saved: false, confirmedSaved: true
        ))
        XCTAssertTrue(StatusRecoverySignOutPolicy.authorizesArchive(
            hasRecoveryKey: true, saved: true, confirmedSaved: false
        ))
        XCTAssertTrue(StatusRecoverySignOutPolicy.authorizesArchive(
            hasRecoveryKey: false, saved: false, confirmedSaved: false
        ))
    }
}
