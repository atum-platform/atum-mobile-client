import XCTest
import Foundation
import CryptoKit
import Security
@testable import AtumNativeAPI

final class OIDCSignInTests: XCTestCase {
    override func tearDown() { MASProtocol.state.reset(); super.tearDown() }

    @MainActor private final class Operations: OIDCKeychainOperations {
        private var records: [[String: Any]] = []
        var item: [String: Any]? {
            get { records.first { $0[kSecAttrService as String] as? String == OIDCDomainKeychain.service } }
            set {
                records.removeAll { $0[kSecAttrService as String] as? String == OIDCDomainKeychain.service }
                if let newValue { records.append(newValue) }
            }
        }
        var pending: [[String: Any]] {
            records.filter { $0[kSecAttrService as String] as? String == StrandedSessionArchive.domainArchiveService }
        }
        var failAdd = false
        enum Fault: CaseIterable, Equatable {
            case beforeAdd, afterAdd, beforeBind, afterBind, beforeMove, afterMove, beforeDelete, afterDelete
        }
        var fault: Fault?

        private func matches(_ item: [String: Any], _ query: [String: Any]) -> Bool {
            [kSecAttrService, kSecAttrAccount, kSecAttrAccessGroup].allSatisfy { key in
                guard let expected = query[key as String] as? String else { return true }
                return item[key as String] as? String == expected
            }
        }
        func copy(_ query: [String: Any]) -> (OSStatus, CFTypeRef?) {
            let found = records.filter { matches($0, query) }
            guard let item = found.first else { return (errSecItemNotFound, nil) }
            if query[kSecMatchLimit as String] as? String == kSecMatchLimitAll as String {
                return (errSecSuccess, found as CFArray)
            }
            return (errSecSuccess, item as CFDictionary)
        }
        func add(_ attributes: [String: Any]) -> OSStatus {
            if failAdd || consume(.beforeAdd) { return errSecInteractionNotAllowed }
            guard !records.contains(where: { matches($0, attributes) }) else { return errSecDuplicateItem }
            records.append(attributes)
            return consume(.afterAdd) ? errSecInteractionNotAllowed : errSecSuccess
        }
        func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus {
            let isMove = attributes[kSecAttrService as String] != nil
            if consume(isMove ? .beforeMove : .beforeBind) { return errSecInteractionNotAllowed }
            guard let index = records.firstIndex(where: { matches($0, query) }) else { return errSecItemNotFound }
            records[index].merge(attributes) { _, new in new }
            return consume(isMove ? .afterMove : .afterBind) ? errSecInteractionNotAllowed : errSecSuccess
        }
        func delete(_ query: [String: Any]) -> OSStatus {
            if consume(.beforeDelete) { return errSecInteractionNotAllowed }
            guard let index = records.firstIndex(where: { matches($0, query) }) else { return errSecItemNotFound }
            records.remove(at: index)
            return consume(.afterDelete) ? errSecInteractionNotAllowed : errSecSuccess
        }
        private func consume(_ expected: Fault) -> Bool {
            guard fault == expected else { return false }
            fault = nil
            return true
        }
    }

    @MainActor private final class MatrixOperations: OIDCKeychainOperations {
        var item: [String: Any]?
        var failAdd = false
        var loseAddReadback = false
        var loseUpdateReadback = false
        private var refuseRead = false
        func copy(_ query: [String: Any]) -> (OSStatus, CFTypeRef?) {
            if refuseRead { refuseRead = false; return (errSecInteractionNotAllowed, nil) }
            guard let item else { return (errSecItemNotFound, nil) }
            if query[kSecMatchLimit as String] as? String == kSecMatchLimitAll as String {
                var attributes = item
                attributes.removeValue(forKey: kSecValueData as String)
                return (errSecSuccess, [attributes] as CFArray)
            }
            return (errSecSuccess, item as CFDictionary)
        }
        func add(_ attributes: [String: Any]) -> OSStatus {
            if failAdd { return errSecInteractionNotAllowed }
            guard item == nil else { return errSecDuplicateItem }
            refuseRead = loseAddReadback
            item = attributes; return errSecSuccess
        }
        func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus {
            guard item != nil else { return errSecItemNotFound }
            refuseRead = loseUpdateReadback
            item?.merge(attributes) { _, new in new }; return errSecSuccess
        }
        func delete(_ query: [String: Any]) -> OSStatus { XCTFail("Matrix custody must survive domain retry"); return errSecParam }
    }

    private final class PreflightOperations: MatrixKeychainReading, @unchecked Sendable {
        private let lock = NSLock()
        private var items: [[String: Any]] = []
        private var queries: [[String: Any]] = []
        func replace(_ items: [[String: Any]]) { lock.withLock { self.items = items } }
        func copy(_ query: [String: Any]) -> (OSStatus, CFTypeRef?) {
            lock.withLock {
                queries.append(query)
                guard !items.isEmpty else { return (errSecItemNotFound, nil) }
                if query[kSecMatchLimit as String] as? String == kSecMatchLimitAll as String {
                    return (errSecSuccess, items.map { item in
                        var attributes = item
                        attributes.removeValue(forKey: kSecValueData as String)
                        return attributes
                    } as CFArray)
                }
                return (errSecSuccess, items[0] as CFDictionary)
            }
        }
        var materialReads: Int {
            lock.withLock { queries.filter { $0[kSecReturnData as String] as? Bool == true }.count }
        }
    }

    @MainActor private final class Fixture {
        let clients: MASPublicClients, metadata: MASMetadata
        let key = P256.Signing.PrivateKey(), flows = OIDCFlows(), operations = Operations()
        let preflight = PreflightOperations()
        let marker: OIDCInstallationMarker, installation: OIDCInstallation
        let transport = MASHTTP(protocols: [MASProtocol.self])
        var issued: [OIDCFlow] = []
        let matrixSubject: String
        var domainSubject: String, meSubject: String
        var matrixUser = "@p2-synthetic:atum.invalid"
        var betaFeatures: Bool?
        var denyDomain = false, revokeStatus = 200
        var domainMeReply: MASProtocol.Reply?
        var whoamiReply: MASProtocol.Reply?
        var onMe: (() -> Void)?
        var onRevoke: (() -> Void)?
        var beforeDomainCallback: (() throws -> Void)?
        var principal = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
        init(directory: URL, issuer: String = "https://auth.atum.test/",
             subject: String = "synthetic-subject") throws {
            matrixSubject = subject
            domainSubject = subject
            meSubject = subject
            clients = try .init(matrix: "01JPHNMXPQ7R8S9T0V2W3X4Y5Z", domain: "01JPHNDXPQ7R8S9T0V2W3X4Y5Z")
            metadata = try .decode(JSONSerialization.data(withJSONObject: ["issuer": issuer,
                "authorization_endpoint": issuer + "authorize", "token_endpoint": issuer + "token",
                "jwks_uri": issuer + "keys", "revocation_endpoint": issuer + "revoke",
                "id_token_signing_alg_values_supported": ["ES256"], "code_challenge_methods_supported": ["S256"]]),
                expectedIssuer: issuer)
            marker = OIDCInstallationMarker(directory: directory)
            installation = try marker.createForExplicitSignIn(generation: UUID())
        }
        func store() -> OIDCDomainKeychain {
            OIDCDomainKeychain(generation: installation.generation, clients: clients, metadata: metadata, operations: operations)
        }
        func reader() -> MatrixSessionReader {
            MatrixSessionReader(clients: clients, metadata: metadata, operations: preflight)
        }
        func readyMatrix(using signIn: OIDCSignIn) async throws -> MatrixCustodyTicket {
            let matrix = try await signIn.matrix(deviceID: "P2-DEVICE", sessionReader: reader())
            return try commitMatrix(matrix)
        }
        func commitMatrix(_ matrix: OIDCMatrixSignIn) throws -> MatrixCustodyTicket {
            let store = MatrixSessionKeychain(generation: installation.generation, clients: clients,
                                              metadata: metadata, operations: MatrixOperations())
            let prepared = try store.prepare(device: matrix.device, marker: marker,
                                             requestStartedAt: matrix.delivery.requestStartedAt)
            let key = Data(repeating: 42, count: 32).base64EncodedString().replacingOccurrences(of: "=", with: "")
            return try store.commitPrepared(prepared, marker: marker, curve25519: key, ed25519: key)
        }
        func replayDomainQuarantine() async throws {
            try await OIDCDomainKeychain.replayQuarantine(using: transport, clients: clients.domain,
                metadata: metadata, generation: installation.generation, operations: operations)
        }
        func sdkGrant() -> MatrixSDKGrant {
            .init(accessToken: "sdk-matrix-access", refreshToken: "sdk-matrix-refresh",
                  userID: matrixUser, deviceID: "P2-DEVICE", homeserver: MatrixAuthenticatedDevice.homeserver,
                  clientID: clients.matrix)
        }
        func sdkBinding(overrides: [String: Any] = [:]) throws -> Data {
            let now = Int64(Date().timeIntervalSince1970)
            let fields: [String: Any] = ["issuer": metadata.issuer, "subject": domainSubject,
                "clientId": clients.matrix, "deviceId": "P2-DEVICE", "expiresAt": now + 120,
                "notBefore": now - 1, "scopeFamily": "matrix"]
            return try JSONSerialization.data(withJSONObject: fields.merging(overrides) { _, incoming in incoming })
        }
        func combinedIdentityToken(nonce: String, code: String, bearer: String,
                                   overrides: [String: Any] = [:]) throws -> (String, Data) {
            func hash(_ value: String) -> String {
                Data(SHA256.hash(data: Data(value.utf8))).prefix(16).base64URL
            }
            let now = Int64(Date().timeIntervalSince1970)
            let claims: [String: Any] = ["iss": metadata.issuer, "aud": MASProduction.combinedMatrixClientID,
                "sub": matrixSubject, "nonce": nonce, "iat": now - 1, "exp": now + 300,
                "at_hash": hash(bearer), "c_hash": hash(code)]
            let header = try JSONSerialization.data(withJSONObject: ["alg": "ES256", "kid": "fixture"]).base64URL
            let payload = try JSONSerialization.data(withJSONObject: claims.merging(overrides) { _, new in new }).base64URL
            let input = header + "." + payload
            let signature = try key.signature(for: Data(input.utf8)).rawRepresentation.base64URL
            let xy = key.publicKey.x963Representation
            let keys = try JSONSerialization.data(withJSONObject: ["keys": [["kty": "EC", "kid": "fixture",
                "crv": "P-256", "x": xy.subdata(in: 1..<33).base64URL, "y": xy.subdata(in: 33..<65).base64URL]]])
            return (input + "." + signature, keys)
        }
        func custodyTicket(phase: MatrixCustodyRecord.Phase, installationID: UUID? = nil,
                           generation: UUID? = nil, issuer: String? = nil,
                           clientID: String? = nil, subject: String = "synthetic-subject") -> MatrixCustodyTicket {
            let stored = MatrixStoredSession(userID: "@p2-synthetic:atum.invalid", deviceID: "P2-DEVICE",
                homeserver: MatrixAuthenticatedDevice.homeserver, clientID: clientID ?? clients.matrix,
                accessToken: "p2-matrix-access", refreshToken: "p2-matrix-refresh",
                expiresAt: Date().addingTimeInterval(300))
            let key = Data(repeating: 42, count: 32).base64EncodedString().replacingOccurrences(of: "=", with: "")
            let envelope = MatrixCustodyRecord.Envelope(version: 1,
                installationID: installationID ?? installation.id,
                generation: generation ?? installation.generation,
                issuer: issuer ?? metadata.issuer, subject: subject, session: stored,
                passphrase: Data(repeating: 41, count: 32).base64EncodedString(), phase: phase,
                deviceKeys: phase == .ready ? .init(curve: key, ed: key) : nil)
            return MatrixCustodyTicket(envelope: envelope)
        }
        func custodyItem(phase: MatrixCustodyRecord.Phase, installationID: UUID? = nil,
                         generation: UUID? = nil, issuer: String? = nil,
                         clientID: String? = nil, subject: String = "synthetic-subject") throws -> [String: Any] {
            let ticket = custodyTicket(phase: phase, installationID: installationID,
                generation: generation, issuer: issuer, clientID: clientID, subject: subject)
            var item = MatrixCustodyRecord.match
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            item[kSecAttrSynchronizable as String] = false
            item[kSecValueData as String] = try JSONEncoder().encode(ticket.envelope)
            return item
        }
        func coordinator(revocations: OIDCRevocationJournal? = nil) -> OIDCSignIn {
            OIDCSignIn(clients: clients, metadata: metadata, flows: flows, transport: transport, revocations: revocations) { [self] flow in
                issued.append(flow)
                if flow.kind == .domain && denyDomain { throw OIDCFailure.authorizationDenied }
                let now = Int64(Date().timeIntervalSince1970)
                let subject = flow.kind == .domain ? domainSubject : matrixSubject
                let header = try JSONSerialization.data(withJSONObject: ["alg": "ES256", "kid": "p2-signin"]).base64URL
                let claims = try JSONSerialization.data(withJSONObject: ["iss": metadata.issuer, "sub": subject,
                    "aud": flow.clientID, "nonce": flow.nonce, "iat": now - 1, "exp": now + 300]).base64URL
                let input = header + "." + claims
                let jwt = input + "." + (try key.signature(for: Data(input.utf8))).rawRepresentation.base64URL
                let scope = URLComponents(url: flow.authorizationURL, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "scope" }!.value!
                let response = try JSONSerialization.data(withJSONObject: ["token_type": "Bearer", "expires_in": 120,
                    "access_token": "p2-access-" + flow.clientID, "refresh_token": "p2-refresh-" + flow.clientID,
                    "scope": scope, "id_token": jwt])
                let bytes = key.publicKey.x963Representation
                let keys = try JSONSerialization.data(withJSONObject: ["keys": [["kty": "EC", "kid": "p2-signin",
                    "crv": "P-256", "x": bytes.subdata(in: 1..<33).base64URL, "y": bytes.subdata(in: 33..<65).base64URL]]])
                let deviceID: String
                if case let .matrix(requested) = flow.kind { deviceID = requested } else { deviceID = "P2-DEVICE" }
                let whoami = try JSONSerialization.data(withJSONObject: ["user_id": matrixUser, "device_id": deviceID])
                var meFields: [String: Any] = ["issuer": metadata.issuer, "subject": meSubject,
                                               "principal": principal, "handle": "synthetic"]
                meFields["betaFeatures"] = betaFeatures
                let me = try JSONSerialization.data(withJSONObject: meFields)
                let tokenURL = metadata.tokenEndpoint, keysURL = metadata.jwksURI, revokeURL = metadata.revocationEndpoint
                let status = revokeStatus, meReply = domainMeReply, observedMe = onMe, whoamiReply = self.whoamiReply
                let observedRevoke = onRevoke
                MASProtocol.state.handler = { request in
                    if request.url == tokenURL { return .json(response) }
                    if request.url == keysURL { return .json(keys) }
                    if request.url == MatrixAuthenticatedDevice.whoamiURL { return whoamiReply ?? .json(whoami) }
                    if request.url == MASHTTP.domainMeURL { observedMe?(); return meReply ?? .json(me) }
                    if request.url == revokeURL { observedRevoke?(); return .init(status: status, headers: [:]) }
                    return .init(status: 404)
                }
                if flow.kind == .domain { try beforeDomainCallback?() }
                var callback = URLComponents(url: MASPublicClients.callback, resolvingAgainstBaseURL: false)!
                callback.queryItems = [.init(name: "state", value: flow.state), .init(name: "code", value: "p2-code-" + flow.clientID)]
                return try flows.consume(callback.url!, expectedState: flow.state)
            }
        }
    }

