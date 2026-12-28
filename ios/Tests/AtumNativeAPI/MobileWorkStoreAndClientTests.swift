import CryptoKit
import Foundation
import Observation
import XCTest
@testable import AtumNativeAPI

// MARK: - Test Doubles (Software P-256 Keys & Scripted Platform / Door APIs)

private final class SoftwareWorkKeyStore: PhoneApprovalKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var identityKey = P256.Signing.PrivateKey()
    private var approvalKey = P256.Signing.PrivateKey()
    var cancelApprovalPrompt = false
    var signedRoles: [PhoneKeyRole] = []
    var onSign: (@Sendable (PhoneKeyRole) -> Void)?

    func create(_ role: PhoneKeyRole) throws {
        lock.withLock {
            switch role {
            case .identity: identityKey = P256.Signing.PrivateKey()
            case .approval: approvalKey = P256.Signing.PrivateKey()
            }
        }
    }

    func publicKey(_ role: PhoneKeyRole) throws -> Data {
        lock.withLock {
            switch role {
            case .identity: return identityKey.publicKey.derRepresentation
            case .approval: return approvalKey.publicKey.derRepresentation
            }
        }
    }

    func sign(_ bytes: Data, role: PhoneKeyRole, reason: String) throws -> Data {
        let hook: (@Sendable (PhoneKeyRole) -> Void)? = lock.withLock { onSign }
        hook?(role)
        return try lock.withLock {
            if role == .approval && cancelApprovalPrompt {
                throw PhoneApprovalFailure.cancelled
            }
            signedRoles.append(role)
            let key = (role == .identity) ? identityKey : approvalKey
            return try key.signature(for: bytes).rawRepresentation
        }
    }

    func remove(_ role: PhoneKeyRole) throws {}
}

private final class StubKeyVault: PhoneApprovalKeyVault, @unchecked Sendable {
    private let lock = NSLock()
    var wipeResults: [Bool]
    var wipeCalls = 0
    private let keyStore = SoftwareWorkKeyStore()

    init(wipeResults: [Bool]) { self.wipeResults = wipeResults }

    func store(for namespace: PhoneKeyNamespace) -> PhoneApprovalKeyStore { keyStore }
    func keysExist(for namespace: PhoneKeyNamespace) -> Bool { true }
    func wipe(owner: String) -> Bool {
        lock.withLock {
            wipeCalls += 1
            return wipeResults.isEmpty ? true : wipeResults.removeFirst()
        }
    }
}

private final class ScriptedWorkPlatform: MobileWorkPlatformAPI, @unchecked Sendable {
    var meResponse: MobileWorkNativeMeResponse?
    var beforeMeResponse: (@MainActor () async -> Void)?
    var hostsCalls = 0
    var hostsResponse: MobileWorkHostsResponse?
    var hostsDelay: Duration = .zero
    var mintEndpoint = "https://mac-a.work-tunnel.atum.test"
    var mintOwner = try! NativeID("22222222-2222-4222-8222-222222222222")
    var mintEnv = try! NativeID("33333333-3333-4333-8333-333333333333")
    var mintMacEpoch: Int64 = 3
    private let mintNowLock = NSLock()
    private var _mintNow: Int64 = 1_797_140_000
    var mintNow: Int64 {
        get { mintNowLock.withLock { _mintNow } }
        set { mintNowLock.withLock { _mintNow = newValue } }
    }
    var mintCalls = 0
    var onMint: (@MainActor (Int) -> Void)?

    @MainActor func fetchWorkCapabilities(
        account: OIDCRestoredAccount?, dispatchGate: @escaping NativeDispatchGate
    ) async throws -> MobileWorkNativeMeResponse {
        guard dispatchGate() else { throw NativeDispatchBlocked() }
        guard let meResponse else { throw MobileWorkClientFailure.transportUnavailable }
        await beforeMeResponse?()
        return meResponse
    }

    @MainActor func registerWorkPhone(
        _ request: MobileWorkPhoneRegisterRequest, dispatchGate: @escaping NativeDispatchGate
    ) async throws -> MobileWorkPhoneRegisterResponse {
        guard dispatchGate() else { throw NativeDispatchBlocked() }
        return MobileWorkPhoneRegisterResponse(
            phoneId: request.body.phoneId, epoch: request.body.epoch, state: .active,
            identityKeyId: String(repeating: "a", count: 43),
            approvalKeyId: String(repeating: "b", count: 43)
        )
    }

    @MainActor func revokeWorkPhone(
        phoneID: NativeID, dispatchGate: @escaping NativeDispatchGate
    ) async throws -> MobileWorkPhoneRevokeResponse {
        guard dispatchGate() else { throw NativeDispatchBlocked() }
        return MobileWorkPhoneRevokeResponse(phoneId: phoneID)
    }

    @MainActor func workPhoneHosts(
        phoneID: NativeID, dispatchGate: @escaping NativeDispatchGate
    ) async throws -> MobileWorkHostsResponse {
        guard dispatchGate() else { throw NativeDispatchBlocked() }
        hostsCalls += 1
        if hostsDelay > .zero { try await Task.sleep(for: hostsDelay) }
        guard let hostsResponse else { throw MobileWorkClientFailure.transportUnavailable }
        return hostsResponse
    }

    @MainActor func mintWorkPhoneAssertion(
        phoneID: NativeID, request: MobileWorkMintRequest, dispatchGate: @escaping NativeDispatchGate
    ) async throws -> MobileWorkMintResponse {
        guard dispatchGate() else { throw NativeDispatchBlocked() }
        mintCalls += 1
        onMint?(mintCalls)
        let header = Data("{\"alg\":\"EdDSA\",\"typ\":\"atum-work-phone+jwt\",\"kid\":\"nC1_C2mLE4kKGK03OxTBx0cNdLUJtkctNLhx-IIa7R0\"}".utf8).phoneBase64URL
        let claimsObj: [String: Any] = [
            "iss": "https://api.atum.test",
            "aud": "atum-work-phone:\(request.deviceServiceId.rawValue)",
            "sub": mintOwner.rawValue,
            "iat": mintNow,
            "exp": mintNow + 60,
            "jti": "66666666-6666-4666-8666-666666666661",
            "space": "personal",
            "purpose": request.purpose.rawValue,
            "mac": ["id": request.deviceServiceId.rawValue, "epoch": mintMacEpoch, "route": 7],
            "env": mintEnv.rawValue,
            "phone": ["id": phoneID.rawValue, "epoch": 1],
            "cnf": ["jkt": "scLgfb2QRcs5x75BckAor8ZFx5T4nq7gpmuY5zF3Btc"],
            "grant_gen": 4,
            "cls_gen": 12,
        ]
        let payload = try JSONSerialization.data(withJSONObject: claimsObj, options: [.sortedKeys]).phoneBase64URL
        let sig = Data(repeating: 0x42, count: 64).phoneBase64URL
        return MobileWorkMintResponse(assertion: "\(header).\(payload).\(sig)",
                                      expiresAt: mintNow + 60, endpoint: mintEndpoint)
    }
}

private final class ScriptedWorkDoor: MobileWorkDoorAPI, @unchecked Sendable {
    var statusResponse = MobileWorkDoorStatusResponse(
        visibility: .verified, projects: 2, granted: MobileWorkDoorGranted(reply: true, decide: true)
    )
    var firstPageQueue: [Result<MobileWorkThreadsFirstPageResponse, Error>] = []
    var nextPageQueue: [Result<MobileWorkThreadsNextPageResponse, Error>] = []
    var detailResult: Result<MobileWorkThreadDetailResponse, Error>?
    var historyResult: Result<MobileWorkThreadHistoryResponse, Error>?
    var eventsQueue: [Result<MobileWorkEventsResponse, Error>] = []
    var replyResult: Result<MobileWorkReplyResponse, Error>?
    var answerResult: Result<MobileWorkAnswerResponse, Error>?
    var challengeResult: Result<MobileWorkChallengeResponse, Error>?
    var decisionResult: Result<MobileWorkDecisionResponse, Error>?

    var recordedDecisions: [MobileWorkDecisionRequest] = []
    var recordedAnswerBodies: [Data] = []
    var recordedReplies: [MobileWorkReplyRequest] = []
    var challengeCalls = 0
    var decisionCalls = 0
    var eventsPollCalls = 0
    var nextPageCalls = 0
    var recordedDecisionAssertions: [String] = []

    var firstPageHandler: (@MainActor (MobileWorkThreadGroup, NativeDispatchGate) async throws -> MobileWorkThreadsFirstPageResponse)?
    var nextPageHandler: (@MainActor (MobileWorkThreadGroup, String, NativeDispatchGate) async throws -> MobileWorkThreadsNextPageResponse)?
    var eventsHandler: (@MainActor (String, Int, NativeDispatchGate) async throws -> MobileWorkEventsResponse)?
    var replyHandler: (@MainActor (MobileWorkReplyRequest, NativeDispatchGate) async throws -> MobileWorkReplyResponse)?
    var answerHandler: (@MainActor (Data, NativeDispatchGate) async throws -> MobileWorkAnswerResponse)?
    var challengeHandler: (@MainActor (String, NativeDispatchGate) async throws -> MobileWorkChallengeResponse)?
    var decisionHandler: (@MainActor (String, MobileWorkDecisionRequest, NativeDispatchGate) async throws -> MobileWorkDecisionResponse)?

    @MainActor func status(
        endpoint: String, assertion: String, dispatchGate: NativeDispatchGate
    ) async throws -> MobileWorkDoorStatusResponse {
        guard dispatchGate() else { throw NativeDispatchBlocked() }
        return statusResponse
    }

    @MainActor func threadsFirstPage(
        endpoint: String, assertion: String, group: MobileWorkThreadGroup, dispatchGate: NativeDispatchGate
    ) async throws -> MobileWorkThreadsFirstPageResponse {
        guard dispatchGate() else { throw NativeDispatchBlocked() }
        if let firstPageHandler { return try await firstPageHandler(group, dispatchGate) }
        return try firstPageQueue.removeFirst().get()
    }

    @MainActor func threadsNextPage(
        endpoint: String, assertion: String, group: MobileWorkThreadGroup, cursor: String,
        dispatchGate: NativeDispatchGate
    ) async throws -> MobileWorkThreadsNextPageResponse {
        guard dispatchGate() else { throw NativeDispatchBlocked() }
        nextPageCalls += 1
        if let nextPageHandler { return try await nextPageHandler(group, cursor, dispatchGate) }
        return try nextPageQueue.removeFirst().get()
    }

    @MainActor func threadDetail(
        endpoint: String, assertion: String, threadID: String, dispatchGate: NativeDispatchGate
    ) async throws -> MobileWorkThreadDetailResponse {
        guard dispatchGate() else { throw NativeDispatchBlocked() }
        return try detailResult!.get()
    }

    @MainActor func threadHistory(
        endpoint: String, assertion: String, threadID: String, cursor: String, dispatchGate: NativeDispatchGate
    ) async throws -> MobileWorkThreadHistoryResponse {
        guard dispatchGate() else { throw NativeDispatchBlocked() }
        return try historyResult!.get()
    }

    @MainActor func threadEvents(
        endpoint: String, assertion: String, threadID: String, after: String, waitSeconds: Int,
        dispatchGate: NativeDispatchGate
    ) async throws -> MobileWorkEventsResponse {
        guard dispatchGate() else { throw NativeDispatchBlocked() }
        eventsPollCalls += 1
        if let eventsHandler { return try await eventsHandler(after, waitSeconds, dispatchGate) }
        return try eventsQueue.removeFirst().get()
    }

    var preDispatchCancelReply = false

    @MainActor func sendReply(
        endpoint: String, assertion: String, threadID: String, request: MobileWorkReplyRequest,
        dispatchGate: NativeDispatchGate
    ) async throws -> MobileWorkReplyResponse {
        if preDispatchCancelReply { throw MobileWorkClientFailure.cancelled }
        guard dispatchGate() else { throw NativeDispatchBlocked() }
        recordedReplies.append(request)
        if let replyHandler { return try await replyHandler(request, dispatchGate) }
        return try replyResult!.get()
    }

    @MainActor func submitAnswer(
        endpoint: String, assertion: String, threadID: String, requestID: String, wireBody: Data,
        dispatchGate: NativeDispatchGate
    ) async throws -> MobileWorkAnswerResponse {
        guard dispatchGate() else { throw NativeDispatchBlocked() }
        recordedAnswerBodies.append(wireBody)
        if let answerHandler { return try await answerHandler(wireBody, dispatchGate) }
        return try answerResult!.get()
    }

    @MainActor func requestChallenge(
        endpoint: String, assertion: String, threadID: String, requestID: String, dispatchGate: NativeDispatchGate
    ) async throws -> MobileWorkChallengeResponse {
        guard dispatchGate() else { throw NativeDispatchBlocked() }
        challengeCalls += 1
        if let challengeHandler { return try await challengeHandler(requestID, dispatchGate) }
        return try challengeResult!.get()
    }

    @MainActor func submitDecision(
        endpoint: String, assertion: String, threadID: String, requestID: String,
        request: MobileWorkDecisionRequest, dispatchGate: NativeDispatchGate
    ) async throws -> MobileWorkDecisionResponse {
        guard dispatchGate() else { throw NativeDispatchBlocked() }
        decisionCalls += 1
        recordedDecisionAssertions.append(assertion)
        recordedDecisions.append(request)
        if let decisionHandler { return try await decisionHandler(assertion, request, dispatchGate) }
        return try decisionResult!.get()
    }
}

private final class MobileWorkURLProtocolStub: URLProtocol, @unchecked Sendable {
    private struct StubState: @unchecked Sendable {
        var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?
        var captured: [URLRequest] = []
    }
    private static let state = LockBox(StubState())

