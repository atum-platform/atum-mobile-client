import CryptoKit
import Foundation
import XCTest
@testable import AtumNativeAPI

@MainActor
@available(macOS 14.0, *)
final class CompanyWorkShellWiringTests: XCTestCase {
    private let companyA = try! NativeID("11111111-1111-4111-8111-111111111111")
    private let companyB = try! NativeID("22222222-2222-4222-8222-222222222222")
    private let projectID = try! NativeID("33333333-3333-4333-8333-333333333333")
    private let designationID = try! NativeID("44444444-4444-4444-8444-444444444444")
    private let homeID = try! NativeID("55555555-5555-4555-8555-555555555555")
    private let hostDeviceID = try! NativeID("66666666-6666-4666-8666-666666666666")
    private let envID = try! NativeID("77777777-7777-4777-8777-777777777777")
    private let clientDeviceID = try! NativeID("88888888-8888-4888-8888-888888888888")

    override func tearDown() {
        CompanyWorkTestURLProtocol.reset()
        super.tearDown()
    }

    // MARK: - PhoneApprovalCompanyWorkSigner & CompanyWorkLiveSigner

    func testPhoneApprovalSignerUsesAsyncCancellableIdentityKeyOnly() async throws {
        let keyStore = RecordingAsyncPhoneKeyStore()
        let signer = try PhoneApprovalCompanyWorkSigner(
            deviceID: clientDeviceID,
            enrollmentEpoch: 3,
            keyStore: keyStore
        )

        let identity = try await signer.clientIdentity()
        XCTAssertEqual(identity.deviceID, clientDeviceID)
        XCTAssertEqual(identity.enrollmentEpoch, 3)
        XCTAssertEqual(identity.identityKeyID, PhoneEnrollment.keyID(spki: try keyStore.publicKey(.identity)))

        let preimage = Data("atum.company-work.v1\0MintRequest\0{}".utf8)
        let signature = try await signer.signIdentity(preimage: preimage, reason: "Read company work session")
        XCTAssertEqual(keyStore.asyncSignCount, 1)
        XCTAssertEqual(keyStore.syncSignCount, 0)
        XCTAssertEqual(keyStore.signedRoles, [.identity])
        XCTAssertTrue(try CompanyWorkP256Verifier.verify(
            signatureBase64URL: signature,
            preimage: preimage,
            publicKey: keyStore.identityPrivateKey.publicKey
        ))
    }

    func testLiveSignerFailsClosedWhenNotEnrolledOrAfterRevocation() async throws {
        let keyStore = RecordingAsyncPhoneKeyStore()
        var enrolled: CompanyWorkPhoneApprovalCredentials? = nil
        let liveSigner = CompanyWorkLiveSigner(credentialsProvider: { enrolled })

        do {
            _ = try await liveSigner.clientIdentity()
            XCTFail("Expected signerUnavailable when phone approval is not enrolled")
        } catch let error as CompanyWorkClientError {
            XCTAssertEqual(error, .signerUnavailable)
        }

        // Enroll verified credentials
        enrolled = CompanyWorkPhoneApprovalCredentials(
            deviceID: clientDeviceID,
            enrollmentEpoch: 2,
            keyStore: keyStore
        )
        let identity = try await liveSigner.clientIdentity()
        XCTAssertEqual(identity.deviceID, clientDeviceID)
        XCTAssertEqual(identity.enrollmentEpoch, 2)

        let payload = Data("atum.company-work.v1\0Reply\0{}".utf8)
        let sig = try await liveSigner.signIdentity(preimage: payload, reason: "Send company work reply")
        XCTAssertTrue(try CompanyWorkP256Verifier.verify(
            signatureBase64URL: sig,
            preimage: payload,
            publicKey: keyStore.identityPrivateKey.publicKey
        ))

        // Revoke / switch to Personal / sign out -> immediately fails closed
        enrolled = nil
        do {
            _ = try await liveSigner.signIdentity(preimage: payload, reason: "Send company work reply")
            XCTFail("Expected signerUnavailable after credentials cleared")
        } catch let error as CompanyWorkClientError {
            XCTAssertEqual(error, .signerUnavailable)
        }
    }

