import AtumChat
import CryptoKit
import Foundation
import MatrixRustSDK
import Network
import Security
import XCTest
@testable import AtumExtensionCore
@testable import AtumMobile
@testable import AtumNativeAPI

@MainActor
final class MatrixSecurityTests: XCTestCase {
    #if DEBUG
    func testSDKOAuthVoidSaveCannotInstallAnUnconfirmedSession() {
        let session = Session(accessToken: "synthetic-access", refreshToken: "synthetic-refresh",
            userId: "@synthetic:example.org", deviceId: "EXAMPLEDEVICE", homeserverUrl: "https://example.org/",
            oauthData: nil, slidingSyncVersion: .unstable)
        let delegate = MatrixLiveSessionDelegate(session: nil)
        XCTAssertThrowsError(try delegate.retrieveSessionFromKeychain(userId: session.userId))
        delegate.saveSessionInKeychain(session: session)
        XCTAssertThrowsError(try delegate.retrieveSessionFromKeychain(userId: session.userId))
        XCTAssertThrowsError(try delegate.confirmInitialSession(session))
    }

    func testSDKOAuthStageWriteFailureStopsBeforeTokenInstallation() async throws {
        let keychain = FixtureSignOutKeychain(failedAddService: OIDCRevocationJournal.service)
        let custody = try makeSDKTokenCustody(keychain: keychain)
        let session = Session(accessToken: "fixture-access", refreshToken: "fixture-refresh",
            userId: "@synthetic:example.org", deviceId: "FIXTUREDEVICE", homeserverUrl: "https://example.org/",
            oauthData: nil, slidingSyncVersion: .unstable)
        var installed: Session?
        do {
            // The SDK's exchange tests exercise this same callback before
            // setting session tokens. Inject only the Keychain write failure.
            try await custody.stage(attemptId: custody.attemptID.uuidString,
                                    accessToken: session.accessToken, refreshToken: session.refreshToken)
            installed = session
        } catch OAuthError.CustodyFailed {}
        XCTAssertNil(installed)
        XCTAssertFalse(custody.matches(session))
        XCTAssertTrue(keychain.isEmpty)
    }

    func testSDKOAuthStageRejectsReadbackMismatch() async throws {
        let keychain = FixtureSignOutKeychain(mismatchedReadbackService: OIDCRevocationJournal.service)
        let custody = try makeSDKTokenCustody(keychain: keychain)
        do {
            try await custody.stage(attemptId: custody.attemptID.uuidString,
                                    accessToken: "fixture-access", refreshToken: "fixture-refresh")
            XCTFail("Staging accepted mismatched bytes")
        } catch OAuthError.CustodyFailed {}
        XCTAssertEqual(keychain.values(service: OIDCRevocationJournal.service).count, 1)
        XCTAssertFalse(try OIDCRevocationJournal(operations: keychain).hasPendingRevocations())
    }

    func testSDKOAuthEndpointMismatchStopsWithZeroRequests() async throws {
        try await exerciseSDKOAuthCallback(mismatchedEndpoint: true)
    }

    func testSDKOAuthJournalFailureStopsWithZeroRequests() async throws {
        try await exerciseSDKOAuthCallback(mismatchedEndpoint: false)
    }

    #if ATUM_MATRIX_SDK_COMBINED_OAUTH
    func testCombinedSDKOAuthCallbackRequiresValidatedEndpointAndDurableJournal() async throws {
        try await exerciseSDKOAuthCallback(mismatchedEndpoint: true, combined: true)
        try await exerciseSDKOAuthCallback(mismatchedEndpoint: false, combined: true)
    }

    private func tlsServer(trace: LoopbackTrace? = nil) throws -> SecurityFixtureHomeserver {
        let environment = ProcessInfo.processInfo.environment
        try XCTSkipUnless(environment["ATUM_RC3_LOOPBACK_PKCS12"] != nil,
            "Run scripts/test-rc3-combined-oauth.sh with a disposable simulator and a Debug build-for-testing")
        let encoded = try XCTUnwrap(environment["ATUM_RC3_LOOPBACK_PKCS12"])
        let identityData = try XCTUnwrap(Data(base64Encoded: encoded))
        var imported: CFArray?
        let options: [String: Any] = [kSecImportExportPassphrase as String: "loopback-fixture",
                                      kSecImportToMemoryOnly as String: true]
        XCTAssertEqual(SecPKCS12Import(identityData as CFData, options as CFDictionary, &imported), errSecSuccess)
        let item = try XCTUnwrap((imported as? [[String: Any]])?.first)
        let identity = try XCTUnwrap(item[kSecImportItemIdentity as String])
        guard CFGetTypeID(identity as CFTypeRef) == SecIdentityGetTypeID() else {
            throw MatrixCustodyFailure.invalidIdentity
        }
        let tlsIdentity = try XCTUnwrap(sec_identity_create(identity as! SecIdentity))
        let issuer = try XCTUnwrap(URL(string: MASProduction.issuer))
        return try SecurityFixtureHomeserver(oauthIssuer: issuer, tlsIdentity: tlsIdentity, trace: trace)
    }

    func testPublishedCombinedOAuthAdmissionAndInterruptedCleanup() async throws {
        let server = try tlsServer()
        defer { server.stop() }
        let endpoint = try await server.start()
        let origin = try XCTUnwrap(URL(string: endpoint))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let script = try AuthStageTransport()
        script.setOnline(true)
        let pinned = try await MASProduction.metadata(using: script.transport)
        // Only the SDK's authorization and token URLs use the TLS listener.
        // Every app-side MAS/Matrix proof and revocation uses this test's URLProtocol.
        let metadata = MASMetadata(issuer: pinned.issuer, authorizationEndpoint: origin.appendingPathComponent("authorize"),
            tokenEndpoint: origin.appendingPathComponent("token"), jwksURI: pinned.jwksURI,
            revocationEndpoint: pinned.revocationEndpoint, signingAlgorithms: pinned.signingAlgorithms)
        let clients = try MASProduction.clients(combinedMatrixGrant: true)

        try await exercisePublishedCombinedOAuth(server: server, endpoint: endpoint, root: root.appendingPathComponent("sign-in"),
            metadata: metadata, clients: clients, script: script, interrupted: false)
        try await exercisePublishedCombinedOAuth(server: server, endpoint: endpoint, root: root.appendingPathComponent("cleanup"),
            metadata: metadata, clients: clients, script: script, interrupted: true)
        XCTAssertEqual(server.oauthTokenPosts, 3)
        XCTAssertEqual(server.oauthWhoamiCalls, 1)
        XCTAssertEqual(script.callCount(metadata.jwksURI), 1)
        XCTAssertEqual(script.callCount(MASHTTP.domainMeURL), 1)
        XCTAssertEqual(script.callCount(MASHTTP.matrixBindingURL), 1)
        XCTAssertEqual(script.callCount(MatrixAuthenticatedDevice.whoamiURL), 1)
    }

    @MainActor private struct PullFixture {
        let model: LiveAppModel
        let matrix: LiveMatrixSession
        let delegate: MatrixLiveSessionDelegate
        let marker: OIDCInstallationMarker
        let store: MatrixSessionKeychain
        let domain: NativeDomainClient
        var runtime: MatrixLiveRuntime { matrix.runtime }
    }