    static func install(_ handler: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)) {
        state.modify {
            $0.captured = []
            $0.handler = handler
        }
    }

    static var capturedRequests: [URLRequest] {
        state.get().captured
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?
        Self.state.modify {
            $0.captured.append(request)
            handler = $0.handler
        }
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        do {
            let (response, data) = try handler(request)
            if (300..<400).contains(response.statusCode),
               let location = response.value(forHTTPHeaderField: "Location"),
               let nextURL = URL(string: location) {
                client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: nextURL), redirectResponse: response)
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

// MARK: - Store & Client Tests

@available(macOS 14.0, *)
@MainActor
final class MobileWorkStoreAndClientTests: XCTestCase {
    private let hostID = try! NativeID("11111111-1111-4111-8111-111111111111")
    private let ownerID = try! NativeID("22222222-2222-4222-8222-222222222222")
    private let phoneID = try! NativeID("44444444-4444-4444-8444-444444444444")
    private let macKeyB64u = P256.Signing.PrivateKey().publicKey.derRepresentation.phoneBase64URL
    private let sampleCursor = "eyJjb250cmFjdCI6ImF0dW0ud29yay1waG9uZS8xIn0.iPIDwKXjSyVWtDcWAt3gAKhwCxB5TrVZpkhFl2qWSVE"

    // MARK: - Transport: Fixed Origin, Headers, No Redirect, Dispatch Gate

    func testNativeDomainClientMeCapabilitiesAndWorkPhoneDispatchGateAnd401RetryBlock() async throws {
        let authAttempts = LockBox(0)
        let gateOpen = LockBox(true)

        MobileWorkURLProtocolStub.install { req in
            let url = req.url!
            if url.path == "/api/matrix/v1/me" {
                XCTAssertEqual(req.value(forHTTPHeaderField: "x-atum-capabilities"), "1")
                let body = Data("""
                {"issuer":"https://auth.atum.test/","subject":"sub1","principal":"22222222-2222-4222-8222-222222222222","betaFeatures":true,"capabilities":{"revision":"rev-1","account":{"work_relay":{"contract":"atum.work-phone/1","entitled":true}},"companies":{}}}
                """.utf8)
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                        headerFields: ["Content-Type": "application/json"])!, body)
            }
            if url.path == "/api/matrix/v1/work/phone/44444444-4444-4444-8444-444444444444/hosts" {
                XCTAssertEqual(req.value(forHTTPHeaderField: "x-atum-work-phone-contract"), "1")
                // First request returns 401; close gate before retry!
                gateOpen.set(false)
                let body = Data("{\"error\":\"unauthenticated\"}".utf8)
                return (HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil,
                                        headerFields: ["Content-Type": "application/json"])!, body)
            }
            XCTFail("Unexpected URL \(url)")
            throw URLError(.badURL)
        }

        let client = NativeDomainClient(
            testAuthorization: { forceRefresh in
                authAttempts.modify { $0 += 1 }
                return forceRefresh ? "token-refreshed" : "token-1"
            },
            protocolClasses: [MobileWorkURLProtocolStub.self]
        )

        // 1. `/me` with `x-atum-capabilities: 1`
        let me = try await client.fetchWorkCapabilities(account: nil, dispatchGate: { true })
        XCTAssertEqual(me.capabilities?.account.workRelay?.entitled, true)

        // 2. Dispatch gate blocks initial send before leaving device
        do {
            _ = try await client.workPhoneHosts(phoneID: phoneID, dispatchGate: { false })
            XCTFail("Expected NativeDispatchBlocked")
        } catch is NativeDispatchBlocked {
            // expected
        }

        // 3. Dispatch gate closes after 401 -> blocks 401 retry before leaving device!
        gateOpen.set(true)
        let beforeCount = MobileWorkURLProtocolStub.capturedRequests.count
        do {
            _ = try await client.workPhoneHosts(phoneID: phoneID, dispatchGate: { gateOpen.get() })
            XCTFail("Expected NativeDispatchBlocked on 401 retry")
        } catch is NativeDispatchBlocked {
            // Only the initial attempt hit the wire; retry was blocked before leaving device!
            XCTAssertEqual(MobileWorkURLProtocolStub.capturedRequests.count, beforeCount + 1)
        }
    }

    func testDoorClientEnforcesAllowlistNoRedirectHeadersAndDispatchGate() async throws {
        let doorClient = MobileWorkDoorClient(protocolClasses: [MobileWorkURLProtocolStub.self])

        // Reject untrusted or non-HTTPS endpoints
        XCTAssertFalse(doorClient.isAllowedEndpoint("http://mac-a.work-tunnel.atum.test"))
        XCTAssertFalse(doorClient.isAllowedEndpoint("https://evil.example.com"))
        XCTAssertTrue(doorClient.isAllowedEndpoint("https://mac-a.work-tunnel.atum.test"))

        do {
            _ = try await doorClient.status(endpoint: "https://evil.example.com", assertion: "a.b.c")
            XCTFail("Expected invalidEndpoint")
        } catch let failure as MobileWorkClientFailure {
            XCTAssertEqual(failure, .invalidEndpoint)
        }

        // Dispatch gate blocks before hitting network
        MobileWorkURLProtocolStub.install { _ in
            XCTFail("Network must not be called when dispatchGate is false")
            throw URLError(.cancelled)
        }
        do {
            _ = try await doorClient.status(endpoint: "https://mac-a.work-tunnel.atum.test",
                                            assertion: "a.b.c", dispatchGate: { false })
            XCTFail("Expected NativeDispatchBlocked")
        } catch is NativeDispatchBlocked {}

        // Redirects are refused
        MobileWorkURLProtocolStub.install { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 302, httpVersion: nil,
                                       headerFields: ["Location": "https://other.work-tunnel.atum.test/atum/phone/v1/status"])!
            return (resp, Data())
        }
        do {
            _ = try await doorClient.status(endpoint: "https://mac-a.work-tunnel.atum.test", assertion: "a.b.c")
            XCTFail("Expected redirectRefused")
        } catch let failure as MobileWorkClientFailure {
            XCTAssertEqual(failure, .redirectRefused)
        }

        // Valid request carries exact AtumWorkPhone auth & contract header
        MobileWorkURLProtocolStub.install { req in
            XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "AtumWorkPhone header.payload.sig")
            XCTAssertEqual(req.value(forHTTPHeaderField: "x-atum-work-phone-contract"), "1")
            let body = Data("{\"door\":\"atum.work-phone/1\",\"visibility\":\"verified\",\"projects\":1,\"granted\":{\"reply\":true,\"decide\":true}}".utf8)
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil,
                                    headerFields: ["Content-Type": "application/json"])!, body)
        }
        let status = try await doorClient.status(
            endpoint: "https://mac-a.work-tunnel.atum.test", assertion: "header.payload.sig"
        )
        XCTAssertEqual(status.visibility, .verified)
        XCTAssertEqual(status.projects, 1)
    }

    // MARK: - Store: Account Generation Fencing & Zero Cross-Account Leakage

    private func workMe(beta: Bool = true, entitled: Bool = true, principal: NativeID? = nil) -> MobileWorkNativeMeResponse {
        MobileWorkNativeMeResponse(issuer: "https://auth.atum.test/", subject: "sub1",
                                   principal: principal ?? ownerID, betaFeatures: beta,
                                   capabilities: .init(revision: "r1", account: .init(workRelay: .init(entitled: entitled))))
    }

    func testOnlyExplicitBoundDenialsTriggerGraftCleanup() async {
        let store = MobileWorkStore()
        let platform = ScriptedWorkPlatform()
        store.bindForDiscovery(accountID: "acct-A", ownerPrincipal: ownerID, platform: platform)
        let unknown = MobileWorkNativeMeResponse(issuer: "https://auth.atum.test/", subject: "sub1",
                                                 principal: ownerID, betaFeatures: true, capabilities: nil)
        var denials = 0
        for response in [nil, unknown, workMe(entitled: false, principal: hostID), workMe()] {
            platform.meResponse = response
            await store.refreshCapabilities { denials += 1 }
        }
        XCTAssertEqual(denials, 0)
        for response in [workMe(beta: false), workMe(entitled: false)] {
            platform.meResponse = response
            await store.refreshCapabilities { denials += 1 }
            XCTAssertNil(store.capabilities)
        }
        XCTAssertEqual(denials, 2)
        platform.beforeMeResponse = { store.reset() }
        await store.refreshCapabilities { denials += 1 }
        XCTAssertEqual(denials, 2, "an outgoing account cannot deny the next one")
    }

    func testUnenrolledPhoneDiscoversWorkWithoutHostOrDoorAccess() async {
        let store = MobileWorkStore()
        let platform = ScriptedWorkPlatform()
        store.bindForDiscovery(accountID: "acct-A", ownerPrincipal: ownerID, platform: platform)
        for response in [nil, workMe(beta: false), workMe(entitled: false), workMe(principal: hostID)] {
            platform.meResponse = response
            await store.refreshCapabilities()
            XCTAssertNil(store.capabilities)
            store.activateEnrolledPhone(phoneID: phoneID, phoneEpoch: 1,
                                        door: ScriptedWorkDoor(), keys: SoftwareWorkKeyStore())
            XCTAssertNil(store.phoneID)
        }
        let observed = LockBox(false)
        withObservationTracking {
            _ = store.capabilities?.account.workRelay
        } onChange: {
            observed.set(true)
        }
        platform.meResponse = workMe()
        await store.refreshCapabilities()
        XCTAssertTrue(observed.get())
        XCTAssertEqual(store.capabilities?.account.workRelay?.entitled, true)
        XCTAssertNil(store.phoneID)
        await store.refreshHosts()
        await store.refreshThreadsFirstPage(hostID: hostID, group: .needsYou)
        XCTAssertEqual(platform.hostsCalls, 0)
        XCTAssertEqual(platform.mintCalls, 0)
        store.activateEnrolledPhone(phoneID: phoneID, phoneEpoch: 1,
                                    door: ScriptedWorkDoor(), keys: SoftwareWorkKeyStore())
        XCTAssertEqual(store.phoneID, phoneID)
        XCTAssertNotNil(store.capabilities)
    }

    func testOfflineAndAccountChangeFenceLateWorkEntitlement() async {
        let store = MobileWorkStore()
        let platform = ScriptedWorkPlatform()
        platform.meResponse = workMe()
        platform.hostsResponse = MobileWorkHostsResponse(revision: 1, hosts: [makeHost(liveness: .online)])
        store.rebind(accountID: "acct-A", ownerPrincipal: ownerID, phoneID: phoneID,
                     platform: platform, door: ScriptedWorkDoor(), keys: SoftwareWorkKeyStore())
        await store.refreshCapabilities()
        await store.refreshHosts()
        store.selectHost(hostID)
        XCTAssertNotNil(store.capabilities)
        XCTAssertEqual(store.hosts.count, 1)

        var pending: CheckedContinuation<Void, Never>?
        platform.beforeMeResponse = { await withCheckedContinuation { pending = $0 } }
        let probe = Task { await store.refreshCapabilities() }
        await waitUntil { pending != nil }
        XCTAssertNotNil(pending)
        store.handleConnectivityChanged(isOffline: true)
        XCTAssertNil(store.capabilities)
        XCTAssertTrue(store.hosts.isEmpty)
        XCTAssertNil(store.selectedHostID)
        store.handleConnectivityChanged(isOffline: false)
        pending?.resume()
        await probe.value
        XCTAssertNil(store.capabilities)

        platform.beforeMeResponse = { store.reset() }
        await store.refreshCapabilities()
        XCTAssertNil(store.accountID)
        XCTAssertNil(store.capabilities)
    }

    func testAccountSwitchFencesInFlightReadsAndClearsAllState() async throws {
        let platformA = ScriptedWorkPlatform()
        platformA.hostsDelay = .milliseconds(80)
        platformA.hostsResponse = MobileWorkHostsResponse(revision: 1, hosts: [makeHost(liveness: .online)])
        let platformB = ScriptedWorkPlatform()
        platformB.hostsResponse = MobileWorkHostsResponse(revision: 9, hosts: [])
        let door = ScriptedWorkDoor()
        let keys = SoftwareWorkKeyStore()

        let store = MobileWorkStore()
        store.rebind(accountID: "acct-A", ownerPrincipal: ownerID, phoneID: phoneID,
                     platform: platformA, door: door, keys: keys)

        // Start slow hosts fetch on Account A
        let taskA = Task { await store.refreshHosts() }
        try await Task.sleep(for: .milliseconds(15))

        // Switch to Account B while A's read is still in flight
        store.rebind(accountID: "acct-B", ownerPrincipal: ownerID, phoneID: phoneID,
                     platform: platformB, door: door, keys: keys)
        await taskA.value

        // Account A's slow response MUST NOT leak into Account B!
        XCTAssertEqual(store.accountID, "acct-B")
        XCTAssertTrue(store.hosts.isEmpty)
        XCTAssertEqual(store.hostsRevision, 0)
    }

    // MARK: - Store: D-3 Offline / Sleeping / Background Wipe / 90s Per-View Max Age

    func testD3OfflineSleepingBackgroundAndPerView90SecondExpiry() async throws {
        let clock = LockBox<TimeInterval>(1_000)
        let platform = ScriptedWorkPlatform()
        let door = ScriptedWorkDoor()
        let keys = SoftwareWorkKeyStore()

        let onlineHost = makeHost(liveness: .online)
        let sleepingHost = makeHost(id: try NativeID("11111111-1111-4111-8111-111111111112"),
                                    liveness: .sleeping, lastSeenAt: "2026-12-13T07:20:00Z")
        let offlineHost = makeHost(id: try NativeID("11111111-1111-4111-8111-111111111113"),
                                   liveness: .offline, lastSeenAt: "2026-12-13T06:00:00Z")
        platform.hostsResponse = MobileWorkHostsResponse(revision: 3, hosts: [onlineHost, sleepingHost, offlineHost])

        let store = MobileWorkStore(monotonicNow: { clock.get() }, wallNow: { Date(timeIntervalSince1970: 1_797_140_000) })
        store.rebind(accountID: "acct-1", ownerPrincipal: ownerID, phoneID: phoneID,
                     platform: platform, door: door, keys: keys)
        await store.refreshHosts()

        // Explicit D-3 Mac row states
        XCTAssertEqual(store.hostRowState(for: onlineHost), .ready)
        XCTAssertEqual(store.hostRowState(for: sleepingHost), .sleeping(lastSeenAt: "2026-12-13T07:20:00Z"))
        XCTAssertEqual(store.hostRowState(for: offlineHost), .offline(lastSeenAt: "2026-12-13T06:00:00Z"))

        // Offline / sleeping hosts never fabricate thread rows
        await store.refreshThreadsFirstPage(hostID: sleepingHost.deviceServiceId, group: .needsYou)
        XCTAssertEqual(store.groupLists[.needsYou]?.state, .asleep)
        XCTAssertTrue(store.groupLists[.needsYou]?.rows.isEmpty == true)

        await store.refreshThreadsFirstPage(hostID: offlineHost.deviceServiceId, group: .needsYou)
        XCTAssertEqual(store.groupLists[.needsYou]?.state, .offline)
        XCTAssertTrue(store.groupLists[.needsYou]?.rows.isEmpty == true)

        // Load `needsYou` at t=1000 and `running` at t=1050
        let row1 = makeRow(id: "thr_1", state: .needsYou)
        let row2 = makeRow(id: "thr_2", state: .running)
        door.firstPageQueue = [
            .success(MobileWorkThreadsFirstPageResponse(
                view: "v1:view-a", counts: MobileWorkThreadCounts(needsYou: 1, running: 1, recent: 0),
                threads: [row1], next: sampleCursor
            )),
            .success(MobileWorkThreadsFirstPageResponse(
                view: "v1:view-b", counts: MobileWorkThreadCounts(needsYou: 1, running: 1, recent: 0),
                threads: [row2], next: nil
            )),
        ]
        await store.refreshThreadsFirstPage(hostID: onlineHost.deviceServiceId, group: .needsYou)
        XCTAssertEqual(store.groupLists[.needsYou]?.rows.count, 1)

        clock.set(1_050)
        await store.refreshThreadsFirstPage(hostID: onlineHost.deviceServiceId, group: .running)
        XCTAssertEqual(store.groupLists[.running]?.rows.count, 1)

        // At t=1091 (>90s after needsYou verified at 1000, but only 41s after running verified at 1050):
        // Refreshing `running` MUST NOT renew `needsYou`!
        clock.set(1_091)
        store.expireStaleViews()
        XCTAssertEqual(store.groupLists[.needsYou]?.state, .refreshing)
        XCTAssertTrue(store.groupLists[.needsYou]?.rows.isEmpty == true)
        XCTAssertEqual(store.groupLists[.running]?.state, .live)
        XCTAssertEqual(store.groupLists[.running]?.rows.count, 1)

        // Background entry immediately wipes all thread content while keeping host list metadata!
        store.handleEnterBackground()
        XCTAssertTrue(store.groupLists[.running]?.rows.isEmpty == true)
        XCTAssertEqual(store.hosts.count, 3)
    }

    // MARK: - Store: List Refresh Retires Later Pages & Monotonic Event Polling

    func testListRefreshRetiresLaterPagesAndEventsEnforceMonotonicSeqAndWithdrawal() async throws {
        let platform = ScriptedWorkPlatform()
        let door = ScriptedWorkDoor()
        let keys = SoftwareWorkKeyStore()
        platform.hostsResponse = MobileWorkHostsResponse(revision: 1, hosts: [makeHost(liveness: .online)])

        let store = MobileWorkStore(wallNow: { Date(timeIntervalSince1970: 1_797_140_000) })
        store.rebind(accountID: "acct-1", ownerPrincipal: ownerID, phoneID: phoneID,
                     platform: platform, door: door, keys: keys)
        await store.refreshHosts()

        let row1 = makeRow(id: "thr_1", state: .needsYou)
        let row2 = makeRow(id: "thr_2", state: .running)
        let row1Resolved = makeRow(id: "thr_1", state: .running)

        door.firstPageQueue = [
            .success(MobileWorkThreadsFirstPageResponse(
                view: "v1:list-1", counts: MobileWorkThreadCounts(needsYou: 1, running: 1, recent: 0),
                threads: [row1], next: sampleCursor
            )),
            .success(MobileWorkThreadsFirstPageResponse(
                view: "v1:list-1", counts: MobileWorkThreadCounts(needsYou: 0, running: 2, recent: 0),
                threads: [row1Resolved], next: nil
            )),
        ]
        door.nextPageQueue = [
            .success(MobileWorkThreadsNextPageResponse(view: "v1:list-1", threads: [row2], next: nil))
        ]

        await store.refreshThreadsFirstPage(hostID: hostID, group: .needsYou)
        await store.loadThreadsNextPage(hostID: hostID, group: .needsYou)
        XCTAssertEqual(store.groupLists[.needsYou]?.rows.map(\.id), ["thr_1", "thr_2"])
        XCTAssertEqual(store.counts.needsYou, 1)

        // Astra R2 P1-2: next first-page refresh updates counts AND retires later pages!
        await store.refreshThreadsFirstPage(hostID: hostID, group: .needsYou)
        XCTAssertEqual(store.counts.needsYou, 0)
        XCTAssertEqual(store.groupLists[.needsYou]?.rows.map(\.id), ["thr_1"])
        XCTAssertNil(store.groupLists[.needsYou]?.nextCursor)

        // Thread detail + monotonic event ordering + withdrawal wipe
        let msg1 = MobileWorkItem.message(MobileWorkMessageItem(id: "m1", at: "2026-12-13T08:00:00Z", role: .owner, text: "First"))
        let msg2 = MobileWorkItem.message(MobileWorkMessageItem(id: "m2", at: "2026-12-13T08:00:05Z", role: .assistant, text: "Newer"))
        let msgStale = MobileWorkItem.message(MobileWorkMessageItem(id: "m2", at: "2026-12-13T08:00:01Z", role: .assistant, text: "Stale overwrite"))
        door.detailResult = .success(MobileWorkThreadDetailResponse(
            view: "v1:detail-1", thread: row1, items: [msg1], history: nil, events: sampleCursor, partial: false
        ))
        door.eventsQueue = [
            .success(.events(view: "v1:detail-1", events: [.item(seq: 10, item: msg2)], cursor: sampleCursor)),
            // Out-of-order / older seq 9 MUST be ignored!
            .success(.events(view: "v1:detail-1", events: [.item(seq: 9, item: msgStale)], cursor: sampleCursor)),
            .success(.withdrawn),
        ]

        await store.openThread(hostID: hostID, threadID: "thr_1")
        XCTAssertEqual(store.detail.items.count, 1)

        let poll1 = await store.pollEventsOnce(waitSeconds: 0)
        XCTAssertTrue(poll1)
        XCTAssertEqual(store.detail.lastAppliedSeq, 10)
        if case let .message(m) = store.detail.items.last { XCTAssertEqual(m.text, "Newer") }
        else { XCTFail("Expected message") }

        let poll2 = await store.pollEventsOnce(waitSeconds: 0)
        XCTAssertTrue(poll2)
        XCTAssertEqual(store.detail.lastAppliedSeq, 10)
        if case let .message(m) = store.detail.items.last {
            XCTAssertEqual(m.text, "Newer", "Older seq must never overwrite newer item")
        }

        // Withdrawn clears all rendered items immediately
        let poll3 = await store.pollEventsOnce(waitSeconds: 0)
        XCTAssertFalse(poll3)
        XCTAssertEqual(store.detail.state, .withdrawn)
        XCTAssertTrue(store.detail.items.isEmpty)
        XCTAssertNil(store.detail.thread)
    }

    // MARK: - Store: Approval Signing, Cancelled Prompt Fallback, Astra R3 Unknown & Rejected

    func testApprovalPromptCancelledSendsDenyWithIdentityKeyAndAstraR3UnknownNeverRetries() async throws {
        let platform = ScriptedWorkPlatform()
        let door = ScriptedWorkDoor()
        let keys = SoftwareWorkKeyStore()

        let store = MobileWorkStore(wallNow: { Date(timeIntervalSince1970: 1_797_140_030) })
        store.rebind(accountID: "acct-1", ownerPrincipal: ownerID, phoneID: phoneID,
                     platform: platform, door: door, keys: keys)

        let evidence = try XCTUnwrap(MobileWorkApprovalEvidence.canonicalize(
            .codexModern(request: "req_1", kind: "command", command: "git status", cwd: "/tmp/proj",
                         reason: "Check tree", hasNetworkApprovalContext: false)
        ))
        let approvalItem = MobileWorkRequestItem(
            id: "req_1", at: "2026-12-13T08:00:00Z", kind: .approval, status: .pending,
            decision: nil, resolver: nil, delivery: nil,
            evidence: MobileWorkEvidenceWire(canonicalB64: evidence.canonicalBytes.phoneBase64URL, sha256: evidence.sha256),
            questions: nil,
            remote: MobileWorkRemoteActions(allow: true, deny: true, answer: false, reason: nil)
        )

        // Case 1: User cancels Face ID / passcode prompt on allow_once -> auto-sends deny(prompt_cancelled) with identity key!
        keys.cancelApprovalPrompt = true
        door.challengeResult = .success(MobileWorkChallengeResponse(
            challenge: String(repeating: "c", count: 43), evidenceSha256: evidence.sha256, expiresAt: 1_797_140_150
        ))
        door.decisionResult = .success(.recorded(decision: .deny, at: "2026-12-13T08:00:31Z", delivery: .pending))

        await store.decideApproval(hostID: hostID, threadID: "thr_1", requestItem: approvalItem,
                                   decision: .allowOnce, userPresenceReason: "Confirm")
        XCTAssertEqual(door.recordedDecisions.count, 1)
        XCTAssertEqual(door.recordedDecisions[0].envelope.decision, .deny)
        XCTAssertEqual(door.recordedDecisions[0].envelope.cause, .promptCancelled)
        XCTAssertEqual(store.approvalOutcomes["req_1"],
                       .recordedPending(decision: .deny, at: "2026-12-13T08:00:31Z", promptCancelled: true))
        // Verify P-256 signature on wire decision matches identity key!
        let decBytes = try MobileWorkCrypto.signedBytes(domain: .decision, payload: door.recordedDecisions[0].envelope)
        XCTAssertTrue(try MobileWorkCrypto.verifyP256(
            signatureB64u: door.recordedDecisions[0].sig, over: decBytes,
            spkiB64u: try keys.publicKey(.identity).phoneBase64URL
        ))

        // Case 2: Astra R3 accepted-but-pruned unknown outcome MUST NOT auto-retry!
        keys.cancelApprovalPrompt = false
        let approvalItem2 = MobileWorkRequestItem(
            id: "req_2", at: "2026-12-13T08:00:00Z", kind: .approval, status: .pending,
            decision: nil, resolver: nil, delivery: nil,
            evidence: MobileWorkEvidenceWire(canonicalB64: evidence.canonicalBytes.phoneBase64URL, sha256: evidence.sha256),
            questions: nil,
            remote: MobileWorkRemoteActions(allow: true, deny: true, answer: false, reason: nil)
        )
        door.decisionResult = .success(.unknownCommitted(MobileWorkPrunedUnknownOutcome()))
        await store.decideApproval(hostID: hostID, threadID: "thr_1", requestItem: approvalItem2,
                                   decision: .allowOnce, userPresenceReason: "Confirm")
        XCTAssertEqual(store.approvalOutcomes["req_2"], .actionOutcomeUnknown)
        XCTAssertEqual(store.approvalOutcomes["req_2"]?.allowsRetry, false)
        let callsAfterUnknown = door.decisionCalls
        // Attempting to invoke decideApproval again MUST be a no-op (never auto-retry unknown outcome!).
        await store.decideApproval(hostID: hostID, threadID: "thr_1", requestItem: approvalItem2,
                                   decision: .allowOnce, userPresenceReason: "Confirm")
        XCTAssertEqual(door.decisionCalls, callsAfterUnknown)

        // Case 3: Astra R3 rejected receipt (409 already_resolved elsewhere) MUST NOT credit this_phone!
        let approvalItem3 = MobileWorkRequestItem(
            id: "req_3", at: "2026-12-13T08:00:00Z", kind: .approval, status: .pending,
            decision: nil, resolver: nil, delivery: nil,
            evidence: MobileWorkEvidenceWire(canonicalB64: evidence.canonicalBytes.phoneBase64URL, sha256: evidence.sha256),
            questions: nil,
            remote: MobileWorkRemoteActions(allow: true, deny: true, answer: false, reason: nil)
        )
        door.decisionResult = .failure(MobileWorkClientFailure.door(.alreadyResolved(decision: .deny, resolver: .elsewhere)))
        await store.decideApproval(hostID: hostID, threadID: "thr_1", requestItem: approvalItem3,
                                   decision: .allowOnce, userPresenceReason: "Confirm")
        XCTAssertEqual(store.approvalOutcomes["req_3"], .resolvedElsewhere(decision: .deny))
    }

    // MARK: - Store: Answer Exact-Byte Signing, Reply Preserving Failed Text & Key Wipe Verification

    func testAnswerExactByteSigningReplyPreservationAndAccountDeletionKeyWipe() async throws {
        let platform = ScriptedWorkPlatform()
        let door = ScriptedWorkDoor()
        let keys = SoftwareWorkKeyStore()

        let store = MobileWorkStore(wallNow: { Date(timeIntervalSince1970: 1_797_140_020) })
        store.rebind(accountID: "acct-1", ownerPrincipal: ownerID, phoneID: phoneID,
                     platform: platform, door: door, keys: keys)

        let questionItem = MobileWorkRequestItem(
            id: "req_q_1", at: "2026-12-13T08:00:00Z", kind: .question, status: .pending,
            decision: nil, resolver: nil, delivery: nil, evidence: nil,
            questions: [
                MobileWorkQuestion(
                    id: "q1", header: "Target", prompt: "Pick targets",
                    multiSelect: true, required: true, allowCustom: false,
                    options: [
                        MobileWorkQuestionOption(index: 0, label: "Alpha", description: ""),
                        MobileWorkQuestionOption(index: 1, label: "Beta", description: ""),
                    ]
                )
            ],
            remote: MobileWorkRemoteActions(allow: false, deny: false, answer: true, reason: nil)
        )
        door.answerResult = .success(.recorded(at: "2026-12-13T08:00:21Z", delivery: .pending))

        await store.submitAnswer(hostID: hostID, threadID: "thr_1", requestItem: questionItem,
                                 answers: ["q1": .selected([1, 0])])
        XCTAssertEqual(store.questionOutcomes["req_q_1"], .recordedPending(at: "2026-12-13T08:00:21Z"))
        XCTAssertEqual(door.recordedAnswerBodies.count, 1)
        let parsedAnswer = try MobileWorkAnswerRequest.decode(door.recordedAnswerBodies[0])
        XCTAssertEqual(parsedAnswer.answers["q1"], .selected([1, 0]))
        let ansBytes = try MobileWorkCrypto.signedBytes(domain: .answer, payload: parsedAnswer.envelope)
        XCTAssertTrue(try MobileWorkCrypto.verifyP256(
            signatureB64u: parsedAnswer.sig, over: ansBytes,
            spkiB64u: try keys.publicKey(.identity).phoneBase64URL
        ))

        // Reply: failed reply preserves user text in composer; queued reply distinguishes queued vs started.
        door.replyResult = .failure(MobileWorkClientFailure.transportUnavailable)
        await store.sendReply(hostID: hostID, threadID: "thr_1", text: "Keep this draft text")
        XCTAssertEqual(store.replyOutcome, .failed(.transportUnavailable, preservedText: "Keep this draft text"))

        let msgID = try NativeID("55555555-5555-4555-8555-555555555555")
        door.replyResult = .success(.recorded(state: .queued, messageId: msgID, at: "2026-12-13T08:00:25Z"))
        await store.sendReply(hostID: hostID, threadID: "thr_1", text: "Keep this draft text", messageID: msgID)
        XCTAssertEqual(store.replyOutcome, .queued(messageID: msgID, at: "2026-12-13T08:00:25Z"))

        // Plan §8.2: account deletion checks `vault.wipe(owner:)` Boolean result, retries once,
        // and sets `keyWipePending = true` if wipe still fails!
        let failingVault = StubKeyVault(wipeResults: [false, false])
        XCTAssertFalse(store.wipeForAccountDeletion(owner: ownerID.rawValue, vault: failingVault))
        XCTAssertEqual(failingVault.wipeCalls, 2)
        XCTAssertTrue(store.keyWipePending)

        let recoveringVault = StubKeyVault(wipeResults: [false, true])
        XCTAssertTrue(store.wipeForAccountDeletion(owner: ownerID.rawValue, vault: recoveringVault))
        XCTAssertEqual(recoveringVault.wipeCalls, 2)
        XCTAssertFalse(store.keyWipePending)
    }

    // MARK: - Sol R1 P1 #1: D-3 Full Content & Outcomes Wipe + In-Flight Fencing

    func testD3InvalidationWipesAllOutcomesAndFencesLateInFlightMutations() async throws {
        let platform = ScriptedWorkPlatform()
        let door = ScriptedWorkDoor()
        let keys = SoftwareWorkKeyStore()
        platform.hostsResponse = MobileWorkHostsResponse(revision: 1, hosts: [makeHost(liveness: .online)])

        let store = MobileWorkStore(wallNow: { Date(timeIntervalSince1970: 1_797_140_020) })
        store.rebind(accountID: "acct-1", ownerPrincipal: ownerID, phoneID: phoneID,
                     platform: platform, door: door, keys: keys)
        await store.refreshHosts()

        let row1 = makeRow(id: "thr_1", state: .needsYou)
        let row2 = makeRow(id: "thr_2", state: .running)
        door.firstPageQueue = [
            .success(MobileWorkThreadsFirstPageResponse(
                view: "v1:list-a", counts: MobileWorkThreadCounts(needsYou: 2, running: 3, recent: 1),
                threads: [row1], next: sampleCursor
            )),
            .success(MobileWorkThreadsFirstPageResponse(
                view: "v1:list-b", counts: MobileWorkThreadCounts(needsYou: 2, running: 3, recent: 1),
                threads: [row2], next: nil
            )),
        ]
        door.detailResult = .success(MobileWorkThreadDetailResponse(
            view: "v1:detail-1", thread: row1, items: [], history: nil, events: sampleCursor, partial: false
        ))
        await store.refreshThreadsFirstPage(hostID: hostID, group: .needsYou)
        await store.refreshThreadsFirstPage(hostID: hostID, group: .running)
        await store.openThread(hostID: hostID, threadID: "thr_1")

        // Populate failed reply text, approval outcome, and question outcome.
        door.replyResult = .failure(MobileWorkClientFailure.transportUnavailable)
        await store.sendReply(hostID: hostID, threadID: "thr_1", text: "Private draft text")
        XCTAssertEqual(store.replyOutcome, .failed(.transportUnavailable, preservedText: "Private draft text"))

        let approvalItem = makeApprovalItem(id: "req_app_1")
        door.challengeResult = .success(MobileWorkChallengeResponse(
            challenge: String(repeating: "c", count: 43),
            evidenceSha256: approvalItem.evidence!.sha256,
            expiresAt: 1_797_140_140
        ))
        door.decisionResult = .success(.recorded(decision: .allowOnce, at: "2026-12-13T08:00:22Z", delivery: .pending))
        await store.decideApproval(hostID: hostID, threadID: "thr_1", requestItem: approvalItem,
                                   decision: .allowOnce, userPresenceReason: "Confirm")
        XCTAssertNotNil(store.approvalOutcomes["req_app_1"])

        let questionItem = makeQuestionItem(id: "req_q_1")
        door.answerResult = .success(.recorded(at: "2026-12-13T08:00:23Z", delivery: .pending))
        await store.submitAnswer(hostID: hostID, threadID: "thr_1", requestItem: questionItem,
                                 answers: ["q1": .selected([0])])
        XCTAssertNotNil(store.questionOutcomes["req_q_1"])

        // Background entry wipes ALL lists, counts, detail, failed reply text, approvalOutcomes, and questionOutcomes!
        store.handleEnterBackground()
        XCTAssertTrue(store.groupLists[.needsYou]?.rows.isEmpty == true)
        XCTAssertTrue(store.groupLists[.running]?.rows.isEmpty == true)
        XCTAssertEqual(store.counts, MobileWorkThreadCounts(needsYou: 0, running: 0, recent: 0))
        XCTAssertNil(store.detail.thread)
        XCTAssertEqual(store.replyOutcome, .idle)
        XCTAssertTrue(store.approvalOutcomes.isEmpty)
        XCTAssertTrue(store.questionOutcomes.isEmpty)
        XCTAssertEqual(store.hosts.count, 1)

        // Now test fencing in-flight reply, approval, and answer against D-3 wipe (and host-wide 403 refusal):
        var replyContinuation: CheckedContinuation<MobileWorkReplyResponse, Error>?
        var replyGateAfterWipe: Bool?
        door.replyHandler = { _, gate in
            defer { replyGateAfterWipe = gate() }
            return try await withCheckedThrowingContinuation { cont in
                replyContinuation = cont
            }
        }
        var approvalContinuation: CheckedContinuation<MobileWorkDecisionResponse, Error>?
        door.decisionHandler = { _, _, _ in
            try await withCheckedThrowingContinuation { cont in
                approvalContinuation = cont
            }
        }
        var answerContinuation: CheckedContinuation<MobileWorkAnswerResponse, Error>?
        door.answerHandler = { _, _ in
            try await withCheckedThrowingContinuation { cont in
                answerContinuation = cont
            }
        }

        let replyTask = Task { await store.sendReply(hostID: hostID, threadID: "thr_1", text: "Late secret reply") }
        let approvalTask = Task {
            await store.decideApproval(hostID: hostID, threadID: "thr_1", requestItem: approvalItem,
                                       decision: .allowOnce, userPresenceReason: "Confirm")
        }
        let answerTask = Task {
            await store.submitAnswer(hostID: hostID, threadID: "thr_1", requestItem: questionItem,
                                     answers: ["q1": .selected([0])])
        }
        await waitUntil { replyContinuation != nil && approvalContinuation != nil && answerContinuation != nil }
        XCTAssertNotNil(replyContinuation)
        XCTAssertNotNil(approvalContinuation)
        XCTAssertNotNil(answerContinuation)

        // Trigger D-3 offline wipe while all three mutations are in flight!
        store.handleConnectivityChanged(isOffline: true)
        XCTAssertEqual(store.replyOutcome, .idle)
        XCTAssertTrue(store.approvalOutcomes.isEmpty)
        XCTAssertTrue(store.questionOutcomes.isEmpty)

        // Resume all three late completions (including a failure with preserved text) -> NONE may repopulate!
        replyContinuation?.resume(throwing: MobileWorkClientFailure.transportUnavailable)
        approvalContinuation?.resume(returning: .recorded(decision: .allowOnce, at: "2026-12-13T08:00:30Z", delivery: .pending))
        answerContinuation?.resume(returning: .recorded(at: "2026-12-13T08:00:31Z", delivery: .pending))
        await replyTask.value
        await approvalTask.value
        await answerTask.value

        // Dispatch gate MUST evaluate false after D-3 wipe!
        XCTAssertEqual(replyGateAfterWipe, false)
        XCTAssertEqual(store.replyOutcome, .idle)
        XCTAssertTrue(store.approvalOutcomes.isEmpty)
        XCTAssertTrue(store.questionOutcomes.isEmpty)

        // Come back online and verify host-wide 403 (`grant_revoked`) on one group wipes sibling lists, counts, detail & outcomes!
        store.handleConnectivityChanged(isOffline: false)
        door.replyHandler = nil
        door.decisionHandler = nil
        door.answerHandler = nil
        door.firstPageQueue = [
            .success(MobileWorkThreadsFirstPageResponse(
                view: "v1:list-a", counts: MobileWorkThreadCounts(needsYou: 1, running: 2, recent: 0),
                threads: [row1], next: nil
            )),
            .success(MobileWorkThreadsFirstPageResponse(
                view: "v1:list-b", counts: MobileWorkThreadCounts(needsYou: 1, running: 2, recent: 0),
                threads: [row2], next: nil
            )),
            .failure(MobileWorkClientFailure.door(.simple(.grantRevoked))),
        ]
        await store.refreshThreadsFirstPage(hostID: hostID, group: .needsYou)
        await store.refreshThreadsFirstPage(hostID: hostID, group: .running)
        await store.openThread(hostID: hostID, threadID: "thr_1")
        door.replyResult = .failure(MobileWorkClientFailure.transportUnavailable)
        await store.sendReply(hostID: hostID, threadID: "thr_1", text: "Draft before revoke")
        XCTAssertEqual(store.replyOutcome, .failed(.transportUnavailable, preservedText: "Draft before revoke"))

        await store.refreshThreadsFirstPage(hostID: hostID, group: .needsYou)
        XCTAssertEqual(store.groupLists[.needsYou]?.state, .denied)
        XCTAssertEqual(store.groupLists[.running]?.state, .denied)
        XCTAssertTrue(store.groupLists[.running]?.rows.isEmpty == true)
        XCTAssertEqual(store.counts, MobileWorkThreadCounts(needsYou: 0, running: 0, recent: 0))
        XCTAssertEqual(store.detail.state, .denied)
        XCTAssertNil(store.detail.thread)
        XCTAssertEqual(store.replyOutcome, .idle)
        XCTAssertTrue(store.approvalOutcomes.isEmpty)
        XCTAssertTrue(store.questionOutcomes.isEmpty)
    }

    // MARK: - Sol R1 P1 #2: Auto-Scheduled 90s Expiry + Counts Expiry

    func testAutoScheduled90SecondExpiryClearsQuietListCountsAndDetailWithoutManualCall() async throws {
        let clock = LockBox<TimeInterval>(1_000)
        let sleeper = ManualSleeper()
        let platform = ScriptedWorkPlatform()
        let door = ScriptedWorkDoor()
        let keys = SoftwareWorkKeyStore()
        platform.hostsResponse = MobileWorkHostsResponse(revision: 1, hosts: [makeHost(liveness: .online)])

        let store = MobileWorkStore(
            monotonicNow: { clock.get() },
            wallNow: { Date(timeIntervalSince1970: 1_797_140_000) },
            sleep: { duration in try await sleeper.sleep(duration) }
        )
        store.rebind(accountID: "acct-1", ownerPrincipal: ownerID, phoneID: phoneID,
                     platform: platform, door: door, keys: keys)
        await store.refreshHosts()

        let row1 = makeRow(id: "thr_1", state: .needsYou)
        door.firstPageQueue = [
            .success(MobileWorkThreadsFirstPageResponse(
                view: "v1:list-1", counts: MobileWorkThreadCounts(needsYou: 3, running: 2, recent: 1),
                threads: [row1], next: sampleCursor
            )),
        ]
        await store.refreshThreadsFirstPage(hostID: hostID, group: .needsYou)
        await sleeper.waitForCount(1)
        XCTAssertEqual(sleeper.recordedDurations.first, MobileWorkContract.phoneViewMaxAgeSeconds)
        XCTAssertEqual(store.counts, MobileWorkThreadCounts(needsYou: 3, running: 2, recent: 1))
        XCTAssertEqual(store.groupLists[.needsYou]?.state, .live)

        // Advance clock to 90s and let the scheduled timer fire WITHOUT calling `expireStaleViews()`!
        clock.set(1_090)
        sleeper.fireNext()
        await waitUntil { store.groupLists[.needsYou]?.state == .refreshing }
        XCTAssertEqual(store.groupLists[.needsYou]?.state, .refreshing)
        XCTAssertTrue(store.groupLists[.needsYou]?.rows.isEmpty == true)
        XCTAssertNil(store.groupLists[.needsYou]?.nextCursor)
        XCTAssertEqual(store.counts, MobileWorkThreadCounts(needsYou: 0, running: 0, recent: 0))

        // Detail view auto-expires at 90s too, and pollEventsOnce cancels/reschedules its timer!
        let msg1 = MobileWorkItem.message(MobileWorkMessageItem(id: "m1", at: "2026-12-13T08:00:00Z", role: .owner, text: "Hello"))
        door.detailResult = .success(MobileWorkThreadDetailResponse(
            view: "v1:detail-1", thread: row1, items: [msg1], history: nil, events: sampleCursor, partial: false
        ))
        door.eventsQueue = [
            .success(.events(view: "v1:detail-1", events: [], cursor: sampleCursor)),
        ]
        await store.openThread(hostID: hostID, threadID: "thr_1")
        await sleeper.waitForCount(2)
        XCTAssertEqual(store.detail.state, .live)

        // Renew detail at t=1120 via poll -> cancels old timer #2 and schedules fresh 90s timer #3!
        clock.set(1_120)
        _ = await store.pollEventsOnce(waitSeconds: 0)
        await sleeper.waitForCount(3)
        XCTAssertEqual(sleeper.cancelledCount, 1)
        XCTAssertEqual(store.detail.state, .live)

        // Fire timer #3 -> detail automatically expires to `.refreshing` with empty items!
        clock.set(1_210)
        sleeper.fireNext()
        await waitUntil { store.detail.state == .refreshing }
        XCTAssertEqual(store.detail.state, .refreshing)
        XCTAssertTrue(store.detail.items.isEmpty)
        XCTAssertNil(store.detail.thread)
    }

    // MARK: - Sol R1 P1 #3: Refresh Invalidates Cursor & Rejects Stale Next-Page Append

    func testRefreshImmediatelyInvalidatesCursorAndRejectsStaleNextPageAppend() async throws {
        let platform = ScriptedWorkPlatform()
        let door = ScriptedWorkDoor()
        let keys = SoftwareWorkKeyStore()
        platform.hostsResponse = MobileWorkHostsResponse(revision: 1, hosts: [makeHost(liveness: .online)])

        let store = MobileWorkStore(wallNow: { Date(timeIntervalSince1970: 1_797_140_000) })
        store.rebind(accountID: "acct-1", ownerPrincipal: ownerID, phoneID: phoneID,
                     platform: platform, door: door, keys: keys)
        await store.refreshHosts()

        let cursor1 = "eyJjb250cmFjdCI6ImF0dW0ud29yay1waG9uZS8xIiwicGFnZSI6MX0.iPIDwKXjSyVWtDcWAt3gAKhwCxB5TrVZpkhFl2qWSVE"
        let cursor2 = "eyJjb250cmFjdCI6ImF0dW0ud29yay1waG9uZS8xIiwicGFnZSI6Mn0.iPIDwKXjSyVWtDcWAt3gAKhwCxB5TrVZpkhFl2qWSVE"
        let row1 = makeRow(id: "thr_1", state: .needsYou)
        let rowFresh = makeRow(id: "thr_fresh", state: .needsYou)
        let rowStale = makeRow(id: "thr_stale_page2", state: .needsYou)

        door.firstPageQueue = [
            .success(MobileWorkThreadsFirstPageResponse(
                view: "v1:same-view", counts: MobileWorkThreadCounts(needsYou: 2, running: 0, recent: 0),
                threads: [row1], next: cursor1
            )),
        ]
        await store.refreshThreadsFirstPage(hostID: hostID, group: .needsYou)
        XCTAssertEqual(store.groupLists[.needsYou]?.nextCursor, cursor1)

        // Case A: Start refresh -> cursor is IMMEDIATELY cleared; loadNextPage while refresh is in flight is rejected!
        var refreshContinuation: CheckedContinuation<MobileWorkThreadsFirstPageResponse, Error>?
        door.firstPageHandler = { _, _ in
            try await withCheckedThrowingContinuation { cont in
                refreshContinuation = cont
            }
        }
        let refreshTask = Task { await store.refreshThreadsFirstPage(hostID: hostID, group: .needsYou) }
        await waitUntil { refreshContinuation != nil }

        XCTAssertNil(store.groupLists[.needsYou]?.nextCursor, "Refresh must clear old pagination cursor immediately")
        await store.loadThreadsNextPage(hostID: hostID, group: .needsYou)
        XCTAssertEqual(door.nextPageCalls, 0, "loadNextPage must not dispatch while refresh is in flight")

        refreshContinuation?.resume(returning: MobileWorkThreadsFirstPageResponse(
            view: "v1:same-view", counts: MobileWorkThreadCounts(needsYou: 1, running: 0, recent: 0),
            threads: [row1], next: cursor1
        ))
        await refreshTask.value

        // Case B: Next-page starts with cursor1, then a full refresh lands fresh page 1 with the SAME view string;
        // late next-page completion MUST be dropped and MUST NOT append stale rows or clobber cursor2!
        door.firstPageHandler = nil
        var nextPageContinuation: CheckedContinuation<MobileWorkThreadsNextPageResponse, Error>?
        door.nextPageHandler = { _, _, _ in
            try await withCheckedThrowingContinuation { cont in
                nextPageContinuation = cont
            }
        }
        let nextPageTask = Task { await store.loadThreadsNextPage(hostID: hostID, group: .needsYou) }
        await waitUntil { nextPageContinuation != nil }

        door.firstPageQueue = [
            .success(MobileWorkThreadsFirstPageResponse(
                view: "v1:same-view", counts: MobileWorkThreadCounts(needsYou: 1, running: 0, recent: 0),
                threads: [rowFresh], next: cursor2
            )),
        ]
        await store.refreshThreadsFirstPage(hostID: hostID, group: .needsYou)
        XCTAssertEqual(store.groupLists[.needsYou]?.rows.map(\.id), ["thr_fresh"])
        XCTAssertEqual(store.groupLists[.needsYou]?.nextCursor, cursor2)

        nextPageContinuation?.resume(returning: MobileWorkThreadsNextPageResponse(
            view: "v1:same-view", threads: [rowStale], next: nil
        ))
        await nextPageTask.value

        XCTAssertEqual(store.groupLists[.needsYou]?.rows.map(\.id), ["thr_fresh"],
                       "Stale next-page completion must never append onto refreshed first page")
        XCTAssertEqual(store.groupLists[.needsYou]?.nextCursor, cursor2)
    }

    // MARK: - Sol R1 P1 #4: Distinct Poll Identity & Monotonic Cursor Acceptance

    func testRestartedPollCancellationDoesNotCancelReplacementOrRewindCursor() async throws {
        let platform = ScriptedWorkPlatform()
        let door = ScriptedWorkDoor()
        let keys = SoftwareWorkKeyStore()
        platform.hostsResponse = MobileWorkHostsResponse(revision: 1, hosts: [makeHost(liveness: .online)])

        let store = MobileWorkStore(wallNow: { Date(timeIntervalSince1970: 1_797_140_000) })
        store.rebind(accountID: "acct-1", ownerPrincipal: ownerID, phoneID: phoneID,
                     platform: platform, door: door, keys: keys)
        await store.refreshHosts()

        let cursorA = "eyJjb250cmFjdCI6ImF0dW0ud29yay1waG9uZS8xIiwiYSI6MX0.iPIDwKXjSyVWtDcWAt3gAKhwCxB5TrVZpkhFl2qWSVE"
        let cursorB = "eyJjb250cmFjdCI6ImF0dW0ud29yay1waG9uZS8xIiwiYSI6Mn0.iPIDwKXjSyVWtDcWAt3gAKhwCxB5TrVZpkhFl2qWSVE"
        let cursorC = "eyJjb250cmFjdCI6ImF0dW0ud29yay1waG9uZS8xIiwiYSI6M30.iPIDwKXjSyVWtDcWAt3gAKhwCxB5TrVZpkhFl2qWSVE"
        let row1 = makeRow(id: "thr_1", state: .running)
        let msg1 = MobileWorkItem.message(MobileWorkMessageItem(id: "m1", at: "2026-12-13T08:00:00Z", role: .owner, text: "First"))
        let msg2 = MobileWorkItem.message(MobileWorkMessageItem(id: "m2", at: "2026-12-13T08:00:05Z", role: .assistant, text: "Second"))
        let msg3 = MobileWorkItem.message(MobileWorkMessageItem(id: "m3", at: "2026-12-13T08:00:10Z", role: .assistant, text: "Third"))

        door.detailResult = .success(MobileWorkThreadDetailResponse(
            view: "v1:detail-1", thread: row1, items: [msg1], history: nil, events: cursorA, partial: false
        ))
        await store.openThread(hostID: hostID, threadID: "thr_1")

        var poll1Cont: CheckedContinuation<MobileWorkEventsResponse, Error>?
        var poll3Cont: CheckedContinuation<MobileWorkEventsResponse, Error>?
        var callNumber = 0
        door.eventsHandler = { after, _, _ in
            callNumber += 1
            if callNumber == 1 {
                XCTAssertEqual(after, cursorA)
                return try await withCheckedThrowingContinuation { cont in poll1Cont = cont }
            }
            if callNumber == 2 {
                XCTAssertEqual(after, cursorA)
                return .events(view: "v1:detail-1", events: [.item(seq: 5, item: msg2)], cursor: cursorB)
            }
            XCTAssertEqual(after, cursorB)
            return try await withCheckedThrowingContinuation { cont in poll3Cont = cont }
        }

        // Start Poll Loop #1 -> suspends on poll1Cont
        store.startEventPolling(waitSeconds: 25, maxIterations: 2)
        await waitUntil { poll1Cont != nil }
        XCTAssertNotNil(poll1Cont)

        // Restart polling -> cancels Loop #1, starts Loop #2 which immediately advances cursorA -> cursorB and waits on poll3Cont!
        store.startEventPolling(waitSeconds: 25, maxIterations: 2)
        await waitUntil { poll3Cont != nil }
        XCTAssertNotNil(poll3Cont)
        XCTAssertEqual(store.detail.eventsCursor, cursorB)
        XCTAssertEqual(store.detail.state, .live)

        // Now old Poll #1 fails in its catch block with a transport error AFTER Loop #2 is live:
        // It MUST NOT cancel Loop #2, MUST NOT clear detail, and MUST NOT rewind cursor!
        poll1Cont?.resume(throwing: MobileWorkClientFailure.transportUnavailable)
        for _ in 0..<10 { await Task.yield() }

        XCTAssertEqual(store.detail.state, .live)
        XCTAssertEqual(store.detail.eventsCursor, cursorB)
        XCTAssertEqual(store.detail.items.count, 2)

        // Replacement Loop #2's next poll STILL completes and advances cursorB -> cursorC!
        poll3Cont?.resume(returning: .events(view: "v1:detail-1", events: [.item(seq: 6, item: msg3)], cursor: cursorC))
        await waitUntil { store.detail.eventsCursor == cursorC }

        XCTAssertEqual(store.detail.state, .live)
        XCTAssertEqual(store.detail.eventsCursor, cursorC)
        XCTAssertEqual(store.detail.items.count, 3)

        // Also verify a superseded direct pollEventsOnce returning late NEVER rewinds cursorC back to cursorA!
        var stalePollCont: CheckedContinuation<MobileWorkEventsResponse, Error>?
        var directCall = 0
        door.eventsHandler = { _, _, _ in
            directCall += 1
            if directCall == 1 {
                return try await withCheckedThrowingContinuation { cont in stalePollCont = cont }
            }
            return .events(view: "v1:detail-1", events: [], cursor: cursorB)
        }
        let staleTask = Task { await store.pollEventsOnce(waitSeconds: 0) }
        await waitUntil { stalePollCont != nil }
        let newerOK = await store.pollEventsOnce(waitSeconds: 0)
        XCTAssertTrue(newerOK)
        XCTAssertEqual(store.detail.eventsCursor, cursorB)

        stalePollCont?.resume(returning: .events(view: "v1:detail-1", events: [], cursor: cursorA))
        let staleOK = await staleTask.value
        XCTAssertFalse(staleOK)
        XCTAssertEqual(store.detail.eventsCursor, cursorB, "Late poll must never rewind cursor")
    }

    // MARK: - Sol R1 P1 #5: Single Approval In Flight + Mid-Prompt Assertion Refresh Binding Check

    func testSingleApprovalInFlightAndMidPromptAssertionRefreshChecksBinding() async throws {
        let nowEpoch = LockBox<Int64>(1_797_140_000)
        let platform = ScriptedWorkPlatform()
        platform.mintNow = 1_797_140_000
        let door = ScriptedWorkDoor()
        let keys = SoftwareWorkKeyStore()

        let store = MobileWorkStore(wallNow: { Date(timeIntervalSince1970: TimeInterval(nowEpoch.get())) })
        store.rebind(accountID: "acct-1", ownerPrincipal: ownerID, phoneID: phoneID,
                     platform: platform, door: door, keys: keys)

        let item1 = makeApprovalItem(id: "req_double_tap")
        var challengeCont: CheckedContinuation<MobileWorkChallengeResponse, Error>?
        door.challengeHandler = { _, _ in
            try await withCheckedThrowingContinuation { cont in challengeCont = cont }
        }
        door.decisionResult = .success(.recorded(decision: .allowOnce, at: "2026-12-13T08:00:05Z", delivery: .pending))

        // 1. Double-tap while `.confirming` MUST NOT request a second challenge!
        let tap1 = Task {
            await store.decideApproval(hostID: hostID, threadID: "thr_1", requestItem: item1,
                                       decision: .allowOnce, userPresenceReason: "Confirm")
        }
        await waitUntil { challengeCont != nil }
        XCTAssertEqual(store.approvalOutcomes["req_double_tap"], .confirming)
        XCTAssertEqual(store.approvalOutcomes["req_double_tap"]?.allowsRetry, false)
        XCTAssertFalse(MobileWorkApprovalOutcome.submitting.allowsRetry)

        await store.decideApproval(hostID: hostID, threadID: "thr_1", requestItem: item1,
                                   decision: .allowOnce, userPresenceReason: "Confirm")
        XCTAssertEqual(door.challengeCalls, 1, "Second tap while confirming must never fetch a second challenge")

        challengeCont?.resume(returning: MobileWorkChallengeResponse(
            challenge: String(repeating: "a", count: 43),
            evidenceSha256: item1.evidence!.sha256,
            expiresAt: 1_797_140_120
        ))
        await tap1.value
        XCTAssertEqual(door.challengeCalls, 1)
        XCTAssertEqual(door.decisionCalls, 1)

        // 2. Slow Face ID (55s) leaves <=10s on 60s assertion while 120s challenge is live ->
        // refreshes assertion on matching binding & submits on SAME challenge!
        door.challengeHandler = nil
        nowEpoch.set(1_797_140_000)
        platform.mintNow = 1_797_140_000
        platform.mintCalls = 0
        door.challengeCalls = 0
        door.decisionCalls = 0
        door.recordedDecisionAssertions = []
        store.invalidateHostContent(hostID: hostID)

        let item2 = makeApprovalItem(id: "req_refresh_ok")
        let challenge2 = String(repeating: "b", count: 43)
        door.challengeResult = .success(MobileWorkChallengeResponse(
            challenge: challenge2, evidenceSha256: item2.evidence!.sha256, expiresAt: 1_797_140_120
        ))
        keys.onSign = { role in
            if role == .approval {
                nowEpoch.set(1_797_140_055) // 5s left on assertion, 65s left on challenge!
                platform.mintNow = 1_797_140_055
            }
        }

        await store.decideApproval(hostID: hostID, threadID: "thr_1", requestItem: item2,
                                   decision: .allowOnce, userPresenceReason: "Confirm")
        XCTAssertEqual(platform.mintCalls, 2, "Must refresh near-expiry assertion before submitDecision")
        XCTAssertEqual(door.challengeCalls, 1, "Must submit on the SAME challenge without requesting a second")
        XCTAssertEqual(door.decisionCalls, 1)
        XCTAssertEqual(door.recordedDecisions.last?.envelope.challenge, challenge2)
        if case .recordedPending = store.approvalOutcomes["req_refresh_ok"] {}
        else { XCTFail("Expected recordedPending, got \(String(describing: store.approvalOutcomes["req_refresh_ok"]))") }

        // 2b. Slow Face ID (55s) followed by prompt cancellation ALSO refreshes assertion on matching binding
        // and submits `deny` with `cause: .promptCancelled` on the SAME live challenge!
        nowEpoch.set(1_797_140_000)
        platform.mintNow = 1_797_140_000
        platform.mintCalls = 0
        door.challengeCalls = 0
        door.decisionCalls = 0
        store.invalidateHostContent(hostID: hostID)

        let item2b = makeApprovalItem(id: "req_refresh_cancel_ok")
        let challenge2b = String(repeating: "g", count: 43)
        door.challengeResult = .success(MobileWorkChallengeResponse(
            challenge: challenge2b, evidenceSha256: item2b.evidence!.sha256, expiresAt: 1_797_140_120
        ))
        door.decisionResult = .success(.recorded(decision: .deny, at: "2026-12-13T08:00:56Z", delivery: .pending))
        keys.cancelApprovalPrompt = true
        keys.onSign = { role in
            if role == .approval {
                nowEpoch.set(1_797_140_055)
                platform.mintNow = 1_797_140_055
            }
        }
        await store.decideApproval(hostID: hostID, threadID: "thr_1", requestItem: item2b,
                                   decision: .allowOnce, userPresenceReason: "Confirm")
        XCTAssertEqual(platform.mintCalls, 2)
        XCTAssertEqual(door.challengeCalls, 1)
        XCTAssertEqual(door.decisionCalls, 1)
        XCTAssertEqual(door.recordedDecisions.last?.envelope.challenge, challenge2b)
        XCTAssertEqual(door.recordedDecisions.last?.envelope.decision, .deny)
        XCTAssertEqual(door.recordedDecisions.last?.envelope.cause, .promptCancelled)
        XCTAssertEqual(store.approvalOutcomes["req_refresh_cancel_ok"],
                       .recordedPending(decision: .deny, at: "2026-12-13T08:00:56Z", promptCancelled: true))
        keys.cancelApprovalPrompt = false
        door.decisionResult = .success(.recorded(decision: .allowOnce, at: "2026-12-13T08:00:05Z", delivery: .pending))

        // 3. Mid-prompt assertion refresh whose binding changed (e.g. env changed) -> MUST NOT submit!
        nowEpoch.set(1_797_140_000)
        platform.mintNow = 1_797_140_000
        platform.mintEnv = try NativeID("33333333-3333-4333-8333-333333333333")
        platform.mintCalls = 0
        door.challengeCalls = 0
        door.decisionCalls = 0
        store.invalidateHostContent(hostID: hostID)

        let item3 = makeApprovalItem(id: "req_refresh_mismatch")
        door.challengeResult = .success(MobileWorkChallengeResponse(
            challenge: String(repeating: "d", count: 43),
            evidenceSha256: item3.evidence!.sha256,
            expiresAt: 1_797_140_120
        ))
        let changedEnv = try NativeID("99999999-9999-4999-8999-999999999999")
        platform.onMint = { callCount in
            if callCount == 2 { platform.mintEnv = changedEnv }
        }
        await store.decideApproval(hostID: hostID, threadID: "thr_1", requestItem: item3,
                                   decision: .allowOnce, userPresenceReason: "Confirm")
        XCTAssertEqual(platform.mintCalls, 2)
        XCTAssertEqual(door.challengeCalls, 1)
        XCTAssertEqual(door.decisionCalls, 0, "Must never submit decision when refreshed assertion binding changed")
        XCTAssertEqual(store.approvalOutcomes["req_refresh_mismatch"], .actionRejected(.authenticationRefused))

        // 4. Slow prompt that exceeds challenge deadline (t=125 > 120) -> fails closed with challengeExpired!
        platform.onMint = nil
        platform.mintEnv = try NativeID("33333333-3333-4333-8333-333333333333")
        nowEpoch.set(1_797_140_000)
        platform.mintNow = 1_797_140_000
        platform.mintCalls = 0
        door.challengeCalls = 0
        door.decisionCalls = 0
        store.invalidateHostContent(hostID: hostID)

        let item4 = makeApprovalItem(id: "req_expired_prompt")
        door.challengeResult = .success(MobileWorkChallengeResponse(
            challenge: String(repeating: "e", count: 43),
            evidenceSha256: item4.evidence!.sha256,
            expiresAt: 1_797_140_120
        ))
        keys.onSign = { role in
            if role == .approval { nowEpoch.set(1_797_140_125) }
        }
        await store.decideApproval(hostID: hostID, threadID: "thr_1", requestItem: item4,
                                   decision: .allowOnce, userPresenceReason: "Confirm")
        XCTAssertEqual(door.challengeCalls, 1)
        XCTAssertEqual(door.decisionCalls, 0)
        XCTAssertEqual(store.approvalOutcomes["req_expired_prompt"], .actionRejected(.door(.simple(.challengeExpired))))
    }

    // MARK: - Sol R1 P1 #6: Monotonic Action Outcome Merge

    func testMonotonicActionOutcomeMergePreventsLateRecordedPendingRegressingDelivered() async throws {
        let platform = ScriptedWorkPlatform()
        let door = ScriptedWorkDoor()
        let keys = SoftwareWorkKeyStore()
        platform.hostsResponse = MobileWorkHostsResponse(revision: 1, hosts: [makeHost(liveness: .online)])

        let store = MobileWorkStore(wallNow: { Date(timeIntervalSince1970: 1_797_140_020) })
        store.rebind(accountID: "acct-1", ownerPrincipal: ownerID, phoneID: phoneID,
                     platform: platform, door: door, keys: keys)
        await store.refreshHosts()

        let row1 = makeRow(id: "thr_1", state: .needsYou)
        let approvalItem = makeApprovalItem(id: "req_race_app")
        let questionItem = makeQuestionItem(id: "req_race_q")
        door.detailResult = .success(MobileWorkThreadDetailResponse(
            view: "v1:detail-race", thread: row1, items: [.request(approvalItem), .request(questionItem)],
            history: nil, events: sampleCursor, partial: false
        ))
        await store.openThread(hostID: hostID, threadID: "thr_1")

        door.challengeResult = .success(MobileWorkChallengeResponse(
            challenge: String(repeating: "f", count: 43),
            evidenceSha256: approvalItem.evidence!.sha256,
            expiresAt: 1_797_140_140
        ))
        var decisionCont: CheckedContinuation<MobileWorkDecisionResponse, Error>?
        door.decisionHandler = { _, _, _ in
            try await withCheckedThrowingContinuation { cont in decisionCont = cont }
        }
        var answerCont: CheckedContinuation<MobileWorkAnswerResponse, Error>?
        door.answerHandler = { _, _ in
            try await withCheckedThrowingContinuation { cont in answerCont = cont }
        }

        let appTask = Task {
            await store.decideApproval(hostID: hostID, threadID: "thr_1", requestItem: approvalItem,
                                       decision: .allowOnce, userPresenceReason: "Confirm")
        }
        let qTask = Task {
            await store.submitAnswer(hostID: hostID, threadID: "thr_1", requestItem: questionItem,
                                     answers: ["q1": .selected([0])])
        }
        await waitUntil { decisionCont != nil && answerCont != nil }

        // Event feed arrives FIRST with `.delivered` for both requests!
        let deliveredApproval = MobileWorkRequestItem(
            id: "req_race_app", at: "2026-12-13T08:00:00Z", kind: .approval, status: .resolved,
            decision: .allowOnce, resolver: .thisPhone, delivery: .delivered,
            evidence: approvalItem.evidence, questions: nil,
            remote: MobileWorkRemoteActions(allow: false, deny: false, answer: false, reason: nil)
        )
        let deliveredQuestion = MobileWorkRequestItem(
            id: "req_race_q", at: "2026-12-13T08:00:00Z", kind: .question, status: .resolved,
            decision: nil, resolver: .thisPhone, delivery: .delivered,
            evidence: nil, questions: questionItem.questions,
            remote: MobileWorkRemoteActions(allow: false, deny: false, answer: false, reason: nil)
        )
        door.eventsQueue = [
            .success(.events(
                view: "v1:detail-race",
                events: [
                    .item(seq: 1, item: .request(deliveredApproval)),
                    .item(seq: 2, item: .request(deliveredQuestion)),
                ],
                cursor: sampleCursor
            )),
        ]
        _ = await store.pollEventsOnce(waitSeconds: 0)
        XCTAssertEqual(store.approvalOutcomes["req_race_app"], .delivered(decision: .allowOnce))
        XCTAssertEqual(store.questionOutcomes["req_race_q"], .delivered)

        // Slower HTTP mutation responses arrive later with `.recordedPending` -> MUST NOT regress `.delivered`!
        decisionCont?.resume(returning: .recorded(decision: .allowOnce, at: "2026-12-13T08:00:22Z", delivery: .pending))
        answerCont?.resume(returning: .recorded(at: "2026-12-13T08:00:22Z", delivery: .pending))
        await appTask.value
        await qTask.value

        XCTAssertEqual(store.approvalOutcomes["req_race_app"], .delivered(decision: .allowOnce))
        XCTAssertEqual(store.questionOutcomes["req_race_q"], .delivered)

        // Direct merge precedence verification across terminal & pending states:
        let pendingApp = MobileWorkApprovalOutcome.recordedPending(decision: .allowOnce, at: "t", promptCancelled: false)
        XCTAssertEqual(MobileWorkApprovalOutcome.merge(.resolvedThisPhone(decision: .allowOnce), with: pendingApp),
                       .resolvedThisPhone(decision: .allowOnce))
        XCTAssertEqual(MobileWorkApprovalOutcome.merge(.resolvedElsewhere(decision: .deny), with: pendingApp),
                       .resolvedElsewhere(decision: .deny))
        XCTAssertEqual(MobileWorkApprovalOutcome.merge(.actionOutcomeUnknown, with: pendingApp),
                       .actionOutcomeUnknown)
        XCTAssertEqual(MobileWorkApprovalOutcome.merge(.actionRejected(.transportUnavailable), with: pendingApp),
                       .actionRejected(.transportUnavailable))
        XCTAssertEqual(MobileWorkApprovalOutcome.merge(.actionOutcomeUnknown, with: .delivered(decision: .allowOnce)),
                       .delivered(decision: .allowOnce))

        let pendingQ = MobileWorkQuestionOutcome.recordedPending(at: "t")
        XCTAssertEqual(MobileWorkQuestionOutcome.merge(.resolvedThisPhone, with: pendingQ), .resolvedThisPhone)
        XCTAssertEqual(MobileWorkQuestionOutcome.merge(.resolvedElsewhere, with: pendingQ), .resolvedElsewhere)
        XCTAssertEqual(MobileWorkQuestionOutcome.merge(.actionOutcomeUnknown, with: pendingQ), .actionOutcomeUnknown)
        XCTAssertEqual(MobileWorkQuestionOutcome.merge(.actionRejected(.transportUnavailable), with: pendingQ),
                       .actionRejected(.transportUnavailable))
    }

    // MARK: - Sol R1 P1 #7: Owner-Scoped Persistent Wipe Tracking

    func testOwnerScopedPersistentWipeTrackingIsolatesOwnersAndSurvivesRestart() async throws {
        let suiteName = "test.mobile-work.wipe.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        let wipeStore = MobileWorkPendingWipeStore(defaults: defaults)

        let ownerA = try NativeID("aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa")
        let ownerB = try NativeID("bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb")
        let platformA = ScriptedWorkPlatform()
        platformA.mintOwner = ownerA
        platformA.hostsResponse = MobileWorkHostsResponse(revision: 1, hosts: [makeHost(liveness: .online)])
        let platformB = ScriptedWorkPlatform()
        platformB.mintOwner = ownerB
        platformB.hostsResponse = MobileWorkHostsResponse(revision: 2, hosts: [makeHost(liveness: .online)])
        let door = ScriptedWorkDoor()
        let keys = SoftwareWorkKeyStore()

        let store = MobileWorkStore(pendingWipeStore: wipeStore)
        store.rebind(accountID: "acct-A", ownerPrincipal: ownerA, phoneID: phoneID,
                     platform: platformA, door: door, keys: keys)

        // Owner A's wipe fails twice -> persisted under SHA-256 digest only (never raw owner ID!).
        let failingVaultA = StubKeyVault(wipeResults: [false, false])
        XCTAssertFalse(store.wipeForAccountDeletion(owner: ownerA.rawValue, vault: failingVaultA))
        XCTAssertEqual(failingVaultA.wipeCalls, 2)
        XCTAssertTrue(store.keyWipePending)
        XCTAssertTrue(store.isKeyWipePending(for: ownerA.rawValue))
        XCTAssertFalse(store.isKeyWipePending(for: ownerB.rawValue))

        // Verify UserDefaults NEVER stores raw owner ID strings!
        let persistedDomain = defaults.persistentDomain(forName: suiteName) ?? [:]
        XCTAssertFalse(persistedDomain.isEmpty)
        for (key, value) in persistedDomain {
            XCTAssertFalse(key.contains(ownerA.rawValue), "Raw owner ID must never be persisted in UserDefaults keys")
            XCTAssertFalse(String(describing: value).contains(ownerA.rawValue))
        }

        // Rebind to Owner B -> Owner A's failed wipe MUST NOT block Owner B!
        store.rebind(accountID: "acct-B", ownerPrincipal: ownerB, phoneID: phoneID,
                     platform: platformB, door: door, keys: keys)
        XCTAssertFalse(store.keyWipePending)
        await store.refreshHosts()
        XCTAssertEqual(store.hosts.count, 1, "Owner B must operate normally despite Owner A's pending wipe")

        // Owner B's successful wipe MUST NOT clear Owner A's unresolved pending wipe!
        let succeedingVaultB = StubKeyVault(wipeResults: [true])
        XCTAssertTrue(store.wipeForAccountDeletion(owner: ownerB.rawValue, vault: succeedingVaultB))
        XCTAssertFalse(store.isKeyWipePending(for: ownerB.rawValue))
        XCTAssertTrue(store.isKeyWipePending(for: ownerA.rawValue),
                      "Owner B's wipe must never clear Owner A's unresolved pending wipe")

        // Simulate app restart with a fresh MobileWorkStore sharing the same persistent wipe store!
        let restartedStore = MobileWorkStore(pendingWipeStore: wipeStore)
        restartedStore.rebind(accountID: "acct-A", ownerPrincipal: ownerA, phoneID: phoneID,
                              platform: platformA, door: door, keys: keys)
        XCTAssertTrue(restartedStore.keyWipePending, "Owner A's pending wipe must survive rebind and restart")
        await restartedStore.refreshHosts()
        XCTAssertTrue(restartedStore.hosts.isEmpty, "Owner A must remain blocked until Owner A's wipe succeeds")

        // Once Owner A's vault.wipe(owner: ownerA) succeeds, Owner A is unblocked!
        let recoveringVaultA = StubKeyVault(wipeResults: [true])
        XCTAssertTrue(restartedStore.retryPendingKeyWipe(owner: ownerA.rawValue, vault: recoveringVaultA))
        XCTAssertFalse(restartedStore.isKeyWipePending(for: ownerA.rawValue))
        XCTAssertFalse(restartedStore.keyWipePending)
        await restartedStore.refreshHosts()
        XCTAssertEqual(restartedStore.hosts.count, 1)
    }

    // MARK: - Sol R1 P2: Door Events Resource Timeout Aligned to `wait + 10 s`

    func testDoorEventsResourceTimeoutMatchesWaitPlusTenSeconds() async throws {
        // 25s long poll -> 35s request AND 35s resource timeout (never 40s!)
        let wait25 = MobileWorkDoorClient.eventsTimeout(waitSeconds: 25)
        XCTAssertEqual(wait25, 35)
        let config25 = MobileWorkDoorClient.sessionConfiguration(timeout: wait25, protocolClasses: nil)
        XCTAssertEqual(config25.timeoutIntervalForRequest, 35)
        XCTAssertEqual(config25.timeoutIntervalForResource, 35)

        // Shorter wait (5s -> 15s, 0s -> 10s) never inflated to 35s!
        let wait5 = MobileWorkDoorClient.eventsTimeout(waitSeconds: 5)
        XCTAssertEqual(wait5, 15)
        let config5 = MobileWorkDoorClient.sessionConfiguration(timeout: wait5, protocolClasses: nil)
        XCTAssertEqual(config5.timeoutIntervalForRequest, 15)
        XCTAssertEqual(config5.timeoutIntervalForResource, 15)

        let wait0 = MobileWorkDoorClient.eventsTimeout(waitSeconds: 0)
        XCTAssertEqual(wait0, 10)
        let config0 = MobileWorkDoorClient.sessionConfiguration(timeout: wait0, protocolClasses: nil)
        XCTAssertEqual(config0.timeoutIntervalForRequest, 10)
        XCTAssertEqual(config0.timeoutIntervalForResource, 10)

        // Verify live door request carries exact `wait + 10 s` timeout on URLRequest.
        let doorClient = MobileWorkDoorClient(protocolClasses: [MobileWorkURLProtocolStub.self])
        MobileWorkURLProtocolStub.install { req in
            XCTAssertEqual(req.timeoutInterval, 35)
            let body = Data("{\"view\":\"v1:detail-1\",\"events\":[],\"cursor\":\"eyJjb250cmFjdCI6ImF0dW0ud29yay1waG9uZS8xIn0.iPIDwKXjSyVWtDcWAt3gAKhwCxB5TrVZpkhFl2qWSVE\"}".utf8)
            return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil,
                                    headerFields: ["Content-Type": "application/json"])!, body)
        }
        _ = try await doorClient.threadEvents(
            endpoint: "https://mac-a.work-tunnel.atum.test",
            assertion: "header.payload.sig",
            threadID: "thr_1",
            after: sampleCursor,
            waitSeconds: 25
        )
    }

    // MARK: - Helpers

    private func makeApprovalItem(id: String) -> MobileWorkRequestItem {
        let evidence = MobileWorkApprovalEvidence.canonicalize(
            .codexModern(request: id, kind: "command", command: "git status", cwd: "/tmp/proj",
                         reason: "Check tree", hasNetworkApprovalContext: false)
        )!
        return MobileWorkRequestItem(
            id: id, at: "2026-12-13T08:00:00Z", kind: .approval, status: .pending,
            decision: nil, resolver: nil, delivery: nil,
            evidence: MobileWorkEvidenceWire(canonicalB64: evidence.canonicalBytes.phoneBase64URL, sha256: evidence.sha256),
            questions: nil,
            remote: MobileWorkRemoteActions(allow: true, deny: true, answer: false, reason: nil)
        )
    }

    private func makeQuestionItem(id: String) -> MobileWorkRequestItem {
        MobileWorkRequestItem(
            id: id, at: "2026-12-13T08:00:00Z", kind: .question, status: .pending,
            decision: nil, resolver: nil, delivery: nil, evidence: nil,
            questions: [
                MobileWorkQuestion(
                    id: "q1", header: "Target", prompt: "Pick target",
                    multiSelect: false, required: true, allowCustom: false,
                    options: [
                        MobileWorkQuestionOption(index: 0, label: "Alpha", description: ""),
                        MobileWorkQuestionOption(index: 1, label: "Beta", description: ""),
                    ]
                )
            ],
            remote: MobileWorkRemoteActions(allow: false, deny: false, answer: true, reason: nil)
        )
    }

    private func makeHost(
        id: NativeID? = nil,
        liveness: MobileWorkHostLiveness.State,
        lastSeenAt: String? = "2026-12-13T08:00:00Z"
    ) -> MobileWorkHostSummary {
        MobileWorkHostSummary(
            deviceServiceId: id ?? hostID,
            displayName: "Studio Mac",
            enrollmentEpoch: 3,
            identityKey: macKeyB64u,
            liveness: MobileWorkHostLiveness(state: liveness, lastSeenAt: lastSeenAt),
            work: .ready,
            access: .ready,
            purposes: [.read, .reply, .decide]
        )
    }

    // MARK: - Sol R2 P1 #1: Host Removal Fences Unselected In-Flight First Page

    func testHostRemovalDuringFirstPageLoadBeforeSelectOrRenderFencesLateSnapshot() async throws {
        let platform = ScriptedWorkPlatform()
        let door = ScriptedWorkDoor()
        let keys = SoftwareWorkKeyStore()
        platform.hostsResponse = MobileWorkHostsResponse(revision: 1, hosts: [makeHost(liveness: .online)])

        let store = MobileWorkStore(wallNow: { Date(timeIntervalSince1970: 1_797_140_020) })
        store.rebind(accountID: "acct-1", ownerPrincipal: ownerID, phoneID: phoneID,
                     platform: platform, door: door, keys: keys)
        await store.refreshHosts()
        XCTAssertNil(store.selectedHostID)

        var firstPageCont: CheckedContinuation<MobileWorkThreadsFirstPageResponse, Error>?
        door.firstPageHandler = { _, _ in
            try await withCheckedThrowingContinuation { cont in firstPageCont = cont }
        }

        let loadTask = Task {
            await store.refreshThreadsFirstPage(hostID: hostID, group: .needsYou)
        }
        await waitUntil { firstPageCont != nil }
        XCTAssertNotNil(firstPageCont)

        // Concurrent host refresh removes the Mac BEFORE first page completes!
        platform.hostsResponse = MobileWorkHostsResponse(revision: 2, hosts: [])
        await store.refreshHosts()

        // Late first-page response returns rows & counts -> MUST be dropped!
        let row1 = makeRow(id: "thr_removed", state: .needsYou)
        firstPageCont?.resume(returning: MobileWorkThreadsFirstPageResponse(
            view: "v1:late", counts: MobileWorkThreadCounts(needsYou: 5, running: 2, recent: 1),
            threads: [row1], next: nil
        ))
        await loadTask.value

        XCTAssertTrue(store.groupLists[.needsYou]?.rows.isEmpty == true)
        XCTAssertEqual(store.groupLists[.needsYou]?.state, .unavailable)
        XCTAssertEqual(store.counts, MobileWorkThreadCounts(needsYou: 0, running: 0, recent: 0))
    }

    // MARK: - Sol R2 P1 #2: Active Approval Prompt Runs Off MainActor & Cancels on Background

    func testActiveApprovalPromptRunsOffMainActorAndCancelsOnBackgroundInvalidation() async throws {
        let platform = ScriptedWorkPlatform()
        let door = ScriptedWorkDoor()
        let promptKeys = SuspendingPromptKeyStore()
        platform.hostsResponse = MobileWorkHostsResponse(revision: 1, hosts: [makeHost(liveness: .online)])

        let store = MobileWorkStore(wallNow: { Date(timeIntervalSince1970: 1_797_140_020) })
        store.rebind(accountID: "acct-1", ownerPrincipal: ownerID, phoneID: phoneID,
                     platform: platform, door: door, keys: promptKeys)
        await store.refreshHosts()

        let approvalItem = makeApprovalItem(id: "req_prompt_bg")
        door.challengeResult = .success(MobileWorkChallengeResponse(
            challenge: String(repeating: "p", count: 43),
            evidenceSha256: approvalItem.evidence!.sha256,
            expiresAt: 1_797_140_140
        ))
        door.decisionResult = .success(.recorded(decision: .allowOnce, at: "2026-12-13T08:00:25Z", delivery: .pending))

        let approvalTask = Task {
            await store.decideApproval(hostID: hostID, threadID: "thr_1", requestItem: approvalItem,
                                       decision: .allowOnce, userPresenceReason: "Confirm")
        }
        await promptKeys.waitForPromptStart()
        XCTAssertFalse(promptKeys.ranOnMainThread, "Prompt-backed signing must run off the main actor")

        // Background invalidation runs IMMEDIATELY on MainActor while the system prompt is active!
        store.handleEnterBackground()
        XCTAssertTrue(promptKeys.cancellationCallbackFired, "Invalidation must cancel the active prompt context")

        // Even if the biometric prompt happened to complete with a valid signature at the same instant,
        // neither `allow_once` nor a spurious `prompt_cancelled` deny may be submitted!
        promptKeys.resumePromptWithValidSignature()
        await approvalTask.value

        XCTAssertEqual(door.decisionCalls, 0)
        XCTAssertTrue(store.approvalOutcomes.isEmpty)
    }

    // MARK: - Sol R2 P1 #3: Refresh Preserves 90s Expiry Across Slow & Cancelled Refreshes

    func testRefreshAt89SecondsPreserves90SecondExpiryAcrossSlowAndCancelledRefresh() async throws {
        let clock = LockBox<TimeInterval>(1_000)
        let sleeper = ManualSleeper()
        let platform = ScriptedWorkPlatform()
        let door = ScriptedWorkDoor()
        let keys = SoftwareWorkKeyStore()
        platform.hostsResponse = MobileWorkHostsResponse(revision: 1, hosts: [makeHost(liveness: .online)])

        let store = MobileWorkStore(
            monotonicNow: { clock.get() },
            wallNow: { Date(timeIntervalSince1970: 1_797_140_000) },
            sleep: { duration in try await sleeper.sleep(duration) }
        )
        store.rebind(accountID: "acct-1", ownerPrincipal: ownerID, phoneID: phoneID,
                     platform: platform, door: door, keys: keys)
        await store.refreshHosts()

        let oldRow = makeRow(id: "thr_old", state: .needsYou)
        let freshRow = makeRow(id: "thr_fresh", state: .needsYou)
        door.firstPageQueue = [
            .success(MobileWorkThreadsFirstPageResponse(
                view: "v1:old", counts: MobileWorkThreadCounts(needsYou: 4, running: 1, recent: 0),
                threads: [oldRow], next: nil
            )),
        ]
        await store.refreshThreadsFirstPage(hostID: hostID, group: .needsYou)
        await sleeper.waitForCount(1)
        XCTAssertEqual(store.groupLists[.needsYou]?.rows.map(\.id), ["thr_old"])
        XCTAssertEqual(store.counts.needsYou, 4)

        // Start a slow refresh at age 89s -> original 90s timer MUST NOT be cancelled!
        clock.set(1_089)
        var slowCont: CheckedContinuation<MobileWorkThreadsFirstPageResponse, Error>?
        door.firstPageHandler = { _, _ in
            try await withCheckedThrowingContinuation { cont in slowCont = cont }
        }
        let slowRefresh = Task {
            await store.refreshThreadsFirstPage(hostID: hostID, group: .needsYou)
        }
        await waitUntil { slowCont != nil }
        XCTAssertEqual(sleeper.cancelledCount, 0, "Refresh must not cancel the active 90s expiry timer while old rows stay visible")

        // At age 90s, timer #1 fires while slow refresh is STILL in flight -> old rows & counts MUST clear immediately!
        clock.set(1_090)
        sleeper.fireNext()
        await waitUntil { store.groupLists[.needsYou]?.rows.isEmpty ?? true }
        XCTAssertTrue(store.groupLists[.needsYou]?.rows.isEmpty == true)
        XCTAssertEqual(store.counts, MobileWorkThreadCounts(needsYou: 0, running: 0, recent: 0))
        XCTAssertEqual(store.groupLists[.needsYou]?.state, .loading)

        // Fresh page lands at t=1_092 -> populates fresh rows & schedules timer #2!
        clock.set(1_092)
        slowCont?.resume(returning: MobileWorkThreadsFirstPageResponse(
            view: "v1:fresh", counts: MobileWorkThreadCounts(needsYou: 2, running: 0, recent: 0),
            threads: [freshRow], next: nil
        ))
        await slowRefresh.value
        await sleeper.waitForCount(2)
        XCTAssertEqual(store.groupLists[.needsYou]?.rows.map(\.id), ["thr_fresh"])
        XCTAssertEqual(store.counts.needsYou, 2)

        // Now start another refresh at t=1_180 and CANCEL it -> state recovers from `.loading`,
        // AND original timer #2 STILL expires the snapshot at t=1_182!
        clock.set(1_180)
        var cancelCont: CheckedContinuation<MobileWorkThreadsFirstPageResponse, Error>?
        door.firstPageHandler = { _, _ in
            try await withCheckedThrowingContinuation { cont in cancelCont = cont }
        }
        let cancelledRefresh = Task {
            await store.refreshThreadsFirstPage(hostID: hostID, group: .needsYou)
        }
        await waitUntil { cancelCont != nil }
        cancelledRefresh.cancel()
        cancelCont?.resume(throwing: CancellationError())
        await cancelledRefresh.value
        XCTAssertEqual(store.groupLists[.needsYou]?.state, .live)

        clock.set(1_182)
        sleeper.fireNext()
        await waitUntil { store.groupLists[.needsYou]?.state == .refreshing }
        XCTAssertEqual(store.groupLists[.needsYou]?.state, .refreshing)
        XCTAssertTrue(store.groupLists[.needsYou]?.rows.isEmpty == true)
        XCTAssertEqual(store.counts, MobileWorkThreadCounts(needsYou: 0, running: 0, recent: 0))
    }

    // MARK: - Sol R2 P1 #4: Cancellation Restores Pre-Dispatch State & Reconciles Post-Dispatch State

    func testTransportCancellationRecoversPreDispatchAndReconcilesPostDispatch() async throws {
        let platform = ScriptedWorkPlatform()
        let door = ScriptedWorkDoor()
        let keys = SoftwareWorkKeyStore()
        platform.hostsResponse = MobileWorkHostsResponse(revision: 1, hosts: [makeHost(liveness: .online)])

        let store = MobileWorkStore(wallNow: { Date(timeIntervalSince1970: 1_797_140_020) })
        store.rebind(accountID: "acct-1", ownerPrincipal: ownerID, phoneID: phoneID,
                     platform: platform, door: door, keys: keys)
        await store.refreshHosts()

        // Case A: Cancel approval during challenge fetch (before mutation dispatch) -> retryable, NOT stuck in `.confirming`!
        let appItem = makeApprovalItem(id: "req_cancel_challenge")
        var challengeCont: CheckedContinuation<MobileWorkChallengeResponse, Error>?
        door.challengeHandler = { _, _ in
            try await withCheckedThrowingContinuation { cont in challengeCont = cont }
        }
        let cancelledApp = Task {
            await store.decideApproval(hostID: hostID, threadID: "thr_1", requestItem: appItem,
                                       decision: .allowOnce, userPresenceReason: "Confirm")
        }
        await waitUntil { challengeCont != nil }
        XCTAssertEqual(store.approvalOutcomes["req_cancel_challenge"], .confirming)

        cancelledApp.cancel()
        challengeCont?.resume(throwing: MobileWorkClientFailure.cancelled)
        await cancelledApp.value
        XCTAssertNil(store.approvalOutcomes["req_cancel_challenge"], "Pre-dispatch cancel must restore retryable state")

        // Next tap succeeds!
        door.challengeHandler = nil
        door.challengeResult = .success(MobileWorkChallengeResponse(
            challenge: String(repeating: "z", count: 43),
            evidenceSha256: appItem.evidence!.sha256,
            expiresAt: 1_797_140_140
        ))
        door.decisionResult = .success(.recorded(decision: .allowOnce, at: "2026-12-13T08:00:30Z", delivery: .pending))
        await store.decideApproval(hostID: hostID, threadID: "thr_1", requestItem: appItem,
                                   decision: .allowOnce, userPresenceReason: "Confirm")
        XCTAssertEqual(store.approvalOutcomes["req_cancel_challenge"],
                       .recordedPending(decision: .allowOnce, at: "2026-12-13T08:00:30Z", promptCancelled: false))

        // Case B: Cancel answer DURING submission (post-dispatch), authoritative door says STILL `.pending` -> retryable!
        let qItemPending = makeQuestionItem(id: "req_q_cancel_pending")
        var answerCont: CheckedContinuation<MobileWorkAnswerResponse, Error>?
        door.answerHandler = { _, _ in
            try await withCheckedThrowingContinuation { cont in answerCont = cont }
        }
        door.detailResult = .success(MobileWorkThreadDetailResponse(
            view: "v1:reconcile-1", thread: makeRow(id: "thr_1", state: .needsYou),
            items: [.request(qItemPending)], history: nil, events: sampleCursor, partial: false
        ))
        let cancelledQ1 = Task {
            await store.submitAnswer(hostID: hostID, threadID: "thr_1", requestItem: qItemPending,
                                     answers: ["q1": .selected([0])])
        }
        await waitUntil { answerCont != nil }
        XCTAssertEqual(store.questionOutcomes["req_q_cancel_pending"], .submitting)

        cancelledQ1.cancel()
        answerCont?.resume(throwing: CancellationError())
        await cancelledQ1.value
        XCTAssertNil(store.questionOutcomes["req_q_cancel_pending"], "Reconciled pending request must be retryable")

        // Retry tap succeeds!
        door.answerHandler = nil
        door.answerResult = .success(.recorded(at: "2026-12-13T08:00:35Z", delivery: .pending))
        await store.submitAnswer(hostID: hostID, threadID: "thr_1", requestItem: qItemPending,
                                 answers: ["q1": .selected([0])])
        XCTAssertEqual(store.questionOutcomes["req_q_cancel_pending"], .recordedPending(at: "2026-12-13T08:00:35Z"))

        // Case C: Cancel answer DURING submission, authoritative door says ALREADY `.resolved` (`.delivered`) -> adopts `.delivered`!
        let qItemDelivered = makeQuestionItem(id: "req_q_cancel_delivered")
        let resolvedQItem = MobileWorkRequestItem(
            id: "req_q_cancel_delivered", at: "2026-12-13T08:00:00Z", kind: .question, status: .resolved,
            decision: nil, resolver: .thisPhone, delivery: .delivered, evidence: nil,
            questions: qItemDelivered.questions,
            remote: MobileWorkRemoteActions(allow: false, deny: false, answer: false, reason: nil)
        )
        var answerCont2: CheckedContinuation<MobileWorkAnswerResponse, Error>?
        door.answerHandler = { _, _ in
            try await withCheckedThrowingContinuation { cont in answerCont2 = cont }
        }
        door.detailResult = .success(MobileWorkThreadDetailResponse(
            view: "v1:reconcile-2", thread: makeRow(id: "thr_1", state: .running),
            items: [.request(resolvedQItem)], history: nil, events: sampleCursor, partial: false
        ))
        let cancelledQ2 = Task {
            await store.submitAnswer(hostID: hostID, threadID: "thr_1", requestItem: qItemDelivered,
                                     answers: ["q1": .selected([0])])
        }
        await waitUntil { answerCont2 != nil }
        cancelledQ2.cancel()
        answerCont2?.resume(throwing: MobileWorkClientFailure.cancelled)
        await cancelledQ2.value
        XCTAssertEqual(store.questionOutcomes["req_q_cancel_delivered"], .delivered)
        XCTAssertEqual(store.questionOutcomes["req_q_cancel_delivered"]?.allowsRetry, false)

        // Case D: Cancel approval DURING submission, authoritative detail fails -> `.actionOutcomeUnknown` (never stuck in `.submitting` and never blind retry)!
        let appItemUnknown = makeApprovalItem(id: "req_app_cancel_unknown")
        door.challengeResult = .success(MobileWorkChallengeResponse(
            challenge: String(repeating: "u", count: 43),
            evidenceSha256: appItemUnknown.evidence!.sha256,
            expiresAt: 1_797_140_140
        ))
        var decCont: CheckedContinuation<MobileWorkDecisionResponse, Error>?
        door.decisionHandler = { _, _, _ in
            try await withCheckedThrowingContinuation { cont in decCont = cont }
        }
        door.detailResult = .failure(MobileWorkClientFailure.transportUnavailable)
        let cancelledApp2 = Task {
            await store.decideApproval(hostID: hostID, threadID: "thr_1", requestItem: appItemUnknown,
                                       decision: .allowOnce, userPresenceReason: "Confirm")
        }
        await waitUntil { decCont != nil }
        cancelledApp2.cancel()
        decCont?.resume(throwing: CancellationError())
        await cancelledApp2.value
        XCTAssertEqual(store.approvalOutcomes["req_app_cancel_unknown"], .actionOutcomeUnknown)
        XCTAssertEqual(store.approvalOutcomes["req_app_cancel_unknown"]?.allowsRetry, false)
    }

    // MARK: - Sol R2 P2: Pending Key Wipe Persisted Before First Vault Attempt

    func testWipeForAccountDeletionPersistsPendingMarkerBeforeFirstVaultAttempt() throws {
        let suiteName = "atum.mobile-work.r2-p2-wipe.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let wipeStore = MobileWorkPendingWipeStore(defaults: defaults)
        let store = MobileWorkStore(pendingWipeStore: wipeStore)

        let sawPendingDuringAttempt = LockBox<Bool>(false)
        let vault = InspectingKeyVault { owner in
            sawPendingDuringAttempt.set(wipeStore.isWipePending(for: owner))
            return true
        }
        XCTAssertTrue(store.wipeForAccountDeletion(owner: ownerID.rawValue, vault: vault))
        XCTAssertTrue(sawPendingDuringAttempt.get(), "Owner digest must be persisted before first wipe attempt")
        XCTAssertFalse(store.isKeyWipePending(for: ownerID.rawValue))
    }

    // MARK: - Sol R3 P1 Regression Tests

    func testTaskCancellationRacingSuccessfulPromptRestoresRetryableOutcome() async throws {
        let platform = ScriptedWorkPlatform()
        let door = ScriptedWorkDoor()
        let promptKeys = SuspendingPromptKeyStore()
        platform.hostsResponse = MobileWorkHostsResponse(revision: 1, hosts: [makeHost(liveness: .online)])

        let store = MobileWorkStore(wallNow: { Date(timeIntervalSince1970: 1_797_140_020) })
        store.rebind(accountID: "acct-1", ownerPrincipal: ownerID, phoneID: phoneID,
                     platform: platform, door: door, keys: promptKeys)
        await store.refreshHosts()

        let approvalItem = makeApprovalItem(id: "req_prompt_race_cancel")
        door.challengeResult = .success(MobileWorkChallengeResponse(
            challenge: String(repeating: "r", count: 43),
            evidenceSha256: approvalItem.evidence!.sha256,
            expiresAt: 1_797_140_140
        ))
        door.decisionResult = .success(.recorded(decision: .allowOnce, at: "2026-12-13T08:00:25Z", delivery: .pending))

        let approvalTask = Task {
            await store.decideApproval(hostID: hostID, threadID: "thr_1", requestItem: approvalItem,
                                       decision: .allowOnce, userPresenceReason: "Confirm")
        }
        await promptKeys.waitForPromptStart()
        XCTAssertEqual(store.approvalOutcomes["req_prompt_race_cancel"], .confirming)

        // Cancel the task while fence stays valid, and race a successful signature return!
        approvalTask.cancel()
        await waitUntil { promptKeys.cancellationCallbackFired }
        promptKeys.resumePromptWithValidSignature()
        await approvalTask.value

        XCTAssertEqual(door.decisionCalls, 0)
        XCTAssertNil(store.approvalOutcomes["req_prompt_race_cancel"],
                     "Cancelled prompt racing valid bytes must restore retryable outcome, never stick in .confirming")
    }

    func testPreTransportCancelledReplyAndReconciliationPurposeDeniedAndQuestionTerminalStatuses() async throws {
        let platform = ScriptedWorkPlatform()
        let door = ScriptedWorkDoor()
        let keys = SoftwareWorkKeyStore()
        platform.hostsResponse = MobileWorkHostsResponse(revision: 1, hosts: [makeHost(liveness: .online)])

        let store = MobileWorkStore(wallNow: { Date(timeIntervalSince1970: 1_797_140_020) })
        store.rebind(accountID: "acct-1", ownerPrincipal: ownerID, phoneID: phoneID,
                     platform: platform, door: door, keys: keys)
        await store.refreshHosts()

        // 1. Pre-transport `.cancelled` before dispatchGate runs -> definitely unsent reply restores `.idle` (NOT `.actionOutcomeUnknown`)!
        door.preDispatchCancelReply = true
        await store.sendReply(hostID: hostID, threadID: "thr_1", text: "Unsent reply")
        XCTAssertEqual(store.replyOutcome, .idle)
        door.preDispatchCancelReply = false

        // 2. Question reconciliation maps authoritative `.expired` and `.cancelled` directly (NOT `.actionOutcomeUnknown`)!
        for (reqID, terminalStatus, expectedOutcome) in [
            ("req_q_exp", MobileWorkRequestStatus.expired, MobileWorkQuestionOutcome.expired),
            ("req_q_can", MobileWorkRequestStatus.cancelled, MobileWorkQuestionOutcome.cancelled),
        ] {
            let qItem = makeQuestionItem(id: reqID)
            let terminalItem = MobileWorkRequestItem(
                id: reqID, at: "2026-12-13T08:00:00Z", kind: .question, status: terminalStatus,
                decision: nil, resolver: nil, delivery: nil, evidence: nil,
                questions: qItem.questions,
                remote: MobileWorkRemoteActions(allow: false, deny: false, answer: false, reason: nil)
            )
            var answerCont: CheckedContinuation<MobileWorkAnswerResponse, Error>?
            door.answerHandler = { _, _ in
                try await withCheckedThrowingContinuation { cont in answerCont = cont }
            }
            door.detailResult = .success(MobileWorkThreadDetailResponse(
                view: "v1:reconcile-term", thread: makeRow(id: "thr_1", state: .running),
                items: [.request(terminalItem)], history: nil, events: sampleCursor, partial: false
            ))
            let task = Task {
                await store.submitAnswer(hostID: hostID, threadID: "thr_1", requestItem: qItem,
                                         answers: ["q1": .selected([0])])
            }
            await waitUntil { answerCont != nil }
            task.cancel()
            answerCont?.resume(throwing: CancellationError())
            await task.value
            XCTAssertEqual(store.questionOutcomes[reqID], expectedOutcome)
            XCTAssertEqual(store.questionOutcomes[reqID]?.allowsRetry, false)
        }

        // 3. Reconciliation read hitting `403 purpose_denied` triggers D-3 host-wide invalidation (`.denied`, wipes cached rows & detail)!
        door.answerHandler = nil
        let row1 = makeRow(id: "thr_1", state: .needsYou)
        door.firstPageQueue = [
            .success(MobileWorkThreadsFirstPageResponse(
                view: "v1:cached", counts: MobileWorkThreadCounts(needsYou: 1, running: 0, recent: 0),
                threads: [row1], next: nil
            )),
        ]
        await store.refreshThreadsFirstPage(hostID: hostID, group: .needsYou)
        XCTAssertEqual(store.groupLists[.needsYou]?.rows.count, 1)
        door.detailResult = .success(MobileWorkThreadDetailResponse(
            view: "v1:cached-detail", thread: row1, items: [], history: nil, events: sampleCursor, partial: false
        ))
        await store.openThread(hostID: hostID, threadID: "thr_1")
        XCTAssertEqual(store.detail.state, .live)

        let qItemDenied = makeQuestionItem(id: "req_q_purpose_denied")
        var answerContDenied: CheckedContinuation<MobileWorkAnswerResponse, Error>?
        door.answerHandler = { _, _ in
            try await withCheckedThrowingContinuation { cont in answerContDenied = cont }
        }
        door.detailResult = .failure(MobileWorkClientFailure.door(.simple(.purposeDenied)))
        let deniedTask = Task {
            await store.submitAnswer(hostID: hostID, threadID: "thr_1", requestItem: qItemDenied,
                                     answers: ["q1": .selected([0])])
        }
        await waitUntil { answerContDenied != nil }
        deniedTask.cancel()
        answerContDenied?.resume(throwing: CancellationError())
        await deniedTask.value

        XCTAssertEqual(store.groupLists[.needsYou]?.state, .denied)
        XCTAssertTrue(store.groupLists[.needsYou]?.rows.isEmpty == true)
        XCTAssertEqual(store.detail.state, .denied)
        XCTAssertTrue(store.questionOutcomes.isEmpty)
    }

    func testFailedReplyInThreadANeverLeaksIntoThreadBComposer() async throws {
        let platform = ScriptedWorkPlatform()
        let door = ScriptedWorkDoor()
        let keys = SoftwareWorkKeyStore()
        platform.hostsResponse = MobileWorkHostsResponse(revision: 1, hosts: [makeHost(liveness: .online)])

        let store = MobileWorkStore(wallNow: { Date(timeIntervalSince1970: 1_797_140_020) })
        store.rebind(accountID: "acct-1", ownerPrincipal: ownerID, phoneID: phoneID,
                     platform: platform, door: door, keys: keys)
        await store.refreshHosts()

        let rowA = makeRow(id: "thr_A", state: .running)
        let rowB = makeRow(id: "thr_B", state: .running)
        door.detailResult = .success(MobileWorkThreadDetailResponse(
            view: "v1:detail-A", thread: rowA, items: [], history: nil, events: sampleCursor, partial: false
        ))
        await store.openThread(hostID: hostID, threadID: "thr_A")

        var replyCont: CheckedContinuation<MobileWorkReplyResponse, Error>?
        door.replyHandler = { _, _ in
            try await withCheckedThrowingContinuation { cont in replyCont = cont }
        }
        let sendTask = Task {
            await store.sendReply(hostID: hostID, threadID: "thr_A", text: "Private draft for A")
        }
        await waitUntil { replyCont != nil }
        XCTAssertEqual(store.replyOutcomeTarget, MobileWorkThreadTarget(hostID: hostID, threadID: "thr_A"))

        // Navigate to thread B BEFORE thread A's send fails!
        door.detailResult = .success(MobileWorkThreadDetailResponse(
            view: "v1:detail-B", thread: rowB, items: [], history: nil, events: sampleCursor, partial: false
        ))
        await store.openThread(hostID: hostID, threadID: "thr_B")
        XCTAssertEqual(store.replyOutcome, .idle)
        XCTAssertNil(store.replyOutcomeTarget)

        // Thread A's in-flight reply now fails -> MUST NOT repopulate store.replyOutcome on thread B!
        replyCont?.resume(throwing: MobileWorkClientFailure.transportUnavailable)
        await sendTask.value
        XCTAssertEqual(store.replyOutcome, .idle)
        XCTAssertNil(store.replyOutcomeTarget)
    }

    func testExpiryInvalidatesInFlightReplySoSameThreadReopenCannotRestoreExpiredDraft() async throws {
        let clock = LockBox<TimeInterval>(1_000)
        let sleeper = ManualSleeper()
        let platform = ScriptedWorkPlatform()
        let door = ScriptedWorkDoor()
        let keys = SoftwareWorkKeyStore()
        platform.hostsResponse = MobileWorkHostsResponse(revision: 1, hosts: [makeHost(liveness: .online)])

        let store = MobileWorkStore(
            monotonicNow: { clock.get() },
            wallNow: { Date(timeIntervalSince1970: 1_797_140_020) },
            sleep: { duration in try await sleeper.sleep(duration) }
        )
        store.rebind(accountID: "acct-1", ownerPrincipal: ownerID, phoneID: phoneID,
                     platform: platform, door: door, keys: keys)
        await store.refreshHosts()

        let rowA = makeRow(id: "thr_A", state: .running)
        door.detailResult = .success(MobileWorkThreadDetailResponse(
            view: "v1:detail-A1", thread: rowA, items: [], history: nil, events: sampleCursor, partial: false
        ))
        await store.openThread(hostID: hostID, threadID: "thr_A")
        await sleeper.waitForCount(1)

        var replyCont: CheckedContinuation<MobileWorkReplyResponse, Error>?
        door.replyHandler = { _, _ in
            try await withCheckedThrowingContinuation { cont in replyCont = cont }
        }
        let sendTask = Task {
            await store.sendReply(hostID: hostID, threadID: "thr_A", text: "Expired private draft")
        }
        await waitUntil { replyCont != nil }
        XCTAssertEqual(store.replyOutcome, .sending)

        // 90-second expiry fires -> clears detail AND fences the in-flight reply!
        clock.set(1_090)
        sleeper.fireNext()
        await waitUntil { store.detail.state == .refreshing }
        XCTAssertEqual(store.replyOutcome, .idle)
        XCTAssertNil(store.replyOutcomeTarget)

        // Same thread automatically reloads to `.live`.
        door.detailResult = .success(MobileWorkThreadDetailResponse(
            view: "v1:detail-A2", thread: rowA, items: [], history: nil, events: sampleCursor, partial: false
        ))
        await store.openThread(hostID: hostID, threadID: "thr_A")
        XCTAssertEqual(store.detail.state, .live)

        // Pre-expiry in-flight reply now fails -> MUST NOT restore expired preservedText!
        replyCont?.resume(throwing: MobileWorkClientFailure.transportUnavailable)
        await sendTask.value
        XCTAssertEqual(store.replyOutcome, .idle)
        XCTAssertNil(store.replyOutcomeTarget)
    }

    private func waitUntil(timeoutMilliseconds: Int = 2_000, _ condition: () -> Bool) async {
        for attempt in 0..<(timeoutMilliseconds / 5 + 20) {
            if condition() { return }
            if attempt < 20 {
                await Task.yield()
            } else {
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
        }
    }

    private func makeRow(id: String, state: MobileWorkRowState) -> MobileWorkThreadRow {
        MobileWorkThreadRow(
            id: id, title: "Fix parser", project: "personal-app", branch: "main",
            state: state, steps: 4, elapsedMs: 12_000, updatedAt: "2026-12-13T08:00:00Z",
            diff: nil,
            pending: state == .needsYou ? MobileWorkRowPending(id: "req_1", kind: .approval, createdAt: "2026-12-13T08:00:00Z") : nil,
            pendingCount: state == .needsYou ? 1 : 0
        )
    }
}