    // MARK: - NativeDomainClient Platform Transport

    func testInvalidPlatformRoutesRejectedBeforeAuthorization() async throws {
        let domain = NativeDomainClient(testAuthorization: { _ in
            XCTFail("Unexpected authorization")
            return "unused"
        }, protocolClasses: [CompanyWorkTestURLProtocol.self])
        let root = "https://api.atumplatform.com/api/matrix/v1/"
        let work = root + "companies/\(companyA.rawValue)/work"
        let caps = root + "company-capabilities"
        let header = ["x-atum-company-work-contract": "1"]
        let invalid: [(String, String, [String: String])] = [
            (caps + "?extra=1", "GET", ["Atum-Company-Work": "1"]),
            (caps, "GET", ["Atum-Company-Work": "1", "Atum-Company-Invites": "1"]),
            (work, "GET", ["Atum-Company-Work": "1"]),
            (work + "/", "GET", header), (work + "?extra=1", "GET", header),
            (work + "/../work", "GET", header), (work + "/%2e%2e/work", "GET", header),
            (work + "/%74ickets", "POST", header), (work + "/tickets", "GET", header),
            (work + "/assertion#other", "POST", header), (work + "/manage", "POST", header),
            (work.replacingOccurrences(of: "api.atumplatform.com", with: "other.test"), "GET", header)
        ]
        for (raw, method, headers) in invalid {
            do {
                _ = try await domain.companyWorkPlatformHTTP(
                    url: XCTUnwrap(URL(string: raw)), method: method,
                    body: method == "POST" ? Data("{}".utf8) : nil, extraHeaders: headers
                )
                XCTFail("Accepted invalid route")
            } catch NativeDomainClientFailure.invalidRequest {}
        }
        XCTAssertEqual(CompanyWorkTestURLProtocol.requestCount, 0)
    }