    private func pullFixture(_ server: SecurityFixtureHomeserver, combined: Bool = true,
                             observeSDK: Bool = true, ttl: TimeInterval = 300) async throws -> PullFixture {
        let endpoint = try await server.start()
        let origin = try XCTUnwrap(URL(string: endpoint))
        let script = try AuthStageTransport()
        script.setOnline(true)
        let pinned = try await MASProduction.metadata(using: script.transport)
        let metadata = MASMetadata(issuer: pinned.issuer, authorizationEndpoint: pinned.authorizationEndpoint,
            tokenEndpoint: origin.appendingPathComponent("token"), jwksURI: pinned.jwksURI,
            revocationEndpoint: pinned.revocationEndpoint, signingAlgorithms: pinned.signingAlgorithms)
        let clients = try MASProduction.clients(combinedMatrixGrant: combined)
        let delegate = MatrixLiveSessionDelegate(session: nil)
        let client = try await ClientBuilder().homeserverUrl(url: endpoint)
            .disableWellKnownLookup(disableWellKnownLookup: true).setOauthTokenRefresher(refresher: delegate)
            .autoEnableCrossSigning(autoEnableCrossSigning: false).autoEnableBackups(autoEnableBackups: false)
            .slidingSyncVersionBuilder(versionBuilder: .unstable).build()
        let session = Session(accessToken: "fixture-PHONE", refreshToken: nil, userId: "@me:example.org",
            deviceId: "PHONE", homeserverUrl: endpoint, oauthData: #"{"client_id":"\#(clients.matrix)"}"#,
            slidingSyncVersion: .unstable)
        try await client.restoreSession(session: session)
        try client.activateExternalOauthRefresh()
        await client.encryption().waitForE2eeInitializationTasks()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let marker = OIDCInstallationMarker(testDirectory: directory)
        let installation = try marker.createForExplicitSignIn(generation: UUID())
        let envelope = try await custodyEnvelope(client: client, clients: clients, metadata: metadata,
                                                 installation: installation, ttl: ttl)
        let keychain = FixtureSignOutKeychain()
        var item = MatrixCustodyRecord.match
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        item[kSecValueData as String] = try JSONEncoder().encode(envelope)
        XCTAssertEqual(keychain.add(item), errSecSuccess)
        let lock = directory.appendingPathComponent("refresh.lock")
        let reader = MatrixSessionReader(clients: clients, metadata: metadata, operations: keychain)
        let ticket = try reader.loadCurrent()
        let store = MatrixSessionKeychain(generation: ticket.generation, clients: clients, metadata: metadata,
            operations: keychain, refreshLockURL: lock)
        let runtime = try MatrixLiveRuntime(loopbackClient: client, ticket: ticket, reader: reader, sessionStore: store,
            recoverySaveStore: MatrixRecoverySaveStore(ticket: ticket, operations: FixtureReceiptKeychain()),
            recoveryOperations: MatrixRecoveryOperationGate(), marker: marker, refreshDelegate: delegate)
        let recovery = MatrixRecoveryKeychain(operations: keychain)
        let directories = MatrixStoreDirectory(testRoot: directory.appendingPathComponent("matrix"))
        if ttl == 5 {
            let paths = try directories.createPrepared(generation: installation.generation)
            for name in ["matrix-sdk-state.sqlite3", "matrix-sdk-crypto.sqlite3"] {
                try Data([1]).write(to: paths.data.appendingPathComponent(name))
            }
            _ = try recovery.prepare(session: ticket, sessionStore: store, marker: marker) {
                try MatrixRecoveryInput(recoveryKey: "Test Recovery", keyID: "fixture",
                    metadataJSON: #"{"algorithm":"m.secret_storage.v1.aes-hmac-sha2","iv":"AAAAAAAAAAAAAAAAAAAAAA","mac":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"}"#)
            }
        }
        let local = LocalSignOutCoordinator(marker: marker, directories: directories, keychain: keychain,
                                             journalDirectory: directory.appendingPathComponent("signout"))
        let model = LiveAppModel(marker: marker, recovery: recovery, localSignOut: local,
            strandedArchive: StrandedSessionArchive(marker: marker, operations: keychain, refreshLockURL: lock))
        let domain = OIDCDomainKeychain(generation: ticket.generation, clients: clients, metadata: metadata,
                                       operations: keychain)
        let matrix = try model.installRefreshFixture(runtime: runtime, installation: installation, store: store,
                                                     domain: domain, observeSDK: observeSDK)
        return PullFixture(model: model, matrix: matrix, delegate: delegate, marker: marker, store: store,
            domain: NativeDomainClient(combinedStore: store, marker: marker, isCurrent: { true },
                                       authority: runtime.refreshAuthority))
    }

    func testPublishedPullRotatesInPlaceAcrossSwiftAndRust() async throws {
        let trace = LoopbackTrace()
        let server = try tlsServer(trace: trace)
        defer { server.stop() }
        // Emit the fixture timeline only on early exit. Preserve the original error.
        var finished = false
        defer { if !finished { print(trace.report()) } }
        let fixture = try await pullFixture(server, ttl: 5)
        let client = fixture.runtime.client
        defer { fixture.runtime.retireRefresh() }
        let room = "!room:example.org"
        let context = RoomContext(kind: .person, ownUserID: "@me:example.org")
        let conversation = LiveConversationStore(info: ConversationRoomInfo(roomID: room, title: "Loopback",
            context: context, knownNames: [:], catalogBotUserIDs: [], languageCode: "en"))
        await conversation.attach(source: ScriptedTimelineSource(script: ScriptedScript(
            name: room, title: "Loopback", context: context,
            initial: [ChatItem(id: "fixture", kind: .message, body: "Hello")], steps: [], names: [:])))
        fixture.model.attachRefreshFixtureConversation(conversation)
        let generation = conversation.timelineGeneration
        let search = try fixture.matrix.companySearchEndpoint()
        let probes = [PullResourceProtocol.self]
        let drive = try DriveClient(serverURL: XCTUnwrap(URL(string: "https://drive.atum.test")),
                                    domainClient: fixture.domain, protocolClasses: probes)
        let work = NativeDomainClient(testAuthorization: { _ in try await fixture.domain.authorize() },
                                      protocolClasses: probes)
        let tunnel = WorkMobileSyncClient(protocolClasses: probes)
        let owner = try NativeID("11111111-1111-4111-8111-111111111111")
        let agent = try NativeID("22222222-2222-4222-8222-222222222222")
        let scope = AgentScreenScope(ownerPrincipal: owner, ownerUserID: "@me:example.org", deviceID: "PHONE",
                                     roomID: room, agentPrincipal: agent)
        // Stop at the WebSocket boundary. Reuse this prepared control attempt
        // across rotations to catch a token captured during preparation.
        var screenReads = [String]()
        let screen = AgentScreenWebSocketTransport(scope: scope, accessToken: {
            screenReads.append(try await fixture.runtime.accessToken())
            throw CancellationError()
        }, cleanupToken: {
            screenReads.append(try XCTUnwrap(fixture.runtime.refreshAuthority).stored())
            throw CancellationError()
        })
        let control = try await screen.prepareControl(session: agent, revision: 1)
        var captureHeaders = [[String?]]()
        let capture = CaptureIntakeClient(matrix: fixture.matrix, isCurrent: { true }, transport: { request in
            captureHeaders.append(["Authorization", "X-Atum-Matrix-Authorization"].map {
                request.value(forHTTPHeaderField: $0)
            })
            return (Data(), 204)
        })
        for index in 1...3 {
            trace.begin(iteration: index)
            server.requireRotation(index)
            if index > 1 { try await Task.sleep(for: .milliseconds(5100)) }
            if index == 3 {
                let domainLed = try await fixture.domain.authorize()
                XCTAssertEqual(domainLed, "fixture-access-3")
            }
            let reads = (0..<(index == 2 ? 12 : 0)).map { _ in Task { try await fixture.domain.authorize() } }
            trace.note("profile-call")
            try await client.setDisplayName(name: "Loopback")
            trace.note("profile-done")
            let expected = "fixture-access-\(index)"
            for read in reads {
                let value = try await read.value
                XCTAssertEqual(value, expected)
            }
            XCTAssertTrue(fixture.runtime.client === client)
            try fixture.runtime.requireCurrent()
            XCTAssertEqual(try client.session().accessToken, expected)
            XCTAssertNil(try client.session().refreshToken)
            let copied = try fixture.delegate.retrieveSessionFromKeychain(userId: "@me:example.org")
            XCTAssertEqual(copied.accessToken, expected)
            XCTAssertNil(copied.refreshToken)
            XCTAssertEqual(server.oauthTokenPosts, index)
            let personal = try await drive.personalDrive()
            XCTAssertEqual(personal.id, "drive-\(index)")
            let hosts = try await work.fetchWorkMobileSyncHosts()
            XCTAssertEqual(hosts.revision, "rev-\(index)")
            let assertion = try await work.mintWorkMobileSyncAssertion(targetDeviceServiceId: owner.rawValue)
            XCTAssertEqual(assertion.assertion, "assertion-\(index)")
            _ = try await tunnel.exchangeDesktopPeer(originURL: XCTUnwrap(URL(string: assertion.endpoint)),
                                                     assertion: assertion.assertion)
            _ = try? await control.open()
            _ = try? await control.status()
            XCTAssertEqual(Array(screenReads.suffix(2)), [expected, expected])
            let page = try MatrixHomeserverHTTP.appendingQueryItems([.init(name: "next_batch", value: String(index))],
                                                                     to: search.url)
            let response = try await MatrixHomeserverHTTP.sendAuthorized(acceptedStatuses: [200], replaySafe: true,
                protocolClasses: probes, dispatchGate: { (try? search.stillCurrent()) != nil }, authorize: search.authorize
            ) { try MatrixHomeserverHTTP.makeRequest(url: page, method: "POST", accessToken: $0, body: Data("{}".utf8)) }
            XCTAssertEqual(response.body, Data("page-\(index)".utf8))
            try await capture.register(roomID: room)
            XCTAssertEqual(captureHeaders.last, ["Bearer " + expected, "Bearer " + expected])
            do { _ = try await fixture.domain.accountConnections(.poll); XCTFail("5 s TTL failed the poll margin") }
            catch {}
            XCTAssertEqual(server.uniqueGrants, index)
            XCTAssertEqual(server.oauthTokenPosts, index)
            XCTAssertTrue(fixture.model.conversation === conversation)
            XCTAssertEqual(conversation.timelineGeneration, generation, "Timeline detached during rotation")
            XCTAssertFalse(fixture.matrix.rosterAuthorizationWithdrawn)
        }
        let fresh = try fixture.store.localTeardownTicket(matching: fixture.runtime.ticket, marker: fixture.marker)
        XCTAssertEqual(fresh.session.refreshToken, "fixture-refresh-3")
        XCTAssertEqual(fixture.model.currentRecoveryKey(), "Test Recovery")
        fixture.model.markRecoveryKeySaved()
        XCTAssertTrue(fixture.model.recoveryKeySavedOnThisPhone)
        let result = await fixture.model.signOut(confirmedRecoverySaved: true)
        guard case .signedOut = result else { return XCTFail("Rotated custody blocked local sign-out") }
        XCTAssertNil(try fixture.marker.load())
        XCTAssertEqual(server.oauthTokenPosts, 3)
        finished = true
    }

    func testPublishedPullConfirmsRefusalOnce() async throws {
        for mode in 0...3 {
            let server = try tlsServer()
            defer { server.stop() }
            server.requireRotation(1, soft: mode == 1, failure: 400)
            let fixture = try await pullFixture(server, observeSDK: mode < 2)
            let rejected = MatrixBearerRejection(accessToken: "fixture-PHONE")
            do {
                if mode == 3 { _ = try await fixture.domain.authorize(rejecting: rejected) }
                else { try await fixture.runtime.client.setDisplayName(name: "Loopback") }
                XCTFail("Invalid grant authorized a request")
            } catch {}
            await waitFor { fixture.model.confirmedSessionEnds == 1 }
            let confirmation = try XCTUnwrap(server.refusalTime)
            XCTAssertLessThan(confirmation.duration(to: .now), .seconds(2))
            XCTAssertTrue(fixture.matrix.rosterAuthorizationWithdrawn)
            XCTAssertEqual(server.oauthTokenPosts, 1)
            await waitFor { fixture.runtime.isPaused }
            XCTAssertEqual(fixture.model.confirmedSessionEnds, 1)
        }
    }

    func testPublishedPullTransientAndLegacy() async throws {
        for mode in 0...2 {
            let server = try tlsServer()
            defer { server.stop() }
            let fixture = try await pullFixture(server, combined: mode != 0)
            defer { fixture.runtime.retireRefresh() }
            server.requireRotation(mode == 2 ? 2 : 1, failure: mode == 1 ? 503 : nil)
            do {
                try await fixture.runtime.client.setDisplayName(name: "Loopback")
                XCTAssertEqual(mode, 0)
            } catch { XCTAssertNotEqual(mode, 0) }
            if mode == 0 {
                XCTAssertFalse(fixture.runtime.ticket.usesCombinedGrant)
                XCTAssertEqual(try fixture.runtime.client.session().accessToken, "fixture-access-1")
                do { _ = try await fixture.domain.authorize(); XCTFail("Used legacy grant for domain") } catch {}
            }
            try fixture.runtime.requireCurrent()
            XCTAssertEqual(server.oauthTokenPosts, 1)
            XCTAssertFalse(fixture.matrix.rosterAuthorizationWithdrawn)
            XCTAssertEqual(fixture.model.confirmedSessionEnds, 0)
        }
    }

    func testPublishedPullFencesReplacementAndAllowsVerifiedAbort() async throws {
        let server = try tlsServer()
        defer { server.stop() }
        let fixture = try await pullFixture(server)
        defer { fixture.runtime.retireRefresh() }
        let owner = try XCTUnwrap(fixture.runtime.refreshAuthority)
        let user = fixture.runtime.ticket.session.userID
        let rejected = MatrixBearerRejection(accessToken: "fixture-PHONE")
        owner.suspend()
        do { _ = try await owner.accessToken(rejecting: rejected); XCTFail("Spent during preflight") }
        catch { XCTAssertFalse(owner.confirmedRefusal) }
        XCTAssertEqual(server.oauthTokenPosts, 0)
        try owner.reopen()
        XCTAssertEqual(try owner.stored(), "fixture-PHONE")
        server.requireRotation(1, failure: 400, hold: true)
        let request = Task { try await fixture.runtime.client.setDisplayName(name: "Loopback") }
        await waitFor { server.oauthTokenPosts == 1 }
        let old = try XCTUnwrap(fixture.marker.load())
        try fixture.marker.remove(old)
        let replacement = try fixture.marker.createForExplicitSignIn(generation: UUID())
        server.releaseTokenResponse()
        _ = await request.result
        await owner.drain()
        XCTAssertThrowsError(try fixture.delegate.retrieveSessionFromKeychain(userId: user))
        XCTAssertThrowsError(try fixture.runtime.requireCurrent())
        XCTAssertThrowsError(try owner.reopen())
        XCTAssertEqual(try fixture.marker.load(), replacement)
        XCTAssertFalse(owner.confirmedRefusal)
        XCTAssertFalse(fixture.matrix.rosterAuthorizationWithdrawn)
        XCTAssertEqual(fixture.model.confirmedSessionEnds, 0)
        XCTAssertEqual(server.oauthTokenPosts, 1)
    }

    func testPublishedPullRetiresWhileDispatched() async throws {
        let server = try tlsServer()
        defer { server.stop() }
        server.requireRotation(1, hold: true)
        let fixture = try await pullFixture(server)
        let client = fixture.runtime.client
        let request = Task { try await client.setDisplayName(name: "Loopback") }
        await waitFor { server.oauthTokenPosts == 1 }
        request.cancel()
        fixture.runtime.retireRefresh()
        server.releaseTokenResponse()
        await fixture.runtime.refreshAuthority?.drain()
        _ = await request.result
        XCTAssertEqual(try fixture.store.resume(marker: fixture.marker).session.accessToken, "fixture-access-1")
        XCTAssertEqual(try client.session().accessToken, "fixture-PHONE")
        XCTAssertThrowsError(try fixture.delegate.retrieveSessionFromKeychain(userId: "@me:example.org"))
        XCTAssertEqual(server.oauthTokenPosts, 1)
        XCTAssertEqual(fixture.model.confirmedSessionEnds, 0)
        XCTAssertFalse(fixture.matrix.rosterAuthorizationWithdrawn)
    }

    private func exercisePublishedCombinedOAuth(server: SecurityFixtureHomeserver, endpoint: String, root: URL,
                                                metadata: MASMetadata, clients: MASPublicClients,
                                                script: AuthStageTransport, interrupted: Bool) async throws {
        let label = interrupted ? "cleanup" : "admission"
        let device = interrupted ? "CLEANUPDEVICE" : "FIXTUREDEVICE"
        let access = "fixture-\(label)-access", refresh = "fixture-\(label)-refresh", code = "fixture-\(label)-code"
        let keychain = FixtureSignOutKeychain()
        let marker = OIDCInstallationMarker(testDirectory: root)
        let installation = try marker.createForExplicitSignIn(generation: UUID())
        let exchanges = MatrixSDKExchangeStore(operations: keychain)
        let journal = OIDCRevocationJournal(operations: keychain)
        let custody = MatrixSDKTokenCustody(journal: journal, exchanges: exchanges, installation: installation,
            marker: marker, clients: clients, metadata: metadata)
        let reader = MatrixSessionReader(clients: clients, metadata: metadata, operations: keychain)
        let delegate = MatrixLiveSessionDelegate(session: nil)
        func makeClient() async throws -> Client {
            let builder = ClientBuilder().homeserverUrl(url: endpoint)
                .disableWellKnownLookup(disableWellKnownLookup: true)
            return try await (interrupted ? builder.disableAutomaticTokenRefresh()
                : builder.setOauthTokenRefresher(refresher: delegate))
                .autoEnableCrossSigning(autoEnableCrossSigning: false).autoEnableBackups(autoEnableBackups: false)
                .slidingSyncVersionBuilder(versionBuilder: .unstable).build()
        }
        let client = try await makeClient()
        let authorization = try await CombinedSDKAuthorization(deviceID: device, clientID: clients.matrix)
            .makeAuthorization(on: client, metadata: metadata)
        let (url, state, nonce) = try MASProduction.checkedCombinedAuthorizationURL(authorization.loginUrl(),
            deviceID: device, endpoint: metadata.authorizationEndpoint)
        let fields = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        let challenge = try XCTUnwrap(fields.first { $0.name == "code_challenge" }?.value)
        let token = try script.combinedIDToken(nonce: nonce, code: code, bearer: access, metadata: metadata)
        server.registerOAuthCode(code, response: .init(challenge: challenge, clientID: clients.matrix, deviceID: device,
            access: access, refresh: refresh, idToken: token, interruptFirstPost: interrupted))
        var callback = try XCTUnwrap(URLComponents(url: MASPublicClients.callback, resolvingAgainstBaseURL: false))
        callback.queryItems = [.init(name: "state", value: state), .init(name: "code", value: code),
                               .init(name: "iss", value: metadata.issuer)]
        let callbackURL = try XCTUnwrap(callback.url)
        XCTAssertThrowsError(try client.session())
        XCTAssertNoThrow(try reader.requireAbsent())

        if interrupted {
            do {
                _ = try await custody.exchangeCombined(client: client, callback: callbackURL, nonce: nonce, transport: script.transport)
                return XCTFail("The interrupted token POST admitted a session")
            } catch OAuthError.CustodyTokenExchangeFailed {}
            XCTAssertEqual(server.oauthTokenPosts, 2)
            XCTAssertThrowsError(try client.session())
            XCTAssertNoThrow(try reader.requireAbsent())
            XCTAssertFalse(try journal.containsSDKAttempt(custody.attemptID))
            var exchange = try XCTUnwrap(exchanges.pending()).exchangeForRecovery()
            XCTAssertTrue(exchange.cleanupOnly)
            XCTAssertEqual(exchange.authorizationCode, code)
            // Model the restart after RC3's three-minute retry window without a sleep.
            let elapsed = UInt64(Date().timeIntervalSince1970 * 1_000) - 181_000
            exchange.authorizationStartedAtMs = elapsed
            exchange.lastPreparedAtMs = elapsed
            try await custody.write(attemptId: exchange.attemptId, exchange: exchange)
            XCTAssertTrue(try marker.archiveForSignInAgain(id: installation.id))
            try exchanges.finishSignOut(revocations: journal)
            XCTAssertNil(try exchanges.pending())
            let restarted = MatrixSDKExchangeStore(operations: keychain)
            let restartedJournal = OIDCRevocationJournal(operations: keychain)
            let archived = try XCTUnwrap(restarted.archived(custody.attemptID))
            let replacement = try marker.createForExplicitSignIn(generation: UUID())
            let cleanup = MatrixSDKTokenCustody(journal: restartedJournal, exchanges: restarted, archived: archived,
                                               clients: clients, metadata: metadata)
            let recovery = try await makeClient()
            let result = try await recovery.recoverLostOauthExchange(exchange: archived.exchangeForRecovery(),
                tokenEndpoint: metadata.tokenEndpoint.absoluteString, clientId: clients.matrix,
                redirectUri: MASPublicClients.callback.absoluteString, custody: cleanup, journal: cleanup)
            XCTAssertEqual(result, .stagedForCleanup)
            XCTAssertThrowsError(try recovery.session())
            XCTAssertNil(try restarted.archived(archived.attemptID))
            XCTAssertTrue(try restartedJournal.hasStagedSDKGrant(attempt: archived.attemptID,
                generation: installation.generation, clientID: clients.matrix))
            XCTAssertFalse(try restartedJournal.hasPendingRevocations())
            try restartedJournal.reconcileSDKGrants(excluding: restarted.archivedAttempts(),
                                                   admittingGeneration: replacement.generation)
            XCTAssertTrue(try restartedJournal.hasPendingRevocations())
            script.install([metadata.revocationEndpoint: .init(status: 503)])
            await restartedJournal.drain(using: script.transport, metadata: metadata)
            XCTAssertEqual(script.revocationCalls, 2)
            XCTAssertTrue(try restartedJournal.hasPendingRevocations())
            script.install([metadata.revocationEndpoint: .init(status: 200)])
            let retryJournal = OIDCRevocationJournal(operations: keychain)
            await retryJournal.drain(using: script.transport, metadata: metadata)
            XCTAssertEqual(script.revocationCalls, 4)
            XCTAssertFalse(try retryJournal.containsSDKAttempt(archived.attemptID))
            XCTAssertEqual(try marker.load(), replacement)
            XCTAssertNoThrow(try reader.requireAbsent())
            return
        }

        try script.prepareCombinedProof(clients: clients, device: device, meStatus: 200)
        let verified = try await custody.exchangeCombined(client: client, callback: callbackURL, nonce: nonce,
                                                          transport: script.transport)
        let session = try client.session()
        XCTAssertTrue(custody.matches(session))
        XCTAssertEqual(session.accessToken, access)
        XCTAssertEqual(session.refreshToken, refresh)
        XCTAssertEqual(session.userId, "@me:example.org")
        XCTAssertEqual(session.deviceId, device)
        XCTAssertEqual(URL(string: session.homeserverUrl)?.host, "127.0.0.1")
        XCTAssertEqual(session.slidingSyncVersion, .unstable)
        XCTAssertNil(try exchanges.pending())
        XCTAssertNoThrow(try reader.requireAbsent())
        // Keep the app's production homeserver pin for the app custody proof.
        // The SDK's own whoami goes to the loopback homeserver with the issued bearer.
        let grant = MatrixSDKGrant(accessToken: session.accessToken, refreshToken: try XCTUnwrap(session.refreshToken),
            userID: session.userId, deviceID: session.deviceId, homeserver: MatrixAuthenticatedDevice.homeserver,
            clientID: clients.matrix)
        let store = MatrixSessionKeychain(generation: installation.generation, clients: clients, metadata: metadata,
            operations: keychain, refreshLockURL: root.appendingPathComponent("refresh.lock"))
        let prepared = try await store.prepareCombinedSDKGrant(grant, verified: verified, deviceID: device,
            passphrase: try store.reserveSDKStore(marker: marker), marker: marker, using: script.transport)
        XCTAssertThrowsError(try reader.loadCurrent()) {
            XCTAssertEqual($0 as? MatrixCustodyFailure, .interruptedPreparation)
        }
        let encryption = client.encryption()
        await encryption.waitForE2eeInitializationTasks()
        let curve = await encryption.curve25519Key(), ed = await encryption.ed25519Key()
        _ = try store.commitPrepared(prepared.ticket, marker: marker, curve25519: XCTUnwrap(curve), ed25519: XCTUnwrap(ed))
        XCTAssertEqual(try reader.loadCurrent().session.accessToken, access)
        try client.activateExternalOauthRefresh()
        XCTAssertNil(try client.session().refreshToken)
        client.retireExternalOauthRefresh()
        try journal.reconcileSDKGrants()
        XCTAssertFalse(try journal.containsSDKAttempt(custody.attemptID))
        XCTAssertEqual(script.revocationCalls, 0)
    }
    #endif

    func testCombinedSDKSignInCanRetryRefusalAndReoffersAccountChoiceAfterSignOut() async throws {
        #if ATUM_MATRIX_SDK_COMBINED_OAUTH
        let issuer = try XCTUnwrap(URL(string: "https://127.0.0.1/"))
        let server = try SecurityFixtureHomeserver(oauthIssuer: issuer)
        #else
        let server = try SecurityFixtureHomeserver()
        #endif
        defer { server.stop() }
        let endpoint = try await server.start()
        #if ATUM_MATRIX_SDK_COMBINED_OAUTH
        let sdk = try await ClientBuilder().homeserverUrl(url: endpoint)
            .disableWellKnownLookup(disableWellKnownLookup: true).disableAutomaticTokenRefresh().build()
        let sdkMetadata = MASMetadata(issuer: issuer.absoluteString,
            authorizationEndpoint: issuer.appendingPathComponent("authorize"),
            tokenEndpoint: issuer.appendingPathComponent("token"), jwksURI: issuer.appendingPathComponent("keys"),
            revocationEndpoint: issuer.appendingPathComponent("revoke"), signingAlgorithms: ["ES256"])
        #endif
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let marker = OIDCInstallationMarker(testDirectory: root.appendingPathComponent("identity"))
        let directories = MatrixStoreDirectory(testRoot: root.appendingPathComponent("matrix"))
        let lock = root.appendingPathComponent("refresh.lock")
        let keychain = FixtureSignOutKeychain()
        let revocations = OIDCRevocationJournal(operations: keychain)
        let exchanges = MatrixSDKExchangeStore(operations: keychain)
        let archive = StrandedSessionArchive(marker: marker, operations: keychain, refreshLockURL: lock)
        let signOut = LocalSignOutCoordinator(marker: marker, directories: directories, keychain: keychain,
            journalDirectory: root.appendingPathComponent("signout"), revocations: revocations)
        let script = try AuthStageTransport()
        script.setOnline(true)
        let productionClients = try MASProduction.clients(combinedMatrixGrant: true)
        let metadata = try await MASProduction.metadata(using: script.transport)
        var states = Set<String>()
        var challenges = Set<String>()
        var nonces = Set<String>()
        var devices = Set<String>()
        var attempts = 0
        var cancelNextAuthorization = true
        let fixture = LiveAppModel.AuthFixture(transport: script.transport,
            reader: { MatrixSessionReader(clients: $0, metadata: $1, operations: keychain) },
            stores: { generation, clients, metadata in
                (MatrixSessionKeychain(generation: generation, clients: clients, metadata: metadata,
                                       operations: keychain, refreshLockURL: lock),
                 OIDCDomainKeychain(generation: generation, clients: clients, metadata: metadata, operations: keychain))
            },
            signIn: { _, _ in preconditionFailure("Combined sign-in attempted legacy browser authorization") },
            prepare: { prepared, store, reader, onReadyWrite in
                let paths = try directories.createPrepared(generation: prepared.generation)
                for name in ["matrix-sdk-state.sqlite3", "matrix-sdk-crypto.sqlite3"] {
                    try Data([1]).write(to: paths.data.appendingPathComponent(name))
                }
                let client = try await self.fixtureClient(endpoint, device: prepared.session.deviceID,
                                                          autoCrossSigning: false, oauth: true)
                let encryption = client.encryption()
                await encryption.waitForE2eeInitializationTasks()
                let curve = await encryption.curve25519Key(), ed = await encryption.ed25519Key()
                let ready = try store.commitPrepared(prepared, marker: marker, curve25519: XCTUnwrap(curve),
                                                      ed25519: XCTUnwrap(ed), onReadyWrite: onReadyWrite)
                return try MatrixLiveRuntime(loopbackClient: client, ticket: ready, reader: reader, sessionStore: store,
                    recoverySaveStore: MatrixRecoverySaveStore(ticket: ready, operations: keychain),
                    recoveryOperations: MatrixRecoveryOperationGate(), marker: marker)
            },
            resume: { _, _, _, _ in throw MatrixCustodyFailure.recoveryRequired })
        let model = LiveAppModel(marker: marker, recovery: MatrixRecoveryKeychain(operations: keychain),
            localSignOut: signOut, strandedArchive: archive, authFixture: fixture, oidcRevocations: revocations,
            sdkMatrixLoginPilot: true, combinedSDKGrantFixture: { request, custody in
                XCTAssertEqual(request.clientID, productionClients.matrix)
                XCTAssertTrue(request.ephemeral)
                #if ATUM_MATRIX_SDK_COMBINED_OAUTH
                let authorization = try await request.makeAuthorization(on: sdk, metadata: sdkMetadata)
                let (url, state, nonce) = try MASProduction.checkedCombinedAuthorizationURL(authorization.loginUrl(),
                    deviceID: request.deviceID, endpoint: sdkMetadata.authorizationEndpoint)
                await sdk.abortOauthAuth(authorizationData: authorization)
                let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
                let fields = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
                XCTAssertEqual(fields["prompt"], "select_account")
                XCTAssertNil(fields["login_hint"])
                XCTAssertEqual(fields["scope"],
                    "openid urn:matrix:client:api:* urn:matrix:client:device:\(request.deviceID) urn:atum:account")
                XCTAssertEqual(fields["code_challenge_method"], "S256")
                XCTAssertTrue(challenges.insert(try XCTUnwrap(fields["code_challenge"])).inserted)
                #else
                let flow = try OIDCFlows().begin(.domain, clients: productionClients, metadata: metadata)
                let state = flow.state, nonce = flow.nonce
                XCTAssertTrue(challenges.insert(OIDCFlows.challenge(flow.verifier)).inserted)
                #endif
                XCTAssertTrue(states.insert(state).inserted)
                XCTAssertTrue(devices.insert(request.deviceID).inserted)
                XCTAssertTrue(nonces.insert(nonce).inserted)

                if cancelNextAuthorization {
                    cancelNextAuthorization = false
                    throw MASWebAuthFailure.cancelled
                }
                attempts += 1
                try script.prepareCombinedProof(clients: productionClients, device: request.deviceID,
                                                meStatus: attempts == 1 ? 401 : 200)
                let access = "fixture-combined-access-\(attempts)"
                let refresh = "fixture-combined-refresh-\(attempts)"
                let pending = try self.pendingExchange(attempt: custody.attemptID, metadata: metadata, clientID: request.clientID)
                try await custody.write(attemptId: pending.attemptId, exchange: pending)
                try await custody.stage(attemptId: pending.attemptId, accessToken: access, refreshToken: refresh)
                try await custody.write(attemptId: pending.attemptId, exchange: nil)
                let verified = try await script.verifyCombinedIdentity(nonce: nonce, code: pending.authorizationCode,
                                                                      bearer: access, metadata: metadata)
                let grant = MatrixSDKGrant(accessToken: access, refreshToken: refresh, userID: "@me:example.org",
                    deviceID: request.deviceID, homeserver: MatrixAuthenticatedDevice.homeserver, clientID: request.clientID)
                return (grant, verified)
            }, sdkMatrixExchanges: exchanges)
        let reader = fixture.reader(productionClients, metadata)
        await model.bootstrap()
        script.setOnline(false)
        await model.signIn()
        XCTAssertEqual(model.stage, .signedOut(.network))
        XCTAssertNil(try marker.load())
        XCTAssertNil(try exchanges.pending())
        XCTAssertNoThrow(try reader.requireAbsent())

        script.setOnline(true)
        script.install([AuthStageProtocol.matrixMetadataURL: .init(status: 404)])
        await model.signIn()
        guard case .signedOut(.some(_)) = model.stage else {
            return XCTFail("Refused metadata should return to Welcome with a notice")
        }
        XCTAssertTrue(states.isEmpty)
        XCTAssertNil(try marker.load())
        XCTAssertNil(try exchanges.pending())
        XCTAssertNoThrow(try reader.requireAbsent())
        XCTAssertTrue(keychain.values(service: OIDCRevocationJournal.service).isEmpty)

        script.restoreMatrixMetadata()
        await model.signIn()
        XCTAssertEqual(model.stage, .signedOut(.cancelled))
        XCTAssertEqual(states.count, 1)
        XCTAssertNil(try marker.load())
        XCTAssertNil(try exchanges.pending())
        XCTAssertNoThrow(try reader.requireAbsent())

        await model.signIn()
        XCTAssertEqual(model.stage, .signedOut(.refused))
        XCTAssertNoThrow(try reader.requireAbsent())
        XCTAssertNil(try marker.load(), "The pre-custody refusal must remove its installation marker")
        XCTAssertNil(try exchanges.pending())
        XCTAssertEqual(script.callCount(MASHTTP.matrixBindingURL), 0)
        await model.signIn()
        for attempt in 2...3 {
            XCTAssertEqual(attempts, attempt)
            guard case .signedIn = model.stage else { return XCTFail("Combined sign-in failed") }
            XCTAssertEqual(try reader.loadCurrent().session.accessToken, "fixture-combined-access-\(attempt)")
            XCTAssertTrue(keychain.values(service: OIDCDomainKeychain.service).isEmpty)
            let installation = try XCTUnwrap(marker.load())
            let captureRoomKey = CaptureRegistrationCache.key(for: installation.generation)
            UserDefaults.standard.set("!cached-capture:test", forKey: captureRoomKey)
            defer { UserDefaults.standard.removeObject(forKey: captureRoomKey) }
            guard case .signedOut = await model.signOut(confirmedRecoverySaved: false) else {
                return XCTFail("Combined sign-out failed")
            }
            XCTAssertNil(UserDefaults.standard.object(forKey: captureRoomKey))
            XCTAssertNoThrow(try reader.requireAbsent())
            XCTAssertNil(try marker.load())
            XCTAssertNil(try exchanges.pending())
            if attempt == 2 { await model.signIn() }
        }
        XCTAssertEqual(model.stage, .signedOut(nil))
        XCTAssertEqual(script.callCount(MASHTTP.matrixBindingURL), 2)
    }

    func testCombinedStatusRetryRefreshRefusalStartsFreshSignIn() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        var freshAttempts = 0
        let fixture = try await makeStatusRecoveryFixture(root: root, combined: true, meStatus: 401,
            freshSignIn: { _ in
                freshAttempts += 1
                throw MASWebAuthFailure.cancelled
            })
        fixture.script.install([
            fixture.metadata.tokenEndpoint: .init(status: 400, body: Data(#"{"error":"invalid_grant"}"#.utf8))
        ])

        await fixture.model.bootstrap()
        XCTAssertEqual(fixture.model.stage, .recoveryRequired)
        XCTAssertEqual(fixture.script.tokenCalls, 0)
        let needsConfirmation = await fixture.model.retryFromStatus()

        XCTAssertFalse(needsConfirmation)
        XCTAssertEqual(fixture.script.tokenCalls, 1)
        XCTAssertEqual(fixture.script.callCount(MASHTTP.domainMeURL), 1)
        XCTAssertEqual(freshAttempts, 1)
        XCTAssertNil(try fixture.marker.load())
    }

    func testCombinedStatusRetryWithRefusedSuccessorStartsFreshSignInWithoutAnotherRefresh() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        var freshAttempts = 0
        let fixture = try await makeStatusRecoveryFixture(root: root, combined: true, meStatus: 401,
            freshSignIn: { _ in
                freshAttempts += 1
                throw MASWebAuthFailure.cancelled
            })
        let reply = Data(#"{"token_type":"Bearer","access_token":"fixture-successor-access","refresh_token":"fixture-successor-refresh","expires_in":300}"#.utf8)
        fixture.script.install([fixture.metadata.tokenEndpoint: .init(status: 200, body: reply)])

        await fixture.model.bootstrap()
        XCTAssertEqual(fixture.model.stage, .recoveryRequired)
        await fixture.model.retryFromStatus()
        XCTAssertEqual(fixture.model.stage, .recoveryRequired)
        XCTAssertEqual(fixture.script.tokenCalls, 1)
        XCTAssertEqual(fixture.script.callCount(MASHTTP.domainMeURL), 2)

        let needsConfirmation = await fixture.model.retryFromStatus()
        XCTAssertFalse(needsConfirmation)
        XCTAssertEqual(fixture.script.tokenCalls, 1)
        XCTAssertEqual(fixture.script.callCount(MASHTTP.domainMeURL), 2)
        XCTAssertEqual(freshAttempts, 1)
        XCTAssertNil(try fixture.marker.load())
    }

    func testStatusSignOutClearsPhoneApprovalsAfterFailedRestoreAndRetryForBothGrants() async throws {
        let owner = "@me:example.org", device = "PHONE"
        for (combined, legacyMatrixItem) in [(true, false), (false, false), (true, true), (false, true)] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: root) }
            let registrations = try PhoneApprovalRegistrationStore(file: root.appendingPathComponent("registrations.json"))
            let revocations = try PhoneRevocationQueue(file: root.appendingPathComponent("revocations.json"))
            let server = PhoneApprovalScriptedServer(owner: owner)
            let vault = PhoneApprovalSoftwareKeyVault()
            let approvals = PhoneApprovalLifecycle(server: server, vault: vault, registrations: registrations,
                                                    revocations: revocations)
            _ = try await approvals.setUp(owner: owner, identity: .init(userID: owner, deviceID: device,
                fingerprint: String(repeating: "c", count: 43)), device: .init(displayName: "iPhone", osVersion: "26.0",
                authentication: .passcodeOnly), reason: "Turn on phone approvals")
            let registration = await registrations.registration(owner: owner)
            let registrationID = try XCTUnwrap(registration?.deviceServiceId)
            XCTAssertEqual(vault.keyCount, 2)
            await server.set(offline: true)
            let fixture = try await makeStatusRecoveryFixture(root: root, combined: combined, meStatus: 503,
                legacyMatrixItem: legacyMatrixItem,
                cleanup: { actualOwner, settings, actualDevice, client in
                    XCTAssertEqual(actualOwner, owner)
                    XCTAssertEqual(actualDevice, device)
                    XCTAssertNil(settings)
                    XCTAssertNil(client)
                    return await approvals.signOut(owner: actualOwner, matrixDeviceID: actualDevice, hasClient: false)
                })

            await fixture.model.bootstrap()
            XCTAssertEqual(fixture.model.stage, .recoveryRequired)
            fixture.script.setOnline(false)
            await fixture.model.retryFromStatus()
            XCTAssertEqual(fixture.model.stage, .recoveryRequired)
            vault.failDeletes = true
            guard case .failed = await fixture.model.signOutFromStatus(confirmedRecoverySaved: false) else {
                return XCTFail("Sign-out released custody while approval keys still existed")
            }
            XCTAssertNotNil(try fixture.marker.load())
            XCTAssertEqual(vault.keyCount, 2)
            vault.failDeletes = false
            guard case .signedOut = await fixture.model.signOutFromStatus(confirmedRecoverySaved: false) else {
                return XCTFail("Contextless sign-out failed")
            }

            XCTAssertEqual(vault.keyCount, 0)
            let remaining = await registrations.registration(owner: owner)
            let pending = await approvals.pendingRevocations(owner: owner)
            XCTAssertNil(remaining)
            XCTAssertEqual(pending, [registrationID])
            XCTAssertNil(try fixture.marker.load())
        }
    }

    private func makeStatusRecoveryFixture(root: URL, combined: Bool, meStatus: Int, legacyMatrixItem: Bool = false,
        freshSignIn: LiveAppModel.SDKMatrixLoginFixture? = nil,
        cleanup: @escaping LiveAppModel.PhoneApprovalCleanup = { _, _, _, _ in
            PhoneApprovalSignOutResult(keysDeleted: true, revocationRecorded: false, serverRevoked: false,
                                       unresolvedAttempt: false, keysSuffice: true)
        }) async throws -> (model: LiveAppModel, marker: OIDCInstallationMarker, script: AuthStageTransport, metadata: MASMetadata) {
        let marker = OIDCInstallationMarker(testDirectory: root.appendingPathComponent("identity"))
        let installation = try marker.createForExplicitSignIn(generation: UUID())
        let keychain = FixtureSignOutKeychain()
        let lock = root.appendingPathComponent("refresh.lock")
        let archive = StrandedSessionArchive(marker: marker, operations: keychain, refreshLockURL: lock)
        let script = try AuthStageTransport()
        script.setOnline(true)
        let clients = try MASProduction.clients(combinedMatrixGrant: combined)
        let metadata = try await MASProduction.metadata(using: script.transport)
        let device = "PHONE"
        try script.prepareCombinedProof(clients: clients, device: device, meStatus: meStatus)
        let session = MatrixStoredSession(userID: "@me:example.org", deviceID: device,
            homeserver: MatrixAuthenticatedDevice.homeserver, clientID: clients.matrix,
            accessToken: "fixture-status-access", refreshToken: "fixture-status-refresh",
            expiresAt: Date().addingTimeInterval(300))
        let key = String(Data(repeating: 42, count: 32).base64EncodedString().dropLast())
        let envelope = MatrixCustodyRecord.Envelope(version: 1, installationID: installation.id,
            generation: installation.generation, issuer: metadata.issuer, subject: "fixture", session: session,
            passphrase: Data(repeating: 42, count: 32).base64EncodedString(), phase: .ready,
            deviceKeys: .init(curve: key, ed: key), sdkOAuth: combined ? true : nil,
            sdkRevocationEndpoint: combined ? metadata.revocationEndpoint : nil)
        let item = MatrixCustodyRecord.match.merging([
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: try JSONEncoder().encode(envelope)
        ]) { _, new in new }
        XCTAssertEqual(keychain.add(item), errSecSuccess)
        if legacyMatrixItem {
            var legacy = item
            legacy[kSecAttrAccount as String] = UUID().uuidString
            legacy[kSecValueData as String] = Data([0])
            XCTAssertEqual(keychain.add(legacy), errSecSuccess)
        }
        let fixture = LiveAppModel.AuthFixture(transport: script.transport,
            reader: { MatrixSessionReader(clients: $0, metadata: $1, operations: keychain) },
            stores: { generation, clients, metadata in
                (MatrixSessionKeychain(generation: generation, clients: clients, metadata: metadata,
                                       operations: keychain, refreshLockURL: lock),
                 OIDCDomainKeychain(generation: generation, clients: clients, metadata: metadata, operations: keychain))
            },
            signIn: { _, _ in preconditionFailure("Unexpected legacy browser authorization") },
            prepare: { _, _, _, _ in throw MatrixCustodyFailure.recoveryRequired },
            resume: { _, _, _, _ in throw MatrixCustodyFailure.recoveryRequired })
        let model = LiveAppModel(marker: marker, recovery: MatrixRecoveryKeychain(operations: keychain),
            localSignOut: nil, strandedArchive: archive, authFixture: fixture,
            sdkMatrixLoginFixture: freshSignIn, phoneApprovalCleanup: cleanup)
        return (model, marker, script, metadata)
    }

    private func exerciseSDKOAuthCallback(mismatchedEndpoint: Bool, combined: Bool = false) async throws {
        let issuer = try XCTUnwrap(URL(string: "https://127.0.0.1/"))
        let server = try SecurityFixtureHomeserver(oauthIssuer: issuer)
        defer { server.stop() }
        let endpoint = try await server.start()
        let client = try await ClientBuilder().homeserverUrl(url: endpoint)
            .disableWellKnownLookup(disableWellKnownLookup: true).disableAutomaticTokenRefresh().build()
        let clients = try MASProduction.clients(combinedMatrixGrant: combined)
        let callback = MASPublicClients.callback
        let metadata = MASMetadata(issuer: issuer.absoluteString, authorizationEndpoint: issuer.appendingPathComponent("authorize"),
            tokenEndpoint: issuer.appendingPathComponent(mismatchedEndpoint ? "different-token" : "token"),
            jwksURI: issuer.appendingPathComponent("keys"),
            revocationEndpoint: issuer.appendingPathComponent("revoke"), signingAlgorithms: ["ES256"])
        let config = OAuthConfiguration(clientName: "Atum", redirectUri: callback.absoluteString,
            clientUri: issuer.absoluteString, logoUri: nil, tosUri: nil, policyUri: nil,
            staticRegistrations: [issuer.absoluteString: clients.matrix])
        let device = "FIXTUREDEVICE"
        let authorization: OAuthAuthorizationData
        #if ATUM_MATRIX_SDK_COMBINED_OAUTH
        if combined {
            authorization = try await CombinedSDKAuthorization(deviceID: device, clientID: clients.matrix)
                .makeAuthorization(on: client, metadata: metadata)
        } else {
            authorization = try await client.urlForOauth(oauthConfiguration: config, prompt: nil, loginHint: nil,
                                                         deviceId: device, additionalScopes: ["openid"])
        }
        #else
        authorization = try await client.urlForOauth(oauthConfiguration: config, prompt: nil, loginHint: nil,
                                                     deviceId: device, additionalScopes: ["openid"])
        #endif
        let authorizationURL = try XCTUnwrap(URLComponents(string: authorization.loginUrl()))
        let state = try XCTUnwrap(authorizationURL.queryItems?.first { $0.name == "state" }?.value)
        var response = try XCTUnwrap(URLComponents(url: callback, resolvingAgainstBaseURL: false))
        response.queryItems = [URLQueryItem(name: "state", value: state), URLQueryItem(name: "code", value: "fixture-code")]
        let callbackURL = try XCTUnwrap(response.url)
        let keychain = FixtureSignOutKeychain(failedAddService: mismatchedEndpoint ? nil : MatrixSDKExchangeStore.service)
        let custody = try makeSDKTokenCustody(keychain: keychain, configuration: (clients, metadata))
        let beforeCallback = server.requestCount
        #if ATUM_MATRIX_SDK_COMBINED_OAUTH
        let script = combined ? try AuthStageTransport() : nil
        script?.setOnline(true)
        #endif
        do {
            #if ATUM_MATRIX_SDK_COMBINED_OAUTH
            if let script {
                let nonce = try XCTUnwrap(authorizationURL.queryItems?.first { $0.name == "nonce" }?.value)
                _ = try await custody.exchangeCombined(client: client, callback: callbackURL, nonce: nonce,
                                                        transport: script.transport)
            } else {
                try await custody.exchange(client: client, callback: callbackURL)
            }
            #else
            try await custody.exchange(client: client, callback: callbackURL)
            #endif
            XCTFail("SDK accepted an exchange with a failed precondition")
        } catch let error as OAuthError {
            XCTAssertEqual(error, mismatchedEndpoint ? .EndpointMismatch : .CustodyFailed)
        }
        #if ATUM_MATRIX_SDK_COMBINED_OAUTH
        if let script { XCTAssertEqual(script.callCount(metadata.jwksURI), 0) }
        #endif
        XCTAssertEqual(server.requestCount - beforeCallback, 0)
        XCTAssertThrowsError(try client.session())
        XCTAssertTrue(keychain.isEmpty)
    }

    func testSDKExchangeJournalReadbackReloadAndClear() async throws {
        let keychain = FixtureSignOutKeychain()
        let custody = try makeSDKTokenCustody(keychain: keychain)
        var exchange = try pendingExchange(attempt: custody.attemptID)
        try await custody.write(attemptId: exchange.attemptId, exchange: exchange)
        let stored = try XCTUnwrap(keychain.values(service: MatrixSDKExchangeStore.service).first)
        XCTAssertEqual(stored[kSecAttrAccessGroup as String] as? String, OIDCDomainKeychain.accessGroup)
        XCTAssertEqual(stored[kSecAttrAccessible as String] as? String, kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
        XCTAssertEqual(stored[kSecAttrSynchronizable as String] as? Bool, false)
        let restarted = MatrixSDKExchangeStore(operations: keychain)
        XCTAssertEqual(try restarted.pending()?.exchangeForRecovery(), exchange)
        exchange.lastPreparedAtMs += 1
        try await custody.write(attemptId: exchange.attemptId, exchange: exchange)
        XCTAssertEqual(try restarted.pending()?.exchangeForRecovery(), exchange)
        let data = try XCTUnwrap(keychain.values(service: MatrixSDKExchangeStore.service).first?[kSecValueData as String] as? Data)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "cleanupOnly")
        object["futureMetadata"] = ["version": 2]
        let update = try JSONSerialization.data(withJSONObject: object)
        XCTAssertEqual(keychain.update(stored, attributes: [kSecValueData as String: update]), errSecSuccess)
        XCTAssertEqual(try restarted.pending()?.exchangeForRecovery(), exchange)
        try await custody.write(attemptId: exchange.attemptId, exchange: nil)
        XCTAssertNil(try restarted.pending())
    }

    func testSDKExchangeJournalKeepsOldCombinedRecordsCleanupOnly() async throws {
        let keychain = FixtureSignOutKeychain()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let marker = OIDCInstallationMarker(testDirectory: root)
        let installation = try marker.createForExplicitSignIn(generation: UUID())
        let exchanges = MatrixSDKExchangeStore(operations: keychain)
        let pending = MatrixSDKExchangeStore.Pending(installation: installation, attemptID: UUID(),
            authorizationCode: "fixture-code", pkceVerifier: String(repeating: "v", count: 43),
            redirectURI: MASPublicClients.callback.absoluteString, clientID: MASProduction.combinedMatrixClientID,
            tokenEndpoint: "https://auth.atumplatform.com/token", deviceID: "FIXTUREDEVICE",
            authorizationStartedAtMs: 1, lastPreparedAtMs: 2, cleanupOnly: true)
        try exchanges.save(pending, installation: installation)
        let record = try XCTUnwrap(keychain.values(service: MatrixSDKExchangeStore.service).first)
        let data = try XCTUnwrap(record[kSecValueData as String] as? Data)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object.removeValue(forKey: "cleanupOnly") as? Bool, true)
        let legacy = try JSONSerialization.data(withJSONObject: object)
        XCTAssertEqual(keychain.update(record, attributes: [kSecValueData as String: legacy]), errSecSuccess)
        let recovered = try XCTUnwrap(MatrixSDKExchangeStore(operations: keychain).pending())
        XCTAssertTrue(recovered.requiresCleanupOnly)
        #if ATUM_MATRIX_SDK_COMBINED_OAUTH
        let replay = try recovered.exchangeForRecovery()
        XCTAssertTrue(replay.cleanupOnly)
        let script = try AuthStageTransport()
        script.setOnline(true)
        let clients = try MASProduction.clients(combinedMatrixGrant: true)
        let metadata = try await MASProduction.metadata(using: script.transport)
        let server = try SecurityFixtureHomeserver()
        defer { server.stop() }
        let endpoint = try await server.start()
        let client = try await ClientBuilder().homeserverUrl(url: endpoint)
            .disableWellKnownLookup(disableWellKnownLookup: true).disableAutomaticTokenRefresh().build()
        let journal = OIDCRevocationJournal(operations: keychain)
        let custody = MatrixSDKTokenCustody(journal: journal, exchanges: exchanges, installation: installation,
            marker: marker, clients: clients, metadata: metadata, attemptID: pending.attemptID)
        let beforeReplay = server.requestCount
        let expired = try await client.recoverLostOauthExchange(exchange: replay,
            tokenEndpoint: metadata.tokenEndpoint.absoluteString, clientId: clients.matrix,
            redirectUri: MASPublicClients.callback.absoluteString, custody: custody, journal: custody)
        XCTAssertEqual(expired, .unresolved)
        XCTAssertEqual(server.requestCount, beforeReplay)
        XCTAssertFalse(try journal.containsSDKAttempt(pending.attemptID))
        XCTAssertThrowsError(try client.session())
        #else
        XCTAssertThrowsError(try recovered.exchangeForRecovery()) {
            XCTAssertEqual($0 as? OAuthError, .CustodyFailed)
        }
        #endif
        XCTAssertEqual(try exchanges.pending()?.attemptID, pending.attemptID)
    }

    func testSDKExchangeJournalFailsClosedOnReadbackAndStaleAttempt() async throws {
        let keychain = FixtureSignOutKeychain(mismatchedReadbackService: MatrixSDKExchangeStore.service)
        let custody = try makeSDKTokenCustody(keychain: keychain)
        let exchange = try pendingExchange(attempt: custody.attemptID)
        do {
            try await custody.write(attemptId: exchange.attemptId, exchange: exchange)
            XCTFail("An unverified write was reported durable")
        } catch OAuthError.CustodyFailed {}
        XCTAssertEqual(keychain.values(service: MatrixSDKExchangeStore.service).count, 1)
        XCTAssertFalse(try OIDCRevocationJournal(operations: keychain).containsSDKAttempt(custody.attemptID))
        do {
            try await custody.write(attemptId: UUID().uuidString, exchange: nil)
            XCTFail("Another attempt cleared the journal")
        } catch OAuthError.CustodyFailed {}
        XCTAssertEqual(keychain.values(service: MatrixSDKExchangeStore.service).count, 1)
    }

    private func pendingExchange(attempt: UUID, metadata: MASMetadata? = nil,
                                 clientID: String? = nil) throws -> OAuthPendingExchange {
        let (clients, configuration) = try custodyConfiguration()
        let now = UInt64(Date().timeIntervalSince1970 * 1_000)
        let exchange = OAuthPendingExchange(attemptId: attempt.uuidString, authorizationCode: "fixture-code",
            pkceVerifier: String(repeating: "v", count: 43), redirectUri: MASPublicClients.callback.absoluteString,
            clientId: clientID ?? clients.matrix, tokenEndpoint: (metadata ?? configuration).tokenEndpoint.absoluteString,
            deviceId: "FIXTUREDEVICE", authorizationStartedAtMs: now - 1_000, lastPreparedAtMs: now)
        #if ATUM_MATRIX_SDK_COMBINED_OAUTH
        var pending = exchange
        pending.cleanupOnly = pending.clientId == MASProduction.combinedMatrixClientID
        return pending
        #else
        return exchange
        #endif
    }

    private enum SDKExchangeLaunchCase: CaseIterable {
        case deferred, unresolved, ambiguousInvalidGrant, recoveredPair, replayServerError, alreadyStaged, corrupt, combinedExchange
        case combinedUnresolved, combinedArchiveInterrupted, combinedAlreadyStaged

        var combined: Bool {
            self == .combinedExchange || self == .combinedUnresolved || self == .combinedArchiveInterrupted
                || self == .combinedAlreadyStaged
        }
    }

    func testSDKExchangeLaunchRecoveryRetryAndSignOut() async throws {
        for scenario in SDKExchangeLaunchCase.allCases {
            do {
                try await exerciseSDKExchangeLaunch(scenario)
            } catch {
                XCTFail("\(scenario): unexpected \(type(of: error)) during exchange recovery or sign-out")
            }
        }
    }

    private func exerciseSDKExchangeLaunch(_ scenario: SDKExchangeLaunchCase) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let marker = OIDCInstallationMarker(testDirectory: root.appendingPathComponent("identity"))
        let installation = try marker.createForExplicitSignIn(generation: UUID())
        let lock = root.appendingPathComponent("matrix-refresh.lock")
        let keychain = FixtureSignOutKeychain()
        let journal = OIDCRevocationJournal(operations: keychain)
        let exchanges = MatrixSDKExchangeStore(operations: keychain)
        let archive = StrandedSessionArchive(marker: marker, operations: keychain, refreshLockURL: lock)
        let script = try AuthStageTransport()
        script.setOnline(true)
        let clients = try MASProduction.clients(combinedMatrixGrant: scenario.combined)
        let metadata = try await MASProduction.metadata(using: script.transport)
        let custody = MatrixSDKTokenCustody(journal: journal, exchanges: exchanges, installation: installation,
            marker: marker, clients: clients, metadata: metadata)
        let exchange = try pendingExchange(attempt: custody.attemptID, metadata: metadata, clientID: clients.matrix)
        try await custody.write(attemptId: exchange.attemptId, exchange: exchange)
        if scenario == .alreadyStaged || scenario == .combinedAlreadyStaged {
            try await custody.stage(attemptId: exchange.attemptId, accessToken: "fixture-access", refreshToken: "fixture-refresh")
        } else if scenario == .corrupt {
            let record = try XCTUnwrap(keychain.values(service: MatrixSDKExchangeStore.service).first)
            XCTAssertEqual(keychain.update(record, attributes: [kSecValueData as String: Data([0])]), errSecSuccess)
        } else if scenario == .combinedExchange || scenario == .combinedUnresolved {
            let record = try XCTUnwrap(keychain.values(service: MatrixSDKExchangeStore.service).first)
            let data = try XCTUnwrap(record[kSecValueData as String] as? Data)
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            // Older combined records lacked the flag or stored it as false.
            object["cleanupOnly"] = scenario == .combinedUnresolved ? false : nil
            let legacyData = try JSONSerialization.data(withJSONObject: object)
            XCTAssertEqual(keychain.update(record, attributes: [kSecValueData as String: legacyData]), errSecSuccess)
        }

        var replayTimes: [UInt64] = []
        var freshAttempts = 0
        let freshAttempt: LiveAppModel.SDKMatrixLoginFixture = { _ in
            freshAttempts += 1
            throw MASWebAuthFailure.cancelled
        }
        let fixture = LiveAppModel.AuthFixture(transport: script.transport,
            reader: { MatrixSessionReader(clients: $0, metadata: $1, operations: keychain) },
            stores: { generation, clients, metadata in
                (MatrixSessionKeychain(generation: generation, clients: clients, metadata: metadata,
                                       operations: keychain, refreshLockURL: lock),
                 OIDCDomainKeychain(generation: generation, clients: clients, metadata: metadata, operations: keychain))
            },
            signIn: { _, _ in preconditionFailure("Recovery must not open a browser") },
            prepare: { _, _, _, _ in throw MatrixCustodyFailure.recoveryRequired },
            resume: { _, _, _, _ in throw MatrixCustodyFailure.recoveryRequired })
        let model = LiveAppModel(marker: marker, recovery: MatrixRecoveryKeychain(operations: keychain),
            localSignOut: nil, strandedArchive: archive, authFixture: fixture, oidcRevocations: journal,
            sdkMatrixLoginFixture: scenario == .deferred ? nil : freshAttempt,
            sdkMatrixExchanges: MatrixSDKExchangeStore(operations: keychain),
            sdkMatrixRecoveryFixture: { pending, recoveryCustody in
                var replay = try pending.exchangeForRecovery()
                XCTAssertEqual(replay.attemptId, exchange.attemptId)
                XCTAssertTrue(pending.belongs(to: installation))
                replayTimes.append(replay.lastPreparedAtMs)
                switch scenario {
                case .deferred: return .deferred(retryAfterMs: replay.lastPreparedAtMs + 180_001)
                case .unresolved: return .unresolved
                case .ambiguousInvalidGrant:
                    try await recoveryCustody.write(attemptId: replay.attemptId, exchange: nil)
                    return .freshSignInRequired
                case .recoveredPair:
                    try await recoveryCustody.stage(attemptId: replay.attemptId, accessToken: "fixture-access", refreshToken: "fixture-refresh")
                    try await recoveryCustody.write(attemptId: replay.attemptId, exchange: nil)
                    return .signedIn
                case .combinedExchange:
                    #if ATUM_MATRIX_SDK_COMBINED_OAUTH
                    XCTAssertTrue(replay.cleanupOnly)
                    try await recoveryCustody.stage(attemptId: replay.attemptId, accessToken: "fixture-access", refreshToken: "fixture-refresh")
                    try await recoveryCustody.write(attemptId: replay.attemptId, exchange: nil)
                    return .stagedForCleanup
                    #else
                    XCTFail("RC2 cannot replay a cleanup-only exchange")
                    throw OAuthError.CustodyFailed
                    #endif
                case .combinedUnresolved, .combinedArchiveInterrupted:
                    do {
                        try await recoveryCustody.write(attemptId: replay.attemptId, exchange: nil)
                        XCTFail("A combined exchange must have a staged pair before clearing")
                    } catch OAuthError.CustodyFailed {}
                    return .unresolved
                case .replayServerError:
                    // An HTTP 500 reaches Swift as this closed SDK error,
                    // after the replay has updated the durable timestamp.
                    replay.lastPreparedAtMs += 1
                    try await recoveryCustody.write(attemptId: replay.attemptId, exchange: replay)
                    throw OAuthError.CustodyTokenExchangeFailed
                case .alreadyStaged, .combinedAlreadyStaged, .corrupt:
                    XCTFail("Known or unreadable custody must not be replayed")
                    throw OAuthError.CustodyFailed
                }
            })
        await model.bootstrap()
        XCTAssertEqual(freshAttempts, 0)
        switch scenario {
        case .alreadyStaged, .combinedAlreadyStaged:
            XCTAssertEqual(model.stage, .recoveryRequired)
            XCTAssertNil(try exchanges.pending())
            XCTAssertTrue(try journal.containsSDKAttempt(custody.attemptID))
        case .corrupt:
            XCTAssertEqual(model.stage, .unavailable)
            XCTAssertThrowsError(try exchanges.pending())
        case .ambiguousInvalidGrant, .recoveredPair:
            XCTAssertEqual(model.stage, .unavailable)
            XCTAssertNil(try exchanges.pending())
            XCTAssertEqual(replayTimes, [exchange.lastPreparedAtMs])
            await model.retryFromStatus()
            XCTAssertEqual(freshAttempts, 1)
        case .combinedExchange, .combinedUnresolved, .combinedArchiveInterrupted:
            XCTAssertEqual(model.stage, .unavailable)
            #if ATUM_MATRIX_SDK_COMBINED_OAUTH
            if scenario == .combinedExchange {
                XCTAssertNil(try exchanges.pending())
                XCTAssertTrue(try journal.containsSDKAttempt(custody.attemptID))
            } else {
                XCTAssertEqual(try exchanges.pending()?.attemptID, custody.attemptID)
                XCTAssertFalse(try journal.containsSDKAttempt(custody.attemptID))
            }
            XCTAssertEqual(replayTimes, [exchange.lastPreparedAtMs])
            #else
            XCTAssertEqual(try exchanges.pending()?.attemptID, custody.attemptID)
            XCTAssertTrue(replayTimes.isEmpty)
            XCTAssertFalse(try journal.containsSDKAttempt(custody.attemptID))
            #endif
            XCTAssertNoThrow(try fixture.reader(clients, metadata).requireAbsent())
        case .deferred, .unresolved, .replayServerError:
            XCTAssertEqual(model.stage, .unavailable)
            XCTAssertEqual(try exchanges.pending()?.attemptID, custody.attemptID)
            await model.retryFromStatus()
            let rearmed = scenario == .replayServerError ? exchange.lastPreparedAtMs + 1 : exchange.lastPreparedAtMs
            XCTAssertEqual(replayTimes, [exchange.lastPreparedAtMs, rearmed])
            XCTAssertEqual(freshAttempts, 0)
        }
        if scenario == .combinedArchiveInterrupted {
            keychain.failArchiveService = MatrixSDKExchangeStore.service
            guard case .failed = await model.signOutFromStatus(confirmedRecoverySaved: false) else {
                return XCTFail("Sign-out completed after the exchange archive update failed")
            }
            XCTAssertNil(try marker.load())
            XCTAssertEqual(try exchanges.pending()?.attemptID, custody.attemptID)
            XCTAssertTrue(try exchanges.archivedAttempts().isEmpty)
            keychain.failArchiveService = nil
            await model.retryBootstrap()
            XCTAssertEqual(model.stage, .unavailable)
        }
        if scenario == .ambiguousInvalidGrant || scenario == .recoveredPair {
            XCTAssertEqual(model.stage, .signedOut(.cancelled))
        } else {
            guard case .signedOut = await model.signOutFromStatus(confirmedRecoverySaved: false) else {
                return XCTFail("Sign out could not escape \(scenario)")
            }
            XCTAssertEqual(model.stage, .signedOut(nil))
        }
        XCTAssertNil(try exchanges.pending())
        XCTAssertNil(try marker.load())
        let restarted = MatrixSDKExchangeStore(operations: keychain)
        #if ATUM_MATRIX_SDK_COMBINED_OAUTH
        let shouldArchive = scenario == .combinedUnresolved || scenario == .combinedArchiveInterrupted
        #else
        let shouldArchive = scenario.combined && scenario != .combinedAlreadyStaged
        #endif
        XCTAssertEqual(try restarted.archivedAttempts(), shouldArchive ? [custody.attemptID] : [])
        guard shouldArchive else { return }
        let archived = try XCTUnwrap(restarted.archived(custody.attemptID))
        XCTAssertTrue(archived.belongs(to: installation))
        XCTAssertTrue(archived.requiresCleanupOnly)
        let archiveItem = try XCTUnwrap(keychain.values(service: MatrixSDKExchangeStore.archiveService).first)
        XCTAssertEqual(archiveItem[kSecAttrAccessible as String] as? String, kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)

        let replacement = try marker.createForExplicitSignIn(generation: UUID())
        let replacementClients = try MASProduction.clients()
        let next = MatrixSDKTokenCustody(journal: journal, exchanges: restarted, installation: replacement,
                                         marker: marker, clients: replacementClients, metadata: metadata)
        let nextExchange = try pendingExchange(attempt: next.attemptID, metadata: metadata,
                                               clientID: replacementClients.matrix)
        try await next.write(attemptId: nextExchange.attemptId, exchange: nextExchange)
        let cleanup = MatrixSDKTokenCustody(journal: journal, exchanges: restarted, archived: archived,
                                            clients: clients, metadata: metadata)
        #if ATUM_MATRIX_SDK_COMBINED_OAUTH
        var replay = try archived.exchangeForRecovery()
        XCTAssertTrue(replay.cleanupOnly)
        replay.lastPreparedAtMs += 1
        try await cleanup.write(attemptId: replay.attemptId, exchange: replay)
        XCTAssertEqual(try restarted.archived(archived.attemptID)?.lastPreparedAtMs, replay.lastPreparedAtMs)
        #endif
        do {
            try await cleanup.write(attemptId: exchange.attemptId, exchange: nil)
            XCTFail("An ambiguous replay cleared the archived exchange")
        } catch OAuthError.CustodyFailed {}
        try await cleanup.stage(attemptId: exchange.attemptId, accessToken: "archived-access", refreshToken: "archived-refresh")
        XCTAssertTrue(try journal.hasStagedSDKGrant(attempt: archived.attemptID,
                                                    generation: installation.generation, clientID: clients.matrix))
        try await next.stage(attemptId: nextExchange.attemptId, accessToken: "replacement-access", refreshToken: "replacement-refresh")
        try model.reconcileSDKRevocations()
        XCTAssertFalse(try journal.hasPendingRevocations())
        // A restart between the pair write and the SDK's nil callback can
        // complete the same handoff without spending the code again.
        if scenario == .combinedArchiveInterrupted {
            XCTAssertTrue(try MatrixSDKExchangeStore(operations: keychain).clearArchivedIfStaged(archived, journal: journal))
        } else {
            try await cleanup.write(attemptId: exchange.attemptId, exchange: nil)
        }
        try model.reconcileSDKRevocations()
        XCTAssertTrue(try journal.hasStagedSDKGrant(attempt: next.attemptID, generation: replacement.generation,
                                                   clientID: nextExchange.clientId))
        XCTAssertTrue(try journal.hasPendingRevocations())
        XCTAssertNil(try restarted.archived(custody.attemptID))
        XCTAssertEqual(try restarted.pending()?.attemptID, next.attemptID)
        XCTAssertEqual(try marker.load(), replacement)
        XCTAssertNoThrow(try fixture.reader(clients, metadata).requireAbsent())
    }

    private func makeSDKTokenCustody(keychain: FixtureSignOutKeychain,
                                     configuration: (MASPublicClients, MASMetadata)? = nil) throws -> MatrixSDKTokenCustody {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let marker = OIDCInstallationMarker(testDirectory: directory)
        let installation = try marker.createForExplicitSignIn(generation: UUID())
        let (clients, metadata) = try configuration ?? custodyConfiguration()
        return MatrixSDKTokenCustody(journal: OIDCRevocationJournal(operations: keychain),
            exchanges: MatrixSDKExchangeStore(operations: keychain), installation: installation,
            marker: marker, clients: clients, metadata: metadata)
    }

    private enum SDKMatrixAttempt {
        case cancelled, refused(Int), whoamiMismatch, readyWrite
    }

    func testSDKMatrixStatusActionsAfterCancellationAndBindingFailures() async throws {
        try await exerciseSDKMatrixStatus([.cancelled, .refused(401), .refused(403),
                                          .refused(404), .refused(503), .whoamiMismatch])
    }

    func testSDKMatrixReadyWriteRoutesStatusRetryToBootstrap() async throws {
        try await exerciseSDKMatrixStatus([.readyWrite])
    }

    func testSDKMatrixRevocationReplayStaysWithItsOriginalTransport() async throws {
        let earlier = try AuthStageTransport()
        earlier.setOnline(true)
        let clients = try MASProduction.clients()
        let metadata = try await MASProduction.metadata(using: earlier.transport)
        try earlier.prepareSDKProof(clients: clients, device: "FIXTUREDEVICE", status: 503, mismatch: false)
        let journal = OIDCRevocationJournal(operations: FixtureSignOutKeychain())
        try journal.enqueue(OIDCRevocationGrant(sdkMatrixAccessToken: "fixture-earlier-access",
            refreshToken: "fixture-earlier-refresh", clients: clients, metadata: metadata))

        // Model a new scenario starting before the earlier scenario's drain sends its POSTs.
        let later = try AuthStageTransport()
        later.setOnline(true)
        later.install([metadata.revocationEndpoint: .init(status: 200)])
        await journal.drain(using: earlier.transport, metadata: metadata)

        XCTAssertEqual(earlier.revocationCalls, 2)
        XCTAssertEqual(later.revocationCalls, 0)
        XCTAssertTrue(try journal.hasPendingRevocations())
    }

    private func exerciseSDKMatrixStatus(_ scenarios: [SDKMatrixAttempt]) async throws {
        let device = "FIXTUREDEVICE"
        let access = "fixture-sdk-matrix-access", refresh = "fixture-sdk-matrix-refresh"
        for scenario in scenarios {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: root) }
            let marker = OIDCInstallationMarker(testDirectory: root.appendingPathComponent("identity"))
            let lock = root.appendingPathComponent("matrix-refresh.lock")
            let keychain = FixtureSignOutKeychain()
            let journal = OIDCRevocationJournal(operations: keychain)
            let exchanges = MatrixSDKExchangeStore(operations: keychain)
            let archive = StrandedSessionArchive(marker: marker, operations: keychain, refreshLockURL: lock)
            let script = try AuthStageTransport()
            script.setOnline(true)
            var attempts = 0
            var resumed: MatrixCustodyTicket?
            let fixture = LiveAppModel.AuthFixture(
                transport: script.transport,
                reader: { MatrixSessionReader(clients: $0, metadata: $1, operations: keychain) },
                stores: { generation, clients, metadata in
                    (MatrixSessionKeychain(generation: generation, clients: clients, metadata: metadata,
                                           operations: keychain, refreshLockURL: lock),
                     OIDCDomainKeychain(generation: generation, clients: clients, metadata: metadata,
                                        operations: keychain))
                },
                signIn: { clients, metadata in
                    let flows = OIDCFlows()
                    return OIDCSignIn(clients: clients, metadata: metadata, flows: flows, transport: script.transport) {
                        try script.authorize($0, flows: flows, failDomainRead: false)
                    }
                },
                prepare: { _, _, _, _ in
                    XCTFail("The legacy fresh login should not run in the pilot")
                    throw MatrixCustodyFailure.storageUnavailable
                },
                resume: { ticket, _, _, _ in
                    resumed = ticket
                    // Stop after proving that real bootstrap reopened the ready record.
                    throw MatrixCustodyFailure.storageUnavailable
                }
            )
            let attempt: LiveAppModel.SDKMatrixLoginFixture = { onCustodyOwnsGrant in
                attempts += 1
                if attempts > 1 { throw MASWebAuthFailure.cancelled }
                if case .cancelled = scenario { throw MASWebAuthFailure.cancelled }
                let clients = try MASProduction.clients()
                let metadata = try await MASProduction.metadata(using: script.transport)
                let installation = try marker.createForExplicitSignIn(generation: UUID())
                let (store, accountStore) = fixture.stores(installation.generation, clients, metadata)
                let signIn = fixture.signIn(clients, metadata)
                let account = try await signIn.stageAccountForSDKBinding(installation: installation, store: accountStore) {}
                let grant = MatrixSDKGrant(accessToken: access, refreshToken: refresh, userID: "@me:example.org",
                    deviceID: device, homeserver: MatrixAuthenticatedDevice.homeserver, clientID: clients.matrix)
                let custody = MatrixSDKTokenCustody(journal: journal, exchanges: exchanges,
                    installation: installation, marker: marker, clients: clients, metadata: metadata)
                try await custody.stage(attemptId: custody.attemptID.uuidString, accessToken: access, refreshToken: refresh)
                XCTAssertFalse(try journal.hasPendingRevocations())
                let pending = try store.stageSDKGrant(grant, account: account, deviceID: device,
                    passphrase: store.reserveSDKStore(marker: marker), marker: marker)
                let status: Int
                if case let .refused(value) = scenario { status = value } else { status = 200 }
                let mismatch: Bool
                if case .whoamiMismatch = scenario { mismatch = true } else { mismatch = false }
                try script.prepareSDKProof(clients: clients, device: device, status: status, mismatch: mismatch)
                let proven: MatrixCustodyTicket
                do {
                    proven = try await store.proveSDKGrant(pending, account: account, marker: marker,
                                                          using: script.transport)
                } catch {
                    XCTAssertEqual(error as? MatrixSDKBindingFailure, mismatch ? .mismatch : .refused(status))
                    throw error
                }
                guard case .readyWrite = scenario else {
                    XCTFail("A refused proof was accepted")
                    throw MatrixSDKBindingFailure.malformed
                }
                _ = try await signIn.finishAccountForSDKBinding(matrix: proven, installation: installation,
                                                              store: accountStore) {}
                let key = String(Data(repeating: 42, count: 32).base64EncodedString().dropLast())
                _ = try store.commitPrepared(proven, marker: marker, curve25519: key, ed25519: key,
                                             onReadyWrite: onCustodyOwnsGrant)
                throw MatrixCustodyFailure.storageUnavailable
            }
            let model = LiveAppModel(marker: marker, recovery: MatrixRecoveryKeychain(operations: keychain),
                localSignOut: nil, strandedArchive: archive, authFixture: fixture, oidcRevocations: journal,
                sdkMatrixLoginPilot: true, sdkMatrixLoginFixture: attempt, sdkMatrixExchanges: exchanges)

            await model.bootstrap()
            await model.signIn()
            if case .cancelled = scenario {
                XCTAssertEqual(model.stage, .signedOut(.cancelled))
                XCTAssertNil(try marker.load())
                XCTAssertEqual(attempts, 1)
                continue
            }
            XCTAssertEqual(model.stage, .unavailable)
            let original = try marker.load()
            if case .readyWrite = scenario {
                let needsConfirmation = await model.retryFromStatus()
                XCTAssertFalse(needsConfirmation)
                XCTAssertEqual(resumed?.generation, original?.generation)
                XCTAssertEqual(resumed?.session.accessToken, access)
                XCTAssertEqual(try marker.load(), original)
                XCTAssertEqual(attempts, 1)
                XCTAssertTrue(keychain.values(service: OIDCRevocationJournal.service).isEmpty)
                XCTAssertEqual(script.revocationCalls, 0)
                continue
            }

            model.sceneBecameActive()
            await Task.yield()
            await model.retryBootstrap()
            XCTAssertEqual(model.stage, .unavailable)
            XCTAssertEqual(try marker.load(), original)
            XCTAssertEqual(attempts, 1)
            if original != nil {
                // The endpoint refuses both revocations. The exact pair
                // remains journaled while the status actions are available.
                await waitFor { script.revocationCalls >= 2 }
                let data = try XCTUnwrap(keychain.values(service: OIDCRevocationJournal.service)
                    .first?[kSecValueData as String] as? Data)
                let saved = try JSONDecoder().decode(OIDCRevocationGrant.self, from: data)
                XCTAssertEqual(saved.accessToken, access)
                XCTAssertEqual(saved.refreshToken, refresh)
            }
            if case .refused(503) = scenario {
                XCTAssertNotNil(original, "Exercise Sign out with the refused grant still installed")
            } else {
                await model.retryFromStatus()
                XCTAssertEqual(attempts, 2)
                XCTAssertNil(try marker.load())
                XCTAssertEqual(model.stage, .signedOut(.cancelled))
                continue
            }
            guard case .signedOut = await model.signOutFromStatus(confirmedRecoverySaved: false) else {
                return XCTFail("The status Sign out action did not reach Welcome")
            }
            XCTAssertNil(try marker.load())
            XCTAssertEqual(model.stage, .signedOut(nil))
        }
    }
    #endif

    func testSASRequiresMatchingCurrentEmojiAndNativeCompletion() async throws {
        let native = NativeSAS()
        let controller = makeController(native)
        await controller.request()
        guard case .requested(let id) = controller.state else { return XCTFail() }
        native.emit { $0.didAcceptVerificationRequest() }
        await waitFor { native.actions.contains(.start) }
        native.emit { $0.didStartSasVerification() }
        native.emit { $0.didReceiveVerificationData(data: Self.emoji) }
        await waitFor {
            if case .comparing = controller.state { return true }
            return false
        }
        await controller.compare(UUID(), matches: true)
        XCTAssertFalse(native.actions.contains(.approve))
        await controller.compare(id, matches: true)
        XCTAssertEqual(controller.state, .waitingForPeer(id))
        XCTAssertEqual(native.actions, [.request, .start, .approve])
        native.emit { $0.didFinish() }
        await waitFor { controller.state == .finished(.matched) }
        controller.invalidate()
    }

    func testMismatchCallsNativeDeclineAndSuppressesLateFinish() async throws {
        let native = NativeSAS()
        let controller = makeController(native)
        let id = await beginComparison(controller, native: native)
        await controller.compare(id, matches: false)
        native.emit { $0.didFinish() }
        await controller.compare(id, matches: true)
        XCTAssertEqual(controller.state, .finished(.mismatch))
        XCTAssertEqual(native.actions, [.request, .start, .decline])
        controller.invalidate()
    }

    func testCancelClearsDisplayedSASAndBlocksLateTap() async throws {
        let native = NativeSAS()
        let controller = makeController(native)
        let id = await beginComparison(controller, native: native)
        await controller.cancel(id)
        await controller.compare(id, matches: true)
        native.emit { $0.didFinish() }
        XCTAssertEqual(controller.state, .finished(.cancelled))
        XCTAssertEqual(native.actions, [.request, .start, .cancel])
        controller.invalidate()
    }

    func testIncomingOnlyAcceptsSameAccountAndWaitsForRequesterToStart() async throws {
        let native = NativeSAS()
        let controller = makeController(native)
        await controller.listen()
        native.emit { $0.didReceiveVerificationRequest(details: Self.invite(userID: "@other:example.org")) }
        native.emit { $0.didReceiveVerificationRequest(details: Self.invite(deviceID: "PHONE")) }
        native.emit { $0.didReceiveVerificationRequest(details: Self.invite()) }
        await waitFor {
            if case .incoming = controller.state { return true }
            return false
        }
        guard case .incoming(let offer) = controller.state else { return XCTFail() }
        XCTAssertEqual(native.actions, [.acknowledge])
        await controller.accept(offer.id)
        native.emit { $0.didAcceptVerificationRequest() }
        native.emit { $0.didStartSasVerification() }
        native.emit { $0.didReceiveVerificationData(data: Self.emoji) }
        await waitFor {
            if case .comparing = controller.state { return true }
            return false
        }
        XCTAssertEqual(native.actions, [.acknowledge, .accept])
        native.receivePeerCancel()
        await waitFor { controller.state == .finished(.peerCancelled) }
        await controller.compare(offer.id, matches: true)
        XCTAssertFalse(native.actions.contains(.approve))
        controller.invalidate()
    }

    func testSASDeadlineAndSessionChangeCannotApprove() async throws {
        let native = NativeSAS()
        let timed = makeController(native, timeout: .milliseconds(300))
        await timed.request()
        guard case .requested(let id) = timed.state else { return XCTFail() }
        await waitFor { timed.state == .finished(.timedOut) && native.actions.contains(.cancel) }
        native.emit { $0.didFinish() }
        await timed.compare(id, matches: true)
        XCTAssertEqual(timed.state, .finished(.timedOut))
        timed.invalidate()

        let current = NativeSAS()
        let authority = TestAuthority()
        let controller = MatrixSASVerification(
            userID: "@me:example.org", deviceID: "PHONE",
            requireCurrent: {
                guard authority.current else { throw MatrixSecurityFailure.sessionUnavailable }
            },
            load: { current }
        )
        let oldID = await beginComparison(controller, native: current)
        authority.current = false
        await controller.compare(oldID, matches: true)
        current.emit { $0.didFinish() }
        await waitFor { controller.state == .finished(.cancelled) }
        XCTAssertFalse(current.actions.contains(.approve))
    }

    func testPrivateRequiresAllFourDistinctFacts() {
        for bitmask in 0..<16 {
            let snapshot = MatrixSecuritySnapshot(
                sessionVerified: bitmask & 1 != 0, recoveryEnabled: bitmask & 2 != 0,
                backupEnabled: bitmask & 4 != 0, recoveryKeyConfirmed: bitmask & 8 != 0,
                pendingSaveID: nil
            )
            XCTAssertEqual(snapshot.canCreatePrivateChat, bitmask == 15)
        }
    }

    func testPrivateRoomRecipeAndParticipantEvidence() throws {
        let person = try Self.lookup(kind: "human", user: "@person:example.org")
        let targets = try PrivatePeopleChat.people([person], ownUserID: "@me:example.org")
        let plain = PrivatePeopleChat.parameters(name: nil, isDirect: true, targets: targets)
        let encrypted = PrivatePeopleChat.parameters(
            name: "Fixture", isDirect: false, targets: targets, encrypted: true
        )
        XCTAssertFalse(plain.isEncrypted)
        XCTAssertEqual(plain.historyVisibilityOverride, .shared)
        XCTAssertEqual(encrypted.invite, ["@person:example.org"])
        XCTAssertTrue(encrypted.isEncrypted)
        XCTAssertEqual(encrypted.historyVisibilityOverride, .joined)
        for kind in ["agent", "app", "organization"] {
            let nonHuman = try Self.lookup(kind: kind, user: "@nonhuman:example.org")
            XCTAssertThrowsError(try PrivatePeopleChat.people([person, nonHuman], ownUserID: "@me:example.org")) {
                XCTAssertEqual($0 as? MatrixSecurityFailure, .notHuman)
            }
        }
        XCTAssertThrowsError(try PrivatePeopleChat.people([person, person], ownUserID: "@me:example.org"))
        XCTAssertThrowsError(try PrivatePeopleChat.people([person], ownUserID: "@person:example.org"))
    }

    func testRecoveryReceiptUsesExactDefaultKeyIDAndRejectsEmptyState() {
        XCTAssertEqual(MatrixRecoverySaveStore.defaultKeyID(in: #"{"type":"m.secret_storage.default_key","content":{"key":"one"}}"#), "one")
        XCTAssertEqual(MatrixRecoverySaveStore.defaultKeyID(in: #"{"key":"two"}"#), "two")
        XCTAssertNil(MatrixRecoverySaveStore.defaultKeyID(in: #"{"content":{}}"#))
        XCTAssertNil(MatrixRecoverySaveStore.defaultKeyID(in: #"{"key":"not valid"}"#))
    }

    func testPinnedBinaryBootstrapRecoveryAndRoomCreationAgainstLoopback() async throws {
        let server = try SecurityFixtureHomeserver()
        defer { server.stop() }
        let endpoint = try await server.start()
        let unconfigured = try await fixtureClient(endpoint, device: "BEFORE", autoCrossSigning: false)
        await unconfigured.encryption().waitForE2eeInitializationTasks()
        do {
            _ = try await unconfigured.getSessionVerificationController()
            XCTFail("A client without an identity should have no native SAS controller")
        } catch {
            XCTAssertNotEqual(unconfigured.encryption().verificationState(), .verified)
        }
        try await unconfigured.pause()

        // Probe the selected artifact's separate builder-only bootstrap on
        // a fixture that accepts first signing upload without interactive auth.
        let owner = try await fixtureClient(endpoint, device: "OWNER", autoCrossSigning: true, oauth: true)
        await owner.encryption().waitForE2eeInitializationTasks()
        XCTAssertEqual(server.signingUploads, [200])
        let sdk = owner.encryption()
        let native = try await owner.getSessionVerificationController()
        let identity = try await sdk.userIdentity(userId: "@me:example.org", fallbackToServer: false)
        XCTAssertNotNil(identity)
        let backupBefore = try await sdk.backupExistsOnServer()
        XCTAssertFalse(backupBefore)
        let recoveryKey = try await sdk.enableRecovery(
            waitForBackupsToUpload: false, key: nil, progressListener: MatrixRecoverySetupProgress()
        )
        XCTAssertTrue(!recoveryKey.isEmpty)
        XCTAssertEqual(sdk.recoveryState(), .enabled)
        XCTAssertEqual(sdk.backupState(), .enabled)

        let replacement = try await fixtureClient(endpoint, device: "REPLACEMENT", autoCrossSigning: false)
        await replacement.encryption().waitForE2eeInitializationTasks()
        try await replacement.encryption().recover(recoveryKey: recoveryKey)
        XCTAssertEqual(replacement.encryption().recoveryState(), .enabled)
        try await native.requestDeviceVerification()
        try await native.cancelVerification()

        let target = try NativeMatrixUser("@person:example.org")
        _ = try await owner.createRoom(request: PrivatePeopleChat.parameters(
            name: nil, isDirect: true, targets: [target]
        ))
        _ = try await owner.createRoom(request: PrivatePeopleChat.parameters(
            name: "Fixture", isDirect: false, targets: [target], encrypted: true
        ))
        let observed = server.roomEncryptionEvents
        XCTAssertEqual(observed.count, 2)
        XCTAssertNil(observed.first ?? nil)
        XCTAssertEqual(observed.last ?? nil, "m.megolm.v1.aes-sha2")
        try await owner.pause()
        try await replacement.pause()
    }

    func testPinnedBinaryAutoBootstrapPreservesExistingIdentityAndRecovery() async throws {
        let server = try SecurityFixtureHomeserver()
        defer { server.stop() }
        let endpoint = try await server.start()
        let owner = try await fixtureClient(endpoint, device: "OWNER", autoCrossSigning: true, oauth: true)
        let sdk = owner.encryption()
        await sdk.waitForE2eeInitializationTasks()
        _ = try await sdk.enableRecovery(
            waitForBackupsToUpload: false, key: nil, progressListener: MatrixRecoverySetupProgress()
        )
        let original = try server.recoveryFingerprint()
        let second = try await fixtureClient(endpoint, device: "SECOND", autoCrossSigning: true,
                                             autoBackups: true, oauth: true)
        let otherSDK = second.encryption()
        await otherSDK.waitForE2eeInitializationTasks()
        let existing = try await otherSDK.userIdentity(userId: "@me:example.org", fallbackToServer: false)
        XCTAssertNotNil(existing)
        XCTAssertNotEqual(otherSDK.verificationState(), .verified)
        do {
            _ = try await otherSDK.enableRecovery(
                waitForBackupsToUpload: false, key: nil, progressListener: MatrixRecoverySetupProgress()
            )
            XCTFail("This device must not be able to replace the existing backup")
        } catch RecoveryError.BackupExistsOnServer {
            // The stock SDK checks for the current server backup before creating one.
        }
        XCTAssertEqual(server.signingUploads, [200])
        XCTAssertEqual(try server.recoveryFingerprint(), original)
        try await second.pause()
        try await owner.pause()
    }

    func testPinnedBinaryAutomaticBackupCreatesNoSecretStorageOnFreshAccount() async throws {
        let server = try SecurityFixtureHomeserver()
        defer { server.stop() }
        let endpoint = try await server.start()
        let phone = try await fixtureClient(endpoint, device: "PHONE", autoCrossSigning: true,
                                            autoBackups: true, oauth: true)
        let sdk = phone.encryption()
        await sdk.waitForE2eeInitializationTasks()

        XCTAssertEqual(server.signingUploads, [200])
        XCTAssertTrue(server.hasServerBackup)
        XCTAssertFalse(server.hasDefaultStorageKey)
        XCTAssertEqual(sdk.backupState(), .enabled)
        XCTAssertEqual(sdk.recoveryState(), .disabled)
        try await phone.pause()
    }

    func testPinnedBinaryAutomaticBackupAlsoRunsForExistingIdentityOrRejectedUpload() async throws {
        let server = try SecurityFixtureHomeserver()
        defer { server.stop() }
        let endpoint = try await server.start()
        let owner = try await fixtureClient(endpoint, device: "OWNER", autoCrossSigning: true, oauth: true)
        await owner.encryption().waitForE2eeInitializationTasks()
        XCTAssertFalse(server.hasServerBackup)
        let second = try await fixtureClient(endpoint, device: "SECOND", autoCrossSigning: true,
                                             autoBackups: true, oauth: true)
        await second.encryption().waitForE2eeInitializationTasks()
        XCTAssertEqual(server.signingUploads, [200])
        XCTAssertTrue(server.hasServerBackup, "The backup flag does not observe the identity precondition")
        XCTAssertFalse(server.hasDefaultStorageKey)
        try await second.pause()
        try await owner.pause()

        let rejectingServer = try SecurityFixtureHomeserver(requireSigningApproval: true)
        defer { rejectingServer.stop() }
        let rejectingEndpoint = try await rejectingServer.start()
        let phone = try await fixtureClient(rejectingEndpoint, device: "PHONE", autoCrossSigning: true,
                                            autoBackups: true, oauth: true)
        await phone.encryption().waitForE2eeInitializationTasks()
        XCTAssertEqual(rejectingServer.signingUploads, [401])
        XCTAssertFalse(rejectingServer.hasServerIdentity)
        XCTAssertTrue(rejectingServer.hasServerBackup)
        XCTAssertFalse(rejectingServer.hasDefaultStorageKey)
        try await phone.pause()
    }

    func testPinnedBinaryAutoBootstrapDoesNotSurfaceOAuthChallenge() async throws {
        let server = try SecurityFixtureHomeserver(requireSigningApproval: true)
        defer { server.stop() }
        let endpoint = try await server.start()
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let deviceKey: String
        do {
            let client = try await fixtureClient(
                endpoint, device: "PHONE", autoCrossSigning: true, oauth: true, storeDirectory: directory
            )
            let room = try await client.joinRoomById(roomId: "!plain:example.org")
            let eventID = try await room.sendRaw(eventType: "m.room.message",
                                                  content: #"{"msgtype":"m.text","body":"fixture"}"#)
            XCTAssertEqual(eventID, "$plain-message")
            let sdk = client.encryption()
            await sdk.waitForE2eeInitializationTasks()
            let localIdentity = try await sdk.userIdentity(userId: "@me:example.org", fallbackToServer: true)
            XCTAssertNotNil(localIdentity, "A generated local identity does not prove upload succeeded")
            XCTAssertNotEqual(sdk.verificationState(), .verified)
            let ed25519 = await sdk.ed25519Key()
            deviceKey = try XCTUnwrap(ed25519)
            try await client.pause()
        }
        XCTAssertEqual(server.signingUploads, [401])
        XCTAssertEqual(server.plainMessages, ["fixture"])

        // Restore the exact same device store. The rejected identity is still
        // cached, so a second enable-on-restore does not send an upload.
        server.allowSigningUpload()
        let retry = try await fixtureClient(
            endpoint, device: "PHONE", autoCrossSigning: true, oauth: true, storeDirectory: directory
        )
        let retrySDK = retry.encryption()
        await retrySDK.waitForE2eeInitializationTasks()
        let resumedDeviceKey = await retrySDK.ed25519Key()
        XCTAssertEqual(resumedDeviceKey, deviceKey)
        XCTAssertEqual(server.signingUploads, [401])
        XCTAssertFalse(server.hasServerIdentity)
        XCTAssertNotEqual(retrySDK.verificationState(), .verified)
        XCTAssertEqual(server.recoveryWrites, [])
        try await retry.pause()
    }

    func testPinnedBinaryEnableRecoveryDoesNotBootstrapCrossSigning() async throws {
        let server = try SecurityFixtureHomeserver()
        defer { server.stop() }
        let endpoint = try await server.start()
        let phone = try await fixtureClient(endpoint, device: "PHONE", autoCrossSigning: false, oauth: true)
        let sdk = phone.encryption()
        await sdk.waitForE2eeInitializationTasks()
        _ = try await sdk.enableRecovery(
            waitForBackupsToUpload: false, key: nil, progressListener: MatrixRecoverySetupProgress()
        )
        XCTAssertEqual(server.signingUploads, [])
        XCTAssertFalse(server.hasServerIdentity)
        XCTAssertTrue(server.recoveryWrites.contains("create backup"))
        XCTAssertNotEqual(sdk.verificationState(), .verified)
        try await phone.pause()
    }

    func testLiveSetupProvisionsWhenServerConfirmsNoBackup() async throws {
        let server = try SecurityFixtureHomeserver()
        defer { server.stop() }
        let keychain = FixtureReceiptKeychain(readStatus: errSecMissingEntitlement)
        let runtime = try await provisionableRuntime(server, keychain: keychain)

        let checksBeforeFailure = server.backupChecksBeforeFirstWrite
        await assertSetupRefused(runtime, as: .secureStorageUnavailable)
        XCTAssertTrue(server.recoveryWrites.isEmpty)
        XCTAssertGreaterThanOrEqual(server.backupChecksBeforeFirstWrite - checksBeforeFailure, 2)

        keychain.readStatus = errSecSuccess
        let checksBeforeSetup = server.backupChecksBeforeFirstWrite
        let id = try await runtime.setupRecovery()
        XCTAssertTrue(try runtime.withRecoveryKey(id) { !$0.isEmpty })
        let pending = try await runtime.recoverySignOutInterruption()
        XCTAssertEqual(pending, .pendingSave(id))
        XCTAssertEqual(server.activeBackupVersion, "1")
        XCTAssertTrue(server.hasDefaultStorageKey)
        XCTAssertEqual(server.recoveryWrites.filter { $0.contains("backup") }, ["create backup"])
        XCTAssertGreaterThanOrEqual(server.backupChecksBeforeFirstWrite - checksBeforeSetup, 2)

        server.failBackupChecks()
        let resumedID = try await runtime.setupRecovery()
        XCTAssertEqual(resumedID, id)
        await runtime.pause()
    }

    func testLiveSetupRefusesExistingBackupAndRechecksBeforeWriting() async throws {
        for absentFirst in [false, true] {
            let server = try SecurityFixtureHomeserver()
            defer { server.stop() }
            let keychain = FixtureReceiptKeychain(readStatus: errSecMissingEntitlement)
            let runtime = try await provisionableRuntime(server, keychain: keychain)
            server.seedExistingBackup(absentFirst: absentFirst)
            let established = try server.recoveryFingerprint()
            let checksBeforeSetup = server.backupChecksBeforeFirstWrite
            await assertSetupRefused(runtime, as: .existingRecovery)
            XCTAssertGreaterThanOrEqual(server.backupChecksBeforeFirstWrite - checksBeforeSetup, absentFirst ? 2 : 1)
            XCTAssertEqual(try server.recoveryFingerprint(), established)
            XCTAssertEqual(server.activeBackupVersion, "1")
            XCTAssertTrue(server.recoveryWrites.isEmpty)
            await runtime.pause()
        }
    }

    func testLiveSetupRefusesFailedServerBackupCheck() async throws {
        let server = try SecurityFixtureHomeserver()
        defer { server.stop() }
        let keychain = FixtureReceiptKeychain(readStatus: errSecMissingEntitlement)
        let runtime = try await provisionableRuntime(server, keychain: keychain)
        server.failBackupChecks()
        let checksBeforeSetup = server.backupChecksBeforeFirstWrite
        await assertSetupRefused(runtime, as: .recoveryNotReady)
        XCTAssertGreaterThan(server.backupChecksBeforeFirstWrite, checksBeforeSetup)
        XCTAssertTrue(server.recoveryWrites.isEmpty)
        XCTAssertFalse(server.hasServerBackup)
        await runtime.pause()
    }

    private func assertSetupRefused(_ runtime: MatrixLiveRuntime, as expected: MatrixSecurityFailure,
                                    file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await runtime.setupRecovery()
            XCTFail("Setup proceeded without confirmed absence", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? MatrixSecurityFailure, expected, file: file, line: line)
        }
    }

    func testSignOutWaitsForSuspendedSetupAndRequiresItsNewReceiptToBeSaved() async throws {
        let gate = MatrixRecoveryOperationGate()
        let id = UUID()
        var receipt: MatrixRecoverySaveStore.Record?
        var finishSetup: CheckedContinuation<Void, Never>?
        let setup = Task { @MainActor in
            try gate.beginOperation()
            defer { gate.endOperation() }
            await withCheckedContinuation { finishSetup = $0 }
            receipt = .init(userID: "@me:example.org", deviceID: "PHONE", id: id,
                            storageKeyID: nil, pendingKey: "fixture-recovery-key")
        }
        await waitFor { finishSetup != nil }
        XCTAssertNil(receipt, "the sign-out prompt would see no pending key yet")

        var signOutStarted = false
        var reachedDestructiveBoundary = false
        let signOut = Task { @MainActor in
            signOutStarted = true
            try await gate.beginSignOut()
            defer { gate.endSignOut() }
            _ = try gate.requireSignOutReceipt { receipt }
            reachedDestructiveBoundary = true
        }
        await waitFor { signOutStarted }
        XCTAssertFalse(reachedDestructiveBoundary)
        finishSetup?.resume()
        try await setup.value
        do {
            try await signOut.value
            XCTFail("sign-out authorized a newly generated unsaved key")
        } catch {
            XCTAssertEqual(error as? RecoverySignOutInterruption, .pendingSave(id))
        }
        XCTAssertFalse(reachedDestructiveBoundary)
        XCTAssertEqual(receipt?.pendingSaveID, id)
        receipt = .init(userID: "@me:example.org", deviceID: "PHONE", id: id,
                        storageKeyID: "saved-storage-key", pendingKey: nil)
        try await gate.beginSignOut()
        defer { gate.endSignOut() }
        XCTAssertTrue(try gate.requireSignOutReceipt { receipt }, "the saved receipt is included in cleanup")
    }

    func testLiveSignOutRecoveryWaitTimesOutAndCanProceedWithExplicitChoice() async throws {
        let server = try SecurityFixtureHomeserver()
        defer { server.stop() }
        let gate = MatrixRecoveryOperationGate(waitLimit: .milliseconds(50))
        let keychain = FixtureReceiptKeychain()
        let runtime = try await provisionableRuntime(server, keychain: keychain, gate: gate, crossSign: false)
        try gate.beginOperation()
        defer { gate.endOperation() }

        let started = ContinuousClock.now
        var finished = false
        let waiting = Task { @MainActor in
            defer { finished = true }
            let preflight = try await runtime.recoverySignOutInterruption()
            XCTAssertEqual(preflight, .operationTimedOut)
            do {
                try await runtime.beginRecoverySignOut(allowUnfinishedRecovery: false)
                XCTFail("An unfinished operation requires an explicit choice")
            } catch {
                XCTAssertEqual(error as? RecoverySignOutInterruption, .operationTimedOut)
            }
        }
        await waitFor { finished }
        guard finished else { return }
        try await waiting.value
        XCTAssertLessThan(started.duration(to: .now), .seconds(2))
        XCTAssertTrue(gate.operationInFlight)

        try await runtime.beginRecoverySignOut(allowUnfinishedRecovery: true)
        XCTAssertFalse(try runtime.requireRecoverySignOutReceipt(allowUnfinishedRecovery: true))
        let id = UUID()
        try MatrixRecoverySaveStore(ticket: runtime.ticket, operations: keychain)
            .write(id: id, storageKeyID: nil, pendingKey: "fixture")
        XCTAssertThrowsError(try runtime.requireRecoverySignOutReceipt(allowUnfinishedRecovery: true)) {
            XCTAssertEqual($0 as? RecoverySignOutInterruption, .pendingSave(id))
        }
        runtime.endRecoverySignOut()
        let pending = try await runtime.recoverySignOutInterruption()
        XCTAssertEqual(pending, .pendingSave(id))
        await runtime.pause()
    }

    func testCancellingSignOutWaitReleasesRecoveryGate() async throws {
        let gate = MatrixRecoveryOperationGate()
        try gate.beginOperation()
        defer { gate.endOperation() }
        var started = false
        let waiting = Task { @MainActor in
            started = true
            try await gate.beginSignOut()
        }
        await waitFor { started }
        let cancelledAt = ContinuousClock.now
        waiting.cancel()
        do {
            try await waiting.value
            XCTFail("A cancelled sign-out wait must throw")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertLessThan(cancelledAt.duration(to: .now), .seconds(2))
        try await gate.beginSignOut(allowUnfinishedRecovery: true)
        gate.endSignOut()
    }

    func testDomainStatusSignOutArchivesTheRevokingGrantAndPreservesHistory() async throws {
        try await checkDomainStatusSignOut(.pendingRecovery)
    }

    func testDomainStatusSignOutOffersRecoveryWhenPhoneKeyDeletionIsUnconfirmed() async throws {
        try await checkDomainStatusSignOut(.approvalCleanupRequired)
    }

    func testDomainStatusSignOutUsesBoundGrantForPhoneSweepWithoutAProductClient() async throws {
        try await checkDomainStatusSignOut(.approvalSweep)
    }

    private enum DomainStatusSignOutScenario {
        case pendingRecovery, approvalCleanupRequired, approvalSweep
    }

    private func checkDomainStatusSignOut(_ scenario: DomainStatusSignOutScenario) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let marker = OIDCInstallationMarker(testDirectory: directory.appendingPathComponent("identity"))
        let installation = try marker.createForExplicitSignIn(generation: UUID())
        let directories = MatrixStoreDirectory(testRoot: directory.appendingPathComponent("matrix"))
        let paths = try directories.createPrepared(generation: installation.generation)
        for name in ["matrix-sdk-state.sqlite3", "matrix-sdk-crypto.sqlite3"] {
            try Data([1]).write(to: paths.data.appendingPathComponent(name))
        }

        let server = try SecurityFixtureHomeserver()
        defer { server.stop() }
        let endpoint = try await server.start()
        let client = try await fixtureClient(endpoint, device: "PHONE", autoCrossSigning: false, oauth: true)
        await client.encryption().waitForE2eeInitializationTasks()
        let (clients, metadata) = try custodyConfiguration()
        let envelope = try await custodyEnvelope(client: client, clients: clients, metadata: metadata,
                                                 installation: installation)
        let keychain = FixtureSignOutKeychain()
        let matrixItem = MatrixCustodyRecord.match.merging([
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: try JSONEncoder().encode(envelope)
        ]) { _, new in new }
        XCTAssertEqual(keychain.add(matrixItem), errSecSuccess)

        let generation = installation.generation
        let grant = OIDCStoredGrant(generation: generation, issuer: metadata.issuer, clientID: clients.domain,
                                    subject: envelope.subject, accessToken: "fixture-domain",
                                    refreshToken: "fixture-domain-refresh", expiresAt: envelope.session.expiresAt,
                                    phase: .ready, attempt: nil)
        let binding: OIDCDomainKeychain.BoundAccount? = scenario == .approvalSweep
            ? .init(installationID: installation.id, generation: generation, issuer: metadata.issuer,
                    subject: envelope.subject, principal: try NativeID("12345678-1234-1234-1234-123456789abc"),
                    matrixClientID: clients.matrix, domainClientID: clients.domain)
            : nil
        let domainEnvelope = OIDCDomainKeychain.Envelope(version: 1, grant: grant, binding: binding,
                                                         revoking: binding == nil ? true : nil)
        let domainItem: [String: Any] = [
            kSecAttrService as String: OIDCDomainKeychain.service, kSecAttrAccount as String: generation.uuidString,
            kSecAttrAccessGroup as String: OIDCDomainKeychain.accessGroup,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrSynchronizable as String: false,
            kSecValueData as String: try JSONEncoder().encode(domainEnvelope)
        ]
        XCTAssertEqual(keychain.add(domainItem), errSecSuccess)

        let reader = MatrixSessionReader(clients: clients, metadata: metadata, operations: keychain)
        let ticket = try reader.loadCurrent()
        let sessionStore = MatrixSessionKeychain(generation: generation, clients: clients,
                                                 metadata: metadata, operations: keychain,
                                                 refreshLockURL: directory.appendingPathComponent("refresh.lock"))
        let domainStore = OIDCDomainKeychain(generation: generation, clients: clients,
                                             metadata: metadata, operations: keychain)
        let recovery = MatrixRecoveryKeychain(operations: keychain)
        let receiptStore = MatrixRecoverySaveStore(ticket: ticket, operations: keychain)
        let runtime = try MatrixLiveRuntime(loopbackClient: client, ticket: ticket, reader: reader,
                                            sessionStore: sessionStore,
                                            recoverySaveStore: receiptStore,
                                            recoveryOperations: MatrixRecoveryOperationGate(), marker: marker)
        let localSignOut = LocalSignOutCoordinator(marker: marker, directories: directories, keychain: keychain,
                                                   journalDirectory: directory.appendingPathComponent("signout"))
        var cleanupCalls = 0
        let model = LiveAppModel(domainStatusRuntime: runtime, installation: installation,
                                 sessionStore: sessionStore, domainStore: domainStore, marker: marker,
                                 recovery: recovery, localSignOut: localSignOut,
                                 strandedArchive: StrandedSessionArchive(marker: marker, operations: keychain),
                                 phoneApprovalCleanup: { owner, settings, device, server in
            cleanupCalls += 1
            XCTAssertEqual(owner, ticket.session.userID)
            XCTAssertEqual(device, ticket.session.deviceID)
            XCTAssertNil(settings)
            XCTAssertEqual(server != nil, scenario == .approvalSweep)
            return PhoneApprovalSignOutResult(
                keysDeleted: scenario == .pendingRecovery || cleanupCalls > 1,
                revocationRecorded: scenario == .approvalSweep, serverRevoked: scenario == .approvalSweep,
                unresolvedAttempt: false, keysSuffice: server == nil
            )
        })

        XCTAssertEqual(model.stage, .domainRequired(.domainUnavailable))
        if binding == nil {
            XCTAssertThrowsError(try domainStore.load()) {
                XCTAssertEqual($0 as? OIDCGrantFailure, .reauthenticationRequired)
            }
        }
        let draftRoom = "!draft:example.test"
        let restoreUnsent = model.unsentRestorer(for: draftRoom)
        restoreUnsent(.init(text: "Same account", replyToEventID: "$original"))
        XCTAssertEqual(model.savedDraft(for: draftRoom), "Same account")
        let pendingID = UUID()
        if scenario == .pendingRecovery {
            try receiptStore.write(id: pendingID, storageKeyID: nil, pendingKey: "fixture-unsaved-recovery-key")
        }
        let pendingReceipt = try receiptStore.read()
        let rotated = MatrixStoredSession(userID: envelope.session.userID, deviceID: envelope.session.deviceID,
            homeserver: envelope.session.homeserver, clientID: envelope.session.clientID,
            accessToken: "fixture-nse-access", refreshToken: "fixture-nse-refresh", expiresAt: envelope.session.expiresAt)
        let rotatedEnvelope = MatrixCustodyRecord.Envelope(version: 1, installationID: installation.id,
            generation: generation, issuer: envelope.issuer, subject: envelope.subject, session: rotated,
            passphrase: envelope.passphrase, phase: .ready, deviceKeys: envelope.deviceKeys)
        XCTAssertEqual(keychain.update(MatrixCustodyRecord.match,
            attributes: [kSecValueData as String: try JSONEncoder().encode(rotatedEnvelope)]), errSecSuccess)
        XCTAssertThrowsError(try sessionStore.recheck(ticket, marker: marker))
        if scenario == .pendingRecovery {
            let preflight = try await runtime.recoverySignOutInterruption()
            XCTAssertEqual(preflight, .pendingSave(pendingID), "Token rotation should leave the receipt readable")
            XCTAssertThrowsError(try runtime.withRecoveryKey(pendingID) { _ in () }) {
                XCTAssertEqual($0 as? MatrixSecurityFailure, .sessionUnavailable)
            }
            do {
                try await runtime.confirmRecoveryKeySaved(pendingID)
                XCTFail("The stale runtime should not confirm the pending key as saved")
            } catch let failure as MatrixSecurityFailure {
                XCTAssertEqual(failure, .sessionUnavailable)
            }
            let retry = await model.signOutFromStatus(confirmedRecoverySaved: false, allowUnfinishedRecovery: true)
            guard case let .interrupted(.pendingSave(id)) = retry, id == pendingID else {
                return XCTFail("The timeout override should still require an explicit choice for the pending key")
            }
            let unrelatedReceipt = await model.signOutKeepingRecovery(UUID())
            XCTAssertFalse(unrelatedReceipt)
            XCTAssertEqual(cleanupCalls, 0)
            let signedOut = await model.signOutKeepingRecovery(pendingID)
            XCTAssertTrue(signedOut)
        } else {
            let result = await model.signOutFromStatus(confirmedRecoverySaved: false)
            if scenario == .approvalCleanupRequired {
                guard case .failed = result else { return XCTFail("Sign-out should hold while approval remains uncertain") }
                XCTAssertEqual(model.stage, .domainRequired(.phoneApprovalCleanupRequired))
                XCTAssertEqual(try marker.load(), installation)
                XCTAssertNoThrow(try sessionStore.validateLocalTeardown(ticket, marker: marker))
                XCTAssertTrue(keychain.values(service: StrandedSessionArchive.matrixArchiveService).isEmpty)
                let retry = await model.signOutFromStatus(confirmedRecoverySaved: false)
                guard case .signedOut = retry else { return XCTFail("Retry should reach Welcome when key deletion is confirmed") }
            } else {
                guard case .signedOut = result else { return XCTFail("Confirmed device sweep should release sign-out") }
            }
        }

        XCTAssertEqual(model.stage, .signedOut(nil))
        XCTAssertEqual(cleanupCalls, scenario == .approvalCleanupRequired ? 2 : 1)
        let draftAfterSignOut = model.savedDraft(for: draftRoom)
        let stagedID = UUID().uuidString.lowercased()
        let stagingFolder = FileManager.default.temporaryDirectory
            .appendingPathComponent("atum-chat-attachments", isDirectory: true)
        let stagedDir = stagingFolder.appendingPathComponent(stagedID, isDirectory: true)
        try FileManager.default.createDirectory(at: stagedDir, withIntermediateDirectories: true)
        let file = stagedDir.appendingPathComponent("photo.jpg")
        let thumbnail = stagingFolder.appendingPathComponent(stagedID + "-thumbnail.jpg")
        try Data([0]).write(to: file)
        try Data([0]).write(to: thumbnail)
        defer {
            try? FileManager.default.removeItem(at: stagedDir)
            try? FileManager.default.removeItem(at: thumbnail)
        }
        let attachment = OutgoingChatAttachment(id: stagedID, kind: .image(width: 1, height: 1, isAnimated: false),
            filePath: file.path, thumbnailPath: thumbnail.path, filename: "photo.jpg",
            mimetype: "image/jpeg", byteSize: 1)
        restoreUnsent(.init(text: "Delayed refusal", replyToEventID: "$stale", attachments: [attachment]))
        XCTAssertEqual(model.savedDraft(for: draftRoom), draftAfterSignOut)
        let timeout = ContinuousClock.now.advanced(by: .seconds(2))
        while ContinuousClock.now < timeout,
              FileManager.default.fileExists(atPath: file.path) || FileManager.default.fileExists(atPath: thumbnail.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: thumbnail.path))
        XCTAssertNoThrow(try reader.requireAbsent())
        XCTAssertNoThrow(try domainStore.requireAbsentForExplicitSignIn())
        XCTAssertNil(try marker.load())
        XCTAssertTrue(directories.hasActiveStore(generation: generation), "Preserve the encrypted history")
        XCTAssertEqual(try receiptStore.read() == pendingReceipt, true, "Preserve the exact pending key without displaying it")
        XCTAssertEqual(keychain.values(service: StrandedSessionArchive.domainArchiveService).count, 1)
        XCTAssertEqual(keychain.values(service: StrandedSessionArchive.matrixArchiveService).count, 1)
    }

    private enum AuthStageScenario: String {
        case offlineLaunch, offlineRestore, lateCustody, matrixCancel, prepareStorage, readyRuntime
        case domainNetwork, domainMalformed, domainMatrixExpired, domainMatrixRotated
        case signedInOffline, signedInDamagedCustody, archiveRefused, corruptMarker, corruptJournal
    }

    func testEveryLiveAuthStageCanEscapeAndSignInFresh() async throws {
        try await runAuthStageScenarios([.offlineLaunch, .offlineRestore, .lateCustody, .matrixCancel,
            .prepareStorage, .domainNetwork, .domainMalformed, .signedInOffline, .signedInDamagedCustody,
            .archiveRefused, .corruptMarker, .corruptJournal])
    }

    func testPostCommitMatrixRuntimeFailureKeepsGrantForBootstrapRetry() async throws {
        try await runAuthStageScenarios([.readyRuntime])
    }

    func testDomainContinueResumesPendingBindingAfterMatrixRefreshOrRotation() async throws {
        try await runAuthStageScenarios([.domainMatrixExpired, .domainMatrixRotated])
    }

    private func runAuthStageScenarios(_ scenarios: [AuthStageScenario]) async throws {
        let server = try SecurityFixtureHomeserver()
        defer { server.stop() }
        let endpoint = try await server.start()
        for scenario in scenarios {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: directory) }
            let identity = directory.appendingPathComponent("identity")
            let journal = directory.appendingPathComponent("signout")
            let refreshLock = directory.appendingPathComponent("refresh.lock")
            let marker = OIDCInstallationMarker(testDirectory: identity)
            let storeDirectory = MatrixStoreDirectory(testRoot: directory.appendingPathComponent("matrix"))
            let keychain = FixtureSignOutKeychain()
            let recovery = MatrixRecoveryKeychain(operations: keychain)
            let archive = StrandedSessionArchive(marker: marker, operations: keychain, refreshLockURL: refreshLock)
            let revocations = scenario == .readyRuntime ? OIDCRevocationJournal(operations: keychain) : nil
            let coordinator = LocalSignOutCoordinator(marker: marker, directories: storeDirectory,
                                                      keychain: keychain, journalDirectory: journal)
            let script = try AuthStageTransport()
            var failAttempt = true
            var resumedTicket: MatrixCustodyTicket?
            weak var currentModel: LiveAppModel?
            let fixture = LiveAppModel.AuthFixture(
                transport: script.transport,
                reader: { MatrixSessionReader(clients: $0, metadata: $1, operations: keychain) },
                stores: { generation, clients, metadata in
                    (MatrixSessionKeychain(generation: generation, clients: clients, metadata: metadata,
                                           operations: keychain, refreshLockURL: refreshLock),
                     OIDCDomainKeychain(generation: generation, clients: clients, metadata: metadata,
                                        operations: keychain))
                },
                signIn: { clients, metadata in
                    let flows = OIDCFlows()
                    return OIDCSignIn(clients: clients, metadata: metadata, flows: flows,
                                      transport: script.transport) { flow in
                        switch flow.kind {
                        case .matrix:
                            XCTAssertEqual(currentModel?.stage, .authorizingMatrix, scenario.rawValue)
                            if scenario == .matrixCancel && failAttempt { throw MASWebAuthFailure.cancelled }
                        case .domain:
                            XCTAssertEqual(currentModel?.stage, .authorizingDomain, scenario.rawValue)
                            if scenario == .domainMalformed && failAttempt { throw OIDCFailure.authorizationDenied }
                        case .drive:
                            XCTFail("Unexpected Drive authorization")
                        case .reauthentication:
                            XCTFail("Unexpected reauthentication")
                        }
                        return try script.authorize(flow, flows: flows,
                            failDomainRead: [.domainNetwork, .domainMatrixExpired, .domainMatrixRotated].contains(scenario)
                                && failAttempt)
                    }
                },
                prepare: { prepared, store, reader, onReadyWrite in
                    XCTAssertEqual(currentModel?.stage, .preparingDevice, scenario.rawValue)
                    if scenario == .prepareStorage && failAttempt { throw MatrixCustodyFailure.storageUnavailable }
                    let paths = try storeDirectory.createPrepared(generation: prepared.generation)
                    for name in ["matrix-sdk-state.sqlite3", "matrix-sdk-crypto.sqlite3"] {
                        try Data([1]).write(to: paths.data.appendingPathComponent(name))
                    }
                    let client = try await self.fixtureClient(endpoint, device: prepared.session.deviceID,
                                                              autoCrossSigning: false, oauth: true)
                    let encryption = client.encryption()
                    await encryption.waitForE2eeInitializationTasks()
                    let curve = await encryption.curve25519Key(), ed = await encryption.ed25519Key()
                    let ready = try store.commitPrepared(prepared, marker: marker,
                        curve25519: XCTUnwrap(curve), ed25519: XCTUnwrap(ed), onReadyWrite: onReadyWrite)
                    if scenario == .readyRuntime && failAttempt {
                        try await client.pause()
                        throw MatrixCustodyFailure.expired
                    }
                    return try MatrixLiveRuntime(loopbackClient: client, ticket: ready, reader: reader, sessionStore: store,
                        recoverySaveStore: MatrixRecoverySaveStore(ticket: ready, operations: keychain),
                        recoveryOperations: MatrixRecoveryOperationGate(), marker: marker)
                },
                resume: { ticket, store, reader, operations in
                    _ = try storeDirectory.requireExisting(generation: ticket.generation)
                    let client = try await self.fixtureClient(endpoint, device: ticket.session.deviceID,
                                                               autoCrossSigning: false, oauth: true)
                    resumedTicket = ticket
                    return try MatrixLiveRuntime(loopbackClient: client, ticket: ticket, reader: reader, sessionStore: store,
                        recoverySaveStore: MatrixRecoverySaveStore(ticket: ticket, operations: keychain),
                        recoveryOperations: operations, marker: marker)
                }
            )
            let model = LiveAppModel(marker: marker, recovery: recovery, localSignOut: coordinator,
                                     strandedArchive: archive, authFixture: fixture, oidcRevocations: revocations,
                                     sdkMatrixLoginPilot: false)
            currentModel = model
            let oldKey = Data("synthetic orphan key bytes".utf8)
            func installOrphanKey() {
                XCTAssertEqual(keychain.add([
                    kSecAttrService as String: MatrixRecoveryKeychain.service,
                    kSecAttrAccount as String: MatrixRecoveryKeychain.account,
                    kSecAttrAccessGroup as String: MatrixRecoveryKeychain.accessGroup,
                    kSecValueData as String: oldKey
                ]), errSecSuccess)
            }
            if scenario == .archiveRefused {
                installOrphanKey()
            }
            if scenario == .offlineRestore { _ = try marker.createForExplicitSignIn(generation: UUID()) }
            if scenario == .corruptJournal {
                try FileManager.default.createDirectory(at: journal, withIntermediateDirectories: false)
                try Data([0]).write(to: journal.appendingPathComponent("transaction-v1.json"))
            }
            if scenario == .corruptJournal || scenario == .corruptMarker {
                try FileManager.default.createDirectory(at: identity, withIntermediateDirectories: false)
                try Data([0]).write(to: identity.appendingPathComponent("installation-v1.json"))
                installOrphanKey()
            }

            script.setOnline(false)
            XCTAssertEqual(model.stage, .booting)
            await model.bootstrap()
            XCTAssertEqual(script.discoveryCalls, scenario == .offlineRestore ? 1 : 0, scenario.rawValue)
            switch scenario {
            case .offlineLaunch:
                XCTAssertEqual(model.stage, .signedOut(nil))
                await model.signIn()
                XCTAssertEqual(model.stage, .signedOut(.network))
                XCTAssertEqual(script.discoveryCalls, 1)
                await model.retryBootstrap()
            case .offlineRestore, .corruptMarker:
                XCTAssertEqual(model.stage, .recoveryRequired)
                XCTAssertFalse(model.statusRequiresRecoverySave)
            case .lateCustody:
                XCTAssertEqual(model.stage, .signedOut(nil))
                installOrphanKey()
                await model.signIn()
                XCTAssertEqual(model.stage, .recoveryRequired)
                XCTAssertEqual(script.discoveryCalls, 0)
            case .archiveRefused:
                XCTAssertTrue(model.launchSessionExpired)
                keychain.failArchiveService = MatrixRecoveryKeychain.service
                await model.signInAgain()
                XCTAssertEqual(model.stage, .unavailable)
                guard case .failed = await model.signOutFromStatus(confirmedRecoverySaved: false) else {
                    return XCTFail("Storage fault falsely reported a clean namespace")
                }
                keychain.failArchiveService = nil
            case .corruptJournal:
                XCTAssertEqual(model.stage, .unavailable)
                XCTAssertFalse(model.statusRequiresRecoverySave)
            case .matrixCancel, .prepareStorage, .readyRuntime, .domainNetwork, .domainMalformed,
                 .domainMatrixExpired, .domainMatrixRotated, .signedInOffline, .signedInDamagedCustody:
                script.setOnline(true)
                await model.signIn()
                switch scenario {
                case .matrixCancel:
                    XCTAssertEqual(model.stage, .signedOut(.cancelled))
                    await model.retryBootstrap()
                case .prepareStorage:
                    XCTAssertEqual(model.stage, .recoveryRequired)
                case .readyRuntime:
                    XCTAssertEqual(model.stage, .recoveryRequired)
                    XCTAssertFalse(try XCTUnwrap(revocations).hasPendingRevocations())
                    XCTAssertEqual(script.revocationCalls, 0)
                    let installation = try XCTUnwrap(marker.load())
                    try FileManager.default.createDirectory(at: refreshLock, withIntermediateDirectories: false)
                    await model.retryBootstrap()
                    guard case .signedIn = model.stage else { return XCTFail("Retry could not reopen ready custody") }
                    XCTAssertEqual(resumedTicket?.generation, installation.generation)
                    XCTAssertEqual(try marker.load(), installation)
                    XCTAssertEqual(script.revocationCalls, 0)
                case .domainNetwork:
                    XCTAssertEqual(model.stage, .domainRequired(.network))
                case .domainMatrixExpired, .domainMatrixRotated:
                    XCTAssertEqual(model.stage, .domainRequired(.network))
                    let installation = try XCTUnwrap(marker.load())
                    let bytes = try XCTUnwrap(keychain.values(service: MatrixCustodyRecord.service)
                        .first?[kSecValueData as String] as? Data)
                    let original = try JSONDecoder().decode(MatrixCustodyRecord.Envelope.self, from: bytes)
                    let session = original.session
                    let expired = scenario == .domainMatrixExpired
                    let changed = MatrixStoredSession(userID: session.userID, deviceID: session.deviceID,
                        homeserver: session.homeserver, clientID: session.clientID,
                        accessToken: expired ? session.accessToken : "fixture-extension-access",
                        refreshToken: expired ? session.refreshToken : "fixture-extension-refresh",
                        expiresAt: expired ? Date().addingTimeInterval(-1) : session.expiresAt)
                    let envelope = MatrixCustodyRecord.Envelope(version: 1, installationID: installation.id,
                        generation: installation.generation, issuer: original.issuer, subject: original.subject,
                        session: changed, passphrase: original.passphrase, phase: .ready, deviceKeys: original.deviceKeys)
                    XCTAssertEqual(keychain.update(MatrixCustodyRecord.match,
                        attributes: [kSecValueData as String: try JSONEncoder().encode(envelope)]), errSecSuccess)
                    try script.resumeDomainRead()
                    let tokenCalls = script.tokenCalls
                    failAttempt = false
                    await model.continueDomainSignIn()
                    guard case .signedIn = model.stage else { return XCTFail("Pending domain binding could not continue") }
                    XCTAssertEqual(try marker.load(), installation)
                    XCTAssertEqual(resumedTicket?.envelope.deviceKeys, original.deviceKeys)
                    XCTAssertEqual(resumedTicket?.session.deviceID, session.deviceID)
                    XCTAssertEqual(resumedTicket?.session.accessToken,
                                   expired ? "fixture-matrix-refresh-access" : changed.accessToken)
                    XCTAssertEqual(script.tokenCalls - tokenCalls, expired ? 1 : 0)
                    XCTAssertEqual(script.domainAuthorizationCalls, 1, "Continue must reuse the pending domain grant")
                case .domainMalformed:
                    XCTAssertEqual(model.stage, .domainRequired(.refused))
                    let installation = try XCTUnwrap(marker.load())
                    XCTAssertEqual(keychain.add([
                        kSecAttrService as String: OIDCDomainKeychain.service,
                        kSecAttrAccount as String: installation.generation.uuidString,
                        kSecAttrAccessGroup as String: OIDCDomainKeychain.accessGroup,
                        kSecValueData as String: Data([0])
                    ]), errSecSuccess)
                    failAttempt = false
                    await model.continueDomainSignIn()
                    guard case .signedIn = model.stage else { return XCTFail("Malformed grant blocked Retry") }
                case .signedInOffline, .signedInDamagedCustody:
                    guard case .signedIn = model.stage else { return XCTFail("Fixture did not sign in") }
                    if scenario == .signedInDamagedCustody {
                        installOrphanKey()
                        guard case .failed = await model.signOut(confirmedRecoverySaved: false) else {
                            return XCTFail("Account teardown consumed unreadable recovery custody")
                        }
                        XCTAssertEqual(model.stage, .unavailable)
                    }
                default:
                    XCTFail("Unexpected scenario")
                }
            }

            script.setOnline(false)
            switch model.stage {
            case .signedOut: break
            case .signedIn:
                guard case .signedOut = await model.signOut(confirmedRecoverySaved: false) else {
                    return XCTFail("Account sign-out failed offline for \(scenario.rawValue)")
                }
            default:
                guard case .signedOut = await model.signOutFromStatus(confirmedRecoverySaved: false) else {
                    return XCTFail("Status escape failed offline for \(scenario.rawValue)")
                }
            }
            XCTAssertEqual(model.stage, .signedOut(nil), scenario.rawValue)
            XCTAssertFalse(try archive.requiresRecovery(), scenario.rawValue)
            if [.lateCustody, .archiveRefused, .corruptMarker, .corruptJournal, .signedInDamagedCustody].contains(scenario) {
                XCTAssertEqual(keychain.values(service: StrandedSessionArchive.recoveryArchiveService)
                    .first?[kSecValueData as String] as? Data, oldKey)
            }
            failAttempt = false
            script.setOnline(true)
            await model.signIn()
            guard case let .signedIn(account) = model.stage else {
                return XCTFail("Fresh sign-in failed after \(scenario.rawValue): \(model.stage)")
            }
            XCTAssertEqual(account.matrixUserID, "@me:example.org")
        }
    }

    func testResetPreservesRecoveryUntilOAuthApproval() async throws {
        let server = try SecurityFixtureHomeserver()
        defer { server.stop() }
        let endpoint = try await server.start()
        let owner = try await fixtureClient(endpoint, device: "OWNER", autoCrossSigning: true, oauth: true)
        let sdk = owner.encryption()
        await sdk.waitForE2eeInitializationTasks()
        _ = try await sdk.enableRecovery(
            waitForBackupsToUpload: false, key: nil, progressListener: MatrixRecoverySetupProgress()
        )
        XCTAssertTrue(server.hasServerBackup)
        let handle = try await sdk.resetIdentity()
        let reset = try XCTUnwrap(handle)
        guard case .oAuth = reset.authType() else { return XCTFail("Expected OAuth reset approval") }
        XCTAssertEqual(server.signingUploads, [200, 401])
        XCTAssertTrue(server.hasServerBackup)
        XCTAssertFalse(server.recoveryWrites.contains("delete backup"))
        XCTAssertFalse(server.recoveryWrites.contains("clear default key"))
        await reset.cancel()
        XCTAssertTrue(server.hasServerBackup)
        try await owner.pause()
    }

    private func fixtureClient(
        _ endpoint: String, device: String, autoCrossSigning: Bool, autoBackups: Bool = false, oauth: Bool = false,
        storeDirectory: URL? = nil
    ) async throws -> Client {
        var builder = ClientBuilder()
            .homeserverUrl(url: endpoint)
            .disableWellKnownLookup(disableWellKnownLookup: true)
            .disableAutomaticTokenRefresh()
            .autoEnableCrossSigning(autoEnableCrossSigning: autoCrossSigning)
            .autoEnableBackups(autoEnableBackups: autoBackups)
            .requestConfig(config: RequestConfig(retryLimit: 0, timeout: 15_000,
                                                  maxConcurrentRequests: 4, maxRetryTime: 15_000))
        if let storeDirectory {
            builder = builder.sqliteStore(config: SqliteStoreBuilder(
                dataPath: storeDirectory.path, cachePath: storeDirectory.path
            ).passphrase(passphrase: "fixture"))
        }
        let client = try await builder.build()
        try await client.restoreSession(session: Session(
            accessToken: "fixture-" + device, refreshToken: nil, userId: "@me:example.org",
            deviceId: device, homeserverUrl: endpoint,
            oauthData: oauth ? #"{"client_id":"fixture-mobile"}"# : nil, slidingSyncVersion: .unstable
        ))
        return client
    }

    func testLiveRuntimeChecksTheStoredSessionOnceOnEveryCall() async throws {
        let server = try SecurityFixtureHomeserver()
        defer { server.stop() }
        let custody = FixtureSignOutKeychain()
        let runtime = try await provisionableRuntime(server, keychain: FixtureReceiptKeychain(),
                                                     custody: custody, crossSign: false)
        for _ in 0..<2 {
            let before = custody.copyCount
            try runtime.requireCurrent()
            XCTAssertEqual(custody.copyCount - before, 2, "One inventory query and one read of the exact record")
        }
        XCTAssertEqual(custody.delete(MatrixCustodyRecord.match), errSecSuccess)
        XCTAssertThrowsError(try runtime.requireCurrent()) {
            XCTAssertEqual($0 as? MatrixCustodyFailure, .recoveryRequired)
        }
    }

    private func provisionableRuntime(_ server: SecurityFixtureHomeserver,
                                      keychain: FixtureReceiptKeychain,
                                      custody: FixtureSignOutKeychain = FixtureSignOutKeychain(),
                                      gate: MatrixRecoveryOperationGate = MatrixRecoveryOperationGate(),
                                      crossSign: Bool = true) async throws
        -> MatrixLiveRuntime {
        let endpoint = try await server.start()
        let client = try await fixtureClient(endpoint, device: "PHONE", autoCrossSigning: crossSign, oauth: true)
        let encryption = client.encryption()
        await encryption.waitForE2eeInitializationTasks()
        XCTAssertEqual(encryption.recoveryState(), .disabled)

        // Use the real SDK client, session guards and receipt codec with
        // isolated in-memory Keychain operations.
        let (clients, metadata) = try custodyConfiguration()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let marker = OIDCInstallationMarker(testDirectory: directory)
        let installation = try marker.createForExplicitSignIn(generation: UUID())
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let envelope = try await custodyEnvelope(client: client, clients: clients, metadata: metadata,
                                                 installation: installation)
        let item = MatrixCustodyRecord.match.merging([
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: try JSONEncoder().encode(envelope)
        ]) { _, new in new }
        XCTAssertEqual(custody.add(item), errSecSuccess)
        let reader = MatrixSessionReader(clients: clients, metadata: metadata, operations: custody)
        let ticket = try reader.loadCurrent()
        return try MatrixLiveRuntime(
            loopbackClient: crossSign ? VerifiedRecoveryFixtureClient(client) : client,
            ticket: ticket, reader: reader,
            sessionStore: MatrixSessionKeychain(generation: ticket.generation, clients: clients, metadata: metadata,
                                                 operations: custody),
            recoverySaveStore: MatrixRecoverySaveStore(ticket: ticket, operations: keychain),
            recoveryOperations: gate, marker: marker
        )
    }

    private func custodyConfiguration() throws -> (MASPublicClients, MASMetadata) {
        let clients = try MASPublicClients(matrix: "01JPHNMXPQ7R8S9T0V2W3X4Y5Z", domain: "01JPHNDXPQ7R8S9T0V2W3X4Y5Z")
        let url = try XCTUnwrap(URL(string: "https://login.example.org"))
        let metadata = MASMetadata(issuer: url.absoluteString, authorizationEndpoint: url,
                                   tokenEndpoint: url, jwksURI: url, revocationEndpoint: url,
                                   signingAlgorithms: ["ES256"])
        return (clients, metadata)
    }

    private func custodyEnvelope(client: Client, clients: MASPublicClients, metadata: MASMetadata,
                                 installation: OIDCInstallation, ttl: TimeInterval = 600) async throws -> MatrixCustodyRecord.Envelope {
        let session = try client.session()
        let stored = MatrixStoredSession(userID: session.userId, deviceID: session.deviceId,
                                         homeserver: MatrixAuthenticatedDevice.homeserver, clientID: clients.matrix,
                                         accessToken: session.accessToken, refreshToken: "fixture-refresh",
                                         expiresAt: Date().addingTimeInterval(ttl))
        let encryption = client.encryption()
        let curveKey = await encryption.curve25519Key()
        let signingKey = await encryption.ed25519Key()
        return MatrixCustodyRecord.Envelope(
            version: 1, installationID: installation.id, generation: installation.generation, issuer: metadata.issuer,
            subject: "fixture", session: stored, passphrase: Data(repeating: 42, count: 32).base64EncodedString(),
            phase: .ready, deviceKeys: .init(curve: try XCTUnwrap(curveKey), ed: try XCTUnwrap(signingKey)),
            sdkOAuth: clients.matrix == MASProduction.combinedMatrixClientID ? true : nil,
            sdkRevocationEndpoint: clients.matrix == MASProduction.combinedMatrixClientID ? metadata.revocationEndpoint : nil
        )
    }

    private func makeController(_ native: NativeSAS, timeout: Duration = .seconds(30)) -> MatrixSASVerification {
        MatrixSASVerification(userID: "@me:example.org", deviceID: "PHONE", timeout: timeout,
                              requireCurrent: { try Task.checkCancellation() }, load: { native })
    }

    private func beginComparison(_ controller: MatrixSASVerification, native: NativeSAS) async -> UUID {
        await controller.request()
        guard case .requested(let id) = controller.state else { XCTFail(); return UUID() }
        native.emit { $0.didAcceptVerificationRequest() }
        await waitFor { native.actions.contains(.start) }
        native.emit { $0.didStartSasVerification() }
        native.emit { $0.didReceiveVerificationData(data: Self.emoji) }
        await waitFor {
            if case .comparing = controller.state { return true }
            return false
        }
        return id
    }

    private func waitFor(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let limit = ContinuousClock.now.advanced(by: .seconds(3))
        while !condition(), ContinuousClock.now < limit {
            try? await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(condition(), file: file, line: line)
    }

    private static var emoji: SessionVerificationData {
        .emojis(emojis: (0..<7).map { _ in TestEmoji(noHandle: .init()) }, indices: Data(repeating: 1, count: 7))
    }

    private static func invite(userID: String = "@me:example.org", deviceID: String = "MAC") -> SessionVerificationRequestDetails {
        SessionVerificationRequestDetails(
            senderProfile: .init(userId: userID, displayName: nil, avatarUrl: nil, status: nil, call: nil),
            flowId: "fixture-flow", deviceId: deviceID, deviceDisplayName: "Fixture Mac",
            firstSeenTimestamp: 1
        )
    }

    private static func lookup(kind: String, user: String) throws -> AliasLookupResponse {
        try NativeAPI.decode(AliasLookupResponse.self, from: JSONSerialization.data(withJSONObject: [
            "state": "assigned", "handle": "person", "principal": "00000000-0000-4000-8000-175097128f22",
            "kind": kind, "generation": 1, "matrixUser": user
        ]))
    }
}

/// The pinned SDK's verification projection depends on a sync round trip.
/// Supply that one input while exercising the real recovery endpoints.
private final class VerifiedRecoveryFixtureClient: Client, @unchecked Sendable {
    private let native: Client
    private let verifiedEncryption: Encryption

    init(_ native: Client) {
        self.native = native
        verifiedEncryption = VerifiedRecoveryFixtureEncryption(native.encryption())
        super.init(noHandle: Client.NoHandle())
    }

    required init(unsafeFromHandle handle: UInt64) { fatalError("Fixture has no Rust handle") }
    override func encryption() -> Encryption { verifiedEncryption }
    override func session() throws -> Session { try native.session() }
    override func retireExternalOauthRefresh() { native.retireExternalOauthRefresh() }
    override func pause() async throws { try await native.pause() }
}

private final class VerifiedRecoveryFixtureEncryption: Encryption, @unchecked Sendable {
    private let native: Encryption

    init(_ native: Encryption) {
        self.native = native
        super.init(noHandle: Encryption.NoHandle())
    }

    required init(unsafeFromHandle handle: UInt64) { fatalError("Fixture has no Rust handle") }
    override func verificationState() -> VerificationState { .verified }
    override func recoveryState() -> RecoveryState { native.recoveryState() }
    override func waitForE2eeInitializationTasks() async { await native.waitForE2eeInitializationTasks() }
    override func backupExistsOnServer() async throws -> Bool { try await native.backupExistsOnServer() }
    override func enableRecovery(waitForBackupsToUpload: Bool, key: SecretStorageKey?,
                                 progressListener: EnableRecoveryProgressListener) async throws -> String {
        try await native.enableRecovery(waitForBackupsToUpload: waitForBackupsToUpload,
                                        key: key, progressListener: progressListener)
    }
}

@MainActor
private final class AuthStageTransport {
    let transport: MASHTTP
    private let script: AuthStageProtocol.Script
    private let issuer = MASProduction.issuer
    private let key = P256.Signing.PrivateKey()
    private var issueCount = 0
    private(set) var domainAuthorizationCalls = 0
    var discoveryCalls: Int { callCount(MASProduction.discoveryURL) }
    var revocationCalls: Int { callCount(URL(string: issuer + "revoke")!) }
    var tokenCalls: Int { callCount(URL(string: issuer + "token")!) }

    init() throws {
        let issuer = MASProduction.issuer
        let discovery = try JSONSerialization.data(withJSONObject: [
            "issuer": issuer, "authorization_endpoint": issuer + "authorize",
            "token_endpoint": issuer + "token", "jwks_uri": issuer + "keys",
            "revocation_endpoint": issuer + "revoke", "id_token_signing_alg_values_supported": ["ES256"],
            "code_challenge_methods_supported": ["S256"]
        ])
        let script = AuthStageProtocol.Script(discovery: discovery)
        self.script = script
        transport = MASHTTP(protocols: [AuthStageProtocol.self], protocolContext: script)
    }

    func setOnline(_ value: Bool) { script.setOnline(value) }
    func restoreMatrixMetadata() { script.restoreMatrixMetadata() }
    func install(_ routes: [URL: AuthStageProtocol.Reply]) { script.install(routes) }
    func callCount(_ url: URL) -> Int { script.callCount(url) }

    func prepareSDKProof(clients: MASPublicClients, device: String, status: Int, mismatch: Bool) throws {
        let now = Int64(Date().timeIntervalSince1970)
        let proof = try JSONSerialization.data(withJSONObject: [
            "issuer": issuer, "subject": "fixture", "clientId": clients.matrix, "deviceId": device,
            "expiresAt": now + 300, "notBefore": now - 1, "scopeFamily": "matrix",
            "future": ["subject": "ignored"]
        ])
        let refusal = Data(#"{"error":"matrix_\#(status)"}"#.utf8)
        install([
            MASHTTP.matrixBindingURL: .init(status: status, body: status == 200 ? proof : refusal),
            MatrixAuthenticatedDevice.whoamiURL: .init(body: try JSONSerialization.data(
                withJSONObject: ["user_id": mismatch ? "@different:example.org" : "@me:example.org",
                                 "device_id": device])),
            URL(string: issuer + "revoke")!: .init(status: 503)
        ])
    }

    func prepareCombinedProof(clients: MASPublicClients, device: String, meStatus: Int) throws {
        try prepareSDKProof(clients: clients, device: device, status: 200, mismatch: false)
        install([
            MASHTTP.domainMeURL: .init(status: meStatus, body: try domainIdentity()),
            URL(string: issuer + "revoke")!: .init(status: 200)
        ])
    }

    func verifyCombinedIdentity(nonce: String, code: String, bearer: String,
                                metadata: MASMetadata) async throws -> VerifiedCombinedSDKIdentity {
        let token = try combinedIDToken(nonce: nonce, code: code, bearer: bearer, metadata: metadata)
        return try await transport.verifyCombinedSDKIdentity(token, expectedNonce: nonce,
            authorizationCode: code, accessToken: bearer, metadata: metadata)
    }

    func combinedIDToken(nonce: String, code: String, bearer: String, metadata: MASMetadata) throws -> String {
        func hash(_ value: String) -> String {
            Data(SHA256.hash(data: Data(value.utf8))).prefix(16).base64URL
        }
        let now = Int64(Date().timeIntervalSince1970)
        let header = try JSONSerialization.data(withJSONObject: ["alg": "ES256", "kid": "fixture"]).base64URL
        let claims = try JSONSerialization.data(withJSONObject: [
            "iss": issuer, "sub": "fixture", "aud": MASProduction.combinedMatrixClientID, "nonce": nonce,
            "iat": now - 1, "exp": now + 300, "at_hash": hash(bearer), "c_hash": hash(code)
        ]).base64URL
        let input = header + "." + claims
        let token = input + "." + (try key.signature(for: Data(input.utf8))).rawRepresentation.base64URL
        let xy = key.publicKey.x963Representation
        let keys = try JSONSerialization.data(withJSONObject: ["keys": [[
            "kty": "EC", "kid": "fixture", "crv": "P-256",
            "x": xy.subdata(in: 1..<33).base64URL, "y": xy.subdata(in: 33..<65).base64URL
        ]]])
        install([metadata.jwksURI: .init(body: keys)])
        return token
    }

    func resumeDomainRead() throws {
        let refresh = try JSONSerialization.data(withJSONObject: [
            "token_type": "Bearer", "expires_in": 120,
            "access_token": "fixture-matrix-refresh-access", "refresh_token": "fixture-matrix-refresh-successor"
        ])
        install([
            MASHTTP.domainMeURL: .init(body: try domainIdentity()),
            URL(string: issuer + "token")!: .init(body: refresh)
        ])
    }

    private func domainIdentity() throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "issuer": issuer, "subject": "fixture", "principal": "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
        ])
    }

    func authorize(_ flow: OIDCFlow, flows: OIDCFlows, failDomainRead: Bool) throws -> OIDCAcceptedCallback {
        issueCount += 1
        let now = Int64(Date().timeIntervalSince1970)
        let header = try JSONSerialization.data(withJSONObject: ["alg": "ES256", "kid": "fixture"]).base64URL
        let claims = try JSONSerialization.data(withJSONObject: [
            "iss": issuer, "sub": "fixture", "aud": flow.clientID, "nonce": flow.nonce,
            "iat": now - 1, "exp": now + 300
        ]).base64URL
        let input = header + "." + claims
        let jwt = input + "." + (try key.signature(for: Data(input.utf8))).rawRepresentation.base64URL
        let scope = URLComponents(url: flow.authorizationURL, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "scope" }?.value
        let token = try JSONSerialization.data(withJSONObject: [
            "token_type": "Bearer", "expires_in": 120, "scope": XCTUnwrap(scope),
            "access_token": "synthetic-access-\(issueCount)", "refresh_token": "synthetic-refresh-\(issueCount)",
            "id_token": jwt
        ])
        let xy = key.publicKey.x963Representation
        let keys = try JSONSerialization.data(withJSONObject: ["keys": [[
            "kty": "EC", "kid": "fixture", "crv": "P-256",
            "x": xy.subdata(in: 1..<33).base64URL, "y": xy.subdata(in: 33..<65).base64URL
        ]]])
        var routes: [URL: AuthStageProtocol.Reply] = [
            URL(string: issuer + "token")!: .init(body: token),
            URL(string: issuer + "keys")!: .init(body: keys),
            URL(string: issuer + "revoke")!: .init(status: failDomainRead ? 503 : 200),
        ]
        if case let .matrix(deviceID) = flow.kind {
            routes[MatrixAuthenticatedDevice.whoamiURL] = .init(body: try JSONSerialization.data(
                withJSONObject: ["user_id": "@me:example.org", "device_id": deviceID]
            ))
        } else {
            domainAuthorizationCalls += 1
            routes[MASHTTP.domainMeURL] = .init(status: failDomainRead ? 503 : 200, body: try domainIdentity())
        }
        install(routes)
        var callback = try XCTUnwrap(URLComponents(url: MASPublicClients.callback, resolvingAgainstBaseURL: false))
        callback.queryItems = [.init(name: "state", value: flow.state), .init(name: "code", value: "fixture-code")]
        return try flows.consume(XCTUnwrap(callback.url), expectedState: flow.state)
    }
}

/// All resource requests stay in process. Echo only a synthetic sequence
/// number so each consumer must have read the latest committed rotation.
private final class PullResourceProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url else { return fail() }
        let header = request.value(forHTTPHeaderField: "Authorization")
        let body: String
        if url.path == "/api/atum/desktop-peer/exchange" {
            guard header == nil, request.value(forHTTPHeaderField: "Cookie") == nil,
                  request.value(forHTTPHeaderField: "X-Atum-Matrix-Authorization") == nil else { return fail() }
            body = #"{"bootstrapToken":"fixture","environmentId":"env-1","expiresAtMs":1997778800000}"#
        } else {
            let prefix = "Bearer fixture-access-"
            guard let header, header.hasPrefix(prefix), let n = Int(header.dropFirst(prefix.count)) else { return fail() }
            switch url.path {
            case "/graph/v1.0/me/drives":
                body = #"{"value":[{"id":"drive-\#(n)","name":"Personal","driveType":"personal"}]}"#
            case "/api/matrix/v1/work/mobile-sync/hosts":
                body = #"{"revision":"rev-\#(n)","hosts":[]}"#
            case "/api/matrix/v1/work/mobile-sync/assertion":
                body = #"{"assertion":"assertion-\#(n)","expiresAt":1997775890,"endpoint":"https://mac-air.atumplatform.com","environmentId":"env-1","targetDeviceServiceId":"11111111-1111-4111-8111-111111111111","targetEnrollmentEpoch":1,"targetRouteEpoch":1}"#
            case "/_matrix/client/v3/search":
                guard url.query == "next_batch=\(n)" else { return fail() }
                body = "page-\(n)"
            default: return fail()
            }
        }
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                              headerFields: ["Content-Type": "application/json"]) else { return fail() }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    private func fail() { client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)) }
}

