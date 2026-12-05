#if os(macOS)
import Foundation
import XCTest
@testable import AtumNativeAPI

@MainActor
final class ProviderDirectIntakeTests: XCTestCase {
    func testMoonLinksSubmitsToProviderAndRecoversLostResponsesFromStatus() async throws {
        let fixture = try IntakeHTTPFixture()
        defer { fixture.stop() }
        let client = fixture.client
        let apps = try await client.apps()
        let moon = try XCTUnwrap(apps.apps.first { $0.app == "moon" })
        XCTAssertEqual(moon.bot?.transportMode, .botAPI)
        XCTAssertEqual(AppStartPolicy.action(for: moon, existingRoomID: nil), .startChat)
        let setup = try await client.appBotStatus(slug: moon.app)
        XCTAssertEqual(setup.consent.state, .required)

        let consent = try AppBotConsentRequest(disclosureVersion: 3, locale: .vietnamese)
        var gate = AppOnboardingGate(automaticallyContinue: false)
        XCTAssertFalse(gate.statusLoaded())
        await expectFailure(NativeDispatchBlocked()) {
            try await client.acceptAppBotConsent(slug: moon.app, value: consent, dispatchGate: { gate.consentStarted })
        }
        let beforeConsent = try await fixture.evidence()
        XCTAssertFalse(beforeConsent.requests.contains { $0.hasSuffix("/bot/consent") || $0.hasSuffix("/connect") })
        XCTAssertTrue(gate.startPressed())
        _ = try await client.acceptAppBotConsent(slug: moon.app, value: consent, dispatchGate: { gate.consentStarted })
        await expectFailure(NativeDispatchBlocked()) {
            try await client.providerIntakeSetup(app: moon, isCurrent: cancelledBeforeReply())
        }
        let initial = try await client.providerIntakeSetup(app: moon, isCurrent: { true })
        XCTAssertEqual(initial, .connect)
        let nonce = try AppLinkNonce(bytes: Data(repeating: 12, count: 32))
        let started = try await client.beginAppConnection(slug: moon.app, value: .init(nonce: nonce))
        let id = started.initiationID.rawValue
        let code = String(repeating: "C", count: 43)
        let returned = try XCTUnwrap(URL(string: "\(nonce.redirectURL)?code=\(code)&initiation_id=\(id)"))
        let proof = try AppLinkReturnProof.parse(returned, nonce: nonce, initiationID: started.initiationID)
        _ = try await client.confirmAppConnection(slug: moon.app, value: .init(proof: proof, disclosureVersion: 3))
        let waiting = try await client.providerIntakeSetup(app: moon, isCurrent: { true })
        XCTAssertEqual(waiting, .waiting)
        let allowed = try await client.providerIntakeSetup(app: moon, isCurrent: { true })
        XCTAssertEqual(allowed, .ready(started.initiationID))
        let ready = try await client.appBotStatus(slug: moon.app)
        XCTAssertTrue(ready.link.ready)
        XCTAssertEqual(ready.consent.state, .accepted)
        XCTAssertNil(ready.roomID)
        let initiation = started.initiationID

        let session = try await client.beginProviderIntake(app: moon, initiationID: initiation,
                                                          locale: .vietnamese, isCurrent: { true })
        let form = try requireForm(try await client.providerIntake(session, isCurrent: { true }))
        XCTAssertEqual(form.fields.map(\.name), ["preferred_name", "dob", "birth_time", "birth_city", "gender"])
        XCTAssertEqual(form.fields[0].label, "Tên gọi")
        XCTAssertEqual(form.fields.map(\.required), [true, true, false, false, true])
        XCTAssertEqual(form.fields.last?.options?.map(\.label), ["Nam", "Nữ"])
        XCTAssertEqual(form.invalidFields(in: ["dob": "2025-02-29", "birth_time": "24:15", "gender": "unknown"]),
                       ["preferred_name", "dob", "birth_time", "gender"])
        let forged = ProviderIntakeReceipt(binding: session.authority.binding,
                                         value: String(repeating: "B", count: 42) + "A")
        await expectFailure(NativeDomainClientFailure.invalidResponse) {
            try await client.completeProviderIntake(session, receipt: forged, isCurrent: { true })
        }

        var values = ["preferred_name": "Test Moon", "dob": "1900-01-01", "gender": "female"]
        await expectFailure(AppIntakeSubmissionFailure.invalid(field: "dob")) {
            try await client.submitProviderIntake(session, form: form, values: values, isCurrent: { true })
        }
        await expectFailure(NativeDispatchBlocked()) {
            try await client.submitProviderIntake(session, form: form, values: values, isCurrent: cancelledBeforeReply())
        }
        values["dob"] = "1990-01-01"
        await expectFailure(NativeDomainClientFailure.transportUnavailable) {
            try await client.submitProviderIntake(session, form: form, values: values, isCurrent: { true })
        }

        let recovered = try await client.beginProviderIntake(app: moon, initiationID: initiation,
                                                            locale: .vietnamese, resuming: session, isCurrent: { true })
        let receipt = try requireReceipt(try await client.providerIntake(recovered, isCurrent: { true }))
        await expectFailure(NativeDomainClientFailure.transportUnavailable) {
            try await client.completeProviderIntake(recovered, receipt: receipt, isCurrent: { true })
        }
        let resumed = try await client.beginProviderIntake(app: moon, initiationID: initiation,
                                                          locale: .vietnamese, resuming: recovered, isCurrent: { true })
        let sameReceipt = try requireReceipt(try await client.providerIntake(resumed, isCurrent: { true }))
        let chats = FixtureChatPort()
        let room = try await client.redeemProviderIntake(
            resumed, receipt: sameReceipt, app: moon, chats: chats,
            account: fixture.account, journal: fixture.roomStartJournal, isCurrent: { true }
        )
        let replay = try await client.completeProviderIntake(resumed, receipt: sameReceipt, isCurrent: { true })
        await expectFailure(NativeDispatchBlocked()) {
            try await client.completeProviderIntake(resumed, receipt: sameReceipt, isCurrent: cancelledBeforeReply())
        }
        XCTAssertEqual(room.rawValue, "!example:atumplatform.com")
        XCTAssertEqual(replay, .ready(room))
        XCTAssertEqual(chats.created, 1)
        XCTAssertEqual(chats.savedRooms, [room.rawValue])

        let evidence = try await fixture.evidence()
        XCTAssertEqual(evidence.errors, [])
        XCTAssertEqual(evidence.moon_writes, 1)
        XCTAssertEqual(evidence.provider_backchannel, 1)
        XCTAssertEqual(evidence.completion_attempts, 5)
        let startID = try XCTUnwrap(evidence.start_requests.first)
        XCTAssertNotEqual(startID, initiation.rawValue)
        XCTAssertEqual(evidence.start_requests, [startID, startID])
        XCTAssertEqual(evidence.provider_requests, ["GET moon", "POST moon", "POST moon", "POST moon", "GET moon", "GET moon"])
        XCTAssertFalse(evidence.requests.contains(where: { $0.hasSuffix("/bot/intake") }))
    }