    func testPostRefusalAfterOneRefreshStopsWithoutRejectingNewBearer() async throws {
        var authCalls: [Bool] = []
        let domain = NativeDomainClient(testAuthorization: { refresh in
            authCalls.append(refresh)
            return refresh ? "new-token" : "old-token"
        }, protocolClasses: [CompanyWorkTestURLProtocol.self], onAuthenticationFailure: { _ in
            XCTFail("A Company Work refusal must not reject the OAuth session")
        })
        CompanyWorkTestURLProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-atum-company-work-contract"), "1")
            XCTAssertNil(request.value(forHTTPHeaderField: "Atum-Company-Invites"))
            let fresh = request.value(forHTTPHeaderField: "Authorization") == "Bearer new-token"
            let body = fresh ? #"{"error":"bad_host_proof"}"# : #"{"error":"unauthorized"}"#
            return (401, ["Content-Type": "application/json"], Data(body.utf8))
        }
        for suffix in ["assertion", "tickets"] {
            let url = "https://api.atumplatform.com/api/matrix/v1/companies/\(companyA.rawValue)/work/\(suffix)"
            let response = try await domain.companyWorkPlatformHTTP(
                url: XCTUnwrap(URL(string: url)), method: "POST", body: Data("{}".utf8),
                extraHeaders: ["x-atum-company-work-contract": "1"]
            )
            XCTAssertEqual(response.status, 401)
            XCTAssertEqual(try CompanyWorkPlatformErrorResponse.decode(response.body).error, .badHostProof)
        }
        XCTAssertEqual(authCalls, [false, true, false, true])
        XCTAssertEqual(CompanyWorkTestURLProtocol.requestCount, 4)
    }

    func testDomainClientCapabilitiesSendsCompanyWorkHeaderOnlyAndRefreshes401() async throws {
        var authCalls: [Bool] = []
        let domainClient = NativeDomainClient(
            testAuthorization: { forceRefresh in
                authCalls.append(forceRefresh)
                return forceRefresh ? "fresh-bearer-token" : "stale-bearer-token"
            },
            protocolClasses: [CompanyWorkTestURLProtocol.self]
        )

        let responseJSON = """
        {
          "schemaVersion": 1,
          "companies": {
            "\(companyA.rawValue)": {
              "contract": "atum.company-work/1",
              "entitled": true,
              "enabled": true,
              "allowOnce": false
            }
          }
        }
        """

        CompanyWorkTestURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/matrix/v1/company-capabilities")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Atum-Company-Work"), "1")
            XCTAssertNil(request.value(forHTTPHeaderField: "Atum-Company-Invites"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Atum-Company-Wire"))
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer stale-bearer-token" {
                return (401, ["Content-Type": "application/json"], Data("{\"error\":\"unauthorized\"}".utf8))
            }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fresh-bearer-token")
            return (200, ["Content-Type": "application/json"], Data(responseJSON.utf8))
        }

        let client = CompanyWorkClient(domainClient: domainClient)
        let capabilities = try await client.fetchCapabilities()
        XCTAssertTrue(capabilities.isEnabled(for: companyA))
        XCTAssertFalse(capabilities.isEnabled(for: companyB))
        XCTAssertEqual(authCalls, [false, true])
        XCTAssertEqual(CompanyWorkTestURLProtocol.requestCount, 2)
    }

    func testDomainClientStructured401RefusalDoesNotTriggerOAuthRefresh() async throws {
        var authCalls: [Bool] = []
        let domainClient = NativeDomainClient(
            testAuthorization: { forceRefresh in
                authCalls.append(forceRefresh)
                return forceRefresh ? "refreshed-token" : "valid-token"
            },
            protocolClasses: [CompanyWorkTestURLProtocol.self]
        )

        CompanyWorkTestURLProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/matrix/v1/companies/\(self.companyA.rawValue)/work")
            XCTAssertEqual(request.value(forHTTPHeaderField: "x-atum-company-work-contract"), "1")
            return (
                401,
                ["Content-Type": "application/json"],
                Data("{\"error\":\"grant_superseded\"}".utf8)
            )
        }

        let client = CompanyWorkClient(domainClient: domainClient)
        do {
            _ = try await client.fetchWorkSummary(companyID: companyA)
            XCTFail("Expected structured platform refusal")
        } catch let CompanyWorkClientError.platformRefusal(code, status, _) {
            XCTAssertEqual(code, .grantSuperseded)
            XCTAssertEqual(status, 401)
        }
        XCTAssertEqual(authCalls, [false], "Structured Company Work 401 must not trigger OAuth bearer refresh")
        XCTAssertEqual(CompanyWorkTestURLProtocol.requestCount, 1)
    }

    func testDomainClientDispatchGateCancelsBeforeDispatchAndOfflineMapsToOffline() async throws {
        @MainActor final class Flags {
            var current = false
            var offline = false
        }
        let flags = Flags()
        let domainClient = NativeDomainClient(
            testAuthorization: { _ in "valid-token" },
            protocolClasses: [CompanyWorkTestURLProtocol.self]
        )

        let gatedClient = CompanyWorkClient(
            domainClient: domainClient,
            isOffline: { flags.offline },
            isCurrent: { flags.current }
        )

        do {
            _ = try await gatedClient.fetchWorkSummary(companyID: companyA)
            XCTFail("Expected cancelled when dispatch gate is false")
        } catch let error as CompanyWorkClientError {
            XCTAssertEqual(error, .cancelled)
        }
        XCTAssertEqual(CompanyWorkTestURLProtocol.requestCount, 0)

        flags.current = true
        flags.offline = true
        CompanyWorkTestURLProtocol.handler = { _ in
            throw URLError(.notConnectedToInternet)
        }
        do {
            _ = try await gatedClient.fetchWorkSummary(companyID: companyA)
            XCTFail("Expected offline when transport fails while offline")
        } catch let error as CompanyWorkClientError {
            XCTAssertEqual(error, .offline)
        }
    }

    // MARK: - Scoped Client, Hidden-by-Default Entry, & Full Lifecycle

    func testScopedClientHiddenByDefaultAndWipedAcrossPersonalAccountAndSignOut() async throws {
        let now = Date(timeIntervalSince1970: 1_797_200_000)
        var activeClient: (any CompanyWorkClientProtocol)? = nil
        let scopedClient = CompanyWorkScopedClient(provider: { activeClient })
        let keyStore = RecordingAsyncPhoneKeyStore()
        var credentials: CompanyWorkPhoneApprovalCredentials? = CompanyWorkPhoneApprovalCredentials(
            deviceID: clientDeviceID,
            enrollmentEpoch: 1,
            keyStore: keyStore
        )
        let liveSigner = CompanyWorkLiveSigner(credentialsProvider: { credentials })

        let store = CompanyWorkStore(client: scopedClient, signer: liveSigner, clock: { now })

        // 1. Default OFF / hidden when unbound
        XCTAssertEqual(store.entryState, .hidden)
        XCTAssertFalse(store.isEntryVisible(for: companyA))
        await store.loadCapabilities(for: companyA)
        XCTAssertEqual(store.entryState, .hidden)
        XCTAssertFalse(store.isEntryVisible(for: companyA))

        // 2. Bind live client with capability enabled for companyA only
        let domainClient = NativeDomainClient(
            testAuthorization: { _ in "live-token" },
            protocolClasses: [CompanyWorkTestURLProtocol.self]
        )
        let capJSON = """
        {
          "schemaVersion": 1,
          "companies": {
            "\(companyA.rawValue)": {
              "contract": "atum.company-work/1",
              "entitled": true,
              "enabled": true,
              "allowOnce": false
            }
          }
        }
        """
        let summaryJSON = """
        {
          "companyId": "\(companyA.rawValue)",
          "contract": "atum.company-work/1",
          "workEnabled": true,
          "allowOnce": false,
          "callerRole": "member",
          "callerAuthority": "reply",
          "projectAccess": "on_project",
          "spend": null,
          "host": {
            "designationId": "\(designationID.rawValue)",
            "designationEpoch": 2,
            "agen": 5,
            "homeId": "\(homeID.rawValue)",
            "companyProjectId": "\(projectID.rawValue)",
            "projectName": "Settlement",
            "state": "active",
            "suspendReason": null,
            "eraseAuthorized": false,
            "memberAuthority": "reply",
            "lastSyncAt": "2026-12-14T00:59:50Z",
            "online": true,
            "endpoint": "https://door.atum.test"
          }
        }
        """
        CompanyWorkTestURLProtocol.handler = { request in
            if request.url?.path == "/api/matrix/v1/company-capabilities" {
                return (200, ["Content-Type": "application/json"], Data(capJSON.utf8))
            }
            if request.url?.path == "/api/matrix/v1/companies/\(self.companyA.rawValue)/work" {
                return (200, ["Content-Type": "application/json"], Data(summaryJSON.utf8))
            }
            return (404, ["Content-Type": "application/json"], Data("{}".utf8))
        }
        activeClient = CompanyWorkClient(domainClient: domainClient)

        await store.loadCapabilities(for: companyA)
        XCTAssertTrue(store.isEntryVisible(for: companyA))
        XCTAssertFalse(store.isEntryVisible(for: companyB))

        await store.loadSummary(for: companyA)
        XCTAssertEqual(store.entryState, .hostListed)
        XCTAssertTrue(store.isEntryVisible(for: companyA))

        // 3. Switch to Personal (`nil`) wipes all company state immediately
        store.switchCompany(to: nil)
        XCTAssertNil(store.activeCompanyID)
        XCTAssertEqual(store.capabilities, .empty)
        XCTAssertNil(store.summary)
        XCTAssertEqual(store.entryState, .hidden)
        XCTAssertFalse(store.isEntryVisible(for: companyA))

        // 4. Re-enter companyA, then background wipes memory and hides entry until foreground re-probe
        store.switchCompany(to: companyA)
        XCTAssertFalse(store.isEntryVisible(for: companyA))
        await store.loadCapabilities(for: companyA)
        await store.loadSummary(for: companyA)
        XCTAssertEqual(store.entryState, .hostListed)

        store.handleDidEnterBackground()
        XCTAssertEqual(store.capabilities, .empty)
        XCTAssertNil(store.summary)
        XCTAssertEqual(store.entryState, .hidden)
        XCTAssertEqual(store.lastWipeReason, .backgrounded)
        XCTAssertEqual(store.activeCompanyID, companyA)

        // Foreground re-probe restores visibility cleanly
        await store.loadCapabilities(for: companyA)
        XCTAssertTrue(store.isEntryVisible(for: companyA))

        // 5. Account switch & sign-out wipe capability cache and leave zero residual state
        store.handleAccountSwitch()
        XCTAssertNil(store.activeCompanyID)
        XCTAssertEqual(store.capabilities, .empty)
        XCTAssertEqual(store.entryState, .hidden)
        XCTAssertEqual(store.lastWipeReason, .accountSwitched)

        await store.loadCapabilities(for: companyA)
        XCTAssertTrue(store.isEntryVisible(for: companyA))
        credentials = nil
        activeClient = nil
        store.handleSignOut()
        XCTAssertNil(store.activeCompanyID)
        XCTAssertEqual(store.capabilities, .empty)
        XCTAssertEqual(store.entryState, .hidden)
        XCTAssertEqual(store.lastWipeReason, .signedOut)
    }

    func testInvalidateSignerSessionWipesAssertionAndDraftsWithoutHidingEntry() async throws {
        let now = Date(timeIntervalSince1970: 1_797_200_000)
        let keyStore = RecordingAsyncPhoneKeyStore()
        let signer = try PhoneApprovalCompanyWorkSigner(
            deviceID: clientDeviceID,
            enrollmentEpoch: 1,
            keyStore: keyStore
        )
        let client = InMemoryCompanyWorkClient(
            companyID: companyA,
            projectID: projectID,
            designationID: designationID,
            homeID: homeID,
            hostDeviceID: hostDeviceID,
            envID: envID,
            clientDeviceID: clientDeviceID,
            signer: signer,
            now: now
        )
        let store = CompanyWorkStore(client: client, signer: signer, clock: { now })
        await store.loadCapabilities(for: companyA)
        await store.loadSummary(for: companyA)
        await store.loadThreads()
        store.updateReplyDraft("Sensitive company reply", for: "thr_01")
        XCTAssertNotNil(store.activeAssertion)
        XCTAssertEqual(store.replyDraft(for: "thr_01"), "Sensitive company reply")
        XCTAssertTrue(store.isEntryVisible(for: companyA))

        let generationBefore = store.generation
        store.invalidateSignerSession()
        XCTAssertEqual(store.generation, generationBefore + 1)
        XCTAssertNil(store.activeAssertion)
        XCTAssertTrue(store.threads.isEmpty)
        XCTAssertTrue(store.replyDraftsByThread.isEmpty)
        XCTAssertEqual(store.lastWipeReason, .accessRevoked)
        XCTAssertEqual(store.activeCompanyID, companyA)
        XCTAssertTrue(store.isEntryVisible(for: companyA))
    }
}