private final class AuthStageProtocol: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable {
        var status = 200
        var body = Data()
    }

    static let matrixMetadataURL = URL(string: MatrixAuthenticatedDevice.homeserver + "_matrix/client/v1/auth_metadata")!

    // Revocation tasks can outlive the scenario that created them.
    final class Script: NSObject, @unchecked Sendable {
        private let lock = NSLock()
        private var routes: [URL: Reply]
        private var online = false
        private var calls: [URL: Int] = [:]

        init(discovery: Data) {
            let reply = Reply(body: discovery)
            routes = [MASProduction.discoveryURL: reply, matrixMetadataURL: reply]
        }

        func callCount(_ url: URL) -> Int { lock.withLock { calls[url, default: 0] } }
        func restoreMatrixMetadata() {
            lock.withLock { routes[matrixMetadataURL] = routes[MASProduction.discoveryURL] }
        }
        func setOnline(_ value: Bool) { lock.withLock { online = value } }
        func install(_ updates: [URL: Reply]) {
            lock.withLock { routes.merge(updates) { _, new in new } }
        }

        func reply(to url: URL) -> Reply? {
            lock.withLock {
                calls[url, default: 0] += 1
                return online ? routes[url] ?? Reply(status: 404) : nil
            }
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url,
              let script = URLProtocol.property(forKey: MASHTTP.protocolContextKey, in: request) as? Script else {
            XCTFail("An auth fixture request lost its script")
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        guard let reply = script.reply(to: url) else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !reply.body.isEmpty { client?.urlProtocol(self, didLoad: reply.body) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor
private final class FixtureReceiptKeychain: OIDCKeychainOperations {
    var readStatus: OSStatus
    private var data: Data?

    init(readStatus: OSStatus = errSecSuccess) {
        self.readStatus = readStatus
    }

    func copy(_ query: [String: Any]) -> (OSStatus, CFTypeRef?) {
        guard readStatus == errSecSuccess else { return (readStatus, nil) }
        guard let data else { return (errSecItemNotFound, nil) }
        return (errSecSuccess, data as CFData)
    }

    func add(_ attributes: [String: Any]) -> OSStatus {
        guard data == nil else { return errSecDuplicateItem }
        return store(attributes)
    }

    func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus {
        guard data != nil else { return errSecItemNotFound }
        return store(attributes)
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        XCTFail("The runtime must leave receipt deletion to sign-out cleanup")
        return errSecParam
    }

    private func store(_ attributes: [String: Any]) -> OSStatus {
        guard let value = attributes[kSecValueData as String] as? Data else { return errSecParam }
        data = value
        return errSecSuccess
    }
}

@MainActor private final class TestAuthority { var current = true }

private final class TestEmoji: SessionVerificationEmoji, @unchecked Sendable {
    override func symbol() -> String { "🌳" }
    override func description() -> String { "Tree" }
}

private final class NativeSAS: SessionVerificationControllerProtocol, @unchecked Sendable {
    enum Action: Equatable { case acknowledge, accept, start, request, approve, decline, cancel }

    private let lock = NSLock()
    private var delegate: SessionVerificationControllerDelegate?
    private var calls: [Action] = []
    private var cancellation: SessionVerificationCancelInfo?
    var actions: [Action] { lock.withLock { calls } }

    func setDelegate(delegate: SessionVerificationControllerDelegate?) { lock.withLock { self.delegate = delegate } }
    func emit(_ event: (SessionVerificationControllerDelegate) -> Void) {
        if let delegate = lock.withLock({ delegate }) { event(delegate) }
    }
    func receivePeerCancel() {
        lock.withLock { cancellation = .init(reason: "fixture", cancelCode: "m.user", cancelledByUs: false) }
        emit { $0.didCancel() }
    }
    private func append(_ action: Action) { lock.withLock { calls.append(action) } }
    func acceptVerificationRequest() async throws { append(.accept) }
    func acknowledgeVerificationRequest(senderId: String, flowId: String) async throws { append(.acknowledge) }
    func approveVerification() async throws { append(.approve) }
    func cancelVerification() async throws { append(.cancel) }
    func declineVerification() async throws { append(.decline) }
    func requestCancelInfo() -> SessionVerificationCancelInfo? { lock.withLock { cancellation } }
    func sasCancelInfo() -> SessionVerificationCancelInfo? { nil }
    func requestDeviceVerification() async throws { append(.request) }
    func requestUserVerification(userId: String) async throws { XCTFail("Expected self-verification") }
    func startSasVerification() async throws { append(.start) }
}

/// Bounded timeline of one loopback fixture. `StaticString` keeps request data
/// out, and its own lock lets a failing test read it while the server is stuck.
private final class LoopbackTrace: @unchecked Sendable {
    private let lock = NSLock()
    private let clock = ContinuousClock.now
    private var iteration = 0
    private var connections = 0
    private var events: [String] = []

    func begin(iteration: Int) {
        lock.withLock { self.iteration = iteration }
        note("iteration")
    }

    func accept() -> Int {
        let id = lock.withLock {
            connections += 1
            return connections
        }
        note("accept", id)
        return id
    }

    func note(_ event: StaticString, _ connection: Int = 0) {
        lock.withLock {
            if events.count == 120 { events.removeFirst() }
            events.append("+\(elapsed)ms i\(iteration) c\(connection) \(event)")
        }
    }

    func report() -> String {
        lock.withLock {
            "Loopback events (+ms, iteration, connection)\n" + events.joined(separator: "\n")
        }
    }

    private var elapsed: Int { Int(clock.duration(to: .now) / .milliseconds(1)) }

    static func name(_ state: NWConnection.State) -> StaticString {
        switch state {
        case .setup: "setup"
        case .waiting: "waiting"
        case .preparing: "preparing"
        case .ready: "ready"
        case .failed(.tls): "failed-tls"
        case .failed: "failed"
        case .cancelled: "cancelled"
        @unknown default: "unknown"
        }
    }
}

/// A loopback protocol fixture for the native library. The only keys seen here
/// are ephemeral test keys generated by the selected simulator binary.
private final class SecurityFixtureHomeserver: @unchecked Sendable {
    private enum Failure: Error { case unreachable }
    struct OAuthCode {
        let challenge, clientID, deviceID, access, refresh, idToken: String
        var interruptFirstPost: Bool
    }

    private let listener: NWListener
    private let oauthIssuer: URL?
    private let usesTLS: Bool
    private let trace: LoopbackTrace?
    private var requireSigningApproval: Bool
    private let queue = DispatchQueue(label: "MatrixSecurityTests.fixture")
    private var accountData: [String: [String: Any]] = [:]
    private var deviceKeys: [String: [String: Any]] = [:]
    private var identity: [String: [String: Any]] = [:]
    private var backup: [String: Any]?
    private var roomEvents: [String?] = []
    private var signingStatuses: [Int] = []
    private var messages: [String] = []
    private var writes: [String] = []
    private var backupCheckCount = 0
    private var initialAbsence = false
    private var deniesBackupChecks = false
    private var receivedRequests = 0
    private var requiredRotation = 1
    private var submitted = Set<String>()
    private var softLogout = false
    private var tokenFailure: Int?
    private var holdReply = false
    private var heldReply: (() -> Void)?
    private var confirmedAt: ContinuousClock.Instant?
    var refusalTime: ContinuousClock.Instant? { queue.sync { confirmedAt } }
    var uniqueGrants: Int { queue.sync { submitted.count } }
    func requireRotation(_ count: Int, soft: Bool = false, failure: Int? = nil, hold: Bool = false) {
        queue.sync {
            requiredRotation = count
            softLogout = soft
            tokenFailure = failure
            holdReply = hold
        }
    }
    func releaseTokenResponse() {
        queue.sync {
            heldReply?()
            heldReply = nil
        }
    }

    private var tokenPosts = 0
    private var whoamiCalls = 0
    private var oauthCodes: [String: OAuthCode] = [:]
    private var oauthDevices: [String: String] = [:]

    init(requireSigningApproval: Bool = false, oauthIssuer: URL? = nil, tlsIdentity: sec_identity_t? = nil,
         trace: LoopbackTrace? = nil) throws {
        self.trace = trace
        self.requireSigningApproval = requireSigningApproval
        self.oauthIssuer = oauthIssuer
        usesTLS = tlsIdentity != nil
        let config: NWParameters
        if let tlsIdentity {
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_local_identity(tls.securityProtocolOptions, tlsIdentity)
            config = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        } else {
            config = .tcp
        }
        config.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: config)
    }

    var roomEncryptionEvents: [String?] { queue.sync { roomEvents } }
    var signingUploads: [Int] { queue.sync { signingStatuses } }
    var recoveryWrites: [String] { queue.sync { writes } }
    var hasServerBackup: Bool { queue.sync { backup != nil } }
    var activeBackupVersion: String? { queue.sync { backup?["version"] as? String } }
    var hasServerIdentity: Bool { queue.sync { !identity.isEmpty } }
    var hasDefaultStorageKey: Bool { queue.sync { accountData["m.secret_storage.default_key"]?["key"] != nil } }
    var plainMessages: [String] { queue.sync { messages } }
    var backupChecksBeforeFirstWrite: Int { queue.sync { backupCheckCount } }
    var requestCount: Int { queue.sync { receivedRequests } }
    var oauthTokenPosts: Int { queue.sync { tokenPosts } }
    var oauthWhoamiCalls: Int { queue.sync { whoamiCalls } }

    func registerOAuthCode(_ code: String, response: OAuthCode) {
        queue.sync { oauthCodes[code] = response }
    }

    func seedExistingBackup(absentFirst: Bool) {
        queue.sync {
            initialAbsence = absentFirst
            backup = ["version": "1", "count": 0, "etag": "fixture",
                      "algorithm": "m.megolm_backup.v1.curve25519-aes-sha2",
                      "auth_data": ["public_key": String(Data(repeating: 42, count: 32).base64EncodedString().dropLast()),
                                    "signatures": [:]]]
        }
    }

    func failBackupChecks() { queue.sync { deniesBackupChecks = true } }

    func allowSigningUpload() { queue.sync { requireSigningApproval = false } }

    func recoveryFingerprint() throws -> SHA256.Digest {
        try queue.sync {
            let state: [String: Any] = ["identity": identity, "backup": backup ?? [:], "accountData": accountData]
            return SHA256.hash(data: try JSONSerialization.data(withJSONObject: state, options: .sortedKeys))
        }
    }

    func start() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                let id = trace?.accept() ?? 0
                if let trace {
                    connection.stateUpdateHandler = { trace.note(LoopbackTrace.name($0), id) }
                }
                connection.start(queue: queue)
                receive(connection, id: id)
            }
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    listener.stateUpdateHandler = nil
                    if let endpoint {
                        continuation.resume(returning: endpoint)
                    } else {
                        continuation.resume(throwing: Failure.unreachable)
                    }
                case .failed:
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: Failure.unreachable)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }

    private var endpoint: String? {
        listener.port.map { "\(usesTLS ? "https" : "http")://127.0.0.1:\($0.rawValue)" }
    }

    private func receive(_ connection: NWConnection, id: Int, buffer: Data = Data()) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, error in
            if error != nil || data == nil { self?.trace?.note(error == nil ? "receive-ended" : "receive-failed", id) }
            guard let self, error == nil, let data else { connection.cancel(); return }
            if buffer.isEmpty { trace?.note("first-byte", id) }
            let message = buffer + data
            if replyIfComplete(message, connection: connection, id: id) { return }
            guard !complete, message.count < 2_000_000 else { connection.cancel(); return }
            receive(connection, id: id, buffer: message)
        }
    }

    private func replyIfComplete(_ message: Data, connection: NWConnection, id: Int) -> Bool {
        guard let separator = message.range(of: Data([13, 10, 13, 10])),
              let header = String(data: message[..<separator.lowerBound], encoding: .utf8),
              let first = header.components(separatedBy: "\r\n").first
        else { return false }
        let request = first.split(separator: " ")
        guard request.count >= 2 else { connection.cancel(); return true }
        let length = header.components(separatedBy: "\r\n")
            .first { $0.lowercased().hasPrefix("content-length:") }
            .flatMap { Int($0.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) } ?? 0
        let body = message[separator.upperBound...]
        guard body.count >= length else { return false }
        let path = String(request[1]).split(separator: "?", maxSplits: 1).first.map(String.init) ?? ""
        let data = Data(body.prefix(length))
        let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        receivedRequests += 1
        trace?.note(path == "/token" ? "request-token" : path.hasSuffix("/displayname") ? "request-profile"
            : "request-other", id)
        let (status, response) = if usesTLS && request[0] == "POST" && path == "/token" {
            oauthTokenReply(data)
        } else if usesTLS && path.hasSuffix("/displayname") {
            displayNameReply(header)
        } else if usesTLS && request[0] == "GET" && path.hasSuffix("/account/whoami") {
            oauthWhoamiReply(header)
        } else {
            reply(method: String(request[0]), path: path, payload: payload)
        }
        let responseData = (try? JSONSerialization.data(withJSONObject: response)) ?? Data("{}".utf8)
        let headers = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(responseData.count)\r\nConnection: close\r\n\r\n"
        trace?.note(status.hasPrefix("200") ? "reply-200" : "reply-other", id)
        let send = { [trace] in
            connection.send(content: Data(headers.utf8) + responseData,
                            completion: .contentProcessed { error in
                                trace?.note(error == nil ? "sent" : "send-failed", id)
                                connection.cancel()
                            })
        }
        if holdReply && path == "/token" { heldReply = send } else { send() }
        return true
    }

    private func displayNameReply(_ headers: String) -> (String, [String: Any]) {
        let expected = "authorization: bearer fixture-access-\(requiredRotation)"
        guard tokenPosts >= requiredRotation, headers.lowercased().components(separatedBy: "\r\n").contains(expected) else {
            return ("401 Unauthorized", ["errcode": "M_UNKNOWN_TOKEN", "error": "Expired", "soft_logout": softLogout])
        }
        return ("200 OK", [:])
    }

    private func oauthTokenReply(_ data: Data) -> (String, [String: Any]) {
        tokenPosts += 1
        let form = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "+", with: "%20")
        let fields = URLComponents(string: "?" + form)?.queryItems ?? []
        func field(_ name: String) -> String? { fields.first { $0.name == name }?.value }
        if field("grant_type") == "refresh_token" {
            let expected = tokenPosts == 1 ? "fixture-refresh" : "fixture-refresh-\(tokenPosts - 1)"
            guard let grant = field("refresh_token"), submitted.insert(grant).inserted, grant == expected else {
                return ("400 Bad Request", ["error": "invalid_request"])
            }
            if tokenFailure == 400 {
                confirmedAt = .now
                return ("400 Bad Request", ["error": "invalid_grant"])
            }
            if tokenFailure == 503 { return ("503 Service Unavailable", [:]) }
            return ("200 OK", ["token_type": "Bearer", "access_token": "fixture-access-\(tokenPosts)",
                               "refresh_token": "fixture-refresh-\(tokenPosts)", "expires_in": 5])
        }
        guard field("grant_type") == "authorization_code", field("redirect_uri") == MASPublicClients.callback.absoluteString,
              let code = field("code"), var grant = oauthCodes[code], field("client_id") == grant.clientID,
              let verifier = field("code_verifier"),
              Data(SHA256.hash(data: Data(verifier.utf8))).base64URL == grant.challenge else {
            return ("400 Bad Request", ["error": "invalid_grant"])
        }
        if grant.interruptFirstPost {
            grant.interruptFirstPost = false
            oauthCodes[code] = grant
            return ("503 Service Unavailable", [:])
        }
        oauthCodes.removeValue(forKey: code)
        oauthDevices[grant.access] = grant.deviceID
        return ("200 OK", ["token_type": "Bearer", "access_token": grant.access, "refresh_token": grant.refresh,
                           "expires_in": 300, "id_token": grant.idToken])
    }

    private func oauthWhoamiReply(_ headers: String) -> (String, [String: Any]) {
        whoamiCalls += 1
        let prefix = "authorization: bearer "
        guard let header = headers.components(separatedBy: "\r\n").first(where: { $0.lowercased().hasPrefix(prefix) }),
              let device = oauthDevices[String(header.dropFirst(prefix.count))] else {
            return ("401 Unauthorized", ["errcode": "M_UNKNOWN_TOKEN", "error": "Expected the issued fixture bearer"])
        }
        return ("200 OK", ["user_id": "@me:example.org", "device_id": device])
    }

    private func reply(method: String, path: String, payload: [String: Any]) -> (String, [String: Any]) {
        let ok = "200 OK"
        let notFound: (String, [String: Any]) = ("404 Not Found", [
            "errcode": "M_NOT_FOUND", "error": "Fixture resource does not exist"
        ])
        if path.hasSuffix("/versions") {
            return (ok, ["versions": [oauthIssuer == nil ? "v1.17" : "v1.19"], "unstable_features": [:]])
        }
        if path.hasSuffix("/auth_metadata"), let oauthIssuer {
            guard let authorizationOrigin = usesTLS ? endpoint.flatMap(URL.init(string:)) : oauthIssuer else { return notFound }
            return (ok, ["issuer": oauthIssuer.absoluteString,
                "authorization_endpoint": authorizationOrigin.appendingPathComponent("authorize").absoluteString,
                "token_endpoint": authorizationOrigin.appendingPathComponent("token").absoluteString,
                "revocation_endpoint": oauthIssuer.appendingPathComponent("revoke").absoluteString,
                "response_types_supported": ["code"], "response_modes_supported": ["query", "fragment"],
                "grant_types_supported": ["authorization_code", "refresh_token"],
                "code_challenge_methods_supported": ["S256"]])
        }
        if path.hasSuffix("/keys/query") {
            var keys: [String: Any] = ["failures": [:], "device_keys": ["@me:example.org": deviceKeys]]
            for (kind, key) in identity { keys[kind] = ["@me:example.org": key] }
            return (ok, keys)
        }
        if path.hasSuffix("/keys/upload") {
            if let key = payload["device_keys"] as? [String: Any], let device = key["device_id"] as? String {
                deviceKeys[device] = key
            }
            return (ok, ["one_time_key_counts": ["signed_curve25519": 50]])
        }
        if path.hasSuffix("/keys/device_signing/upload") {
            if requireSigningApproval || !identity.isEmpty {
                signingStatuses.append(401)
                return ("401 Unauthorized", [
                    "session": "fixture-approval",
                    "flows": [["stages": ["m.oauth"]], ["stages": ["org.matrix.cross_signing_reset"]]],
                    "params": [
                        "m.oauth": ["url": "https://example.invalid/account?action=org.matrix.cross_signing_reset"],
                        "org.matrix.cross_signing_reset": [
                            "url": "https://example.invalid/account?action=org.matrix.cross_signing_reset"
                        ]
                    ]
                ])
            }
            signingStatuses.append(200)
            for kind in ["master_key", "self_signing_key", "user_signing_key"] {
                identity[kind + "s"] = payload[kind] as? [String: Any]
            }
            return (ok, [:])
        }
        if path.hasSuffix("/keys/signatures/upload") { return (ok, ["failures": [:]]) }
        if let eventType = path.components(separatedBy: "/account_data/").last,
           path.contains("/account_data/") {
            let key = eventType.removingPercentEncoding ?? eventType
            if method == "PUT" {
                if key == "m.secret_storage.default_key", payload["key"] == nil {
                    writes.append("clear default key")
                } else {
                    writes.append("write account data")
                }
                accountData[key] = payload
                return (ok, [:])
            }
            return accountData[key].map { (ok, $0) } ?? notFound
        }
        if path.hasSuffix("/room_keys/version") || path.hasSuffix("/room_keys/version/1") {
            if method == "POST" {
                let version = backup == nil ? "1" : "2"
                writes.append("create backup")
                backup = payload.merging(["version": version, "count": 0, "etag": "fixture"]) { _, new in new }
                return (ok, ["version": version])
            }
            if method == "DELETE" {
                writes.append("delete backup")
                backup = nil
                return (ok, [:])
            }
            if writes.isEmpty { backupCheckCount += 1 }
            if deniesBackupChecks { return ("403 Forbidden", ["errcode": "M_FORBIDDEN"]) }
            if initialAbsence {
                initialAbsence = false
                return notFound
            }
            return backup.map { (ok, $0) } ?? notFound
        }
        if path.hasSuffix("/room_keys/keys") { return (ok, ["rooms": [:], "etag": "fixture", "count": 0]) }
        if path.contains("/sendToDevice/") { return (ok, [:]) }
        if method == "POST", path.removingPercentEncoding?.hasSuffix("/rooms/!plain:example.org/join") == true {
            return (ok, ["room_id": "!plain:example.org"])
        }
        if method == "PUT", path.contains("/send/m.room.message/"), let body = payload["body"] as? String {
            messages.append(body)
            return (ok, ["event_id": "$plain-message"])
        }
        if path.hasSuffix("/createRoom") {
            let events = payload["initial_state"] as? [[String: Any]] ?? []
            let encryption = events.first { $0["type"] as? String == "m.room.encryption" }
            let content = encryption?["content"] as? [String: Any]
            roomEvents.append(content?["algorithm"] as? String)
            return (ok, ["room_id": "!fixture\(roomEvents.count):example.org"])
        }
        return notFound
    }
}
