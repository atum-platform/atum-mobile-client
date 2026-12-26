import AtumChat
import AtumDesign
import Foundation
import XCTest
@testable import AtumNativeAPI

/// Account-settings plan slice 1, iOS: the mapping table of §4.5 and the
/// confirmed-outcome rule of §4.2, against desktop's reference
/// (`account-state.test.ts`, `manage-sections.test.tsx`, atum-desktop #359).
/// Bodies are hand-built from the platform handlers (`matrix-app-links.ts`,
/// `app-link-state.ts`, `app-bots/user.ts`, `matrix-authority.ts`) until the
/// real-bytes fixtures land in `spec/mobile-native-api/v1.5/fixtures/wire/`.
/// The app is a neutral fixture; nothing names a real app.
@MainActor
final class AppManageStateTests: XCTestCase {
    // MARK: Fixtures

    private func catalogApp(linkMode: String = "external_account", linkState: String = "linked",
                            bot: Bool = true, transport: String = "legacy_turn", guest: Bool = false,
                            disclosure: Int = 3) throws -> AppDescriptor {
        var entry: [String: Any] = [
            "app": "fixture-app", "app_id": "00000000-0000-4000-8000-00000000f001",
            "app_version_id": "00000000-0000-4000-8000-00000000f0a1",
            "name": ["en": "Fixture"], "subtitle": NSNull(), "description": NSNull(),
            "icon": ["url": "https://cdn.atumplatform.com/apps/fixture.png", "sha256": String(repeating: "a", count: 64)],
            "accent": NSNull(), "affiliation": "third_party", "verified": false, "availability": "available",
            "roster_default": false, "roster_order": 1, "supported_modes": ["direct"], "has_surface": true,
            "link": ["mode": linkMode, "state": linkState],
        ]
        if bot {
            entry["bot"] = [
                "v": 1, "user_id": "@app-fixture:atumplatform.com", "handle": "fixture_bot",
                "display_name": "Fixture",
                "avatar": ["url": "https://cdn.atumplatform.com/apps/fixture-bot.png",
                           "sha256": String(repeating: "b", count: 64)],
                "device_generation": 1,
                "device": ["device_id": "FIXTURE.1", "ed25519": String(repeating: "A", count: 43),
                           "curve25519": String(repeating: "B", count: 43)],
                "state": "active", "groups": false, "consent": "accepted", "disclosure_version": disclosure,
                "open_route_id": "open", "open_shared_memory": false, "purchase_route_id": "purchase",
                "transport_mode": transport, "guest_enabled": guest,
                "direct_profile": guest ? AppBotDescriptor.guestDirectProfile : NSNull(),
            ] as [String: Any]
        }
        let body = try JSONSerialization.data(withJSONObject: ["profile": "atum.app-catalog/1", "apps": [entry]])
        return try NativeAPI.decode(AppCatalogResponse.self, from: body).apps[0]
    }

    private func facts(_ app: AppDescriptor) -> AppManageFacts { AppManageFacts(app: app) }