    @MainActor func testTemporaryIdentityFailureRetainsVerifiedBindingAcrossRelaunchAndRotation() async throws {
        let fixture = try Fixture(directory: directory())
        fixture.domainMeReply = .init(status: 503)
        let signIn = fixture.coordinator()
        let matrix = fixture.custodyTicket(phase: .ready)
        let store = fixture.store()
        do {
            _ = try await signIn.domain(matrix: matrix, installation: fixture.installation, store: store)
            XCTFail("Unavailable /me bound account")
        } catch { XCTAssertEqual(error as? MASHTTPFailure, .httpStatus(503)) }
        XCTAssertEqual(try store.load()?.phase, .ready)
        XCTAssertThrowsError(try store.resume(installation: fixture.marker))

        // Advance the persisted grant's expiry without delaying the test.
        let original = try XCTUnwrap(store.load())
        try store.save(OIDCStoredGrant(generation: original.generation, issuer: original.issuer,
            clientID: original.clientID, subject: original.subject, accessToken: original.accessToken,
            refreshToken: original.refreshToken, expiresAt: Date(timeIntervalSince1970: 100), phase: .ready, attempt: nil))
        let renewed = Data(#"{"token_type":"Bearer","access_token":"synthetic-rotated-access","refresh_token":"synthetic-rotated-refresh","expires_in":120}"#.utf8)
        MASProtocol.state.reset()
        MASProtocol.state.handler = { request in
            if request.url == MASHTTP.domainMeURL { return .init(status: 503) }
            return .json(renewed)
        }
        let relaunch = fixture.store()
        do {
            _ = try await fixture.coordinator().domain(matrix: matrix, installation: fixture.installation, store: relaunch)
            XCTFail("Unavailable /me bound account")
        } catch { XCTAssertEqual(error as? MASHTTPFailure, .httpStatus(503)) }
        XCTAssertEqual(try relaunch.load()?.refreshToken, "synthetic-rotated-refresh")
        XCTAssertEqual(MASProtocol.state.requests.map(\.url), [fixture.metadata.tokenEndpoint, MASHTTP.domainMeURL])

        let me = try JSONSerialization.data(withJSONObject: ["issuer": fixture.metadata.issuer,
            "subject": "synthetic-subject", "principal": fixture.principal])
        MASProtocol.state.reset()
        MASProtocol.state.handler = { request in
            XCTAssertEqual(request.url, MASHTTP.domainMeURL)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer synthetic-rotated-access")
            return .json(me)
        }
        let rebound = try await fixture.coordinator().domain(matrix: matrix, installation: fixture.installation,
                                                             store: fixture.store())
        XCTAssertEqual(rebound.binding.principal.rawValue, fixture.principal)
        XCTAssertEqual(fixture.issued.count, 1)
        XCTAssertEqual(MASProtocol.state.requests.map(\.url), [MASHTTP.domainMeURL])
    }

    @MainActor func testMatrixDeliveryIsJournaledWhenWhoamiFailsBeforeCustody() async throws {
        let fixture = try Fixture(directory: directory())
        let storage = OIDCRevocationTests.Keychain()
        fixture.whoamiReply = .init(status: 503)
        fixture.revokeStatus = 503
        let attempted = expectation(description: "Both failed-creation credentials reached revoke")
        attempted.expectedFulfillmentCount = 2
        fixture.onRevoke = { attempted.fulfill() }
        do {
            _ = try await fixture.coordinator(revocations: OIDCRevocationJournal(operations: storage))
                .matrix(deviceID: "P2-DEVICE", sessionReader: fixture.reader())
            XCTFail("Unavailable whoami admitted Matrix custody")
        } catch { XCTAssertEqual(error as? MASHTTPFailure, .httpStatus(503)) }
        let grant = try XCTUnwrap(storage.grants.first)
        XCTAssertEqual(grant.clientID, fixture.clients.matrix)
        XCTAssertEqual(grant.refreshToken, "p2-refresh-" + fixture.clients.matrix)
        XCTAssertEqual(grant.accessToken, "p2-access-" + fixture.clients.matrix)
        await fulfillment(of: [attempted], timeout: 2)
    }

    private func directory() throws -> URL {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("p2-signin-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: path) }
        return path
    }

    private func replacing(_ ticket: MatrixCustodyTicket, installationID: UUID? = nil,
                           generation: UUID? = nil, issuer: String? = nil,
                           clientID: String? = nil, subject: String? = nil) -> MatrixCustodyTicket {
        let original = ticket.envelope
        let session = MatrixStoredSession(userID: original.session.userID,
            deviceID: original.session.deviceID, homeserver: original.session.homeserver,
            clientID: clientID ?? original.session.clientID,
            accessToken: original.session.accessToken, refreshToken: original.session.refreshToken,
            expiresAt: original.session.expiresAt)
        return MatrixCustodyTicket(envelope: .init(version: original.version,
            installationID: installationID ?? original.installationID,
            generation: generation ?? original.generation,
            issuer: issuer ?? original.issuer, subject: subject ?? original.subject,
            session: session, passphrase: original.passphrase, phase: original.phase,
            deviceKeys: original.deviceKeys))
    }

    @MainActor func testFirstSignInRefusesEveryCustodySurvivorBeforeCreatingBrowserFlow() async throws {
        let fixture = try Fixture(directory: directory()), signIn = fixture.coordinator()
        let ready = try fixture.custodyItem(phase: .ready)
        let prepared = try fixture.custodyItem(phase: .prepared)
        var malformed = ready
        malformed[kSecValueData as String] = Data("malformed-custody".utf8)
        var legacy = ready
        legacy[kSecAttrAccount as String] = UUID().uuidString
        let cases: [(String, [[String: Any]])] = [
            ("ready", [ready]), ("prepared", [prepared]),
            ("malformed", [malformed]), ("legacy", [legacy]),
            ("coexisting", [ready, legacy])
        ]

        for (name, survivors) in cases {
            fixture.preflight.replace(survivors)
            do {
                _ = try await signIn.matrix(deviceID: "P2-DEVICE", sessionReader: fixture.reader())
                XCTFail("\(name) survivor opened the browser")
            } catch {
                XCTAssertTrue(error is MatrixCustodyFailure, "\(name): \(error)")
            }
            XCTAssertTrue(fixture.issued.isEmpty, name)
            XCTAssertEqual(fixture.flows.activeCount, 0, name)
            XCTAssertTrue(MASProtocol.state.requests.isEmpty, name)
        }
        XCTAssertGreaterThan(fixture.preflight.materialReads, 0)
    }

    @MainActor func testActualTransportTwoGrantsBindBeforeDomainReadinessAndPersistForRelaunch() async throws {
        let fixture = try Fixture(directory: directory()), signIn = fixture.coordinator(), store = fixture.store()
        fixture.betaFeatures = true
        let matrix = try await fixture.readyMatrix(using: signIn)
        let domain = try await signIn.domain(matrix: matrix, installation: fixture.installation, store: store)
        XCTAssertEqual(domain.binding.principal.rawValue, fixture.principal)
        XCTAssertTrue(domain.betaFeatures)
        let restored = try store.resume(installation: fixture.marker)
        XCTAssertEqual(restored.account.subject, "synthetic-subject")
        XCTAssertNoThrow(try restored.account.reconcile(matrix: fixture.custodyTicket(phase: .ready)))
        XCTAssertThrowsError(try restored.account.reconcile(
            matrix: fixture.custodyTicket(phase: .ready, subject: "other-subject")
        )) {
            XCTAssertEqual($0 as? OIDCFailure, .subjectMismatch)
        }
        XCTAssertEqual(matrix.session.deviceID, "P2-DEVICE")
        XCTAssertEqual(fixture.flows.activeCount, 0)
        XCTAssertEqual(fixture.issued.count, 2)
        XCTAssertNotEqual(fixture.issued[0].state, fixture.issued[1].state)
        XCTAssertNotEqual(fixture.issued[0].nonce, fixture.issued[1].nonce)
        XCTAssertNotEqual(fixture.issued[0].verifier, fixture.issued[1].verifier)
        let requests = MASProtocol.state.requests
        XCTAssertEqual(requests.map(\.url), [fixture.metadata.tokenEndpoint, fixture.metadata.jwksURI,
            MatrixAuthenticatedDevice.whoamiURL, fixture.metadata.tokenEndpoint, fixture.metadata.jwksURI, MASHTTP.domainMeURL])
        XCTAssertEqual(requests[2].value(forHTTPHeaderField: "Authorization"), "Bearer p2-access-" + fixture.clients.matrix)
        XCTAssertEqual(requests[5].value(forHTTPHeaderField: "Authorization"), "Bearer p2-access-" + fixture.clients.domain)
        XCTAssertTrue(requests.allSatisfy { $0.value(forHTTPHeaderField: "Origin") == nil && $0.value(forHTTPHeaderField: "Cookie") == nil })
        XCTAssertEqual(fixture.operations.item?[kSecAttrAccessible as String] as? String, kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
        XCTAssertEqual(fixture.operations.item?[kSecAttrAccessGroup as String] as? String, OIDCDomainKeychain.accessGroup)
        XCTAssertFalse(fixture.operations.item?[kSecAttrSynchronizable as String] as? Bool ?? true)
    }

    @MainActor func testSDKMatrixSignInUsesProofBeforeAccountAndReadyCustody() async throws {
        let root = try directory()
        let fixture = try Fixture(directory: root), signIn = fixture.coordinator(), domain = fixture.store()
        let operations = MatrixOperations()
        let store = MatrixSessionKeychain(generation: fixture.installation.generation, clients: fixture.clients,
                                          metadata: fixture.metadata, operations: operations,
                                          refreshLockURL: root.appendingPathComponent("matrix-refresh.lock"))
        let account = try await signIn.stageAccountForSDKBinding(installation: fixture.installation, store: domain) {}
        XCTAssertEqual(fixture.issued.map(\.kind), [.domain])
        XCTAssertThrowsError(try domain.resume(installation: fixture.marker))
        XCTAssertFalse(MASProtocol.state.requests.contains { $0.url == MASHTTP.domainMeURL })
        let passphrase = try store.reserveSDKStore(marker: fixture.marker)
        let pending = try store.stageSDKGrant(fixture.sdkGrant(), account: account, deviceID: "P2-DEVICE",
                                              passphrase: passphrase, marker: fixture.marker)
        let key = Data(repeating: 42, count: 32).base64EncodedString().dropLast().description
        XCTAssertThrowsError(try store.commitPrepared(pending, marker: fixture.marker, curve25519: key, ed25519: key))
        let proof = try fixture.sdkBinding()
        let bindingURL = MASHTTP.matrixBindingURL
        let domainHandler = try XCTUnwrap(MASProtocol.state.handler)
        MASProtocol.state.handler = { request in request.url == bindingURL ? .json(proof) : domainHandler(request) }
        let proven = try await store.proveSDKGrant(pending, account: account, marker: fixture.marker, using: fixture.transport)
        XCTAssertThrowsError(try store.resume(marker: fixture.marker))
        let result = try await signIn.finishAccountForSDKBinding(matrix: proven, installation: fixture.installation,
                                                                store: domain) {
            try store.recheck(proven, marker: fixture.marker)
        }
        XCTAssertEqual(result.binding.principal.rawValue, fixture.principal)
        let requests = MASProtocol.state.requests
        XCTAssertEqual(requests.map(\.url), [fixture.metadata.tokenEndpoint, fixture.metadata.jwksURI,
            bindingURL, MatrixAuthenticatedDevice.whoamiURL, MASHTTP.domainMeURL])
        XCTAssertEqual(requests[2].httpMethod, "POST")
        XCTAssertNil(requests[2].httpBody)
        XCTAssertNil(requests[2].httpBodyStream)
        XCTAssertEqual(requests[2].value(forHTTPHeaderField: "Authorization"), "Bearer p2-access-" + fixture.clients.domain)
        XCTAssertEqual(requests[2].value(forHTTPHeaderField: "X-Atum-Matrix-Authorization"), "Bearer sdk-matrix-access")
        XCTAssertEqual(requests[3].value(forHTTPHeaderField: "Authorization"), "Bearer sdk-matrix-access")
        // Lose the first read after the successful ready write, then open the
        // same Keychain from a new owner as on a process restart.
        operations.loseUpdateReadback = true
        var wroteReady = false
        XCTAssertThrowsError(try store.commitPrepared(proven, marker: fixture.marker, curve25519: key, ed25519: key) {
            wroteReady = true
        }, "The ready write should succeed and the first read should fail") {
            XCTAssertEqual($0 as? MatrixRefreshFailure, .keychainLocked)
        }
        XCTAssertTrue(wroteReady)
        let reopened = MatrixSessionKeychain(generation: fixture.installation.generation, clients: fixture.clients,
                                              metadata: fixture.metadata, operations: operations,
                                              refreshLockURL: root.appendingPathComponent("matrix-refresh.lock"))
        XCTAssertEqual(try reopened.resume(marker: fixture.marker).session, proven.session)
        XCTAssertEqual(try reopened.resumeGrantForRefresh(marker: fixture.marker).expectedScope,
                       "openid urn:matrix:client:api:* urn:matrix:client:device:P2-DEVICE")
    }

    @MainActor func testSDKMatrixProofRefusesMismatchesAndKeepsSessionPending() async throws {
        let fixture = try Fixture(directory: directory()), signIn = fixture.coordinator()
        let store = MatrixSessionKeychain(generation: fixture.installation.generation, clients: fixture.clients,
                                          metadata: fixture.metadata, operations: MatrixOperations())
        let account = try await signIn.stageAccountForSDKBinding(installation: fixture.installation, store: fixture.store()) {}
        let pending = try store.stageSDKGrant(fixture.sdkGrant(), account: account, deviceID: "P2-DEVICE",
            passphrase: store.reserveSDKStore(marker: fixture.marker), marker: fixture.marker)
        let bindingURL = MASHTTP.matrixBindingURL
        let whoamiMismatch = try JSONSerialization.data(withJSONObject: ["user_id": fixture.matrixUser, "device_id": "WRONG"])
        let userMismatch = Data(#"{"user_id":"@other:example.org","device_id":"P2-DEVICE"}"#.utf8)
        let cases: [(Data, Int, Data, MatrixSDKBindingFailure)] = [
            (try fixture.sdkBinding(overrides: ["issuer": "https://other.example/"]), 200, Data(), .mismatch),
            (try fixture.sdkBinding(overrides: ["subject": "different"]), 200, Data(), .mismatch),
            (try fixture.sdkBinding(overrides: ["clientId": fixture.clients.domain]), 200, Data(), .mismatch),
            (try fixture.sdkBinding(overrides: ["deviceId": "WRONG"]), 200, Data(), .mismatch),
            (try fixture.sdkBinding(overrides: ["expiresAt": 190, "notBefore": 100]), 200, Data(), .mismatch),
            (try fixture.sdkBinding(), 200, whoamiMismatch, .mismatch),
            (try fixture.sdkBinding(), 200, userMismatch, .mismatch),
            (Data(#"{"error":"matrix_401"}"#.utf8), 401, Data(), .refused(401)),
            (Data(#"{"error":"matrix_403"}"#.utf8), 403, Data(), .refused(403)),
            (Data(#"{"error":"matrix_404"}"#.utf8), 404, Data(), .refused(404)),
            (Data(#"{"error":"matrix_503"}"#.utf8), 503, Data(), .refused(503))
        ]
        for (proof, status, whoami, failure) in cases {
            MASProtocol.state.reset()
            MASProtocol.state.handler = { request in
                request.url == bindingURL ? .init(status: status, chunks: [proof]) : .json(whoami)
            }
            do {
                _ = try await store.proveSDKGrant(pending, account: account, marker: fixture.marker, using: fixture.transport)
                XCTFail("Refused SDK grant acquired proof")
            } catch { XCTAssertEqual(error as? MatrixSDKBindingFailure, failure) }
            XCTAssertThrowsError(try store.resume(marker: fixture.marker))
            XCTAssertNoThrow(try store.recheck(pending, marker: fixture.marker))
            XCTAssertEqual(MASProtocol.state.requests.count, whoami.isEmpty ? 1 : 2)
        }
    }

    @MainActor func testSDKMatrixGrantRequiresStageAndProofReadback() async throws {
        let fixture = try Fixture(directory: directory()), stage = fixture.coordinator(), operations = MatrixOperations()
        let store = MatrixSessionKeychain(generation: fixture.installation.generation, clients: fixture.clients,
                                          metadata: fixture.metadata, operations: operations)
        let account = try await stage.stageAccountForSDKBinding(installation: fixture.installation, store: fixture.store()) {}
        let passphrase = try store.reserveSDKStore(marker: fixture.marker)
        operations.failAdd = true
        XCTAssertThrowsError(try store.stageSDKGrant(fixture.sdkGrant(), account: account, deviceID: "P2-DEVICE",
                                                    passphrase: passphrase, marker: fixture.marker))
        XCTAssertNil(operations.item)
        operations.failAdd = false
        operations.loseAddReadback = true
        XCTAssertThrowsError(try store.stageSDKGrant(fixture.sdkGrant(), account: account, deviceID: "P2-DEVICE",
                                                    passphrase: passphrase, marker: fixture.marker))
        XCTAssertNotNil(operations.item)
        XCTAssertThrowsError(try store.resume(marker: fixture.marker))
        XCTAssertEqual(MASProtocol.state.requests.map(\.url), [fixture.metadata.tokenEndpoint, fixture.metadata.jwksURI])

        operations.item = nil
        operations.loseAddReadback = false
        let pending = try store.stageSDKGrant(fixture.sdkGrant(), account: account, deviceID: "P2-DEVICE",
                                              passphrase: passphrase, marker: fixture.marker)
        operations.loseUpdateReadback = true
        let proof = try fixture.sdkBinding()
        let whoami = try JSONSerialization.data(withJSONObject: ["user_id": fixture.matrixUser, "device_id": "P2-DEVICE"])
        MASProtocol.state.handler = { $0.url == MatrixAuthenticatedDevice.whoamiURL ? .json(whoami) : .json(proof) }
        do {
            _ = try await store.proveSDKGrant(pending, account: account, marker: fixture.marker, using: fixture.transport)
            XCTFail("A write without readback released a proven ticket")
        } catch { XCTAssertEqual(error as? MatrixRefreshFailure, .keychainLocked) }
        XCTAssertThrowsError(try store.resume(marker: fixture.marker))
    }

    func testCombinedGrantSelectsClientAndExactScope() throws {
        let legacy = try MASProduction.clients(combinedMatrixGrant: false)
        let combined = try MASProduction.clients(combinedMatrixGrant: true)
        XCTAssertEqual(legacy.matrix, "01M4AFFPZ5299GNAEJFKC5HAF8")
        XCTAssertEqual(combined.matrix, "01MDQW96M08CJ0D1ZS9C69PAMX")
        XCTAssertEqual(legacy.domain, combined.domain)
        XCTAssertEqual(MASProduction.combinedScopes(deviceID: "FIXTUREDEVICE"),
                       "openid urn:matrix:client:api:* urn:matrix:client:device:FIXTUREDEVICE urn:atum:account")
        let endpoint = try XCTUnwrap(URL(string: "https://auth.example/authorize"))
        let challenge = Data(repeating: 3, count: 32).base64URL
        let sdkState = Data(repeating: 1, count: 16).base64URL
        let sdkNonce = Data(repeating: 2, count: 16).base64URL
        let raw = endpoint.absoluteString + "?client_id=" + combined.matrix
            + "&redirect_uri=https%3A%2F%2Fapi.atumplatform.com%2Foauth%2Fios%2Fcallback"
            + "&response_type=code&code_challenge_method=S256&code_challenge=" + challenge
            + "&state=" + sdkState + "&nonce=" + sdkNonce + "&prompt=select_account"
            + "&scope=urn%3Amatrix%3Aclient%3Aapi%3A%2A+urn%3Amatrix%3Aclient%3Adevice%3AFIXTUREDEVICE+openid+urn%3Aatum%3Aaccount"
        let (url, state, nonce) = try MASProduction.checkedCombinedAuthorizationURL(raw, deviceID: "FIXTUREDEVICE", endpoint: endpoint)
        XCTAssertEqual(state, sdkState)
        XCTAssertEqual(nonce, sdkNonce)
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(items.first { $0.name == "scope" }?.value, MASProduction.combinedScopes(deviceID: "FIXTUREDEVICE"))
        XCTAssertEqual(items.first { $0.name == "code_challenge" }?.value, challenge)
        XCTAssertEqual(items.first { $0.name == "nonce" }?.value, sdkNonce)
        for invalid in [
            raw + "&login_hint=",
            raw + "+urn%3Aatum%3Aextra",
            raw + "+openid",
            raw + "&nonce=" + sdkNonce,
            raw + "&request_uri=https%3A%2F%2Fauth.example%2Foverride",
            raw.replacingOccurrences(of: "&nonce=" + sdkNonce, with: ""),
            raw.replacingOccurrences(of: sdkNonce, with: sdkState),
            raw.replacingOccurrences(of: sdkNonce, with: "%00"),
            raw.replacingOccurrences(of: challenge, with: "short"),
            raw.replacingOccurrences(of: "S256", with: "plain"),
            raw.replacingOccurrences(of: "select_account", with: "consent"),
            raw.replacingOccurrences(of: combined.matrix, with: legacy.matrix)
        ] {
            XCTAssertThrowsError(try MASProduction.checkedCombinedAuthorizationURL(invalid, deviceID: "FIXTUREDEVICE",
                                                                                     endpoint: endpoint))
        }
    }

    @MainActor func testCombinedIDTokenRejectsWrongIssuerAudienceSignatureNonceAndHashes() async throws {
        let fixture = try Fixture(directory: directory(), issuer: MASProduction.issuer)
        let nonce = Data(repeating: 2, count: 16).base64URL
        let code = "fixture-code", access = "fixture-bearer"
        let (token, keys) = try fixture.combinedIdentityToken(nonce: nonce, code: code, bearer: access)
        let metadata = fixture.metadata
        MASProtocol.state.handler = { request in
            XCTAssertEqual(request.url, metadata.jwksURI)
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            return .json(keys)
        }
        let verified = try await fixture.transport.verifyCombinedSDKIdentity(token, expectedNonce: nonce,
            authorizationCode: code, accessToken: access, metadata: metadata)
        XCTAssertEqual(verified.identity.subject, fixture.matrixSubject)
        XCTAssertTrue(verified.matches(accessToken: access))
        XCTAssertFalse(verified.matches(accessToken: "other"))
        let foreign = MASMetadata(issuer: metadata.issuer, authorizationEndpoint: metadata.authorizationEndpoint,
            tokenEndpoint: metadata.tokenEndpoint, jwksURI: URL(string: "https://foreign.test/keys")!,
            revocationEndpoint: metadata.revocationEndpoint, signingAlgorithms: metadata.signingAlgorithms)
        do {
            _ = try await fixture.transport.verifyCombinedSDKIdentity(token, expectedNonce: nonce,
                authorizationCode: code, accessToken: access, metadata: foreign)
            XCTFail("An unrelated JWKS origin was accepted")
        } catch { XCTAssertEqual(error as? OIDCFailure, .invalidConfiguration) }
        XCTAssertEqual(MASProtocol.state.requests.map(\.url), [metadata.jwksURI])
        let now = Date()
        for overrides: [String: Any] in [
            ["iss": "https://foreign.test/"], ["aud": fixture.clients.matrix], ["exp": 1],
            ["nonce": Data(repeating: 1, count: 16).base64URL], ["nonce": NSNull()]
        ] {
            let (misbound, _) = try fixture.combinedIdentityToken(nonce: nonce, code: code, bearer: access, overrides: overrides)
            XCTAssertThrowsError(try OIDCVerifier.verifyCombined(misbound, jwks: keys, expectedNonce: nonce,
                authorizationCode: code, accessToken: access, metadata: metadata, now: now))
        }
        let wrongKey = try Fixture(directory: directory(), issuer: MASProduction.issuer)
        let (forged, _) = try wrongKey.combinedIdentityToken(nonce: nonce, code: code, bearer: access)
        XCTAssertThrowsError(try OIDCVerifier.verifyCombined(forged, jwks: keys, expectedNonce: nonce,
            authorizationCode: code, accessToken: access, metadata: metadata, now: now))
        XCTAssertThrowsError(try OIDCVerifier.verifyCombined(token, jwks: keys, expectedNonce: nonce,
            authorizationCode: "other-code", accessToken: access, metadata: metadata, now: now))
        XCTAssertThrowsError(try OIDCVerifier.verifyCombined(token, jwks: keys, expectedNonce: nonce,
            authorizationCode: code, accessToken: "other-access", metadata: metadata, now: now))
    }

    @MainActor private func readyCombinedFixture(expiresIn: TimeInterval = 300, combined: Bool = true) throws -> (
        fixture: Fixture, keychain: FixtureSignOutKeychain, lock: URL, store: MatrixSessionKeychain, ticket: MatrixCustodyTicket
    ) {
        let root = try directory()
        let fixture = try Fixture(directory: root.appendingPathComponent("identity"), issuer: MASProduction.issuer)
        let keychain = FixtureSignOutKeychain()
        let clients = try MASProduction.clients(combinedMatrixGrant: combined)
        let lock = root.appendingPathComponent("refresh.lock")
        let store = MatrixSessionKeychain(generation: fixture.installation.generation,
            clients: clients, metadata: fixture.metadata, operations: keychain, refreshLockURL: lock)
        let key = Data(repeating: 42, count: 32).base64EncodedString()
        let publicKey = String(key.dropLast())
        let envelope = MatrixCustodyRecord.Envelope(version: 1, installationID: fixture.installation.id,
            generation: fixture.installation.generation, issuer: fixture.metadata.issuer, subject: fixture.matrixSubject,
            session: MatrixStoredSession(userID: fixture.matrixUser, deviceID: "PHONE", homeserver: MatrixAuthenticatedDevice.homeserver,
                clientID: clients.matrix, accessToken: "fixture-access-a", refreshToken: "fixture-refresh-a",
                expiresAt: Date().addingTimeInterval(expiresIn)),
            passphrase: key, phase: .ready, deviceKeys: .init(curve: publicKey, ed: publicKey),
            sdkOAuth: combined ? true : nil, sdkRevocationEndpoint: combined ? fixture.metadata.revocationEndpoint : nil)
        var item = MatrixCustodyRecord.match
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        item[kSecValueData as String] = try JSONEncoder().encode(envelope)
        XCTAssertEqual(keychain.add(item), errSecSuccess)
        return (fixture, keychain, lock, store, try store.resume(marker: fixture.marker))
    }

    private func combinedRefreshReply(_ suffix: String, expiresIn: Int = 300) throws -> MASProtocol.Reply {
        try .json(JSONSerialization.data(withJSONObject: [
            "token_type": "Bearer", "access_token": "fixture-access-" + suffix,
            "refresh_token": "fixture-refresh-" + suffix, "expires_in": expiresIn
        ]))
    }

    /// 1.0.18 foreground return: the phone slept past the 300 s bearer, and
    /// 88 domain reads failed at once with `grant_storage_unavailable`. They
    /// now share one renewal and all get the successor.
    @MainActor func testExpiredCombinedBearerIsRenewedOnceForAConcurrentHerd() async throws {
        let (fixture, _, _, store, _) = try readyCombinedFixture(expiresIn: -60)
        var renewals = 0
        let authority = MatrixRefreshAuthority(ticket: try store.resume(marker: fixture.marker),
            store: store, marker: fixture.marker, transport: fixture.transport, current: { true },
            foreground: { true }, beginAssertion: { renewals += 1; return {} })
        let domain = NativeDomainClient(combinedStore: store, marker: fixture.marker, isCurrent: { true },
                                        authority: authority)
        let tokenEndpoint = fixture.metadata.tokenEndpoint
        let refreshReply = try combinedRefreshReply("b")
        MASProtocol.state.handler = { request in
            XCTAssertEqual(request.url, tokenEndpoint)
            return refreshReply
        }
        let herd = (0..<12).map { _ in Task { @MainActor in try await domain.authorize() } }
        var tokens: [String] = []
        for request in herd { tokens.append(try await request.value) }
        XCTAssertEqual(tokens, Array(repeating: "fixture-access-b", count: 12))
        XCTAssertEqual(renewals, 1, "one renewal for the whole herd")
        XCTAssertEqual(MASProtocol.state.requests.filter { $0.url == tokenEndpoint }.count, 1)

        // The successor is now stored: later reads use it with no renewal.
        let later = try await domain.authorize()
        XCTAssertEqual(later, "fixture-access-b")
        XCTAssertEqual(renewals, 1)
    }

    /// A client without a renewal path (cleanup) keeps failing closed.
    @MainActor func testExpiredCombinedBearerWithoutRenewalStillFailsClosed() async throws {
        let (fixture, _, _, store, _) = try readyCombinedFixture(expiresIn: -60)
        let domain = NativeDomainClient(combinedStore: store, marker: fixture.marker, isCurrent: { true })
        do {
            _ = try await domain.authorize()
            XCTFail("An expired bearer was used")
        } catch {
            XCTAssertEqual(error as? OIDCGrantFailure, .storageUnavailable)
        }
        XCTAssertTrue(MASProtocol.state.requests.isEmpty)
    }

    @MainActor func testRepeatedDriveRefusalRequiresFreshSignInOrAnAlreadyStoredSuccessor() async throws {
        let (fixture, _, _, store, _) = try readyCombinedFixture()
        var recovery: MatrixBearerRecovery?
        let domain = NativeDomainClient(combinedStore: store, marker: fixture.marker, isCurrent: { true },
            authority: MatrixRefreshAuthority(ticket: try store.resume(marker: fixture.marker),
                store: store, marker: fixture.marker, transport: fixture.transport,
                current: { true }, foreground: { true }), onBearerRejection: { outcome, _ in recovery = outcome })
        let drive = try DriveClient(serverURL: XCTUnwrap(URL(string: "https://drive.atum.test")),
                                    domainClient: domain, protocolClasses: [MASProtocol.self])
        let tokenEndpoint = fixture.metadata.tokenEndpoint
        let refreshReply = try combinedRefreshReply("b")
        MASProtocol.state.handler = { request in
            request.url == tokenEndpoint ? refreshReply : .init(status: 401)
        }
        do {
            _ = try await drive.personalDrive()
            XCTFail("Drive accepted the refused bearer")
        } catch is DriveFailure {}
        let requests = MASProtocol.state.requests
        XCTAssertEqual(requests.filter { $0.url == tokenEndpoint }.count, 1)
        XCTAssertEqual(requests.filter { $0.url != tokenEndpoint }.map { $0.value(forHTTPHeaderField: "Authorization") },
                       ["Bearer fixture-access-a", "Bearer fixture-access-b"])
        let rejected = try XCTUnwrap(recovery)
        guard case .reuseSuccessor = rejected else { return XCTFail("The retry used its refresh allowance") }
        let retry = try await store.resumeAfterBearerRejection(rejected, marker: fixture.marker, using: fixture.transport)
        XCTAssertNil(retry, "A nil ticket sends Try again to fresh sign-in")
        XCTAssertEqual(MASProtocol.state.requests.count, requests.count)

        let nextRefreshReply = try combinedRefreshReply("c")
        MASProtocol.state.handler = { _ in nextRefreshReply }
        _ = try await store.refreshAccessToken(marker: fixture.marker, rejecting: .init(accessToken: "fixture-access-b"),
                                               using: fixture.transport)
        let requestCountWithSuccessor = MASProtocol.state.requests.count
        let reused = try await store.resumeAfterBearerRejection(rejected, marker: fixture.marker, using: fixture.transport)
        XCTAssertEqual(reused?.session.accessToken, "fixture-access-c")
        XCTAssertEqual(MASProtocol.state.requests.count, requestCountWithSuccessor)
    }

    @MainActor func testLegacyMatrixNeighborStillAllowsOfflineApprovalCleanupAndArchiving() async throws {
        let (fixture, keychain, lock, store, ticket) = try readyCombinedFixture()
        let root = lock.deletingLastPathComponent()
        var legacy = MatrixCustodyRecord.match
        legacy[kSecAttrAccount as String] = UUID().uuidString
        legacy[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        legacy[kSecValueData as String] = Data([0])
        XCTAssertEqual(keychain.add(legacy), errSecSuccess)
        XCTAssertThrowsError(try store.resume(marker: fixture.marker))

        let owner = ticket.session.userID, device = ticket.session.deviceID
        let registrations = try PhoneApprovalRegistrationStore(file: root.appendingPathComponent("approvals.json"))
        let revocations = try PhoneRevocationQueue(file: root.appendingPathComponent("approval-revocations.json"))
        let server = PhoneApprovalScriptedServer(owner: owner)
        let vault = PhoneApprovalSoftwareKeyVault()
        let approvals = PhoneApprovalLifecycle(server: server, vault: vault, registrations: registrations, revocations: revocations)
        _ = try await approvals.setUp(owner: owner, identity: .init(userID: owner, deviceID: device,
            fingerprint: String(repeating: "c", count: 43)), device: .init(displayName: "iPhone", osVersion: "26.0",
            authentication: .passcodeOnly), reason: "Enable approvals")
        let registration = await registrations.registration(owner: owner)
        let id = try XCTUnwrap(registration?.deviceServiceId)
        XCTAssertEqual(vault.keyCount, 2)
        await server.set(offline: true)

        let archive = StrandedSessionArchive(marker: fixture.marker, operations: keychain, refreshLockURL: lock)
        let identity = try XCTUnwrap(archive.phoneApprovalIdentity(installation: fixture.installation))
        XCTAssertEqual(identity.owner, owner)
        XCTAssertEqual(identity.deviceID, device)
        let cleanup = await approvals.signOut(owner: identity.owner, matrixDeviceID: identity.deviceID, hasClient: false)
        XCTAssertTrue(cleanup.allowsSignOut)
        XCTAssertEqual(vault.keyCount, 0)
        let pending = await approvals.pendingRevocations(owner: owner)
        XCTAssertEqual(pending, [id])
        let journal = OIDCRevocationJournal(operations: keychain)
        XCTAssertEqual(try archive.archive(revocations: journal, expectedInstallation: fixture.installation).matrixRecords, 2)
        XCTAssertTrue(try journal.hasPendingRevocations())
        XCTAssertFalse(try archive.requiresRecovery())
    }

    @MainActor func testAuthorityReusesSuccessorInBackgroundAndOnlySpendsInForeground() async throws {
        let (fixture, _, _, store, old) = try readyCombinedFixture()
        var active = false
        let authority = MatrixRefreshAuthority(ticket: old, store: store, marker: fixture.marker,
            transport: fixture.transport, current: { true }, foreground: { active })
        let rejected = MatrixBearerRejection(accessToken: old.session.accessToken)
        do { _ = try await authority.accessToken(rejecting: rejected); XCTFail("Background spend") }
        catch { XCTAssertFalse(authority.confirmedRefusal) }
        XCTAssertTrue(MASProtocol.state.requests.isEmpty)
        let reply = try combinedRefreshReply("b", expiresIn: 1)
        MASProtocol.state.handler = { _ in reply }
        active = true
        let token = try await authority.accessToken(rejecting: rejected)
        XCTAssertEqual(token, "fixture-access-b")
        let ready = try store.readyTicket(matching: old, marker: fixture.marker)
        XCTAssertEqual(ready.session.refreshToken, "fixture-refresh-b")
        active = false
        let reused = try await authority.accessToken(rejecting: rejected)
        XCTAssertEqual(reused, token)
        active = true
        let premature = MatrixBearerRejection(accessToken: token)
        do { _ = try await authority.accessToken(rejecting: premature); XCTFail("Premature rotation") }
        catch { XCTAssertFalse(authority.confirmedRefusal) }
        XCTAssertEqual(MASProtocol.state.requests.count, 1)
        try await Task.sleep(for: .milliseconds(1100))
        let next = try combinedRefreshReply("c")
        MASProtocol.state.handler = { _ in next }
        let fresh = try await authority.accessToken(rejecting: premature)
        XCTAssertEqual(fresh, "fixture-access-c")
        XCTAssertEqual(MASProtocol.state.requests.count, 2)
    }

    @MainActor func testHomeserverReplaysOnlyAnExplicitSafeUnknownTokenOnce() async throws {
        let url = try XCTUnwrap(URL(string: "https://auth.atum.test/_matrix/client/v3/rooms/fixture/messages"))
        for (safe, code, expected) in [(true, "M_UNKNOWN_TOKEN", 2), (false, "M_UNKNOWN_TOKEN", 1),
                                       (true, "M_FORBIDDEN", 1)] {
            MASProtocol.state.reset()
            let body = try JSONSerialization.data(withJSONObject: ["errcode": code])
            MASProtocol.state.handler = { _ in .init(status: 401, chunks: [body]) }
            let response = try await MatrixHomeserverHTTP.sendAuthorized(replaySafe: safe,
                protocolClasses: [MASProtocol.self], dispatchGate: { true }, authorize: { rejected in
                    if let rejected {
                        XCTAssertTrue(rejected.matches("fixture-old"))
                        return "fixture-new"
                    }
                    return "fixture-old"
                }) { try MatrixHomeserverHTTP.makeRequest(url: url, method: safe ? "GET" : "POST", accessToken: $0) }
            XCTAssertEqual(response.status, 401)
            let requests = MASProtocol.state.requests
            XCTAssertEqual(requests.count, expected)
            XCTAssertEqual(requests.last?.value(forHTTPHeaderField: "Authorization"),
                           expected == 2 ? "Bearer fixture-new" : "Bearer fixture-old")
        }
    }

    @MainActor func testLastWaiterCancelledDuringContentionCannotStartASpend() async throws {
        let (fixture, _, lock, store, old) = try readyCombinedFixture(expiresIn: -1)
        let authority = MatrixRefreshAuthority(ticket: old, store: store, marker: fixture.marker,
            transport: fixture.transport, current: { true }, foreground: { true })
        var lease: MatrixRefreshLease? = try MatrixRefreshLease.acquire(at: lock)
        let request = Task { try await authority.accessToken() }
        try await Task.sleep(for: .milliseconds(120))
        request.cancel()
        XCTAssertNotNil(lease)
        lease = nil
        do { _ = try await request.value; XCTFail("Published after cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        await authority.drain()
        XCTAssertTrue(MASProtocol.state.requests.isEmpty)
        XCTAssertFalse(authority.confirmedRefusal)
    }

    @MainActor func testTransientRejectedDomainRefreshAndPollCannotSignalRevocation() async throws {
        let (fixture, _, _, store, old) = try readyCombinedFixture()
        let authority = MatrixRefreshAuthority(ticket: old, store: store, marker: fixture.marker,
            transport: fixture.transport, current: { true }, foreground: { true })
        var withdrawals = 0
        let domain = NativeDomainClient(combinedStore: store, marker: fixture.marker, isCurrent: { true },
            authority: authority, onBearerRejection: { _, _ in withdrawals += 1 })
        MASProtocol.state.handler = { _ in .init(error: URLError(.timedOut)) }
        do { _ = try await domain.authorize(rejecting: .init(accessToken: old.session.accessToken)); XCTFail() }
        catch { XCTAssertFalse(authority.confirmedRefusal) }
        do { _ = try await domain.accountConnections(.poll); XCTFail() } catch {}
        XCTAssertEqual(MASProtocol.state.requests.count, 1)
        XCTAssertEqual(withdrawals, 0)
        XCTAssertGreaterThan(authority.retryAt, Date())
    }

    @MainActor func testLegacyMatrixMayRotateButCannotAuthorizeCombinedDomain() async throws {
        let (fixture, _, _, store, old) = try readyCombinedFixture(combined: false)
        let authority = MatrixRefreshAuthority(ticket: old, store: store, marker: fixture.marker,
            transport: fixture.transport, current: { true }, foreground: { true })
        let rejection = MatrixBearerRejection(accessToken: old.session.accessToken)
        XCTAssertThrowsError(try authority.stored(combinedOnly: true))
        do {
            _ = try await store.refreshAccessToken(marker: fixture.marker, rejecting: rejection, using: fixture.transport)
            XCTFail("Legacy Matrix authorized the domain")
        } catch { XCTAssertEqual(error as? OIDCGrantFailure, .reauthenticationRequired) }
        XCTAssertTrue(MASProtocol.state.requests.isEmpty)
        let reply = try combinedRefreshReply("legacy")
        MASProtocol.state.handler = { _ in reply }
        let token = try await authority.accessToken(rejecting: rejection)
        XCTAssertEqual(token, "fixture-access-legacy")
        XCTAssertEqual(MASProtocol.state.requests.count, 1)
    }

    @MainActor func testContentionTimesOutWithoutWithdrawalForExpiryAndExplicitRejection() async throws {
        let cases = try [-1.0, 300].map { try readyCombinedFixture(expiresIn: $0) }
        let leases = try cases.map { try MatrixRefreshLease.acquire(at: $0.lock) }
        defer { withExtendedLifetime(leases) {} }
        let start = ContinuousClock.now
        let calls = cases.map { item in Task { @MainActor in
            let authority = MatrixRefreshAuthority(ticket: item.ticket, store: item.store, marker: item.fixture.marker,
                transport: item.fixture.transport, current: { true }, foreground: { true })
            let rejected = item.ticket.session.expiresAt > Date()
                ? MatrixBearerRejection(accessToken: item.ticket.session.accessToken) : nil
            do { _ = try await authority.accessToken(rejecting: rejected); XCTFail("Spent under contention") }
            catch { XCTAssertEqual(error as? MatrixRefreshFailure, .busy) }
            XCTAssertFalse(authority.confirmedRefusal)
        } }
        for call in calls { await call.value }
        XCTAssertGreaterThanOrEqual(start.duration(to: .now), .seconds(6))
        XCTAssertTrue(MASProtocol.state.requests.isEmpty)
    }

    @MainActor func testAuthorityRequiresAnExactPendingInvalidGrantBeforeWithdrawal() async throws {
        for status in [503, 400] {
            MASProtocol.state.reset()
            let (fixture, _, _, store, old) = try readyCombinedFixture(expiresIn: -1)
            let authority = MatrixRefreshAuthority(ticket: old, store: store, marker: fixture.marker,
                transport: fixture.transport, current: { true }, foreground: { true })
            MASProtocol.state.handler = { _ in
                .init(status: status, chunks: [Data(#"{"error":"invalid_grant"}"#.utf8)])
            }
            let herd = (0..<8).map { _ in Task { @MainActor in try await authority.accessToken() } }
            for task in herd {
                do { _ = try await task.value; XCTFail("Refusal exposed a token") } catch {}
            }
            XCTAssertEqual(authority.confirmedRefusal, status == 400)
            XCTAssertEqual(MASProtocol.state.requests.count, 1)
            authority.retire()
            XCTAssertFalse(authority.confirmedRefusal)
        }
    }

    @MainActor func testAuthorityRechecksAdmissionAfterContentionAndEachWaiterAfterCommit() async throws {
        let (fixture, _, lock, store, old) = try readyCombinedFixture(expiresIn: -1)
        var active = true
        let authority = MatrixRefreshAuthority(ticket: old, store: store, marker: fixture.marker,
            transport: fixture.transport, current: { true }, foreground: { active })
        var lease: MatrixRefreshLease? = try MatrixRefreshLease.acquire(at: lock)
        let waiting = Task { try await authority.accessToken() }
        try await Task.sleep(for: .milliseconds(120))
        active = false
        XCTAssertNotNil(lease)
        lease = nil
        do { _ = try await waiting.value; XCTFail("Backgrounded while waiting") } catch {}
        XCTAssertTrue(MASProtocol.state.requests.isEmpty)
        active = true
        let reply = try combinedRefreshReply("b")
        MASProtocol.state.handler = { _ in reply }
        let callers = (0..<4).map { i in Task { @MainActor in
            try await authority.accessToken(rejecting: i == 1 ? .init(accessToken: "fixture-access-b") : nil,
                                            minimumValidity: i == 2 ? 600 : 0)
        } }
        await Task.yield()
        callers[3].cancel()
        for (i, task) in callers.enumerated() {
            do { let token = try await task.value; XCTAssertEqual(i, 0); XCTAssertEqual(token, "fixture-access-b") }
            catch { XCTAssertNotEqual(i, 0) }
        }
        await authority.drain()
        XCTAssertEqual(MASProtocol.state.requests.count, 1)
        XCTAssertEqual(try authority.stored(), "fixture-access-b")
        authority.suspend()
        XCTAssertThrowsError(try authority.stored())
        try authority.reopen()
        XCTAssertEqual(try authority.stored(), "fixture-access-b")
        authority.retire()
        XCTAssertThrowsError(try authority.reopen())
    }

    @MainActor func testCombinedGrantSharesRotationAndClearsActiveAndArchivedBearers() async throws {
        let root = try directory()
        let fixture = try Fixture(directory: root.appendingPathComponent("identity"), issuer: MASProduction.issuer)
        let keychain = FixtureSignOutKeychain()
        let clients = try MASProduction.clients(combinedMatrixGrant: true)
        let lock = root.appendingPathComponent("refresh.lock")
        let store = MatrixSessionKeychain(generation: fixture.installation.generation,
            clients: clients, metadata: fixture.metadata, operations: keychain, refreshLockURL: lock)
        let legacyClients = try MASProduction.clients()
        let reader = MatrixSessionReader(clients: legacyClients, metadata: fixture.metadata, operations: keychain)
        let continuityStore = MatrixSessionKeychain(generation: fixture.installation.generation,
            clients: legacyClients, metadata: fixture.metadata, operations: keychain, refreshLockURL: lock)
        let device = "FIXTUREDEVICE"
        let grant = MatrixSDKGrant(accessToken: "fixture-combined-access", refreshToken: "fixture-combined-refresh",
            userID: fixture.matrixUser, deviceID: device, homeserver: MatrixAuthenticatedDevice.homeserver,
            clientID: clients.matrix)
        let now = Int64(Date().timeIntervalSince1970)
        let me = try JSONSerialization.data(withJSONObject: [
            "issuer": fixture.metadata.issuer, "subject": fixture.matrixSubject, "principal": fixture.principal,
            "betaFeatures": true, "future": ["version": 2]
        ])
        let proof = try fixture.sdkBinding(overrides: ["clientId": clients.matrix, "deviceId": device, "expiresAt": now + 300])
        let whoami = try JSONSerialization.data(withJSONObject: ["device_id": device, "user_id": fixture.matrixUser])
        let bindingURL = try XCTUnwrap(URL(string: "https://api.atumplatform.com/api/matrix/v1/auth/matrix-binding"))
        let nonce = Data(repeating: 2, count: 16).base64URL, code = "fixture-code"
        let (idToken, keys) = try fixture.combinedIdentityToken(nonce: nonce, code: code, bearer: grant.accessToken)
        let verified = try OIDCVerifier.verifyCombined(idToken, jwks: keys, expectedNonce: nonce,
            authorizationCode: code, accessToken: grant.accessToken, metadata: fixture.metadata, now: Date())
        let passphrase = try store.reserveSDKStore(marker: fixture.marker)
        let (otherIdentity, _) = try fixture.combinedIdentityToken(nonce: nonce, code: code, bearer: grant.accessToken,
                                                                 overrides: ["sub": "different-subject"])
        let other = try OIDCVerifier.verifyCombined(otherIdentity, jwks: keys, expectedNonce: nonce,
            authorizationCode: code, accessToken: grant.accessToken, metadata: fixture.metadata, now: Date())
        MASProtocol.state.handler = { request in
            XCTAssertEqual(request.url, MASHTTP.domainMeURL)
            return .json(me)
        }
        do {
            _ = try await store.prepareCombinedSDKGrant(grant, verified: other, deviceID: device,
                passphrase: passphrase, marker: fixture.marker, using: fixture.transport)
            XCTFail("Shell's subject must agree with the verified ID token")
        } catch { XCTAssertEqual(error as? MatrixSDKBindingFailure, .mismatch) }
        XCTAssertNoThrow(try reader.requireAbsent())
        XCTAssertEqual(MASProtocol.state.requests.map(\.url), [MASHTTP.domainMeURL])
        MASProtocol.state.reset()
        let swapped = MatrixSDKGrant(accessToken: "other-access", refreshToken: grant.refreshToken, userID: grant.userID,
            deviceID: grant.deviceID, homeserver: grant.homeserver, clientID: grant.clientID)
        do {
            _ = try await store.prepareCombinedSDKGrant(swapped, verified: verified, deviceID: device,
                passphrase: passphrase, marker: fixture.marker, using: fixture.transport)
            XCTFail("A verified identity authorized a different bearer")
        } catch { XCTAssertEqual(error as? MatrixSDKBindingFailure, .mismatch) }
        XCTAssertNoThrow(try reader.requireAbsent())
        XCTAssertTrue(MASProtocol.state.requests.isEmpty)
        let refusedStore = MatrixSessionKeychain(generation: fixture.installation.generation, clients: clients,
            metadata: fixture.metadata, operations: FixtureSignOutKeychain())
        let refusedBinding = try fixture.sdkBinding(overrides: [
            "subject": "different-subject", "clientId": clients.matrix, "deviceId": device
        ])
        MASProtocol.state.handler = { request in
            if request.url == MASHTTP.domainMeURL { return .json(me) }
            XCTAssertEqual(request.url, bindingURL)
            return .json(refusedBinding)
        }
        do {
            _ = try await refusedStore.prepareCombinedSDKGrant(grant, verified: verified, deviceID: device,
                passphrase: passphrase, marker: fixture.marker, using: fixture.transport)
            XCTFail("Matrix binding must agree with the verified ID token")
        } catch { XCTAssertEqual(error as? MatrixSDKBindingFailure, .mismatch) }
        XCTAssertThrowsError(try refusedStore.resume(marker: fixture.marker)) {
            XCTAssertEqual($0 as? MatrixCustodyFailure, .interruptedPreparation)
        }
        XCTAssertEqual(MASProtocol.state.requests.map(\.url), [MASHTTP.domainMeURL, bindingURL])
        MASProtocol.state.reset()
        MASProtocol.state.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + grant.accessToken)
            XCTAssertNil(request.value(forHTTPHeaderField: "X-Atum-Matrix-Authorization"))
            if request.url == MASHTTP.domainMeURL { return .json(me) }
            if request.url == MatrixAuthenticatedDevice.whoamiURL { return .json(whoami) }
            XCTAssertEqual(request.url, bindingURL)
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertNil(request.httpBody)
            XCTAssertNil(request.httpBodyStream)
            return .json(proof)
        }
        let prepared = try await store.prepareCombinedSDKGrant(grant, verified: verified, deviceID: device,
            passphrase: passphrase, marker: fixture.marker, using: fixture.transport)
        XCTAssertEqual(prepared.account.principal.rawValue, fixture.principal)
        XCTAssertTrue(prepared.betaFeatures)
        XCTAssertEqual(MASProtocol.state.requests.map(\.url),
                       [MASHTTP.domainMeURL, bindingURL, MatrixAuthenticatedDevice.whoamiURL])
        let key = String(Data(repeating: 42, count: 32).base64EncodedString().dropLast())
        _ = try store.commitPrepared(prepared.ticket, marker: fixture.marker, curve25519: key, ed25519: key)
        let restored = try await continuityStore.restoreCombinedAccount(matrix: reader.loadCurrent(), marker: fixture.marker,
                                                                         using: fixture.transport)
        XCTAssertEqual(restored.account, prepared.account)
        let domain = NativeDomainClient(combinedStore: store, marker: fixture.marker, isCurrent: { true },
            authority: MatrixRefreshAuthority(ticket: try store.resume(marker: fixture.marker),
                store: store, marker: fixture.marker, transport: fixture.transport,
                current: { true }, foreground: { true }))
        let before = try await domain.authorize()
        XCTAssertEqual(before, grant.accessToken)

        // The same client reads the Matrix writer's latest pair, including
        // rotations performed outside the app's account-service client.
        let resume = try continuityStore.resumeGrantForRefresh(marker: fixture.marker)
        XCTAssertEqual(resume.expectedScope, MASProduction.combinedScopes(deviceID: device))
        let refresh = try OIDCGrantRefresh(resuming: resume)
        let rotated = "fixture-combined-rotated"
        let token = try JSONSerialization.data(withJSONObject: [
            "token_type": "Bearer", "access_token": rotated, "refresh_token": "fixture-rotated-refresh",
            "expires_in": 300, "scope": MASProduction.combinedScopes(deviceID: device)
        ])
        let metadata = fixture.metadata
        MASProtocol.state.handler = { _ in .json(token) }
        _ = try await refresh.refresh(now: Date()) { request in
            XCTAssertEqual(request.url, metadata.tokenEndpoint)
            return try await fixture.transport.refresh(request, metadata: metadata)
        }
        let after = try await domain.authorize()
        XCTAssertEqual(after, rotated)
        XCTAssertEqual(try reader.loadCurrent().session.accessToken, rotated)
        MASProtocol.state.reset()
        let successor = try await domain.authorize(rejecting: MatrixBearerRejection(accessToken: before))
        XCTAssertEqual(successor, rotated)
        XCTAssertTrue(MASProtocol.state.requests.isEmpty)

        // A Drive-only 401 can rotate an otherwise unexpired grant. The retry
        // sends the persisted successor and never spends a second refresh.
        let drive = try DriveClient(serverURL: XCTUnwrap(URL(string: "https://drive.atum.test")),
                                    domainClient: domain, protocolClasses: [MASProtocol.self])
        let driveSuccessor = "fixture-combined-drive-successor"
        let driveRefresh = try JSONSerialization.data(withJSONObject: [
            "token_type": "Bearer", "access_token": driveSuccessor,
            "refresh_token": "fixture-combined-drive-refresh", "expires_in": 300
        ])
        MASProtocol.state.handler = { request in
            if request.url == metadata.tokenEndpoint { return .json(driveRefresh) }
            XCTAssertEqual(request.url?.path, "/graph/v1.0/me/drives")
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer " + rotated {
                return .init(status: 401)
            }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + driveSuccessor)
            return .json(Data(#"{"value":[{"id":"fixture-drive","name":"Personal","driveType":"personal"}]}"#.utf8))
        }
        let personal = try await drive.personalDrive()
        XCTAssertEqual(personal.id, "fixture-drive")
        XCTAssertEqual(MASProtocol.state.requests.map(\.url?.path), ["/graph/v1.0/me/drives", metadata.tokenEndpoint.path,
                                                                    "/graph/v1.0/me/drives"])
        XCTAssertEqual(try reader.loadCurrent().session.accessToken, driveSuccessor)

        let journal = OIDCRevocationJournal(operations: keychain)
        let archive = StrandedSessionArchive(marker: fixture.marker, operations: keychain, refreshLockURL: lock)
        MASProtocol.state.reset()
        MASProtocol.state.handler = { _ in
            .init(status: 400, chunks: [Data(#"{"error":"invalid_grant"}"#.utf8)])
        }
        // Reopen after a process restart. A second rejection on the original
        // live authority would be suppressed by the premature-401 cooldown.
        let reopened = NativeDomainClient(combinedStore: store, marker: fixture.marker, isCurrent: { true },
            authority: MatrixRefreshAuthority(ticket: try store.resume(marker: fixture.marker),
                store: store, marker: fixture.marker, transport: fixture.transport,
                current: { true }, foreground: { true }))
        let latestRejection = MatrixBearerRejection(accessToken: driveSuccessor)
        do {
            _ = try await reopened.authorize(rejecting: latestRejection)
            XCTFail("A refused refresh authorized the rejected bearer")
        } catch let failure as OIDCRefreshFailure {
            XCTAssertTrue(failure.refusesGrant)
        }
        do {
            _ = try await reopened.authorize(rejecting: latestRejection)
            XCTFail("A refused refresh was attempted again")
        } catch let failure as MatrixRefreshFailure {
            XCTAssertEqual(failure, .unavailable)
        }
        XCTAssertEqual(MASProtocol.state.requests.map(\.url), [metadata.tokenEndpoint])
        let approvalIdentity = try archive.phoneApprovalIdentity(installation: fixture.installation)
        XCTAssertEqual(approvalIdentity?.owner, fixture.matrixUser)
        XCTAssertEqual(approvalIdentity?.deviceID, device)
        _ = try archive.archive(revocations: journal, expectedInstallation: fixture.installation)
        XCTAssertNoThrow(try reader.requireAbsent())
        XCTAssertNil(try fixture.marker.load())
        let value = try XCTUnwrap(keychain.values(service: StrandedSessionArchive.matrixArchiveService)
            .first?[kSecValueData as String] as? Data)
        let archived = try XCTUnwrap(JSONSerialization.jsonObject(with: value) as? [String: Any])
        let session = try XCTUnwrap(archived["session"] as? [String: Any])
        XCTAssertNil(session["accessToken"])
        XCTAssertNil(session["refreshToken"])
        XCTAssertNotNil(archived["passphrase"])
        XCTAssertTrue(try journal.hasPendingRevocations())
        do {
            _ = try await domain.authorize()
            XCTFail("Signed-out custody authorized a request")
        } catch let failure as MatrixCustodyFailure {
            XCTAssertEqual(failure, .recoveryRequired)
        }
    }

    @MainActor func testGeneratedContractSignOutThenFreshSignInWithAnotherAccount() async throws {
        let root = try directory()
        let identity = root.appendingPathComponent("identity")
        let directories = MatrixStoreDirectory(root: root.appendingPathComponent("matrix"))
        let keychain = FixtureSignOutKeychain()
        let recovery = MatrixRecoveryKeychain(operations: keychain)

        // Use the same custody and sign-out operations as the app. The browser,
        // Keychain service and Matrix SDK's on-disk files are fixture boundaries.
        func signIn(_ name: String, deviceID: String, user: String) async throws
            -> (OIDCInstallation, MatrixCustodyTicket, MatrixSessionKeychain, OIDCDomainKeychain, Fixture) {
            let http = try NativeAuthHTTPFixture.named(name)
            let expected = try NativeAPI.decode(OIDCMe.self, from: http.data)
            let fixture = try Fixture(directory: identity, issuer: expected.issuer, subject: expected.subject)
            fixture.domainMeReply = http.reply
            fixture.matrixUser = user
            let installation = fixture.installation
            let reader = MatrixSessionReader(clients: fixture.clients, metadata: fixture.metadata, operations: keychain)
            let matrixStore = MatrixSessionKeychain(generation: installation.generation, clients: fixture.clients,
                metadata: fixture.metadata, operations: keychain, refreshLockURL: root.appendingPathComponent("refresh.lock"))
            let domainStore = OIDCDomainKeychain(generation: installation.generation, clients: fixture.clients,
                metadata: fixture.metadata, operations: keychain)
            try domainStore.requireAbsentForExplicitSignIn()
            let coordinator = fixture.coordinator()
            let matrix = try await coordinator.matrix(deviceID: deviceID, sessionReader: reader)
            let prepared = try matrixStore.prepare(device: matrix.device, marker: fixture.marker,
                requestStartedAt: matrix.delivery.requestStartedAt)
            let paths = try directories.createPrepared(generation: installation.generation)
            for file in ["matrix-sdk-state.sqlite3", "matrix-sdk-crypto.sqlite3"] {
                let url = paths.data.appendingPathComponent(file)
                #if os(iOS)
                try Data([1]).write(to: url, options: .completeFileProtectionUntilFirstUserAuthentication)
                #else
                try Data([1]).write(to: url)
                #endif
            }
            let publicKey = Data(repeating: 42, count: 32).base64EncodedString().replacingOccurrences(of: "=", with: "")
            let ticket = try matrixStore.commitPrepared(prepared, marker: fixture.marker,
                curve25519: publicKey, ed25519: publicKey)
            let domain = try await coordinator.domain(matrix: ticket, installation: installation, store: domainStore)
            XCTAssertEqual(domain.binding.principal, expected.principal)
            XCTAssertEqual(domain.betaFeatures, expected.betaFeatures)
            XCTAssertEqual(try reader.loadCurrent().envelope.session.userID, user)
            XCTAssertEqual(fixture.issued.count, 2)
            XCTAssertEqual(fixture.flows.activeCount, 0)

            let restored = try domainStore.resume(installation: fixture.marker)
            try restored.account.reconcile(matrix: try matrixStore.resume(marker: fixture.marker))
            let refresh = try OIDCGrantRefresh(resuming: restored)
            let authorization = try XCTUnwrap(refresh.storedAccessTokenWithoutRefresh(now: Date(), minimumValidity: 0))
            let drive = try NativeAuthHTTPFixture.named("native-drive-active")
            MASProtocol.state.handler = { request in
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + authorization)
                if request.url == MASHTTP.domainMeURL { return http.reply }
                if request.url == DriveContract.accountURL { return drive.reply }
                XCTFail("Unexpected authenticated request")
                return .init(status: 404)
            }
            let client = NativeDomainClient(testAuthorization: { _ in authorization }, protocolClasses: [MASProtocol.self])
            let restoredMe = try await client.me(for: restored.account)
            XCTAssertEqual(restoredMe, expected)
            let driveAccount = try await client.driveAccount()
            XCTAssertEqual(driveAccount.state, .active)
            return (installation, ticket, matrixStore, domainStore, fixture)
        }

        let (oldInstallation, oldTicket, oldMatrix, oldDomain, first) = try await signIn(
            "native-me-handled", deviceID: "P2-DEVICE", user: "@fixture-one:atum.invalid")
        let local = LocalSignOutCoordinator(marker: first.marker, directories: directories, keychain: keychain,
            journalDirectory: root.appendingPathComponent("signout"))
        let receipt = try local.signOut(installation: oldInstallation, session: oldTicket, sessionStore: oldMatrix,
            domainStore: oldDomain, recoveryStore: recovery, confirmedRecoverySaved: false)
        XCTAssertFalse(receipt.purgePending)
        XCTAssertNil(try local.resumePending())
        XCTAssertNil(try first.marker.load())
        XCTAssertFalse(directories.hasActiveStore(generation: oldInstallation.generation))
        XCTAssertTrue(keychain.isEmpty)
        XCTAssertThrowsError(try oldDomain.resume(installation: first.marker))

        let (newInstallation, newTicket, _, _, second) = try await signIn(
            "native-me-legacy", deviceID: "P2-NEW-DEVICE", user: "@fixture-two:atum.invalid")
        XCTAssertNotEqual(newInstallation, oldInstallation)
        XCTAssertNotEqual(newTicket.envelope.subject, oldTicket.envelope.subject)
        XCTAssertNotEqual(newTicket.envelope.session.deviceID, oldTicket.envelope.session.deviceID)
        XCTAssertTrue(Set(first.issued.map(\.state)).isDisjoint(with: second.issued.map(\.state)))
        XCTAssertThrowsError(try oldDomain.resume(installation: second.marker))
    }

    @MainActor func testRestoredDomainClientReadsMeAndRejectsAnotherPrincipal() async throws {
        let fixture = try Fixture(directory: directory()), signIn = fixture.coordinator(), store = fixture.store()
        _ = try await signIn.domain(matrix: fixture.custodyTicket(phase: .ready),
                                    installation: fixture.installation, store: store)
        let restored = try store.resume(installation: fixture.marker)
        let client = NativeDomainClient(testAuthorization: { _ in "restored-domain" },
                                        protocolClasses: [MASProtocol.self])
        let body = try JSONSerialization.data(withJSONObject: ["issuer": fixture.metadata.issuer,
            "subject": restored.account.subject, "principal": fixture.principal, "betaFeatures": true,
            "handle": "synthetic", "futureIdentityMetadata": ["version": 2]])
        MASProtocol.state.handler = { request in
            XCTAssertEqual(request.url, MASHTTP.domainMeURL)
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer restored-domain")
            return .json(body)
        }
        let me = try await client.me(for: restored.account)
        XCTAssertTrue(me.betaFeatures)

        let foreign = try JSONSerialization.data(withJSONObject: ["issuer": fixture.metadata.issuer,
            "subject": restored.account.subject, "principal": "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb",
            "betaFeatures": true])
        MASProtocol.state.handler = { _ in .json(foreign) }
        do {
            _ = try await client.me(for: restored.account)
            XCTFail("A different principal cannot supply the restored account's beta answer")
        } catch {
            XCTAssertEqual(error as? OIDCFailure, .subjectMismatch)
        }
    }

    /// W4-Z1 review r1: the optional /me beta read must never force a grant
    /// rotation, so a retired client's 401 cannot race its replacement.
    @MainActor func testRestoredMeReadNeverForcesRefreshOn401() async throws {
        let fixture = try Fixture(directory: directory()), signIn = fixture.coordinator(), store = fixture.store()
        _ = try await signIn.domain(matrix: fixture.custodyTicket(phase: .ready),
                                    installation: fixture.installation, store: store)
        let restored = try store.resume(installation: fixture.marker)
        var forcedRefreshes = 0, authorizations = 0
        let client = NativeDomainClient(testAuthorization: { force in
            authorizations += 1
            if force { forcedRefreshes += 1 }
            return "restored-domain"
        }, protocolClasses: [MASProtocol.self])
        let unauthenticated = Data(#"{"error":"matrix_401","details":{"reason":"expired","futureDetail":null},"futureErrorMetadata":{}}"#.utf8)
        MASProtocol.state.reset()
        MASProtocol.state.handler = { _ in .init(status: 401, chunks: [unauthenticated]) }
        do {
            _ = try await client.me(for: restored.account)
            XCTFail("A 401 /me read cannot succeed")
        } catch let failure as NativeDomainClientFailure {
            guard case let .http(http) = failure else { return XCTFail("Unexpected failure \(failure)") }
            XCTAssertEqual(http.response.error, .unauthenticated)
            XCTAssertEqual(http.response.details?.reason, "expired")
        }
        XCTAssertEqual(authorizations, 1)
        XCTAssertEqual(forcedRefreshes, 0)
        XCTAssertEqual(MASProtocol.state.requests.filter { $0.url == MASHTTP.domainMeURL }.count, 1)

        for body in [#"{"futureErrorMetadata":{}}"#,
                     #"{"error":"matrix_401","details":{"reason":42,"futureDetail":null}}"#,
                     #"{"error":"matrix_503","futureErrorMetadata":{}}"#] {
            MASProtocol.state.handler = { _ in .init(status: 401, chunks: [Data(body.utf8)]) }
            do {
                _ = try await client.me(for: restored.account)
                XCTFail("Accepted a malformed identity error response")
            } catch {
                XCTAssertEqual(error as? NativeDomainClientFailure, .invalidResponse)
            }
        }
    }

    @MainActor func testSubjectMismatchRevokesOnlyDomainAndNeverLinks() async throws {
        for mismatch in ["id-token", "me"] {
            MASProtocol.state.reset()
            let fixture = try Fixture(directory: directory()), signIn = fixture.coordinator(), store = fixture.store()
            if mismatch == "id-token" { fixture.domainSubject = "other-subject" }
            else { fixture.meSubject = "other-subject" }
            let matrix = try await fixture.readyMatrix(using: signIn)
            do { _ = try await signIn.domain(matrix: matrix, installation: fixture.installation, store: store); XCTFail("Mismatch linked") }
            catch { XCTAssertEqual(error as? OIDCFailure, .subjectMismatch) }
            let requests = MASProtocol.state.requests, revocations = requests.filter { $0.url == fixture.metadata.revocationEndpoint }
            XCTAssertEqual(revocations.count, 2)
            XCTAssertEqual(requests.filter { $0.url == MASHTTP.domainMeURL }.count, mismatch == "id-token" ? 0 : 1)
            XCTAssertNil(try store.load()); XCTAssertNil(fixture.operations.item)
            XCTAssertEqual(try fixture.marker.load(), fixture.installation)
            XCTAssertEqual(matrix.session.userID, "@p2-synthetic:atum.invalid")
            XCTAssertEqual(fixture.flows.activeCount, 0)
        }
    }

    @MainActor func testFailedRevocationIsIsolatedFromTheActiveNamespaceUntilAck() async throws {
        let fixture = try Fixture(directory: directory()), signIn = fixture.coordinator(), store = fixture.store()
        fixture.meSubject = "other-subject"; fixture.revokeStatus = 503
        let matrix = try await fixture.readyMatrix(using: signIn)
        do { _ = try await signIn.domain(matrix: matrix, installation: fixture.installation, store: store); XCTFail("Mismatch linked") }
        catch { XCTAssertEqual(error as? OIDCFailure, .subjectMismatch) }
        let raw = try XCTUnwrap(fixture.operations.pending.first?[kSecValueData as String] as? Data)
        let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        let data = try JSONSerialization.data(withJSONObject: try XCTUnwrap(envelope["grant"]))
        let record = try JSONDecoder().decode(OIDCStoredGrant.self, from: data)
        let revocations = try MASHTTP.domainRevocationRequests(record, metadata: fixture.metadata)
        XCTAssertEqual(revocations.map { String(decoding: $0.httpBody!, as: UTF8.self) }, [
            "client_id=\(fixture.clients.domain)&token=p2-refresh-\(fixture.clients.domain)&token_type_hint=refresh_token",
            "client_id=\(fixture.clients.domain)&token=p2-access-\(fixture.clients.domain)&token_type_hint=access_token"])
        XCTAssertTrue(revocations.allSatisfy { $0.httpMethod == "POST" && $0.value(forHTTPHeaderField: "Authorization") == nil })
        let next = fixture.store()
        XCTAssertNil(try next.load())
        XCTAssertFalse(try next.hasRecordForLocalSignOut())
        XCTAssertNoThrow(try next.requireAbsentForExplicitSignIn())
        XCTAssertThrowsError(try next.resume(installation: fixture.marker))
        try next.remove()
        XCTAssertEqual(fixture.operations.pending.count, 1)
        MASProtocol.state.reset()
        MASProtocol.state.handler = { _ in .init(headers: [:]) }
        try await fixture.replayDomainQuarantine()
        XCTAssertEqual(MASProtocol.state.requests.count, 2)
        XCTAssertTrue(MASProtocol.state.requests.allSatisfy { $0.url == fixture.metadata.revocationEndpoint })
        XCTAssertNil(try next.load())
        XCTAssertFalse(try next.hasRecordForLocalSignOut())
        try await fixture.replayDomainQuarantine()
        XCTAssertEqual(MASProtocol.state.requests.count, 2) // No duplicate cleanup after removal.
        XCTAssertEqual(matrix.session.deviceID, "P2-DEVICE")
    }

    @MainActor func testFailedRevocationSurvivesNewStoreAndRefusesExposureOrRemovalUntilAck() async throws {
        let fixture = try Fixture(directory: directory())
        let record = OIDCStoredGrant(generation: fixture.installation.generation, issuer: fixture.metadata.issuer,
            clientID: fixture.clients.domain, subject: "synthetic-subject", accessToken: "fixture-access",
            refreshToken: "fixture-refresh", expiresAt: Date(), phase: .ready, attempt: nil)
        // Earlier clients could leave the revoking envelope in the active slot.
        try fixture.store().save(record)
        var item = try XCTUnwrap(fixture.operations.item)
        item[kSecValueData as String] = try JSONEncoder().encode(
            OIDCDomainKeychain.Envelope(version: 1, grant: record, binding: nil, revoking: true))
        fixture.operations.item = item
        let reopened = fixture.store()
        XCTAssertThrowsError(try reopened.load())
        XCTAssertThrowsError(try reopened.resume(installation: fixture.marker))
        XCTAssertThrowsError(try reopened.remove())
        XCTAssertThrowsError(try reopened.requireEmptyForSignIn(installation: fixture.installation,
                                                                clients: fixture.clients, metadata: fixture.metadata))

        try reopened.quarantineActiveGeneration()
        MASProtocol.state.handler = { _ in .init(status: 503) }
        do {
            try await fixture.replayDomainQuarantine()
            XCTFail("An unacknowledged grant was discarded")
        } catch { XCTAssertEqual(error as? MASHTTPFailure, .httpStatus(503)) }

        let afterRelaunch = fixture.store()
        XCTAssertNil(try afterRelaunch.load())
        XCTAssertEqual(fixture.operations.pending.count, 1)
        XCTAssertNoThrow(try afterRelaunch.requireAbsentForExplicitSignIn())
        MASProtocol.state.reset()
        MASProtocol.state.handler = { _ in .init(headers: [:]) }
        try await fixture.replayDomainQuarantine()
        try await fixture.replayDomainQuarantine()
        XCTAssertEqual(MASProtocol.state.requests.map(\.url), Array(repeating: fixture.metadata.revocationEndpoint, count: 2))
        XCTAssertTrue(fixture.operations.pending.isEmpty)
    }

    @MainActor func testDeniedDomainBrowserKeepsVerifiedMatrixAndDoesNotCreateDomainRecord() async throws {
        let fixture = try Fixture(directory: directory()), signIn = fixture.coordinator(), store = fixture.store()
        let matrix = try await fixture.readyMatrix(using: signIn)
        fixture.denyDomain = true
        do { _ = try await signIn.domain(matrix: matrix, installation: fixture.installation, store: store); XCTFail("Denied browser linked") }
        catch { XCTAssertEqual(error as? OIDCFailure, .authorizationDenied) }
        XCTAssertNil(try store.load()); XCTAssertEqual(fixture.flows.activeCount, 0)
        XCTAssertEqual(MASProtocol.state.requests.count, 3)
        XCTAssertEqual(matrix.session.deviceID, "P2-DEVICE")
    }

    @MainActor func testDeniedDomainCanRetryFromReadyMatrixCustodyAfterTransientGrantIsDiscarded() async throws {
        let fixture = try Fixture(directory: directory())
        let signIn = fixture.coordinator()
        let matrix = try await signIn.matrix(deviceID: "P2-DEVICE", sessionReader: fixture.reader())
        let operations = MatrixOperations()
        let matrixStore = MatrixSessionKeychain(generation: fixture.installation.generation,
            clients: fixture.clients, metadata: fixture.metadata, operations: operations)
        let prepared = try matrixStore.prepare(device: matrix.device, marker: fixture.marker,
            requestStartedAt: matrix.delivery.requestStartedAt)
        let key = Data(repeating: 42, count: 32).base64EncodedString().replacingOccurrences(of: "=", with: "")
        let ready = try matrixStore.commitPrepared(prepared, marker: fixture.marker,
            curve25519: key, ed25519: key)

        fixture.denyDomain = true
        do {
            _ = try await signIn.domain(matrix: ready, installation: fixture.installation, store: fixture.store())
            XCTFail("Denied domain browser linked")
        } catch { XCTAssertEqual(error as? OIDCFailure, .authorizationDenied) }
        XCTAssertNil(try fixture.store().load())

        fixture.denyDomain = false
        let resumed = try await signIn.domain(matrix: ready, installation: fixture.installation, store: fixture.store())
        XCTAssertEqual(resumed.binding.principal.rawValue, fixture.principal)
        XCTAssertEqual(ready.session.userID, "@p2-synthetic:atum.invalid")
        XCTAssertNotNil(operations.item)
        XCTAssertEqual(fixture.issued.filter { $0.kind == .domain }.count, 2)
    }

    @MainActor func testCustodyRetryRejectsPreparedForeignInstallationAndProviderIdentityBeforeBrowser() async throws {
        let fixture = try Fixture(directory: directory()), signIn = fixture.coordinator()
        let matrix = try await signIn.matrix(deviceID: "P2-DEVICE", sessionReader: fixture.reader())
        let operations = MatrixOperations()
        let matrixStore = MatrixSessionKeychain(generation: fixture.installation.generation,
            clients: fixture.clients, metadata: fixture.metadata, operations: operations)
        let prepared = try matrixStore.prepare(device: matrix.device, marker: fixture.marker,
            requestStartedAt: matrix.delivery.requestStartedAt)
        let key = Data(repeating: 42, count: 32).base64EncodedString().replacingOccurrences(of: "=", with: "")
        let ready = try matrixStore.commitPrepared(prepared, marker: fixture.marker,
            curve25519: key, ed25519: key)
        let matrixRecord = operations.item?[kSecValueData as String] as? Data
        let before = fixture.issued.count

        do {
            _ = try await signIn.domain(matrix: prepared, installation: fixture.installation, store: fixture.store())
            XCTFail("Prepared custody opened a browser")
        } catch { XCTAssertEqual(error as? MatrixCustodyFailure, .interruptedPreparation) }

        for (name, ticket) in [
            ("installation", replacing(ready, installationID: UUID())),
            ("generation", replacing(ready, generation: UUID()))
        ] {
            do {
                _ = try await signIn.domain(matrix: ticket, installation: fixture.installation, store: fixture.store())
                XCTFail("Foreign \(name) opened a browser")
            } catch { XCTAssertEqual(error as? MatrixCustodyFailure, .recoveryRequired, name) }
        }
        for (name, ticket) in [
            ("issuer", replacing(ready, issuer: "https://foreign.invalid/")),
            ("client", replacing(ready, clientID: fixture.clients.domain))
        ] {
            do {
                _ = try await signIn.domain(matrix: ticket, installation: fixture.installation, store: fixture.store())
                XCTFail("Foreign \(name) opened a browser")
            } catch { XCTAssertEqual(error as? OIDCGrantFailure, .invalidIdentity, name) }
        }
        XCTAssertEqual(fixture.issued.count, before)
        XCTAssertEqual(operations.item?[kSecValueData as String] as? Data, matrixRecord)
        XCTAssertNil(try fixture.store().load())
    }

    @MainActor func testCustodyRetrySubjectAndMeMismatchRevokeOnlyDomainAndPreserveMatrix() async throws {
        let fixture = try Fixture(directory: directory()), signIn = fixture.coordinator()
        let matrix = try await signIn.matrix(deviceID: "P2-DEVICE", sessionReader: fixture.reader())
        let operations = MatrixOperations()
        let matrixStore = MatrixSessionKeychain(generation: fixture.installation.generation,
            clients: fixture.clients, metadata: fixture.metadata, operations: operations)
        let prepared = try matrixStore.prepare(device: matrix.device, marker: fixture.marker,
            requestStartedAt: matrix.delivery.requestStartedAt)
        let key = Data(repeating: 42, count: 32).base64EncodedString().replacingOccurrences(of: "=", with: "")
        let ready = try matrixStore.commitPrepared(prepared, marker: fixture.marker,
            curve25519: key, ed25519: key)
        let matrixRecord = operations.item?[kSecValueData as String] as? Data

        for mismatch in ["id-token", "me"] {
            MASProtocol.state.reset()
            fixture.domainSubject = mismatch == "id-token" ? "foreign-subject" : "synthetic-subject"
            fixture.meSubject = mismatch == "me" ? "foreign-subject" : "synthetic-subject"
            do {
                _ = try await signIn.domain(matrix: ready, installation: fixture.installation, store: fixture.store())
                XCTFail("\(mismatch) mismatch linked")
            } catch { XCTAssertEqual(error as? OIDCFailure, .subjectMismatch) }
            let requests = MASProtocol.state.requests
            XCTAssertEqual(requests.filter { $0.url == fixture.metadata.revocationEndpoint }.count, 2)
            XCTAssertEqual(requests.filter { $0.url == MASHTTP.domainMeURL }.count,
                           mismatch == "id-token" ? 0 : 1)
            XCTAssertNil(try fixture.store().load())
            XCTAssertEqual(operations.item?[kSecValueData as String] as? Data, matrixRecord)
        }
    }

    @MainActor func testSecondRevocationFailureKeepsJournalAndExplicitReplayRetriesBothTokens() async throws {
        let fixture = try Fixture(directory: directory()), signIn = fixture.coordinator(), store = fixture.store()
        let matrix = try await fixture.readyMatrix(using: signIn)
        fixture.meSubject = "other-subject"; fixture.revokeStatus = 503
        do { _ = try await signIn.domain(matrix: matrix, installation: fixture.installation, store: store) }
        catch { XCTAssertEqual(error as? OIDCFailure, .subjectMismatch) }
        MASProtocol.state.reset()
        MASProtocol.state.handler = { _ in
            .init(status: MASProtocol.state.requests.count == 1 ? 200 : 503, headers: [:])
        }
        do { try await fixture.replayDomainQuarantine(); XCTFail("Partial cleanup removed journal") }
        catch { XCTAssertEqual(error as? MASHTTPFailure, .httpStatus(503)) }
        XCTAssertNil(try store.load())
        XCTAssertEqual(fixture.operations.pending.count, 1)
        MASProtocol.state.reset(); MASProtocol.state.handler = { _ in .init(headers: [:]) }
        try await fixture.replayDomainQuarantine()
        XCTAssertEqual(MASProtocol.state.requests.count, 2)
        XCTAssertNil(try store.load())
    }

    @MainActor func testFailedDomainGrantSurvivesEveryPersistenceAndRevokeBoundary() async throws {
        for boundary in Operations.Fault.allCases {
            let fixture = try Fixture(directory: directory())
            let signIn = fixture.coordinator(), store = fixture.store()
            let matrix = try await fixture.readyMatrix(using: signIn)
            if ![.beforeBind, .afterBind].contains(boundary) { fixture.meSubject = "different-subject" }
            fixture.revokeStatus = [.beforeDelete, .afterDelete].contains(boundary) ? 200 : 503
            fixture.operations.fault = boundary
            do {
                _ = try await signIn.domain(matrix: matrix, installation: fixture.installation, store: store)
                XCTFail("Abandoned grant linked at \(boundary)")
            } catch { }
            XCTAssertNil(fixture.operations.fault, "\(boundary)")

            // Retry and local sign-out use the same move. A failed mutation may
            // have taken effect already, so retry from a recreated adapter.
            let reopened = fixture.store()
            try reopened.quarantineActiveGeneration()
            XCTAssertNil(try reopened.load(), "\(boundary)")
            XCTAssertEqual(fixture.operations.pending.count, boundary == .afterDelete ? 0 : 1)

            MASProtocol.state.reset()
            MASProtocol.state.handler = { _ in .init(headers: [:]) }
            try await fixture.replayDomainQuarantine()
            let hasReplayableHandle = ![.afterDelete, .afterBind].contains(boundary)
            XCTAssertEqual(MASProtocol.state.requests.count, hasReplayableHandle ? 2 : 0)
            XCTAssertEqual(fixture.operations.pending.count, boundary == .afterBind ? 1 : 0)

            fixture.meSubject = "synthetic-subject"
            fixture.revokeStatus = 200
            let newGrant = try await signIn.domain(matrix: matrix, installation: fixture.installation, store: reopened)
            XCTAssertEqual(newGrant.binding.principal.rawValue, fixture.principal, "\(boundary)")
        }
    }

    @MainActor func testMalformedExactGenerationMovesWithoutReadingTokensAndCanSignInAgain() async throws {
        let fixture = try Fixture(directory: directory())
        let signIn = fixture.coordinator(), store = fixture.store()
        let matrix = try await fixture.readyMatrix(using: signIn)
        let bytes = Data("synthetic unreadable envelope".utf8)
        let foreignGeneration = UUID()
        let attributes: [String: Any] = [
            kSecAttrService as String: OIDCDomainKeychain.service,
            kSecAttrAccount as String: fixture.installation.generation.uuidString,
            kSecAttrAccessGroup as String: OIDCDomainKeychain.accessGroup,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrSynchronizable as String: false,
            kSecValueData as String: bytes
        ]
        XCTAssertEqual(fixture.operations.add(attributes), errSecSuccess)
        var foreign = attributes
        foreign[kSecAttrAccount as String] = foreignGeneration.uuidString
        XCTAssertEqual(fixture.operations.add(foreign), errSecSuccess)
        XCTAssertThrowsError(try store.load())

        try store.quarantineActiveGeneration()
        XCTAssertNil(try store.load())
        XCTAssertEqual(fixture.operations.item?[kSecAttrAccount as String] as? String, foreignGeneration.uuidString)
        XCTAssertEqual(fixture.operations.pending.first?[kSecValueData as String] as? Data, bytes)
        MASProtocol.state.reset()
        try await fixture.replayDomainQuarantine()
        XCTAssertTrue(MASProtocol.state.requests.isEmpty)
        XCTAssertEqual(fixture.operations.pending.count, 1)

        let newGrant = try await signIn.domain(matrix: matrix, installation: fixture.installation, store: store)
        XCTAssertEqual(newGrant.binding.principal.rawValue, fixture.principal)
    }

    @MainActor func testLocalSignOutQuarantinesUnusableDomainCustodyOffline() async throws {
        enum Custody: CaseIterable { case unbound, revoking, malformed }
        for custody in Custody.allCases {
            let dataDirectory = try directory()
            let fixture = try Fixture(directory: dataDirectory.appendingPathComponent("identity"))
            let domain = fixture.store(), operations = fixture.operations
            let installation = fixture.installation
            let matrixSignIn = try await fixture.coordinator().matrix(deviceID: "P2-DEVICE",
                                                                     sessionReader: fixture.reader())
            let matrix = MatrixSessionKeychain(generation: installation.generation,
                clients: fixture.clients, metadata: fixture.metadata, operations: operations,
                refreshLockURL: dataDirectory.appendingPathComponent("refresh.lock"))
            let prepared = try matrix.prepare(device: matrixSignIn.device, marker: fixture.marker,
                                              requestStartedAt: matrixSignIn.delivery.requestStartedAt)
            let key = Data(repeating: 42, count: 32).base64URL
            let ticket = try matrix.commitPrepared(prepared, marker: fixture.marker, curve25519: key, ed25519: key)

            let directories = MatrixStoreDirectory(root: dataDirectory.appendingPathComponent("matrix"))
            let paths = try directories.createPrepared(generation: installation.generation)
            for file in ["matrix-sdk-state.sqlite3", "matrix-sdk-crypto.sqlite3"] {
                try Data([1]).write(to: paths.data.appendingPathComponent(file))
            }
            try domain.save(OIDCStoredGrant(generation: installation.generation, issuer: fixture.metadata.issuer,
                clientID: fixture.clients.domain, subject: "synthetic-subject", accessToken: "synthetic-access",
                refreshToken: "synthetic-refresh", expiresAt: Date().addingTimeInterval(300), phase: .ready, attempt: nil))
            var attributes = try XCTUnwrap(operations.item)
            let rawGrant = try XCTUnwrap(attributes[kSecValueData as String] as? Data)
            let envelope: Data
            switch custody {
            case .unbound:
                envelope = rawGrant
            case .revoking:
                var value = try XCTUnwrap(JSONSerialization.jsonObject(with: rawGrant) as? [String: Any])
                value["revoking"] = true
                envelope = try JSONSerialization.data(withJSONObject: value)
            case .malformed:
                envelope = Data([0])
            }
            attributes[kSecValueData as String] = envelope
            operations.item = attributes
            let signOut = LocalSignOutCoordinator(marker: fixture.marker, directories: directories, keychain: operations,
                journalDirectory: dataDirectory.appendingPathComponent("signout"))
            let requestCount = MASProtocol.state.requests.count
            let receipt = try signOut.signOut(installation: installation, session: ticket, sessionStore: matrix,
                domainStore: domain, recoveryStore: MatrixRecoveryKeychain(operations: operations), confirmedRecoverySaved: false)

            XCTAssertFalse(receipt.purgePending)
            XCTAssertNil(try fixture.marker.load())
            XCTAssertNoThrow(try domain.requireAbsentForExplicitSignIn())
            XCTAssertEqual(operations.pending.first?[kSecValueData as String] as? Data, envelope)
            XCTAssertEqual(MASProtocol.state.requests.count, requestCount, "Local sign-out must leave remote work pending")
        }
    }

    @MainActor func testRepairRetainsPriorPrincipalAcrossQuarantineAndRelaunch() async throws {
        let fixture = try Fixture(directory: directory())
        let ticket = fixture.custodyTicket(phase: .ready)
        let first = try await fixture.coordinator().domain(matrix: ticket,
            installation: fixture.installation, store: fixture.store())
        let prior = first.binding.principal.rawValue
        try fixture.store().quarantineActiveGeneration()

        fixture.principal = "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
        for _ in 0..<2 {
            do {
                _ = try await fixture.coordinator().domain(matrix: ticket,
                    installation: fixture.installation, store: fixture.store())
                XCTFail("A different principal was bound to the same installation")
            } catch { XCTAssertEqual(error as? OIDCFailure, .subjectMismatch) }
            XCTAssertNil(try fixture.store().load())
        }
        fixture.principal = prior
        let repaired = try await fixture.coordinator().domain(matrix: ticket,
            installation: fixture.installation, store: fixture.store())
        XCTAssertEqual(repaired.binding.principal, first.binding.principal)
    }

    @MainActor func testDomainCallbackAfterLocalExitCannotReinstallGrant() async throws {
        let fixture = try Fixture(directory: directory()), signIn = fixture.coordinator(), store = fixture.store()
        var active = true
        fixture.beforeDomainCallback = { active = false }
        do {
            _ = try await signIn.domain(matrix: fixture.custodyTicket(phase: .ready),
                                        installation: fixture.installation, store: store) {
                guard active else { throw CancellationError() }
            }
            XCTFail("Late callback restored local authority")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertNil(try store.load())
        XCTAssertFalse(MASProtocol.state.requests.contains { $0.url == MASHTTP.domainMeURL })
        XCTAssertEqual(MASProtocol.state.requests.filter { $0.url == fixture.metadata.revocationEndpoint }.count, 2)
    }

    @MainActor func testCancellationAfterGrantCannotBindAndCleanupRunsOutsideCancelledTask() async throws {
        let fixture = try Fixture(directory: directory()), signIn = fixture.coordinator(), store = fixture.store()
        let matrix = try await fixture.readyMatrix(using: signIn)
        let started = expectation(description: "Authenticated me started")
        fixture.domainMeReply = .init(held: true); fixture.onMe = { started.fulfill() }
        let attempt = Task { try await signIn.domain(matrix: matrix, installation: fixture.installation, store: store) }
        await fulfillment(of: [started], timeout: 2)
        attempt.cancel()
        do { _ = try await attempt.value; XCTFail("Cancelled flow became ready") }
        catch { XCTAssertEqual(error as? MASHTTPFailure, .cancelled) }
        XCTAssertNil(try store.load())
        XCTAssertEqual(MASProtocol.state.requests.filter { $0.url == fixture.metadata.revocationEndpoint }.count, 2)
        XCTAssertEqual(matrix.session.deviceID, "P2-DEVICE")
    }

    @MainActor func testStorageFailureNeverSendsMeOrExposesDomainReadiness() async throws {
        let fixture = try Fixture(directory: directory()), signIn = fixture.coordinator(), store = fixture.store()
        let matrix = try await fixture.readyMatrix(using: signIn)
        fixture.operations.failAdd = true
        do { _ = try await signIn.domain(matrix: matrix, installation: fixture.installation, store: store); XCTFail("Failed storage became ready") }
        catch { XCTAssertEqual(error as? OIDCGrantFailure, .storageUnavailable) }
        XCTAssertFalse(MASProtocol.state.requests.contains { $0.url == MASHTTP.domainMeURL })
        XCTAssertEqual(MASProtocol.state.requests.filter { $0.url == fixture.metadata.revocationEndpoint }.count, 2)
        XCTAssertNil(fixture.operations.item)
    }

    @MainActor func testAnotherAttemptPublishedDuringBrowserIsNeverRevokedByRefusedInstallation() async throws {
        let fixture = try Fixture(directory: directory()), signIn = fixture.coordinator(), store = fixture.store()
        let matrix = try await fixture.readyMatrix(using: signIn)
        let existing = OIDCStoredGrant(generation: fixture.installation.generation, issuer: fixture.metadata.issuer,
            clientID: fixture.clients.domain, subject: "other-in-flight-subject", accessToken: "other-access",
            refreshToken: "other-refresh", expiresAt: Date().addingTimeInterval(120), phase: .ready, attempt: nil)
        fixture.beforeDomainCallback = { try store.save(existing) }
        do { _ = try await signIn.domain(matrix: matrix, installation: fixture.installation, store: store); XCTFail("Foreign record replaced") }
        catch { XCTAssertEqual(error as? OIDCGrantFailure, .invalidIdentity) }
        XCTAssertEqual(try store.load(), existing)
        XCTAssertEqual(MASProtocol.state.requests.filter { $0.url == fixture.metadata.revocationEndpoint }.count, 2)
        XCTAssertFalse(MASProtocol.state.requests.contains { $0.url == MASHTTP.domainMeURL })
        XCTAssertEqual(matrix.session.deviceID, "P2-DEVICE")
    }

    @MainActor func testMatrixGrantCannotStageDomainCustodyAndRedirectDoesNotLeakBearer() async throws {
        let fixture = try Fixture(directory: directory()), signIn = fixture.coordinator(), store = fixture.store()
        let matrix = try await signIn.matrix(deviceID: "P2-DEVICE", sessionReader: fixture.reader())
        let grant = matrix.delivery.grant
        let record = OIDCStoredGrant(generation: fixture.installation.generation, issuer: fixture.metadata.issuer,
            clientID: fixture.clients.domain, subject: grant.identity.subject, accessToken: grant.response.accessToken,
            refreshToken: grant.refreshToken, expiresAt: Date().addingTimeInterval(300), phase: .ready, attempt: nil)
        MASProtocol.state.reset()
        XCTAssertThrowsError(try store.stageBinding(record, authorization: grant, installation: fixture.installation,
                                                     matrixSubject: grant.identity.subject)) {
            XCTAssertEqual($0 as? OIDCGrantFailure, .invalidIdentity)
        }
        XCTAssertTrue(MASProtocol.state.requests.isEmpty)
        XCTAssertNil(try store.load())
        fixture.domainMeReply = .init(redirect: URL(string: "https://foreign.test/token-target")!)
        let ready = try fixture.commitMatrix(matrix)
        do { _ = try await signIn.domain(matrix: ready, installation: fixture.installation, store: store); XCTFail("Redirect followed") }
        catch { XCTAssertEqual(error as? MASHTTPFailure, .redirectRefused) }
        XCTAssertFalse(MASProtocol.state.requests.contains { $0.url?.host == "foreign.test" })
    }
}