    func testNovelRegistrationCanChangeItsSchemaAndLegacyNoFormAppsRemainNoForm() async throws {
        let fixture = try IntakeHTTPFixture()
        defer { fixture.stop() }
        let client = fixture.client
        let apps = try await client.apps()
        let novel = try XCTUnwrap(apps.apps.first { $0.app == "novel" })
        let session = try await client.beginProviderIntake(app: novel, initiationID: fixture.initiation,
                                                          locale: .english, isCurrent: { true })
        let form = try requireForm(try await client.providerIntake(session, isCurrent: { true }))
        XCTAssertEqual(form.fields.map(\.required), [true, false])
        XCTAssertEqual(form.fields[0].label, "What would you like to focus on?")
        XCTAssertTrue(form.invalidFields(in: ["focus": "study"]).isEmpty)
        let changed = try requireForm(try await client.submitProviderIntake(
            session, form: form, values: ["focus": "study", "daily_time": "  "], isCurrent: { true }
        ))
        XCTAssertEqual(changed.fields.map(\.name), ["focus", "due_date"])
        XCTAssertEqual(changed.schemaRevision, "alternate.2")
        XCTAssertEqual(changed.fields[0].options?.map(\.value), ["work"])
        XCTAssertEqual(changed.invalidFields(in: ["focus": "study"]), ["focus", "due_date"])

        for slug in ["andy", "skinexa"] {
            let app = try XCTUnwrap(apps.apps.first { $0.app == slug })
            XCTAssertNil(app.intakeProfile)
            let setup = try await client.appBotStatus(slug: slug)
            XCTAssertEqual(AppStartPolicy.mode(for: app, status: setup), slug == "skinexa" ? .guest : .linked)
            let status = try await client.appIntake(slug: slug)
            XCTAssertTrue(status.complete)
            XCTAssertTrue(status.fields.isEmpty)
            XCTAssertTrue(AppOnboardingPolicy.acceptsIntake(status, for: slug))
        }
        let evidence = try await fixture.evidence()
        XCTAssertEqual(evidence.errors, [])
        XCTAssertEqual(evidence.provider_requests, ["GET novel", "POST novel"])
    }