private final class LockBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func get() -> Value { lock.withLock { value } }
    func set(_ newValue: Value) { lock.withLock { value = newValue } }
    func modify(_ body: (inout Value) -> Void) { lock.withLock { body(&value) } }
}

private final class ManualSleeper: @unchecked Sendable {
    private struct Entry {
        let id: UUID
        var continuation: CheckedContinuation<Void, Error>?
    }
    private let lock = NSLock()
    private var entries: [Entry] = []
    private var durations: [TimeInterval] = []
    private var cancelled: Int = 0

    var recordedDurations: [TimeInterval] { lock.withLock { durations } }
    var cancelledCount: Int { lock.withLock { cancelled } }

    func sleep(_ duration: TimeInterval) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let alreadyCancelled = Task.isCancelled
                if alreadyCancelled {
                    lock.withLock {
                        durations.append(duration)
                        cancelled += 1
                    }
                    cont.resume(throwing: CancellationError())
                    return
                }
                lock.withLock {
                    durations.append(duration)
                    entries.append(Entry(id: id, continuation: cont))
                }
            }
        } onCancel: {
            let cont: CheckedContinuation<Void, Error>? = lock.withLock {
                guard let idx = entries.firstIndex(where: { $0.id == id }) else { return nil }
                let c = entries[idx].continuation
                entries.remove(at: idx)
                cancelled += 1
                return c
            }
            cont?.resume(throwing: CancellationError())
        }
    }

    func fireNext() {
        let cont: CheckedContinuation<Void, Error>? = lock.withLock {
            guard !entries.isEmpty else { return nil }
            return entries.removeFirst().continuation
        }
        cont?.resume()
    }

    func waitForCount(_ count: Int) async {
        for attempt in 0..<420 {
            if recordedDurations.count >= count { return }
            if attempt < 20 {
                await Task.yield()
            } else {
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
        }
    }
}