// MARK: - Test Doubles

private final class RecordingAsyncPhoneKeyStore: AsyncCancellablePhoneApprovalKeyStore, @unchecked Sendable {
    let identityPrivateKey = P256.Signing.PrivateKey()
    let approvalPrivateKey = P256.Signing.PrivateKey()
    private let lock = NSLock()
    private var _asyncSignCount = 0
    private var _syncSignCount = 0
    private var _signedRoles: [PhoneKeyRole] = []

    var asyncSignCount: Int { lock.withLock { _asyncSignCount } }
    var syncSignCount: Int { lock.withLock { _syncSignCount } }
    var signedRoles: [PhoneKeyRole] { lock.withLock { _signedRoles } }

    func create(_ role: PhoneKeyRole) throws {}
    func remove(_ role: PhoneKeyRole) throws {}

    func publicKey(_ role: PhoneKeyRole) throws -> Data {
        switch role {
        case .identity: return identityPrivateKey.publicKey.derRepresentation
        case .approval: return approvalPrivateKey.publicKey.derRepresentation
        }
    }

    func sign(_ bytes: Data, role: PhoneKeyRole, reason: String) throws -> Data {
        lock.withLock {
            _syncSignCount += 1
            _signedRoles.append(role)
        }
        let key = role == .identity ? identityPrivateKey : approvalPrivateKey
        return try key.signature(for: bytes).rawRepresentation
    }