    func testRefusesUnknownProfileExpirationOriginChangesUnsupportedSchemaAndSwitchedAccount() async throws {
        let fixture = try IntakeHTTPFixture()
        defer { fixture.stop() }
        let client = fixture.client
        let apps = try await client.apps()
        for slug in ["unknown", "expired", "wrong-origin", "platform-origin", "manifest-mismatch", "noncanonical-token"] {
            let app = try XCTUnwrap(apps.apps.first { $0.app == slug })
            let expected: NativeDomainClientFailure = slug == "unknown" ? .invalidRequest : .invalidResponse
            await expectFailure(expected) {
                try await client.beginProviderIntake(app: app, initiationID: fixture.initiation,
                                                     locale: .vietnamese, isCurrent: { true })
            }
        }
        let drifting = try XCTUnwrap(apps.apps.first { $0.app == "refresh-drift" })
        let pinned = try await client.beginProviderIntake(app: drifting, initiationID: fixture.initiation,
                                                         locale: .vietnamese, isCurrent: { true })
        await expectFailure(NativeDomainClientFailure.invalidResponse) {
            try await client.beginProviderIntake(app: drifting, initiationID: fixture.initiation,
                                                 locale: .vietnamese, resuming: pinned, isCurrent: { true })
        }
        for slug in ["wrong-binding", "unknown-schema", "redirect", "novel"] {
            let app = try XCTUnwrap(apps.apps.first { $0.app == slug })
            let session = try await client.beginProviderIntake(app: app, initiationID: fixture.initiation,
                                                              locale: slug == "novel" ? .english : .vietnamese,
                                                              isCurrent: { true })
            if slug == "novel" {
                let form = try requireForm(try await client.providerIntake(session, isCurrent: { true }))
                await expectFailure(NativeDispatchBlocked()) {
                    try await client.submitProviderIntake(
                        session, form: form, values: ["focus": "study"], isCurrent: { false }
                    )
                }
            } else {
                await expectFailure(NativeDomainClientFailure.invalidResponse) {
                    try await client.providerIntake(session, isCurrent: { true })
                }
            }
        }
        let evidence = try await fixture.evidence()
        XCTAssertEqual(evidence.errors, [])
        XCTAssertEqual(evidence.provider_requests, ["GET wrong-binding", "GET unknown-schema", "GET redirect", "GET novel"])
        XCTAssertFalse(evidence.requests.contains(where: { $0.hasSuffix("/bot/intake") }))
        XCTAssertFalse(evidence.requests.contains(where: { $0.contains("redirect-target") || $0.hasSuffix("unknown/manifest") }))
    }

    func testPrelinkedSetupUsesServerInitiationAndRelinkRejectsThePriorAttempt() async throws {
        let fixture = try IntakeHTTPFixture()
        defer { fixture.stop() }
        let client = fixture.client
        let catalog = try await client.apps()
        let app = try XCTUnwrap(catalog.apps.first { $0.app == "prelinked" })
        guard case .ready(let prelinked) = try await client.providerIntakeSetup(app: app, isCurrent: { true }) else {
            throw IntakeFixtureError.unexpectedState
        }
        var gate = AppOnboardingGate(automaticallyContinue: false)
        XCTAssertTrue(gate.statusLoaded(consentAlreadyAccepted: true))
        XCTAssertFalse(gate.consentStarted)
        let first = try await client.beginProviderIntake(app: app, initiationID: prelinked,
                                                        locale: .vietnamese, isCurrent: { true })
        guard case .ready(let relinked) = try await client.providerIntakeSetup(app: app, isCurrent: { true }) else {
            throw IntakeFixtureError.unexpectedState
        }
        XCTAssertNotEqual(prelinked, relinked)
        await expectFailure(NativeDomainClientFailure.invalidResponse) {
            try await client.beginProviderIntake(app: app, initiationID: prelinked, locale: .vietnamese,
                                                 resuming: first, isCurrent: { true })
        }
        await expectFailure(NativeDomainClientFailure.invalidResponse) {
            try await client.beginProviderIntake(app: app, initiationID: relinked, locale: .vietnamese,
                                                 resuming: first, isCurrent: { true })
        }
        _ = try await client.beginProviderIntake(app: app, initiationID: relinked,
                                                locale: .vietnamese, isCurrent: { true })
        let evidence = try await fixture.evidence()
        XCTAssertFalse(evidence.requests.contains { $0.hasSuffix("/connect") || $0.hasSuffix("/bot/consent") })
    }