private final class SuspendingPromptKeyStore: AsyncCancellablePhoneApprovalKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private let identityKey = P256.Signing.PrivateKey()
    private let approvalKey = P256.Signing.PrivateKey()
    private var promptContinuation: CheckedContinuation<Data, Error>?
    private var promptBytes: Data?
    private var _promptStarted = false
    private var _ranOnMainThread = true
    private var _cancellationCallbackFired = false

    var ranOnMainThread: Bool { lock.withLock { _ranOnMainThread } }
    var cancellationCallbackFired: Bool { lock.withLock { _cancellationCallbackFired } }

    func create(_ role: PhoneKeyRole) throws {}
    func remove(_ role: PhoneKeyRole) throws {}

    func publicKey(_ role: PhoneKeyRole) throws -> Data {
        switch role {
        case .identity: return identityKey.publicKey.derRepresentation
        case .approval: return approvalKey.publicKey.derRepresentation
        }
    }

    func sign(_ bytes: Data, role: PhoneKeyRole, reason: String) throws -> Data {
        let key = (role == .identity) ? identityKey : approvalKey
        return try key.signature(for: bytes).rawRepresentation
    }

    private nonisolated static func checkMainThread() -> Bool {
        Thread.isMainThread
    }

    func signAsync(
        _ bytes: Data,
        role: PhoneKeyRole,
        reason: String,
        cancellation: PhoneApprovalCancellationHandle
    ) async throws -> Data {
        if role == .identity {
            return try sign(bytes, role: role, reason: reason)
        }
        return try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                let isMain = Self.checkMainThread()
                self.lock.withLock {
                    self._ranOnMainThread = isMain
                    self._promptStarted = true
                    self.promptBytes = bytes
                }
                cancellation.setOnCancel {
                    self.lock.withLock { self._cancellationCallbackFired = true }
                }
                return try await withCheckedThrowingContinuation { cont in
                    self.lock.withLock { self.promptContinuation = cont }
                }
            }.value
        } onCancel: {
            cancellation.cancel()
        }
    }

    func waitForPromptStart() async {
        for attempt in 0..<420 {
            let started = lock.withLock { _promptStarted && promptContinuation != nil }
            if started { return }
            if attempt < 20 {
                await Task.yield()
            } else {
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
        }
    }

    func resumePromptWithValidSignature() {
        let (cont, bytes) = lock.withLock { () -> (CheckedContinuation<Data, Error>?, Data?) in
            let c = promptContinuation
            promptContinuation = nil
            return (c, promptBytes)
        }
        guard let cont, let bytes else { return }
        do {
            cont.resume(returning: try approvalKey.signature(for: bytes).rawRepresentation)
        } catch {
            cont.resume(throwing: error)
        }
    }
}

private final class InspectingKeyVault: PhoneApprovalKeyVault, @unchecked Sendable {
    private let keyStore = SoftwareWorkKeyStore()
    private let onWipe: @Sendable (String) -> Bool
    init(onWipe: @escaping @Sendable (String) -> Bool) { self.onWipe = onWipe }
    func store(for namespace: PhoneKeyNamespace) -> PhoneApprovalKeyStore { keyStore }
    func keysExist(for namespace: PhoneKeyNamespace) -> Bool { true }
    func wipe(owner: String) -> Bool { onWipe(owner) }
}