    func signAsync(
        _ bytes: Data,
        role: PhoneKeyRole,
        reason: String,
        cancellation: PhoneApprovalCancellationHandle
    ) async throws -> Data {
        if cancellation.isCancelled { throw PhoneApprovalFailure.cancelled }
        lock.withLock {
            _asyncSignCount += 1
            _signedRoles.append(role)
        }
        let key = role == .identity ? identityPrivateKey : approvalPrivateKey
        return try key.signature(for: bytes).rawRepresentation
    }
}

private final class CompanyWorkTestURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (Int, [String: String], Data)
    private static let lock = NSLock()
    private static var _handler: Handler?
    private static var _requestCount = 0

    static var handler: Handler? {
        get { lock.withLock { _handler } }
        set { lock.withLock { _handler = newValue } }
    }

    static var requestCount: Int {
        lock.withLock { _requestCount }
    }

    static func reset() {
        lock.withLock {
            _handler = nil
            _requestCount = 0
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let handler: Handler? = Self.lock.withLock {
            Self._requestCount += 1
            return Self._handler
        }
        guard let handler, let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (status, headers, data) = try handler(request)
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class InMemoryCompanyWorkClient: CompanyWorkClientProtocol, @unchecked Sendable {
    let companyID: NativeID
    let projectID: NativeID
    let designationID: NativeID
    let homeID: NativeID
    let hostDeviceID: NativeID
    let envID: NativeID
    let clientDeviceID: NativeID
    let signer: any CompanyWorkSigner
    let now: Date

    init(companyID: NativeID, projectID: NativeID, designationID: NativeID, homeID: NativeID,
         hostDeviceID: NativeID, envID: NativeID, clientDeviceID: NativeID,
         signer: any CompanyWorkSigner, now: Date) {
        self.companyID = companyID
        self.projectID = projectID
        self.designationID = designationID
        self.homeID = homeID
        self.hostDeviceID = hostDeviceID
        self.envID = envID
        self.clientDeviceID = clientDeviceID
        self.signer = signer
        self.now = now
    }

    func fetchCapabilities() async throws -> CompanyWorkCapabilitiesResponse {
        CompanyWorkCapabilitiesResponse(companies: [
            companyID: try CompanyWorkCapabilityEntry(entitled: true, enabled: true, allowOnce: false)
        ])
    }

    func fetchWorkSummary(companyID: NativeID) async throws -> CompanyWorkSummaryResponse {
        let host = try CompanyWorkHostCard(
            designationId: designationID,
            designationEpoch: 2,
            agen: 5,
            homeId: homeID,
            companyProjectId: projectID,
            projectName: "Settlement",
            state: .active,
            suspendReason: nil,
            eraseAuthorized: false,
            memberAuthority: .reply,
            lastSyncAt: "2026-12-14T00:59:50Z",
            online: true,
            endpoint: "https://cw-host-a.work-tunnel.atum.test"
        )
        return try CompanyWorkSummaryResponse(
            companyId: companyID,
            workEnabled: true,
            callerRole: .member,
            callerAuthority: .reply,
            projectAccess: .onProject,
            spend: nil,
            host: host
        )
    }

    func mintReadAssertion(companyID: NativeID, designationID: NativeID, signer: any CompanyWorkSigner,
                           nonce: String?, now: Date) async throws -> CompanyWorkValidatedReadAssertion {
        let identity = try await signer.clientIdentity()
        let iat = Int64(floor(now.timeIntervalSince1970))
        let exp = iat + 60
        let data = try CompanyWorkContractTests.makeSyntheticMintResponseJSON(
            iat: iat,
            exp: exp,
            companyID: companyID.rawValue,
            designationID: designationID.rawValue,
            clientID: identity.deviceID.rawValue,
            keyID: identity.identityKeyID
        )
        let response = try CompanyWorkMintResponse.decode(data)
        return try CompanyWorkValidatedReadAssertion(
            response: response,
            expectedCompanyID: companyID,
            expectedDesignationID: designationID,
            now: now
        )
    }

    func issueReplyTicket(context: CompanyWorkActionBindingContext, threadID: String, messageID: NativeID,
                          text: String, actionID: NativeID, signer: any CompanyWorkSigner,
                          now: Date) async throws -> CompanyWorkSignedTicketEnvelope<CompanyWorkReplyAction> {
        throw CompanyWorkClientError.unavailable
    }

    func issueDenyTicket(context: CompanyWorkActionBindingContext, threadID: String, requestID: String,
                         evidenceSha256: String?, cause: CompanyWorkDenyCause?, actionID: NativeID,
                         signer: any CompanyWorkSigner, now: Date) async throws -> CompanyWorkSignedTicketEnvelope<CompanyWorkDenyAction> {
        throw CompanyWorkClientError.unavailable
    }

    func fetchDoorStatus(assertion: CompanyWorkValidatedReadAssertion, now: Date) async throws -> CompanyWorkDoorStatusResponse {
        throw CompanyWorkClientError.unavailable
    }

    func fetchThreads(assertion: CompanyWorkValidatedReadAssertion, group: CompanyWorkThreadGroup,
                      cursor: String?, now: Date) async throws -> CompanyWorkThreadsPage {
        let row = try CompanyWorkThreadRow(
            id: "thr_01",
            title: "Verify batch",
            project: "Settlement",
            branch: "main",
            state: .needsYou,
            steps: 3,
            elapsedMs: 12_000,
            updatedAt: "2026-12-14T01:00:00Z",
            diff: nil,
            pending: nil,
            pendingCount: 0
        )
        let page = try CompanyWorkThreadsFirstPageResponse(
            view: "v1:cf999999-9999-4999-8999-999999999999:3:14:8:600926fb516f93fa3e10ffa799345f442491b0ad2fdf284bc194aa5e93e95d75",
            counts: try CompanyWorkThreadCounts(needsYou: 1, running: 0, recent: 0),
            threads: [row],
            next: nil
        )
        return .first(page)
    }

    func fetchThreadDetail(assertion: CompanyWorkValidatedReadAssertion, threadID: String,
                           olderCursor: String?, now: Date) async throws -> CompanyWorkThreadDetailResponse {
        throw CompanyWorkClientError.unavailable
    }

    func submitReply(assertion: CompanyWorkValidatedReadAssertion,
                     ticketEnvelope: CompanyWorkSignedTicketEnvelope<CompanyWorkReplyAction>,
                     text: String, now: Date) async throws -> CompanyWorkDoorReplyResponse {
        throw CompanyWorkClientError.unavailable
    }

    func submitDeny(assertion: CompanyWorkValidatedReadAssertion,
                    ticketEnvelope: CompanyWorkSignedTicketEnvelope<CompanyWorkDenyAction>,
                    now: Date) async throws -> CompanyWorkDoorDenyResponse {
        throw CompanyWorkClientError.unavailable
    }
}