    func testRoomStartKeepsAmbiguousRequestIDAndRotatesOnlyAfterTerminalUnavailableAndUserRetry() async throws {
        let fixture = try IntakeHTTPFixture(terminalStart: true)
        defer { fixture.stop() }
        let client = fixture.client
        let catalog = try await client.apps()
        let moon = try XCTUnwrap(catalog.apps.first { $0.app == "moon" })
        let session = try await client.beginProviderIntake(app: moon, initiationID: fixture.initiation,
                                                          locale: .vietnamese, isCurrent: { true })
        let receipt = try requireReceipt(try await client.providerIntake(session, isCurrent: { true }))
        let chats = FixtureChatPort()
        // A new journal instance on each retry discards all in-memory Start
        // state, as reopening the app after an ambiguous request would do.
        func redeem(using client: NativeDomainClient) async throws -> MatrixRoomID {
            let fresh = try await client.beginProviderIntake(app: moon, initiationID: fixture.initiation,
                                                             locale: .vietnamese, isCurrent: { true })
            let recovered = try requireReceipt(try await client.providerIntake(fresh, isCurrent: { true }))
            XCTAssertEqual(recovered.value, receipt.value)
            return try await client.redeemProviderIntake(
                fresh, receipt: recovered, app: moon, chats: chats, account: fixture.account,
                journal: fixture.roomStartJournal, isCurrent: { true }
            )
        }
        await expectFailure(AppStartFailure.platformUnavailable(.botUnavailable)) { try await redeem(using: client) }
        let afterUnavailable = try await fixture.evidence()
        let first = try XCTUnwrap(afterUnavailable.start_requests.first)
        XCTAssertNotEqual(first, fixture.initiation.rawValue)
        XCTAssertEqual(afterUnavailable.start_requests, [first])
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.journalFile.path))
        XCTAssertEqual(chats.created, 0)

        await expectFailure(NativeDomainClientFailure.transportUnavailable) { try await redeem(using: client) }
        let afterLoss = try await fixture.evidence()
        let replacement = try XCTUnwrap(afterLoss.start_requests.last)
        XCTAssertNotEqual(replacement, first)
        XCTAssertNotEqual(replacement, fixture.initiation.rawValue)
        XCTAssertEqual(afterLoss.start_requests, [first, replacement])
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.journalFile.path))

        let reopenedClient = NativeDomainClient(testAuthorization: { _ in "fixture-atum-account" },
                                                 protocolClasses: [IntakeLoopbackProtocol.self])
        let room = try await redeem(using: reopenedClient)
        let completed = try await fixture.evidence()
        XCTAssertEqual(completed.start_requests, [first, replacement, replacement, replacement])
        XCTAssertEqual(completed.completion_attempts, 4)
        XCTAssertEqual(room.rawValue, "!example:atumplatform.com")
        XCTAssertEqual(completed.errors, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.journalFile.path))
    }

    func testLegacyAnswersStayUnsentAfterCatalogOrAccountChangeBeforeFirstSendOr401Retry() async throws {
        let fixture = try IntakeHTTPFixture()
        defer { fixture.stop() }
        let old = try NativeAPI.decode(AppIntakeStatus.self, from: Data("""
            {"complete":false,"missing":["name"],"fields":[{"name":"name","type":"text"}]}
            """.utf8))
        let draft = try AppIntakeSubmission(values: ["name": "Fixture draft"], fields: old.missingFields)
        let context = FixtureDispatchContext()
        let beforeSend = NativeDomainClient(testAuthorization: { _ in
            context.current = false
            return "fixture-atum-account"
        }, protocolClasses: [IntakeLoopbackProtocol.self])
        await expectFailure(NativeDispatchBlocked()) {
            try await beforeSend.submitAppIntake(slug: "legacy", value: draft, dispatchGate: { context.current })
        }
        let unsent = try await fixture.evidence()
        XCTAssertTrue(unsent.legacy_posts.isEmpty)

        context.current = true
        let beforeReplay = NativeDomainClient(testAuthorization: { refreshed in
            if refreshed {
                context.current = false
                return "fixture-bearer-after-switch"
            }
            return "fixture-atum-account"
        }, protocolClasses: [IntakeLoopbackProtocol.self])
        await expectFailure(NativeDispatchBlocked()) {
            try await beforeReplay.submitAppIntake(slug: "legacy", value: draft, dispatchGate: { context.current })
        }
        let evidence = try await fixture.evidence()
        XCTAssertEqual(evidence.errors, [])
        XCTAssertEqual(evidence.legacy_posts, ["Bearer fixture-atum-account"])
    }

    func testRoomStartJournalKeepsOnlyScopedIDsAndInvalidatesOnNewAttemptRelinkAndAccountSwitch() async throws {
        let fixture = try IntakeHTTPFixture(terminalStart: true)
        defer { fixture.stop() }
        let catalog = try await fixture.client.apps()
        let app = try XCTUnwrap(catalog.apps.first { $0.app == "moon" })
        let session = try await fixture.client.beginProviderIntake(app: app, initiationID: fixture.initiation,
                                                                  locale: .vietnamese, isCurrent: { true })
        let binding = session.authority.binding
        let appID = app.appID.rawValue
        let account = fixture.account
        let initial = try fixture.roomStartJournal.requestID(account: account, appID: appID, binding: binding)
        XCTAssertNotEqual(initial.uuidString.lowercased(), binding.initiationID.rawValue)
        XCTAssertEqual(initial, try fixture.roomStartJournal.requestID(account: account, appID: appID, binding: binding))
        let storedData = try Data(contentsOf: fixture.journalFile)
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: storedData) as? [String: Any])
        let apps = try XCTUnwrap(record["apps"] as? [String: [String: Any]])
        let entry = try XCTUnwrap(apps[appID])
        let storedBinding = try XCTUnwrap(entry["binding"] as? [String: Any])
        XCTAssertEqual(Set(record.keys), ["account", "apps"])
        XCTAssertEqual(Set(entry.keys), ["binding", "requestID"])
        XCTAssertEqual(Set(storedBinding.keys), ["app_version_id", "initiation_id", "link_epoch", "session_id"])

        var newSession = storedBinding
        newSession["session_id"] = "33333333-3333-4333-8333-333333333339"
        let newBinding = try NativeAPI.decode(ProviderDirectIntake.Binding.self,
            from: JSONSerialization.data(withJSONObject: newSession))
        let fresh = try fixture.roomStartJournal.requestID(account: account, appID: appID, binding: newBinding)
        XCTAssertNotEqual(initial, fresh)
        XCTAssertEqual(fresh, try fixture.roomStartJournal.requestID(account: account, appID: appID, binding: newBinding))

        let relinked = try NativeID("22222222-2222-4222-8222-222222222224")
        try fixture.roomStartJournal.reconcile(account: account, app: app, setup: .ready(relinked))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.journalFile.path))
        let afterRelink = try fixture.roomStartJournal.requestID(account: account, appID: appID, binding: newBinding)
        XCTAssertNotEqual(fresh, afterRelink)

        let switched = UUID()
        try fixture.roomStartJournal.activate(account: switched)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.journalFile.path))
        let afterSwitch = try fixture.roomStartJournal.requestID(account: switched, appID: appID, binding: newBinding)
        XCTAssertNotEqual(afterRelink, afterSwitch)
        let emptyCatalog = try NativeAPI.decode(AppCatalogResponse.self,
            from: Data(#"{"profile":"atum.app-catalog/1","apps":[]}"#.utf8))
        try fixture.roomStartJournal.reconcile(account: switched, catalog: emptyCatalog)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.journalFile.path))
    }

    func testPinnedPlatformFixturesDecodeWithTheNativeReaders() throws {
        let url = IntakeHTTPFixture.directory.appendingPathComponent("provider-direct-intake-v1.json")
        let objects = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        func data(_ key: String) throws -> Data {
            try JSONSerialization.data(withJSONObject: XCTUnwrap(objects[key]))
        }
        let authority = try NativeAPI.decode(ProviderDirectIntake.Authority.self,
                                             from: data("authority_response"), forbidden: [])
        let receipt = try requireReceipt(try readFixtureState("provider_complete", data: data))
        let room = try NativeAPI.decode(ProviderDirectIntake.Completion.self, from: data("room_response"))
        XCTAssertEqual(authority.binding, receipt.binding)
        XCTAssertEqual(room.binding, receipt.binding)
        _ = try NativeAPI.decode(ProviderDirectIntake.CompletionPending.self, from: data("room_pending"))
        let initial = try requireForm(try readFixtureState("moon_form", data: data))
        let revised = try requireForm(try readFixtureState("moon_schema_changed", data: data))
        XCTAssertEqual(initial.binding, revised.binding)
        XCTAssertNotEqual(initial.schemaRevision, revised.schemaRevision)
        XCTAssertEqual(revised.fields.last?.options?.last?.value, "unspecified")
        let setup = try NativeAPI.decode([ProviderIntakeSetupResponse].self, from: data("setup_responses"))
        XCTAssertEqual(setup.map(\.state), [.connect, .waiting, .ready(authority.binding.initiationID)])
        XCTAssertTrue(setup.allSatisfy { $0.appVersionID == authority.binding.appVersionID })
    }

    func testPendingConnectCanBeCancelledAndConfirmationOutcomesUseSetup() async throws {
        let fixture = try IntakeHTTPFixture(confirmRecovery: true)
        defer { fixture.stop() }
        let client = fixture.client
        let catalog = try await client.apps()
        let moon = try XCTUnwrap(catalog.apps.first { $0.app == "moon" })
        _ = try await client.acceptAppBotConsent(slug: moon.app,
                                                value: .init(disclosureVersion: 3, locale: .vietnamese))
        let nonce = try AppLinkNonce(bytes: Data(repeating: 8, count: 32))
        await expectFailure(NativeDispatchBlocked()) {
            try await client.beginAppConnection(slug: moon.app, value: .init(nonce: nonce),
                                                dispatchGate: cancelledBeforeReply())
        }

        var progress = ProviderIntakeLinkProgress()
        let connect = try await client.providerIntakeSetup(app: moon, isCurrent: { true })
        XCTAssertEqual(progress.observe(connect), .connect)
        func confirm(_ initiation: NativeID, nonce: AppLinkNonce) async throws {
            let code = String(repeating: "C", count: 43)
            let callback = try XCTUnwrap(URL(string: "\(nonce.redirectURL)?code=\(code)&initiation_id=\(initiation.rawValue)"))
            let proof = try AppLinkReturnProof.parse(callback, nonce: nonce, initiationID: initiation)
            try await client.confirmAppConnectionForIntake(slug: moon.app,
                value: .init(proof: proof, disclosureVersion: 3), isCurrent: { true })
        }
        // The first browser attempt gets a definitive refusal from confirm.
        // The server still reports connect, and Retry can use this same sheet.
        let first = try await client.beginAppConnection(slug: moon.app, value: .init(nonce: nonce))
        progress.beganConfirming(first.initiationID)
        try await confirm(first.initiationID, nonce: nonce)
        let disconnected = try await client.providerIntakeSetup(app: moon, isCurrent: { true })
        XCTAssertEqual(progress.observe(disconnected), .retryConnect)
        XCTAssertEqual(progress.observe(disconnected), .connect)

        // The replacement confirm commits before its HTTP reply is lost.
        let nextNonce = try AppLinkNonce(bytes: Data(repeating: 9, count: 32))
        let next = try await client.beginAppConnection(slug: moon.app, value: .init(nonce: nextNonce))
        progress.beganConfirming(next.initiationID)
        try await confirm(next.initiationID, nonce: nextNonce)
        let waiting = try await client.providerIntakeSetup(app: moon, isCurrent: { true })
        XCTAssertEqual(progress.observe(waiting), .waiting)
        let ready = try await client.providerIntakeSetup(app: moon, isCurrent: { true })
        XCTAssertEqual(progress.observe(ready), .intake(next.initiationID))
        XCTAssertEqual(progress.observe(.ready(first.initiationID)), .linkChanged)
        let evidence = try await fixture.evidence()
        XCTAssertEqual(evidence.errors, [])
    }

    func testThirdPartyDirectIntakeFailsClosedWithoutValidHTTPSLegalURLAndLegacyCutover409Surfaces() async throws {
        let fixture = try IntakeHTTPFixture()
        defer { fixture.stop() }
        let client = fixture.client

        func decodeThirdParty(slug: String,
                              appID: String = "00000000-0000-4000-8000-000000000099",
                              appVersionID: String = "00000000-0000-4000-8000-000000000001",
                              termsURL: Any?, privacyURL: Any? = nil) throws -> AppDescriptor {
            var app: [String: Any] = [
                "app": slug,
                "app_id": appID,
                "app_version_id": appVersionID,
                "name": ["en": slug.capitalized],
                "subtitle": NSNull(),
                "description": NSNull(),
                "icon": NSNull(),
                "accent": NSNull(),
                "affiliation": NSNull(),
                "verified": true,
                "availability": "available",
                "roster_default": true,
                "roster_order": 5,
                "supported_modes": ["direct"],
                "has_surface": true,
                "intake_profile": ProviderDirectIntake.profile,
                "link": ["mode": "external_account", "state": "never_linked"],
                "bot": [
                    "v": 1,
                    "user_id": "@app-\(slug):atumplatform.com",
                    "handle": "\(slug)_bot",
                    "display_name": slug.capitalized,
                    "avatar": ["url": "https://example.invalid/bot.png", "sha256": String(repeating: "0", count: 64)],
                    "device_generation": 1,
                    "device": ["device_id": "FIXTURE", "ed25519": String(repeating: "A", count: 43),
                               "curve25519": String(repeating: "B", count: 43)],
                    "state": "active",
                    "groups": false,
                    "consent": "required",
                    "disclosure_version": 1,
                    "open_route_id": "chat",
                    "open_shared_memory": false,
                    "purchase_route_id": "purchase",
                    "transport_mode": "bot_api",
                ] as [String: Any],
            ]
            if let termsURL { app["terms_url"] = termsURL }
            if let privacyURL { app["privacy_url"] = privacyURL }
            let data = try JSONSerialization.data(withJSONObject: ["profile": "atum.app-catalog/1", "apps": [app]])
            return try NativeAPI.decode(AppCatalogResponse.self, from: data).apps[0]
        }

        // Valid https:// terms_url or privacy_url is eligible.
        let validTerms = try decodeThirdParty(slug: "validterms", termsURL: "https://provider.example.invalid/terms")
        XCTAssertEqual(AppStartPolicy.action(for: validTerms, existingRoomID: nil), .startChat)
        let validPrivacy = try decodeThirdParty(slug: "validprivacy", termsURL: nil,
                                                privacyURL: "https://provider.example.invalid/privacy")
        XCTAssertEqual(AppStartPolicy.action(for: validPrivacy, existingRoomID: nil), .startChat)

        // Missing, http://, empty, or malformed URLs fail closed before any setup/authority HTTP call.
        let copyTermsURL = try XCTUnwrap(URL(string: "https://provider.example.invalid/copy-terms"))
        let blockedCases: [Any?] = [nil, "http://provider.example.invalid/terms", "", "not a url",
                                    "https://provider.example.invalid/terms#frag"]
        for raw in blockedCases {
            let blocked = try decodeThirdParty(slug: "blocked", termsURL: raw)
            XCTAssertEqual(AppStartPolicy.action(for: blocked, existingRoomID: nil), .none)
            await expectFailure(NativeDomainClientFailure.invalidRequest) {
                try await client.providerIntakeSetup(app: blocked, isCurrent: { true })
            }
            await expectFailure(NativeDomainClientFailure.invalidRequest) {
                try await client.beginProviderIntake(app: blocked, initiationID: fixture.initiation,
                                                     locale: .english, isCurrent: { true })
            }
            if raw != nil {
                // Malformed catalog legal URLs STILL fail closed before HTTP even when copyTerms is .valid.
                await expectFailure(NativeDomainClientFailure.invalidRequest) {
                    try await client.providerIntakeSetup(app: blocked, copyTerms: .valid(copyTermsURL),
                                                         isCurrent: { true })
                }
                await expectFailure(NativeDomainClientFailure.invalidRequest) {
                    try await client.beginProviderIntake(app: blocked, initiationID: fixture.initiation,
                                                         locale: .english, copyTerms: .valid(copyTermsURL),
                                                         isCurrent: { true })
                }
            }
        }

        // Invalid bundled copy terms fails closed before HTTP even when catalog terms_url is valid.
        await expectFailure(NativeDomainClientFailure.invalidRequest) {
            try await client.providerIntakeSetup(app: validTerms, copyTerms: .invalid,
                                                 isCurrent: { true })
        }
        await expectFailure(NativeDomainClientFailure.invalidRequest) {
            try await client.beginProviderIntake(app: validTerms, initiationID: fixture.initiation,
                                                 locale: .english, copyTerms: .invalid,
                                                 isCurrent: { true })
        }

        // Copy-only non-first-party app (absent catalog legal URL, valid copyTerms) passes legal gate
        // and reaches providerIntakeSetup & beginProviderIntake over HTTP.
        let catalog = try await client.apps()
        let novel = try XCTUnwrap(catalog.apps.first { $0.app == "novel" })
        let strippedNovel = try decodeThirdParty(
            slug: novel.app,
            appID: novel.appID.rawValue,
            appVersionID: novel.appVersionID.rawValue,
            termsURL: nil,
            privacyURL: nil
        )
        XCTAssertEqual(AppStartPolicy.action(for: strippedNovel, existingRoomID: nil), .none)
        XCTAssertEqual(AppStartPolicy.action(for: strippedNovel, existingRoomID: nil,
                                             copyTerms: .valid(copyTermsURL)), .startChat)
        _ = try await client.providerIntakeSetup(app: strippedNovel, copyTerms: .valid(copyTermsURL),
                                                 isCurrent: { true })
        let copySession = try await client.beginProviderIntake(
            app: strippedNovel, initiationID: fixture.initiation, locale: .english,
            copyTerms: .valid(copyTermsURL), isCurrent: { true }
        )
        XCTAssertEqual(copySession.slug, "novel")

        // First-party Moon and Andy remain allowed without catalog terms_url/privacy_url.
        let moon = try XCTUnwrap(catalog.apps.first { $0.app == "moon" })
        let andy = try XCTUnwrap(catalog.apps.first { $0.app == "andy" })
        XCTAssertNil(moon.legalURL)
        XCTAssertNil(andy.legalURL)
        XCTAssertTrue(AppOnboardingPolicy.hasRequiredLegalURL(for: moon))
        XCTAssertTrue(AppOnboardingPolicy.hasRequiredLegalURL(for: andy))

        // Server-side HTTP 409 direct_intake_required on legacy POST /bot/intake surfaces cleanly.
        let intake = try NativeAPI.decode(AppIntakeStatus.self, from: Data("""
            {"complete":false,"missing":["name"],"fields":[{"name":"name","type":"text"}]}
            """.utf8))
        let submission = try AppIntakeSubmission(values: ["name": "Fixture"], fields: intake.missingFields)
        await expectFailure(AppIntakeSubmissionFailure.directIntakeRequired) {
            try await client.submitAppIntake(slug: "cutover", value: submission, dispatchGate: { true })
        }

        let evidence = try await fixture.evidence()
        XCTAssertEqual(evidence.errors, [])
        XCTAssertFalse(evidence.requests.contains { $0.contains("/blocked/") })
    }

    private func readFixtureState(_ key: String, data: (String) throws -> Data) throws -> ProviderIntakeState {
        let response = try NativeAPI.decode(ProviderIntakeResponse.self, from: data(key))
        guard case let .state(state) = response.outcome else { throw IntakeFixtureError.unexpectedState }
        return state
    }

    /// The request may complete after the sheet closes. Each operation must
    /// check the same fence again before returning the server's result.
    private func cancelledBeforeReply() -> NativeDispatchGate {
        var isFirst = true
        return {
            defer { isFirst = false }
            return isFirst
        }
    }

    private func requireForm(_ state: ProviderIntakeState) throws -> ProviderIntakeForm {
        guard case .form(let form) = state else { throw IntakeFixtureError.unexpectedState }
        return form
    }

    private func requireReceipt(_ state: ProviderIntakeState) throws -> ProviderIntakeReceipt {
        guard case .complete(let receipt) = state else { throw IntakeFixtureError.unexpectedState }
        return receipt
    }

    private func expectFailure<E: Error & Equatable, Value>(_ expected: E, file: StaticString = #filePath,
                                                            line: UInt = #line,
                                                            _ operation: () async throws -> Value) async {
        do {
            _ = try await operation()
            XCTFail("Expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? E, expected, file: file, line: line)
        }
    }
}