    private func connection(_ state: String, readiness: String? = nil, cleanup: String? = nil,
                            available: Bool = true) throws -> AppConnectionSnapshot.Connection {
        let ready = readiness ?? (state == "linked" ? "ready" : "not_linked")
        let cleanupField = cleanup.map { #","cleanup":"\#($0)""# } ?? ""
        let body = #"{"state":"\#(state)","connectionRequired":true\#(cleanupField),"available":\#(available),"readiness":"\#(ready)"}"#
        return try NativeAPI.decode(AppConnectionSnapshot.Connection.self, from: Data(body.utf8))
    }

    private func status(consent: String = "accepted", version: Int = 3, link: String = "linked",
                        ready: Bool = true, guest: String? = nil) throws -> AppBotSetupStatus {
        let consentBody = consent == "accepted"
            ? #"{"state":"accepted","disclosure_version":\#(version),"locale":"en","accepted_at":"2026-12-01T00:00:00.000Z"}"#
            : #"{"state":"\#(consent)","disclosure_version":\#(version),"locale":null,"accepted_at":null}"#
        let linked = link == "linked"
        let linkBody = #"{"state":"\#(link)","ready":\#(linked && ready),"available":\#(linked)}"#
        let guestBody = guest.map { #","guest":{"enabled":true,"state":"\#($0)"}"# } ?? ""
        let body = #"{"profile":"atum.app-bot-status/1","bot":null,"consent":\#(consentBody),"link":\#(linkBody),"room_id":null\#(guestBody)}"#
        return try NativeAPI.decode(AppBotSetupStatus.self, from: Data(body.utf8))
    }

    private func shown(_ view: AppManageAccountView, file: StaticString = #filePath,
                       line: UInt = #line) -> AppManageAccountView.Shown? {
        guard case let .state(value) = view else {
            XCTFail("expected a state, got \(view)", file: file, line: line)
            return nil
        }
        return value
    }

    private func shown(_ view: AppManagePermissionView, file: StaticString = #filePath,
                       line: UInt = #line) -> AppManagePermissionView.Shown? {
        guard case let .state(value) = view else {
            XCTFail("expected a state, got \(view)", file: file, line: line)
            return nil
        }
        return value
    }

    // MARK: §4.5 Atum connection rows

    func testAccountSectionAppearsOnlyForADeclaredConnection() throws {
        let none = facts(try catalogApp(linkMode: "none", linkState: "never_linked"))
        XCTAssertEqual(AppManageMapping.account(facts: none, status: nil, connection: nil, record: nil, busy: false),
                       .hidden)
        XCTAssertFalse(none.accountShown)
        XCTAssertTrue(none.settingsShown)
        XCTAssertFalse(facts(try catalogApp(bot: false)).settingsShown)
    }

    func testAccountRowsFollowThePlanTable() throws {
        let app = facts(try catalogApp())
        func view(_ connection: AppManageRead<AppConnectionSnapshot.Connection>?,
                  _ status: AppManageRead<AppBotSetupStatus>? = nil) -> AppManageAccountView {
            AppManageMapping.account(facts: app, status: status, connection: connection, record: nil, busy: false)
        }
        XCTAssertEqual(view(.loading(cached: nil)), .loading)
        // A failed read (403 included) with nothing kept is "can't check", never "not connected".
        XCTAssertEqual(view(.failed(cached: nil), .failed(cached: nil)), .cantCheck)
        // A kept answer after a failed read: shown as out of date, no destructive action.
        let stale = shown(view(.failed(cached: try connection("linked"))))
        XCTAssertEqual(stale?.state, .connected)
        XCTAssertEqual(stale?.stale, true)
        XCTAssertEqual(stale?.disconnectOffered, false)

        let linked = shown(view(.ok(try connection("linked"), round: 1)))
        XCTAssertEqual(linked?.state, .connected)
        XCTAssertEqual(linked?.disconnectOffered, true)
        XCTAssertEqual(shown(view(.ok(try connection("linked", readiness: "pending"), round: 1)))?.state, .finishing)
        XCTAssertEqual(shown(view(.ok(try connection("linked", readiness: "unavailable"), round: 1)))?.state,
                       .needsAttention)
        XCTAssertEqual(shown(view(.ok(try connection("linked", available: false), round: 1)))?.state, .needsAttention)
        for state in ["ready", "pending", "unavailable"] {
            XCTAssertEqual(shown(view(.ok(try connection("linked", readiness: state), round: 1)))?.disconnectOffered,
                           true, "Disconnect is offered in the three linked rows")
        }
        XCTAssertEqual(shown(view(.ok(try connection("never_linked"), round: 1)))?.state, .notConnected)
        let gone = shown(view(.ok(try connection("unlinked", cleanup: "complete"), round: 1)))
        XCTAssertEqual(gone?.state, .disconnected)
        XCTAssertEqual(gone?.disconnectOffered, false)
        XCTAssertNil(gone?.receipt)
        let pending = shown(view(.ok(try connection("unlinked", cleanup: "pending"), round: 1)))
        XCTAssertEqual(pending?.receipt, .pending)
        XCTAssertEqual(pending?.recheck, true)
        XCTAssertEqual(shown(view(.ok(try connection("unlinked", cleanup: "unconfirmed"), round: 1)))?.receipt,
                       .unconfirmed)
    }

    func testBotAPIAndGuestRowsReadTheDeclaredTransport() throws {
        let botAPI = facts(try catalogApp(linkState: "never_linked", transport: "bot_api"))
        let never = AppManageMapping.account(facts: botAPI, status: nil,
                                             connection: .ok(try connection("never_linked"), round: 1),
                                             record: nil, busy: false)
        XCTAssertEqual(shown(never)?.state, .notConnectedBotAPI)

        let guestApp = facts(try catalogApp(linkState: "unlinked", guest: true))
        let guestStatus = try status(link: "unlinked", guest: "ready")
        let guest = AppManageMapping.account(facts: guestApp, status: .ok(guestStatus, round: 1),
                                             connection: .ok(try connection("unlinked", cleanup: "complete"), round: 1),
                                             record: nil, busy: false)
        XCTAssertEqual(shown(guest)?.state, .guest)
        // Guest needs consent at the current disclosure.
        let older = AppManageMapping.account(facts: guestApp,
                                             status: .ok(try status(version: 2, link: "unlinked", guest: "ready"), round: 1),
                                             connection: .ok(try connection("unlinked", cleanup: "complete"), round: 1),
                                             record: nil, busy: false)
        XCTAssertEqual(shown(older)?.state, .disconnected)
    }

    func testReadsOfTheSameCheckThatDisagreeAreNeverPicked() throws {
        let app = facts(try catalogApp())
        let disagree = AppManageMapping.account(facts: app, status: .ok(try status(link: "unlinked"), round: 4),
                                                connection: .ok(try connection("linked"), round: 4),
                                                record: nil, busy: false)
        XCTAssertEqual(disagree, .unknown(cleanup: nil))
        // Reads from different moments are not compared: the connection read wins.
        let different = AppManageMapping.account(facts: app, status: .ok(try status(link: "unlinked"), round: 3),
                                                 connection: .ok(try connection("linked"), round: 4),
                                                 record: nil, busy: false)
        XCTAssertEqual(shown(different)?.state, .connected)
        // While the connection read is under way the status does not stand in for it.
        XCTAssertEqual(AppManageMapping.account(facts: app, status: .ok(try status(), round: 4),
                                                connection: .loading(cached: nil), record: nil, busy: false), .loading)
    }

    // MARK: §4.5 chat permission rows

    func testPermissionRowsAndTheBotAPIWithdrawGate() throws {
        let app = facts(try catalogApp())
        func view(_ read: AppManageRead<AppBotSetupStatus>?, _ facts: AppManageFacts? = nil) -> AppManagePermissionView {
            AppManageMapping.permission(facts: facts ?? app, status: read, record: nil, busy: false)
        }
        let allowed = shown(view(.ok(try status(), round: 1)))
        XCTAssertEqual(allowed?.state, .allowed)
        XCTAssertEqual(allowed?.withdrawOffered, true)
        XCTAssertEqual(allowed?.transport, .legacyTurn)
        XCTAssertEqual(allowed?.disclosureVersion, 3)
        XCTAssertEqual(shown(view(.ok(try status(version: 2), round: 1)))?.state, .notGiven,
                       "accepted at an older disclosure is not given yet")
        XCTAssertEqual(shown(view(.ok(try status(consent: "revoked"), round: 1)))?.state, .withdrawn)
        XCTAssertEqual(shown(view(.ok(try status(consent: "required"), round: 1)))?.state, .notGiven)
        XCTAssertEqual(view(.failed(cached: nil)), .cantCheck)
        XCTAssertEqual(view(.loading(cached: nil)), .loading)
        let stale = shown(view(.failed(cached: try status())))
        XCTAssertEqual(stale?.stale, true)
        XCTAssertEqual(stale?.withdrawOffered, false)

        // Plan §4.3: 0630 is live in production, so Bot API apps offer Withdraw too.
        XCTAssertTrue(AppManagePolicy.botAPIWithdrawEnforced)
        let botAPI = facts(try catalogApp(transport: "bot_api"))
        let botAllowed = shown(view(.ok(try status(), round: 1), botAPI))
        XCTAssertEqual(botAllowed?.state, .allowed)
        XCTAssertEqual(botAllowed?.transport, .botAPI)
        XCTAssertEqual(botAllowed?.withdrawOffered, true)
        XCTAssertEqual(shown(view(.failed(cached: try status()), botAPI))?.withdrawOffered, false,
                       "still never from a stale value")
    }

    // MARK: Disconnect answer and records

    func testDisconnectAnswerKeepsTheDrainApartAndIgnoresAddedFields() throws {
        func answer(_ body: String) throws -> AppDisconnectAnswer {
            try NativeAPI.decode(AppDisconnectAnswer.self, from: Data(body.utf8))
        }
        XCTAssertEqual(try answer(#"{"state":"unlinked"}"#), .init(state: .unlinked, proxyCleanup: .notReported))
        XCTAssertEqual(try answer(#"{"state":"never_linked","proxyCleanup":"complete"}"#),
                       .init(state: .neverLinked, proxyCleanup: .complete))
        XCTAssertEqual(try answer(#"{"state":"unlinked","proxyCleanup":"later","added":1}"#),
                       .init(state: .unlinked, proxyCleanup: .unknown))
        XCTAssertThrowsError(try answer(#"{"state":"linked"}"#))
    }

    func testCleanupLineDescribesOnlyConfirmedWork() {
        func line(_ proxy: AppDisconnectResult.ProxyCleanup) -> AppManageCleanupLine? {
            AppManageDisconnectRecord(result: .init(unlink: .unlinked, proxyCleanup: proxy, localCleanup: .complete,
                                                    connection: nil), observedAfter: true, announce: true).cleanupLine
        }
        XCTAssertEqual(line(.complete), .confirmed)
        XCTAssertNil(line(.notReported), "nothing reported is nothing to claim")
        for proxy in [AppDisconnectResult.ProxyCleanup.pending, .unconfirmed, .unknown] {
            XCTAssertEqual(line(proxy), .pending)
        }
        // A later answer that reports nothing keeps an earlier open drain open.
        let earlier = AppManageDisconnectRecord(result: .init(unlink: .unknown, proxyCleanup: .unknown,
                                                              localCleanup: .complete, connection: nil),
                                                observedAfter: false, announce: true)
        let later = AppManageDisconnectRecord(result: .init(unlink: .neverLinked, proxyCleanup: .notReported,
                                                            localCleanup: .complete, connection: nil),
                                              observedAfter: true, announce: true)
        XCTAssertEqual(AppManageDisconnectRecord.merge(earlier, later).result.proxyCleanup, .unknown)
    }

    func testClosingPagesKeepsThemButOpensNone() {
        let label = AppWorkspaceSnapshot.RouteLabel(values: ["en": "Page"])
        let state = AppPanelPagesPolicy.State.pages([.init(id: "page", label: label, glyph: "book", opens: true)])
        guard case let .pages(pages) = AppManagePolicy.closingPages(state) else { return XCTFail("pages kept") }
        XCTAssertEqual(pages.map(\.id), ["page"])
        XCTAssertEqual(pages.map(\.opens), [false])
        XCTAssertEqual(AppManagePolicy.closingPages(.loading), .loading)
    }

    // MARK: §4.2 confirmed-outcome rule (session over a scripted port)

    /// A scripted model: every read and write is recorded and answered from
    /// the fields below; a write leaves "the phone" only when its gate says yes.
    @MainActor
    private final class Model {
        var app: AppDescriptor
        var binding: AppManageBinding?
        var connection: AppConnectionSnapshot.Connection?
        var status: AppBotSetupStatus?
        var catalogFresh = true
        var disconnectAnswer: AppManageSend<AppDisconnectAnswer> = .failed
        var withdrawAnswer: AppManageSend<AppBotSetupStatus> = .failed
        /// Runs when a write passed its gate, before it answers (the server commits here).
        var onSend: () -> Void = {}
        /// Runs when a write is about to call its gate (a binding change at dispatch).
        var beforeGate: () -> Void = {}
        /// A connection read that waits for the test to answer it.
        var heldConnection: CheckedContinuation<AppConnectionSnapshot.Connection?, Never>?
        var holdNextConnection = false
        /// The room open now (the model's current conversation).
        var activeRoom: String? = "!room"
        /// Where the next write waits for the test to let it go: before its
        /// dispatch check (authorization suspended) or after it (the request is
        /// in flight; the server commits when it is let go).
        enum Hold { case beforeGate, inFlight }
        var holdNextWrite: Hold?
        var heldWrite: CheckedContinuation<Void, Never>?
        var log: [String] = []
        let memory = AppManageMemory()

        init(app: AppDescriptor) throws {
            self.app = app
            binding = AppManageBinding(accountGeneration: 1, accountKey: "account", appID: app.appID.rawValue,
                                       appVersionID: app.appVersionID.rawValue, roomID: "!room")
        }

        func hold(_ point: Hold) async {
            guard holdNextWrite == point else { return }
            holdNextWrite = nil
            await withCheckedContinuation { heldWrite = $0 }
        }

        func releaseWrite() {
            let held = heldWrite
            heldWrite = nil
            held?.resume()
        }

        /// Waits until a held write is parked.
        func untilWriteHeld() async {
            while heldWrite == nil { await Task.yield() }
        }

        var port: AppManagePort {
            AppManagePort(
                facts: { [unowned self] in AppManageFacts(app: self.app) },
                binding: { [unowned self] in self.binding },
                activeRoomID: { [unowned self] in self.activeRoom },
                readConnection: { [unowned self] in
                    self.log.append("read connection")
                    if self.holdNextConnection {
                        self.holdNextConnection = false
                        return await withCheckedContinuation { self.heldConnection = $0 }
                    }
                    return self.connection
                },
                readStatus: { [unowned self] in
                    self.log.append("read status")
                    return self.status
                },
                disconnect: { [unowned self] gate in
                    await self.hold(.beforeGate)
                    self.beforeGate()
                    guard gate() else { return .failed }
                    self.log.append("disconnect")
                    await self.hold(.inFlight)
                    self.onSend()
                    return self.disconnectAnswer
                },
                withdraw: { [unowned self] gate in
                    await self.hold(.beforeGate)
                    self.beforeGate()
                    guard gate() else { return .failed }
                    self.log.append("withdraw")
                    await self.hold(.inFlight)
                    self.onSend()
                    return self.withdrawAnswer
                },
                closeLocalAuthority: { [unowned self] _ in self.log.append("close pages") },
                refreshCatalog: { [unowned self] in
                    self.log.append("catalog")
                    return self.catalogFresh
                },
                memory: memory
            )
        }

        var pending: Bool { binding.map(memory.isWithdrawalPending) ?? false }
    }

    private func linkedModel(transport: String = "legacy_turn") throws -> Model {
        let model = try Model(app: try catalogApp(transport: transport))
        model.connection = try connection("linked")
        model.status = try status()
        return model
    }

    func testConfirmedDisconnectClosesPagesAtDispatchThenReadsBothAndTheCatalog() async throws {
        let model = try linkedModel()
        let session = AppManageSession(port: model.port)
        await session.reconcile()
        XCTAssertEqual(shown(session.account)?.disconnectOffered, true)
        let confirmation = try XCTUnwrap(session.confirmation(.disconnect))

        var pendingAtSend = false
        model.onSend = {
            pendingAtSend = model.pending
            model.connection = try? self.connection("unlinked", cleanup: "complete")
            model.status = try? self.status(link: "unlinked")
        }
        model.disconnectAnswer = .answered(.init(state: .unlinked, proxyCleanup: .complete))
        model.log.removeAll()
        await session.disconnect(confirmation)

        XCTAssertTrue(pendingAtSend, "the pages close once the dispatch check passed, before the answer")
        XCTAssertEqual(Array(model.log.prefix(2)), ["close pages", "disconnect"])
        XCTAssertEqual(Set(model.log.dropFirst(2)), ["read connection", "read status", "catalog"])
        XCTAssertFalse(model.pending, "a fresh catalog and status read settles the closure")
        let view = shown(session.account)
        XCTAssertEqual(view?.state, .disconnected)
        XCTAssertEqual(view?.outcome, .done)
        XCTAssertEqual(view?.cleanup, .confirmed)
        XCTAssertEqual(view?.disconnectOffered, false)
        XCTAssertEqual(session.unknownAnnouncements, 0)
    }

    func testABindingChangedBeforeConfirmSendsNothingAndReportsNothing() async throws {
        let model = try linkedModel()
        let session = AppManageSession(port: model.port)
        await session.reconcile()
        let confirmation = try XCTUnwrap(session.confirmation(.disconnect))
        model.binding = AppManageBinding(accountGeneration: 2, accountKey: "account",
                                         appID: model.app.appID.rawValue,
                                         appVersionID: model.app.appVersionID.rawValue, roomID: "!room")
        model.log.removeAll()
        await session.disconnect(confirmation)
        XCTAssertFalse(model.log.contains("disconnect"))
        XCTAssertFalse(model.log.contains("close pages"))
        XCTAssertNil(session.disconnectRecord, "nothing reported")
        XCTAssertEqual(session.unknownAnnouncements, 0)
    }

    func testABindingChangedAtDispatchSendsNothingAndTouchesNothing() async throws {
        let model = try linkedModel()
        let session = AppManageSession(port: model.port)
        await session.reconcile()
        let confirmation = try XCTUnwrap(session.confirmation(.withdraw))
        model.beforeGate = {
            model.binding = AppManageBinding(accountGeneration: 1, accountKey: "account",
                                             appID: model.app.appID.rawValue,
                                             appVersionID: "00000000-0000-4000-8000-00000000f0a2", roomID: "!room")
        }
        // No later read may settle a mark, so a mark set before the check would show.
        model.catalogFresh = false
        model.log.removeAll()
        await session.withdraw(confirmation)
        XCTAssertFalse(model.log.contains("withdraw"))
        XCTAssertFalse(model.log.contains("close pages"))
        XCTAssertFalse(model.memory.isWithdrawalPending(confirmation.binding))
        XCTAssertNil(session.withdrawRecord)
        XCTAssertEqual(session.unknownAnnouncements, 0)
    }

    /// A lost answer after the server may have committed: "couldn't confirm",
    /// then the fresh read's state; never "failed".
    func testALostDisconnectAnswerIsUnknownUntilAReadSettlesIt() async throws {
        let model = try linkedModel()
        let session = AppManageSession(port: model.port)
        await session.reconcile()
        let confirmation = try XCTUnwrap(session.confirmation(.disconnect))
        model.onSend = {
            // The server committed; the answer and the reads after it are lost.
            model.connection = nil
            model.status = nil
        }
        model.disconnectAnswer = .failed
        await session.disconnect(confirmation)
        XCTAssertEqual(session.account, .unknown(cleanup: .pending), "unknown drain stays pending")
        XCTAssertEqual(session.unknownAnnouncements, 1)
        XCTAssertTrue(model.pending, "a failed refresh keeps the pages closed")

        // Check again reads only; the fresh read shows what happened.
        model.connection = try connection("unlinked", cleanup: "complete")
        model.status = try status(link: "unlinked")
        model.log.removeAll()
        await session.reconcile()
        XCTAssertFalse(model.log.contains("disconnect"), "Check again never re-sends")
        let view = shown(session.account)
        XCTAssertEqual(view?.state, .disconnected)
        XCTAssertNil(view?.outcome, "an unknown answer is never drawn as done")
        XCTAssertEqual(view?.cleanup, .pending, "a successful read never clears an unconfirmed drain")
        XCTAssertFalse(model.pending, "the catalog and status read after the action settle it")
    }

    func testALostDisconnectWithTheOldStateReadBackIsNotDone() async throws {
        let model = try linkedModel()
        let session = AppManageSession(port: model.port)
        await session.reconcile()
        model.disconnectAnswer = .failed
        await session.disconnect(try XCTUnwrap(session.confirmation(.disconnect)))
        let view = shown(session.account)
        XCTAssertEqual(view?.state, .connected)
        XCTAssertEqual(view?.outcome, .notDone)
        XCTAssertEqual(view?.disconnectOffered, true, "offered again once a fresh read shows the old state")
    }

    func testWithdrawOutcomesAreConfirmedOrUnknown() async throws {
        let model = try linkedModel()
        let session = AppManageSession(port: model.port)
        await session.reconcile()
        // The revoke answered with consent still accepted: not a confirmation.
        model.withdrawAnswer = .answered(try status())
        await session.withdraw(try XCTUnwrap(session.confirmation(.withdraw)))
        XCTAssertEqual(shown(session.permission)?.outcome, .notDone)
        XCTAssertEqual(session.unknownAnnouncements, 1)

        model.onSend = { model.status = try? self.status(consent: "revoked") }
        model.withdrawAnswer = .answered(try status(consent: "revoked"))
        await session.withdraw(try XCTUnwrap(session.confirmation(.withdraw)))
        let view = shown(session.permission)
        XCTAssertEqual(view?.state, .withdrawn)
        XCTAssertEqual(view?.outcome, .done)
        XCTAssertEqual(view?.withdrawOffered, false)
    }

    func testAForbiddenReadIsCantCheckNeverNotConnected() async throws {
        let model = try linkedModel()
        model.connection = nil
        model.status = nil
        let session = AppManageSession(port: model.port)
        await session.reconcile()
        XCTAssertEqual(session.account, .cantCheck)
        XCTAssertEqual(session.permission, .cantCheck)
    }

    /// The pending closure survives a failed refresh and clears only on a
    /// fresh catalog and status read, whatever they say.
    func testThePendingMarkSurvivesAFailedRefresh() async throws {
        let model = try linkedModel()
        let session = AppManageSession(port: model.port)
        await session.reconcile()
        model.catalogFresh = false
        model.onSend = { model.status = try? self.status(consent: "revoked") }
        model.withdrawAnswer = .answered(try status(consent: "revoked"))
        await session.withdraw(try XCTUnwrap(session.confirmation(.withdraw)))
        XCTAssertTrue(model.pending)
        model.status = nil
        model.catalogFresh = true
        await session.reconcile()
        XCTAssertTrue(model.pending, "a failed status read does not settle it")
        model.status = try status(consent: "revoked")
        await session.reconcile()
        XCTAssertFalse(model.pending)
    }

    /// A launch still minting when Withdraw is confirmed: the phone's page
    /// authority closes at dispatch (`LiveAppModel.appContentAuthority` and
    /// `launchAppPage` read this mark), so the mint's re-check refuses it and
    /// the open sheet sees its authority change (`authorityChanged`).
    func testALaunchMintingWhenWithdrawIsConfirmedNeverOpens() async throws {
        let model = try linkedModel()
        let session = AppManageSession(port: model.port)
        await session.reconcile()
        let binding = try XCTUnwrap(model.binding)
        let authority: () -> String? = { model.memory.isWithdrawalPending(binding) ? nil : "authority" }
        let requested = authority()
        let launch = MintingLaunch()
        let mint = Task { @MainActor in
            await withCheckedContinuation { launch.resume = $0 }
            // The launch's own post-mint guard (`launchAppPage`).
            launch.landed = authority() == requested ? "launch-url" : nil
        }
        while launch.resume == nil { await Task.yield() }
        model.withdrawAnswer = .answered(try status(consent: "revoked"))
        model.catalogFresh = false
        await session.withdraw(try XCTUnwrap(session.confirmation(.withdraw)))
        launch.resume?.resume()
        await mint.value
        XCTAssertNil(launch.landed, "a launch minting across the Withdraw never opens")
        XCTAssertNil(authority(), "the sheet's authority is gone until a fresh read settles it")
    }

    @MainActor
    private final class MintingLaunch {
        var resume: CheckedContinuation<Void, Never>?
        var landed: String?
    }

    /// A read that began before the action never lands after it.
    func testAPreActionReadFinishingLateIsDropped() async throws {
        let model = try linkedModel()
        let session = AppManageSession(port: model.port)
        await session.reconcile()
        model.holdNextConnection = true
        let early = Task { @MainActor in await session.reconcile() }
        while model.heldConnection == nil { await Task.yield() }
        model.onSend = {
            model.connection = try? self.connection("unlinked", cleanup: "complete")
            model.status = try? self.status(link: "unlinked")
        }
        model.disconnectAnswer = .answered(.init(state: .unlinked, proxyCleanup: .complete))
        await session.disconnect(try XCTUnwrap(session.confirmation(.disconnect)))
        // The pre-action read answers "linked" only now.
        model.heldConnection?.resume(returning: try connection("linked"))
        await early.value
        XCTAssertEqual(shown(session.account)?.state, .disconnected)
    }

    /// Post-0630: a Bot API Withdraw is offered and sent like any other, and
    /// its outcome follows the same confirmed-or-unknown rule.
    func testBotAPIWithdrawIsSentNowThatTheplatformEnforcesIt() async throws {
        let model = try linkedModel(transport: "bot_api")
        let session = AppManageSession(port: model.port)
        await session.reconcile()
        XCTAssertEqual(shown(session.permission)?.withdrawOffered, true)
        model.onSend = { model.status = try? self.status(consent: "revoked") }
        model.withdrawAnswer = .answered(try status(consent: "revoked"))
        model.log.removeAll()
        await session.withdraw(try XCTUnwrap(session.confirmation(.withdraw)))
        XCTAssertTrue(model.log.contains("withdraw"))
        let close = try XCTUnwrap(model.log.firstIndex(of: "close pages"))
        XCTAssertLessThan(close, try XCTUnwrap(model.log.firstIndex(of: "withdraw")))
        XCTAssertEqual(session.withdrawRecord?.outcome, .confirmed)
        XCTAssertEqual(shown(session.permission)?.state, .withdrawn)
        XCTAssertEqual(shown(session.permission)?.outcome, .done)
    }

    /// A request that never passed its dispatch check (an authorization failure
    /// before sending) closes nothing; the fresh read decides what is shown.
    func testADisconnectThatNeverLeftThePhoneClosesNothing() async throws {
        let model = try linkedModel()
        var patched = model.port
        patched.disconnect = { _ in .failed }
        let undispatched = AppManageSession(port: patched)
        await undispatched.reconcile()
        await undispatched.disconnect(try XCTUnwrap(undispatched.confirmation(.disconnect)))
        XCTAssertFalse(model.log.contains("close pages"))
        XCTAssertFalse(model.pending)
        XCTAssertEqual(shown(undispatched.account)?.outcome, .notDone)
        XCTAssertNil(undispatched.disconnectRecord?.cleanupLine, "nothing left the phone: nothing to clean up")
    }

    /// The account's facts outlive one panel: a reopened panel keeps the
    /// clean-up facts but announces no outcome.
    func testAReopenedPanelKeepsCleanupFactsButAnnouncesNothing() async throws {
        let model = try linkedModel()
        let first = AppManageSession(port: model.port)
        await first.reconcile()
        model.onSend = {
            model.connection = try? self.connection("unlinked", cleanup: "pending")
            model.status = try? self.status(link: "unlinked")
        }
        model.disconnectAnswer = .answered(.init(state: .unlinked, proxyCleanup: .pending))
        await first.disconnect(try XCTUnwrap(first.confirmation(.disconnect)))
        XCTAssertEqual(shown(first.account)?.outcome, .done)

        let reopened = AppManageSession(port: model.port)
        await reopened.reconcile()
        let view = shown(reopened.account)
        XCTAssertNil(view?.outcome)
        XCTAssertEqual(view?.cleanup, .pending)
        XCTAssertEqual(view?.receipt, .pending)
        XCTAssertEqual(view?.recheck, true)
    }

    // MARK: Review R1 (Codex Sol HOLD) regressions

    /// R1 P1-1, the reviewer's scenario: a Withdraw's request is in flight; the
    /// panel is dismissed and opened again; the reopened panel's reads would
    /// answer the pre-commit state. It reads nothing, offers nothing and
    /// settles nothing; the write's own refresh then fails, and the pages stay
    /// closed.
    func testAPanelReopenedDuringAWriteNeitherReadsOffersNorSettles() async throws {
        let model = try linkedModel()
        let first = AppManageSession(port: model.port)
        await first.reconcile()
        let confirmation = try XCTUnwrap(first.confirmation(.withdraw))
        model.holdNextWrite = .inFlight
        model.withdrawAnswer = .answered(try status(consent: "revoked"))
        let write = Task { @MainActor in await first.withdraw(confirmation) }
        await model.untilWriteHeld()
        XCTAssertTrue(model.pending, "the request left the phone: the pages are closed")

        // Reopened: the server has not committed, so a read would answer "accepted".
        let reopened = AppManageSession(port: model.port)
        model.log.removeAll()
        await reopened.reconcile()
        XCTAssertTrue(model.pending, "pre-commit reads never settle the closure")
        XCTAssertFalse(model.log.contains("read status"), "nothing is read while another panel's write is out")
        XCTAssertFalse(model.log.contains("catalog"))
        XCTAssertEqual(reopened.permission, .loading)
        XCTAssertEqual(reopened.account, .loading)
        // No second destructive action off pre-commit projections.
        await reopened.withdraw(try XCTUnwrap(reopened.confirmation(.withdraw)))
        XCTAssertFalse(model.log.contains("withdraw"))
        let during = reopened.trigger

        // The server commits; the write's own refresh fails.
        model.onSend = {
            model.status = nil
            model.connection = nil
        }
        model.catalogFresh = false
        model.releaseWrite()
        await write.value
        XCTAssertTrue(model.pending, "the closure stands until a fresh catalog and status read")
        XCTAssertNotEqual(reopened.trigger, during, "the reopened panel reads again once the write is over")

        // Its next read is after the commit and may settle it.
        model.status = try status(consent: "revoked")
        model.connection = try connection("linked")
        model.catalogFresh = true
        await reopened.reconcile()
        XCTAssertFalse(model.pending)
        XCTAssertEqual(shown(reopened.permission)?.state, .withdrawn)
    }

    /// R1 P1-1: a read that was out while another panel's write began and
    /// ended may predate the commit; it never lands.
    func testAReadOutAcrossAnotherPanelsWriteIsDropped() async throws {
        let model = try linkedModel()
        let first = AppManageSession(port: model.port)
        await first.reconcile()
        let other = AppManageSession(port: model.port)
        model.holdNextConnection = true
        let early = Task { @MainActor in await other.reconcile() }
        while model.heldConnection == nil { await Task.yield() }
        // Its status read already answered "accepted", before the write.
        model.onSend = { model.status = try? self.status(consent: "revoked") }
        model.withdrawAnswer = .answered(try status(consent: "revoked"))
        await first.withdraw(try XCTUnwrap(first.confirmation(.withdraw)))
        XCTAssertEqual(shown(first.permission)?.state, .withdrawn)

        model.heldConnection?.resume(returning: try connection("linked"))
        await early.value
        if case let .state(view) = other.permission {
            XCTFail("a pre-write read landed after the write: \(view)")
        }
        await other.reconcile()
        XCTAssertEqual(shown(other.permission)?.state, .withdrawn)
        XCTAssertEqual(shown(other.permission)?.withdrawOffered, false)
    }

    /// R1 P1-2: the person moved to another room while authorization was
    /// suspended; the first room still maps to the app, so the binding is
    /// unchanged. Nothing is sent and nothing on the phone changes.
    func testARoomSwitchWhileAuthorizationIsSuspendedSendsNothing() async throws {
        let model = try linkedModel()
        let session = AppManageSession(port: model.port)
        await session.reconcile()
        let confirmation = try XCTUnwrap(session.confirmation(.disconnect))
        model.catalogFresh = false
        model.beforeGate = { model.activeRoom = "!other" }
        model.log.removeAll()
        await session.disconnect(confirmation)
        XCTAssertFalse(model.log.contains("disconnect"))
        XCTAssertFalse(model.log.contains("close pages"))
        XCTAssertFalse(model.memory.isWithdrawalPending(confirmation.binding))
        XCTAssertNil(session.disconnectRecord)
        XCTAssertEqual(session.unknownAnnouncements, 0)
        XCTAssertFalse(model.memory.isWriting(confirmation.binding), "the write's claim is released")
    }

    /// R1 P1-2: an answer from a confirmation given in another room, or that
    /// arrives after the person left the room, is dropped.
    func testAConfirmationFromARoomNoLongerOpenIsDropped() async throws {
        let model = try linkedModel()
        let session = AppManageSession(port: model.port)
        await session.reconcile()
        let confirmation = try XCTUnwrap(session.confirmation(.withdraw))
        model.activeRoom = "!other"
        model.log.removeAll()
        await session.withdraw(confirmation)
        XCTAssertFalse(model.log.contains("withdraw"))
        XCTAssertFalse(model.log.contains("close pages"))

        model.activeRoom = "!room"
        model.onSend = { model.activeRoom = "!other" }
        model.withdrawAnswer = .answered(try status(consent: "revoked"))
        await session.withdraw(try XCTUnwrap(session.confirmation(.withdraw)))
        XCTAssertNil(session.withdrawRecord, "the answer arrived in another room: nothing reported")
        XCTAssertEqual(session.unknownAnnouncements, 0)
    }

    /// R1 P1-2: a read while the dialog was open showed the link gone (same
    /// account, app and version): the old confirmation sends nothing.
    func testAnActionNoLongerOfferedWhileTheDialogWasOpenSendsNothing() async throws {
        let model = try linkedModel()
        let session = AppManageSession(port: model.port)
        await session.reconcile()
        let disconnect = try XCTUnwrap(session.confirmation(.disconnect))
        let withdraw = try XCTUnwrap(session.confirmation(.withdraw))
        model.connection = try connection("unlinked", cleanup: "complete")
        model.status = try status(consent: "revoked", link: "unlinked")
        await session.reconcile()
        model.log.removeAll()
        await session.disconnect(disconnect)
        await session.withdraw(withdraw)
        XCTAssertFalse(model.log.contains("disconnect"))
        XCTAssertFalse(model.log.contains("withdraw"))
        XCTAssertFalse(model.log.contains("close pages"))
        XCTAssertNil(session.disconnectRecord)
        XCTAssertNil(session.withdrawRecord)
    }

    /// R1 P1-2: eligibility is checked again at dispatch. A catalog refresh
    /// while authorization was suspended moved the disclosure on, so the
    /// permission is no longer the one accepted.
    func testEligibilityIsCheckedAgainAtDispatch() async throws {
        let model = try linkedModel()
        let session = AppManageSession(port: model.port)
        await session.reconcile()
        let confirmation = try XCTUnwrap(session.confirmation(.withdraw))
        let newer = try catalogApp(disclosure: 4)
        model.beforeGate = { model.app = newer }
        model.catalogFresh = false
        model.log.removeAll()
        await session.withdraw(confirmation)
        XCTAssertFalse(model.log.contains("withdraw"))
        XCTAssertFalse(model.log.contains("close pages"))
        XCTAssertFalse(model.memory.isWithdrawalPending(confirmation.binding))
    }

    /// R1 P1-3: Allowed, the revoke answers "revoked", the status read after
    /// it fails. The pre-write "Allowed" is never redrawn beside "Atum withdrew…".
    func testAConfirmedWithdrawWithAFailedReadNeverShowsAllowed() async throws {
        let model = try linkedModel()
        let session = AppManageSession(port: model.port)
        await session.reconcile()
        model.withdrawAnswer = .answered(try status(consent: "revoked"))
        model.onSend = { model.status = nil }
        await session.withdraw(try XCTUnwrap(session.confirmation(.withdraw)))
        let view = shown(session.permission)
        XCTAssertEqual(view?.state, .withdrawn, "the revoke's own answer, not the pre-write status")
        XCTAssertEqual(view?.outcome, .done)
        XCTAssertEqual(view?.stale, true, "the failed read is shown: out of date, Retry")
        XCTAssertEqual(view?.withdrawOffered, false)
    }

    /// R1 P1-3: a confirmed unlink, then the connection read (and the status
    /// read) fail. Account never says Connected beside the disconnect.
    func testAConfirmedDisconnectWithFailedReadsNeverShowsConnected() async throws {
        let model = try linkedModel()
        let session = AppManageSession(port: model.port)
        await session.reconcile()
        model.disconnectAnswer = .answered(.init(state: .unlinked, proxyCleanup: .complete))
        model.onSend = {
            model.connection = nil
            model.status = nil
        }
        await session.disconnect(try XCTUnwrap(session.confirmation(.disconnect)))
        let view = shown(session.account)
        XCTAssertEqual(view?.state, .disconnected)
        XCTAssertEqual(view?.outcome, .done)
        XCTAssertEqual(view?.stale, true)
        XCTAssertEqual(view?.disconnectOffered, false)
        XCTAssertEqual(view?.cleanup, .confirmed)
        XCTAssertEqual(session.permission, .cantCheck, "the pre-write status is not redrawn either")

        // Only the connection read fails; the status read answers.
        let other = try linkedModel()
        let second = AppManageSession(port: other.port)
        await second.reconcile()
        other.disconnectAnswer = .answered(.init(state: .unlinked, proxyCleanup: .complete))
        other.onSend = {
            other.connection = nil
            other.status = try? self.status(link: "unlinked")
        }
        await second.disconnect(try XCTUnwrap(second.confirmation(.disconnect)))
        XCTAssertEqual(shown(second.account)?.state, .disconnected)
        XCTAssertEqual(shown(second.account)?.outcome, .done)
    }

    /// R1 P1-4, the reviewer's scenario: first open, `GET …/connection` is
    /// 403 and `GET …/bot` answers `never_linked`. "Can't check", never "Not connected".
    func testAForbiddenConnectionReadWithAStatusIsCantCheck() async throws {
        let model = try linkedModel()
        model.connection = nil
        model.status = try status(consent: "required", link: "never_linked")
        let session = AppManageSession(port: model.port)
        await session.reconcile()
        XCTAssertEqual(session.account, .cantCheck)
        XCTAssertEqual(shown(session.permission)?.state, .notGiven, "the status still answers its own section")

        let botAPI = facts(try catalogApp(linkState: "never_linked", transport: "bot_api"))
        XCTAssertEqual(AppManageMapping.account(facts: botAPI,
                                                status: .ok(try status(link: "never_linked"), round: 1),
                                                connection: .failed(cached: nil), record: nil, busy: false),
                       .cantCheck, "never 'Not connected through Atum' either")
    }

    /// R1 P1-5: the pages close the moment the request passes its dispatch
    /// check, and the host observes it (`AppManageSession.pagesWithdrawn`;
    /// the sheet reads the same mark through `AppContentLaunch.withdrawn`) to
    /// close an open page sheet. A mint released afterwards opens nothing.
    func testAnOpenSheetIsToldToCloseAtDispatchAndAHeldMintOpensNothing() async throws {
        let model = try linkedModel()
        let session = AppManageSession(port: model.port)
        await session.reconcile()
        let binding = try XCTUnwrap(model.binding)
        let sheet = SheetProbe()
        withObservationTracking { _ = session.pagesWithdrawn } onChange: { sheet.told = true }
        let authority: () -> String? = { model.memory.isWithdrawalPending(binding) ? nil : "authority" }
        let requested = authority()
        let launch = MintingLaunch()
        let mint = Task { @MainActor in
            await withCheckedContinuation { launch.resume = $0 }
            launch.landed = authority() == requested ? "launch-url" : nil
        }
        while launch.resume == nil { await Task.yield() }
        model.holdNextWrite = .inFlight
        model.withdrawAnswer = .answered(try status(consent: "revoked"))
        let confirmation = try XCTUnwrap(session.confirmation(.withdraw))
        let write = Task { @MainActor in await session.withdraw(confirmation) }
        await model.untilWriteHeld()
        XCTAssertTrue(sheet.told, "the sheet is told as soon as the request leaves")
        XCTAssertTrue(session.pagesWithdrawn, "so the host closes the sheet")
        launch.resume?.resume()
        await mint.value
        XCTAssertNil(launch.landed, "the held mint opens nothing")
        model.catalogFresh = false
        model.releaseWrite()
        await write.value
    }

    private final class SheetProbe: @unchecked Sendable {
        var told = false
    }

    // MARK: Copy

    func testEveryKeyHasEnglishAndVietnameseWithTheSameArguments() throws {
        let pin = try AtumCopy()
        func resolved(_ key: AppManagePendingCopy.Key, locale: String, argument: String? = nil) throws -> String {
            if pin.contains(key.exportKey) {
                let kinds = pin.parameterKinds(key.exportKey) ?? []
                let args: [AtumCopy.Argument] = kinds.map { $0 == "number" ? .number(1) : .text(argument ?? "App") }
                return try pin.text(key.exportKey, locale: locale, arguments: args)
            }
            return AppManagePendingCopy.text(key, locale: locale, argument: argument)
        }
        for key in AppManagePendingCopy.Key.allCases {
            let english = try resolved(key, locale: "en", argument: "App")
            let vietnamese = try resolved(key, locale: "vi", argument: "App")
            XCTAssertFalse(english.isEmpty, "\(key) en")
            XCTAssertFalse(vietnamese.isEmpty, "\(key) vi")
            XCTAssertNotEqual(english, key.rawValue, "\(key) en")
            XCTAssertNotEqual(vietnamese, key.rawValue, "\(key) vi")
            XCTAssertTrue(key.exportKey.hasPrefix("src.matrix.app-bots.panel-copy.manageCopy."))
        }
        XCTAssertEqual(AppManagePendingCopy.text(.connectUnavailable, locale: "ja", argument: "App"),
                       AppManagePendingCopy.text(.connectUnavailable, locale: "en", argument: "App"),
                       "other locales read English, as on desktop")
        // The locked copy (lane L0): the dialog promises only to start closing
        // sessions; clean-up still pending says so plainly (R1 P2-2).
        XCTAssertEqual(try resolved(.disconnectConfirmBody, locale: "en", argument: "App"),
                       "Atum will end its connection to your App account and start closing the sessions Atum holds for it.")
        XCTAssertEqual(try resolved(.disconnectConfirmBody, locale: "vi", argument: "App"),
                       "Atum sẽ kết thúc kết nối với tài khoản App của bạn và bắt đầu đóng các phiên Atum đang giữ cho tài khoản đó.")
        XCTAssertTrue(try resolved(.disconnectCleanupPending, locale: "en", argument: "App")
            .hasPrefix("Clean-up is still pending."))
        // Neutral withdrawal wording (plan R3-A3): nothing promises pages or messages stop.
        for locale in AppManagePendingCopy.locales {
            for key in [AppManagePendingCopy.Key.withdrawDone, .withdrawConfirmBodyChat, .withdrawConfirmBodyPages] {
                let value = try resolved(key, locale: locale, argument: "App").lowercased()
                XCTAssertFalse(value.contains("stop"), "\(locale) \(key)")
                XCTAssertFalse(value.contains("close"), "\(locale) \(key)")
            }
        }
    }

    // MARK: Slice 1 P2 follow-ups (iOS slice 1 review R2, waived)

    /// The reviewer's case: the person confirms while an eligibility read is
    /// still out and authorization is suspended; the read then answers that
    /// the link is gone before the dispatch check runs. The check sees it:
    /// nothing is sent, the pages are not closed, nothing is reported.
    func testAnIneligibleReadLandingAfterConfirmBlocksTheStaleDispatch() async throws {
        let model = try linkedModel()
        let session = AppManageSession(port: model.port)
        await session.reconcile()
        let confirmation = try XCTUnwrap(session.confirmation(.disconnect))
        // The link ended elsewhere. A refresh starts while the dialog is open and stays out.
        model.holdNextConnection = true
        model.connection = try connection("unlinked", cleanup: "complete")
        model.status = try status(link: "unlinked")
        let refresh = Task { @MainActor in await session.reconcile() }
        while model.heldConnection == nil { await Task.yield() }
        // The person confirms on the prior (linked) value; authorization is suspended.
        model.holdNextWrite = .beforeGate
        model.catalogFresh = false
        model.log.removeAll()
        let action = Task { @MainActor in await session.disconnect(confirmation) }
        await model.untilWriteHeld()
        // The read answers before dispatch: the link is gone.
        model.heldConnection?.resume(returning: try connection("unlinked", cleanup: "complete"))
        model.heldConnection = nil
        await refresh.value
        model.releaseWrite()
        await action.value
        XCTAssertFalse(model.log.contains("disconnect"), "a stale dispatch was sent")
        XCTAssertFalse(model.log.contains("close pages"))
        XCTAssertFalse(model.memory.isWithdrawalPending(confirmation.binding))
        XCTAssertNil(session.disconnectRecord, "nothing reported")
        XCTAssertEqual(session.unknownAnnouncements, 0)
        XCTAssertFalse(model.memory.isWriting(confirmation.binding), "the write's claim is released")
        XCTAssertEqual(shown(session.account)?.state, .disconnected)
    }

    /// The same for Withdraw: a status read landing after confirmation that
    /// shows the permission already withdrawn blocks the dispatch.
    func testAnIneligibleStatusReadLandingAfterConfirmBlocksTheStaleWithdraw() async throws {
        let model = try linkedModel()
        let session = AppManageSession(port: model.port)
        await session.reconcile()
        let confirmation = try XCTUnwrap(session.confirmation(.withdraw))
        model.holdNextConnection = true
        model.status = try status(consent: "revoked")
        let refresh = Task { @MainActor in await session.reconcile() }
        while model.heldConnection == nil { await Task.yield() }
        model.holdNextWrite = .beforeGate
        model.catalogFresh = false
        model.log.removeAll()
        let action = Task { @MainActor in await session.withdraw(confirmation) }
        await model.untilWriteHeld()
        model.heldConnection?.resume(returning: try connection("linked"))
        model.heldConnection = nil
        await refresh.value
        model.releaseWrite()
        await action.value
        XCTAssertFalse(model.log.contains("withdraw"))
        XCTAssertFalse(model.log.contains("close pages"))
        XCTAssertNil(session.withdrawRecord)
        XCTAssertEqual(shown(session.permission)?.state, .withdrawn)
    }

    /// A read still out when the request leaves never lands afterwards (the
    /// agreed rule): the gate used the prior value, the action reads for itself.
    func testAReadStillOutAtDispatchStillCannotLandAfterIt() async throws {
        let model = try linkedModel()
        let session = AppManageSession(port: model.port)
        await session.reconcile()
        let confirmation = try XCTUnwrap(session.confirmation(.disconnect))
        model.holdNextConnection = true
        let refresh = Task { @MainActor in await session.reconcile() }
        while model.heldConnection == nil { await Task.yield() }
        model.onSend = {
            model.connection = try? self.connection("unlinked", cleanup: "complete")
            model.status = try? self.status(link: "unlinked")
        }
        model.disconnectAnswer = .answered(.init(state: .unlinked, proxyCleanup: .complete))
        await session.disconnect(confirmation)
        XCTAssertTrue(model.log.contains("disconnect"), "the read was still out: the prior value stands")
        model.heldConnection?.resume(returning: try connection("linked"))
        await refresh.value
        XCTAssertEqual(shown(session.account)?.state, .disconnected, "the late read never lands after dispatch")
        XCTAssertEqual(shown(session.account)?.outcome, .done)
    }

    /// Failed-read provenance: a value kept across a failed read stays stale
    /// while the next read is under way, at the dispatch check as on screen.
    func testReloadingAFailedReadKeepsItsValueStale() throws {
        let linked = try connection("linked")
        let failed = AppManageRead<AppConnectionSnapshot.Connection>.failed(cached: linked)
        XCTAssertEqual(failed.reloading, .loading(cached: linked, afterFailure: true))
        XCTAssertEqual(failed.reloading.reloading, .loading(cached: linked, afterFailure: true))
        XCTAssertEqual(failed.reloading.settled, .failed(cached: linked), "never promoted to current")
        let fresh = AppManageRead<AppConnectionSnapshot.Connection>.ok(linked, round: 3)
        XCTAssertEqual(fresh.reloading, .loading(cached: linked))
        XCTAssertEqual(fresh.reloading.settled, .ok(linked, round: -1), "the agreed pre-read fallback")
        XCTAssertEqual(AppManageRead<AppConnectionSnapshot.Connection>.loading(cached: nil).settled, .loading(cached: nil))
    }

    /// End to end: a failed refresh, then a confirmation while the next read is
    /// out. The kept value is stale, so no Disconnect is offered or sent.
    func testAConfirmationOverAReloadAfterAFailedReadSendsNothing() async throws {
        let model = try linkedModel()
        let session = AppManageSession(port: model.port)
        await session.reconcile()
        let confirmation = try XCTUnwrap(session.confirmation(.disconnect))
        model.connection = nil
        await session.reconcile()
        XCTAssertEqual(shown(session.account)?.stale, true)
        model.holdNextConnection = true
        let refresh = Task { @MainActor in await session.reconcile() }
        while model.heldConnection == nil { await Task.yield() }
        XCTAssertEqual(shown(session.account)?.disconnectOffered, false)
        model.log.removeAll()
        await session.disconnect(confirmation)
        XCTAssertFalse(model.log.contains("disconnect"))
        XCTAssertFalse(model.log.contains("close pages"))
        model.heldConnection?.resume(returning: try connection("linked"))
        await refresh.value
    }

    // MARK: Slice 5 (plan §4.4): Connect, Reconnect, Agree again

    func testConnectRowsFollowTheReachabilityGateAndNeverDisable() throws {
        let app = facts(try catalogApp(linkState: "unlinked"))
        func account(_ connection: AppManageRead<AppConnectionSnapshot.Connection>,
                     reach: Bool?) -> AppManageAccountView {
            AppManageMapping.account(facts: app, status: nil, connection: connection, record: nil, busy: false,
                                     reach: reach)
        }
        let never = shown(account(.ok(try connection("never_linked"), round: 1), reach: true))
        XCTAssertEqual(never?.connect, .init(action: .connect, reachable: true))
        let ended = shown(account(.ok(try connection("unlinked", cleanup: "complete"), round: 1), reach: true))
        XCTAssertEqual(ended?.connect, .init(action: .reconnect, reachable: true))
        let unreachable = shown(account(.ok(try connection("unlinked", cleanup: "complete"), round: 1), reach: false))
        XCTAssertEqual(unreachable?.connect, .init(action: .reconnect, reachable: false),
                       "drawn as the \"can't connect from here\" line")
        XCTAssertNil(shown(account(.ok(try connection("linked"), round: 1), reach: true))?.connect, "never while linked")
        XCTAssertNil(shown(account(.failed(cached: try connection("never_linked")), reach: true))?.connect,
                     "never from a stale value")
        XCTAssertNil(shown(account(.ok(try connection("never_linked"), round: 1), reach: nil))?.connect,
                     "nothing while the reach is unknown")
        XCTAssertEqual(account(.failed(cached: nil), reach: true), .cantCheck)

        let botAPI = facts(try catalogApp(linkState: "never_linked", transport: "bot_api"))
        let botView = shown(AppManageMapping.account(facts: botAPI, status: nil,
                                                     connection: .ok(try connection("never_linked"), round: 1),
                                                     record: nil, busy: false, reach: false))
        XCTAssertEqual(botView?.state, .notConnectedBotAPI, "the own-sign-in note is kept")
        XCTAssertEqual(botView?.connect?.reachable, false)
    }

    func testGuestStartCanRestoreConsentButCannotReconnectAnAccount() throws {
        let app = try catalogApp(linkState: "unlinked", guest: true)
        let guest = try status(consent: "revoked", link: "unlinked", guest: "start_required")
        XCTAssertEqual(AppStartPolicy.mode(for: app, status: guest), .guest)
        let account = AppManageMapping.account(facts: facts(app), status: .ok(guest, round: 1),
                                              connection: .ok(try connection("unlinked"), round: 1),
                                              record: nil, busy: false, reach: true)
        XCTAssertEqual(shown(account)?.connect, .init(action: .reconnect, reachable: false))
        for state in ["start_required", "unavailable", nil] {
            let value = try status(consent: "revoked", link: "unlinked", guest: state)
            let permission = AppManageMapping.permission(facts: facts(app), status: .ok(value, round: 1),
                                                         record: nil, busy: false, reach: true)
            XCTAssertEqual(shown(permission)?.agreeAgainReachable, state == "start_required")
        }
    }

    func testAgreeAgainFollowsTheReachabilityGate() throws {
        let app = facts(try catalogApp())
        func permission(_ status: AppManageRead<AppBotSetupStatus>, reach: Bool?) -> AppManagePermissionView {
            AppManageMapping.permission(facts: app, status: status, record: nil, busy: false, reach: reach)
        }
        XCTAssertEqual(shown(permission(.ok(try status(consent: "revoked"), round: 1), reach: true))?.agreeAgainReachable, true)
        XCTAssertEqual(shown(permission(.ok(try status(consent: "required"), round: 1), reach: true))?.agreeAgainReachable, true)
        XCTAssertEqual(shown(permission(.ok(try status(version: 2), round: 1), reach: false))?.agreeAgainReachable, false,
                       "accepted at an older disclosure is not given yet")
        XCTAssertNil(shown(permission(.ok(try status(), round: 1), reach: true))?.agreeAgainReachable, "never while allowed")
        XCTAssertNil(shown(permission(.failed(cached: try status(consent: "revoked")), reach: true))?.agreeAgainReachable)
        XCTAssertNil(shown(permission(.ok(try status(consent: "revoked"), round: 1), reach: nil))?.agreeAgainReachable)
    }

    /// Plan §4.4, iOS: the side-effect-free form of `prepareAppOnboarding`'s guard.
    func testTheReachabilityGateMirrorsTheOnboardingGuard() throws {
        func app(transport: String = "legacy_turn", disclosure: Int = 1, terms: Any? = "https://fixture.example/terms",
                 bot: Bool = true) throws -> AppDescriptor {
            var entry: [String: Any] = [
                "app": "fixture-app", "app_id": "00000000-0000-4000-8000-00000000f001",
                "app_version_id": "00000000-0000-4000-8000-00000000f0a1",
                "name": ["en": "Fixture"], "subtitle": NSNull(), "description": NSNull(), "icon": NSNull(),
                "accent": NSNull(), "affiliation": "third_party", "verified": false, "availability": "available",
                "roster_default": false, "roster_order": 1, "supported_modes": ["direct"], "has_surface": true,
                "link": ["mode": "external_account", "state": "unlinked"],
            ]
            if let terms { entry["terms_url"] = terms }
            if bot {
                entry["bot"] = [
                    "v": 1, "user_id": "@app-fixture:atumplatform.com", "handle": "fixture_bot",
                    "display_name": "Fixture",
                    "avatar": ["url": "https://cdn.atumplatform.com/apps/fixture-bot.png",
                               "sha256": String(repeating: "b", count: 64)],
                    "device_generation": 1,
                    "device": ["device_id": "FIXTURE.1", "ed25519": String(repeating: "A", count: 43),
                               "curve25519": String(repeating: "B", count: 43)],
                    "state": "active", "groups": false, "consent": "required", "disclosure_version": disclosure,
                    "open_route_id": "open", "open_shared_memory": false, "purchase_route_id": "purchase",
                    "transport_mode": transport,
                ] as [String: Any]
            }
            let body = try JSONSerialization.data(withJSONObject: ["profile": "atum.app-catalog/1", "apps": [entry]])
            return try NativeAPI.decode(AppCatalogResponse.self, from: body).apps[0]
        }
        XCTAssertTrue(AppManageReachability.onboardingReachable(try app()))
        XCTAssertFalse(AppManageReachability.onboardingReachable(try app(transport: "bot_api")),
                       "Bot API entry has no setup seam")
        XCTAssertFalse(AppManageReachability.onboardingReachable(try app(disclosure: 7)),
                       "a disclosure the phone has no reader for")
        XCTAssertFalse(AppManageReachability.onboardingReachable(try app(terms: nil)), "no legal URL")
        XCTAssertFalse(AppManageReachability.onboardingReachable(try app(terms: "http://fixture.example/terms")),
                       "a malformed legal URL fails closed")
        XCTAssertFalse(AppManageReachability.onboardingReachable(try app(bot: false)), "no bot")
        XCTAssertFalse(AppManageReachability.onboardingReachable(try app(), copyTerms: .invalid))
    }

    /// The session offers the existing flow only while it is reachable, and a
    /// finished onboarding (Connect or agreeing again) makes an open panel read again.
    func testTheSessionStartsOnboardingOnlyWhenReachableAndReadsAgainAfterIt() async throws {
        let model = try Model(app: try catalogApp(linkState: "unlinked"))
        model.connection = try connection("unlinked", cleanup: "complete")
        model.status = try status(consent: "revoked", link: "unlinked")
        var reachable = false
        var started = 0
        var revision: UInt64 = 0
        var port = model.port
        port.onboardingReachable = { reachable }
        port.beginOnboarding = { started += 1 }
        port.onboardingRevision = { revision }
        let session = AppManageSession(port: port)
        await session.reconcile()
        XCTAssertEqual(shown(session.account)?.connect, .init(action: .reconnect, reachable: false))
        XCTAssertEqual(shown(session.permission)?.agreeAgainReachable, false)
        XCTAssertNil(session.onboardingHandoff(for: .connect))
        XCTAssertEqual(started, 0)

        reachable = true
        XCTAssertEqual(shown(session.account)?.connect, .init(action: .reconnect, reachable: true))
        let start = try XCTUnwrap(session.onboardingHandoff(for: .connect))
        XCTAssertEqual(started, 0, "wait for the sheet to dismiss")
        start()
        XCTAssertEqual(started, 1)

        // Onboarding finished (the catalog facts may read the same): the trigger moves.
        let before = session.trigger
        revision &+= 1
        XCTAssertNotEqual(session.trigger, before)
        model.connection = try connection("linked")
        model.status = try status()
        model.log.removeAll()
        await session.reconcile()
        XCTAssertTrue(model.log.contains("read connection") && model.log.contains("read status"))
        XCTAssertEqual(shown(session.account)?.state, .connected)
        XCTAssertNil(shown(session.account)?.connect)
        XCTAssertNil(shown(session.permission)?.agreeAgainReachable)
    }

    func testPanelDismissalDropsOnboardingWhenRoomOrGenerationChanges() async throws {
        let model = try Model(app: try catalogApp(linkState: "unlinked"))
        model.connection = try connection("unlinked", cleanup: "complete")
        model.status = try status(consent: "revoked", link: "unlinked")
        var port = model.port
        port.onboardingReachable = { true }
        port.beginOnboarding = { XCTFail("onboarding escaped its original binding") }
        let session = AppManageSession(port: port)
        await session.reconcile()
        let reconnect = try XCTUnwrap(session.onboardingHandoff(for: .connect))
        let agree = try XCTUnwrap(session.onboardingHandoff(for: .agreeAgain))
        let bound = try XCTUnwrap(model.binding)
        model.activeRoom = "!elsewhere"
        reconnect()
        model.activeRoom = bound.roomID
        model.binding = AppManageBinding(accountGeneration: bound.accountGeneration + 1, accountKey: bound.accountKey,
                                         appID: bound.appID, appVersionID: bound.appVersionID, roomID: bound.roomID)
        await session.reconcile()
        agree()
    }
}