@MainActor private final class FixtureDispatchContext {
    var current = true
}

@MainActor private final class FixtureChatPort: AppBotChatPort {
    var created = 0
    var savedRooms = [String]()

    func existingChat(appID: String, botUserID: String) async -> String? { nil }
    func createChat(appID: String, botUserID: String) async -> String? { nil }
    func createPlainChat(botUserID: String) async -> String? {
        created += 1
        return "!example:atumplatform.com"
    }
    func writeChatRecords(roomID: String, appID: String, botUserID: String) async { savedRooms.append(roomID) }
}

private enum IntakeFixtureError: Error {
    case noPorts, unexpectedState, unsupportedOrigin
}

@MainActor
private final class IntakeHTTPFixture {
    static var directory: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("scripts/fixtures")
    }
    struct Ports: Decodable { let atum: Int; let provider: Int }
    struct Evidence: Decodable {
        let errors: [String]
        let requests: [String]
        let provider_requests: [String]
        let moon_writes: Int
        let completion_attempts: Int
        let provider_backchannel: Int
        let legacy_posts: [String]
        let start_requests: [String]
    }

    let initiation = try! NativeID("22222222-2222-4222-8222-222222222222")
    let process = Process()
    let account = UUID()
    let journalFile = FileManager.default.temporaryDirectory
        .appendingPathComponent("atum-provider-intake-test-" + UUID().uuidString)
    var roomStartJournal: ProviderIntakeRoomStartJournal { ProviderIntakeRoomStartJournal(file: journalFile) }
    let ports: Ports
    let client: NativeDomainClient

    init(terminalStart: Bool = false, confirmRecovery: Bool = false) throws {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [Self.directory.appendingPathComponent("provider-direct-intake.py").path]
        if terminalStart { process.arguments?.append("--terminal-start") }
        if confirmRecovery { process.arguments?.append("--confirm-recovery") }
        let stdout = Pipe()
        process.standardOutput = stdout
        try process.run()
        do {
            var line = Data()
            while let byte = try stdout.fileHandleForReading.read(upToCount: 1)?.first, byte != 10 {
                line.append(byte)
                guard line.count < 256 else { throw IntakeFixtureError.noPorts }
            }
            ports = try JSONDecoder().decode(Ports.self, from: line)
        } catch {
            process.terminate()
            throw error
        }
        IntakeLoopbackProtocol.setPorts(ports)
        client = NativeDomainClient(testAuthorization: { _ in "fixture-atum-account" },
                                    protocolClasses: [IntakeLoopbackProtocol.self])
    }

    func stop() {
        process.terminate()
        process.waitUntilExit()
        try? FileManager.default.removeItem(at: journalFile)
    }

    func evidence() async throws -> Evidence {
        let url = URL(string: "http://127.0.0.1:\(ports.atum)/fixture/evidence")!
        let (data, _) = try await URLSession.shared.data(from: url)
        return try JSONDecoder().decode(Evidence.self, from: data)
    }
}

/// The production client still builds and validates canonical HTTPS URLs.
/// This existing test seam maps only the two fixture origins to local TCP
/// listeners and reports the HTTP status under the original URL.
private final class IntakeLoopbackProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var ports: IntakeHTTPFixture.Ports?
    private let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)

    static func setPorts(_ ports: IntakeHTTPFixture.Ports) {
        lock.withLock { self.ports = ports }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let ports = Self.lock.withLock({ Self.ports }),
              var target = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return fail()
        }
        let port: Int
        switch (target.scheme, target.host, target.port) {
        case ("https", "api.atumplatform.com", nil): port = ports.atum
        case ("https", "provider.example.invalid", ports.provider): port = ports.provider
        default: return fail()
        }
        target.scheme = "http"
        target.host = "127.0.0.1"
        target.port = port
        var input = request
        input.url = target.url
        if let stream = request.httpBodyStream, request.httpBody == nil {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4_096)
            var body = Data()
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count >= 0 else { return fail() }
                if count == 0 { break }
                body.append(contentsOf: buffer.prefix(count))
            }
            input.httpBody = body
        }
        session.dataTask(with: input) { [weak self] data, response, error in
            guard let self else { return }
            if let error {
                self.client?.urlProtocol(self, didFailWithError: error)
                return
            }
            guard let http = response as? HTTPURLResponse,
                  let logical = HTTPURLResponse(url: url, statusCode: http.statusCode, httpVersion: "HTTP/1.1",
                                                headerFields: http.allHeaderFields as? [String: String]) else {
                return self.fail()
            }
            self.client?.urlProtocol(self, didReceive: logical, cacheStoragePolicy: .notAllowed)
            if let data { self.client?.urlProtocol(self, didLoad: data) }
            self.client?.urlProtocolDidFinishLoading(self)
        }.resume()
    }

    override func stopLoading() { session.invalidateAndCancel() }

    private func fail() { client?.urlProtocol(self, didFailWithError: IntakeFixtureError.unsupportedOrigin) }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
#endif
