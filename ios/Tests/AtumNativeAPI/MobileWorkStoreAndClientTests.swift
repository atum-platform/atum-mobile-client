import CryptoKit
import Foundation
import XCTest
@testable import AtumNativeAPI

// MARK: - Test Doubles (Software P-256 Keys & Scripted Platform / Door APIs)

private final class SoftwareWorkKeyStore: PhoneApprovalKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var identityKey = P256.Signing.PrivateKey()
    private var approvalKey = P256.Signing.PrivateKey()
    var cancelApprovalPrompt = false
    var signedRoles: [PhoneKeyRole] = []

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
        try lock.withLock {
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
    var hostsResponse: MobileWorkHostsResponse?
    var hostsDelay: Duration = .zero
    var mintEndpoint = "https://mac-a.work-tunnel.atum.test"
    var mintOwner = try! NativeID("22222222-2222-4222-8222-222222222222")
    var mintEnv = try! NativeID("33333333-3333-4333-8333-333333333333")
    var mintNow: Int64 = 1_797_140_000
    var mintCalls = 0

    @MainActor func fetchWorkCapabilities(
        account: OIDCRestoredAccount?, dispatchGate: @escaping NativeDispatchGate
    ) async throws -> MobileWorkNativeMeResponse {
        guard dispatchGate() else { throw NativeDispatchBlocked() }
        guard let meResponse else { throw MobileWorkClientFailure.transportUnavailable }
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
        if hostsDelay > .zero { try await Task.sleep(for: hostsDelay) }
        guard let hostsResponse else { throw MobileWorkClientFailure.transportUnavailable }
        return hostsResponse
    }

    @MainActor func mintWorkPhoneAssertion(
        phoneID: NativeID, request: MobileWorkMintRequest, dispatchGate: @escaping NativeDispatchGate
    ) async throws -> MobileWorkMintResponse {
        guard dispatchGate() else { throw NativeDispatchBlocked() }
        mintCalls += 1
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
            "mac": ["id": request.deviceServiceId.rawValue, "epoch": 3, "route": 7],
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
        return try firstPageQueue.removeFirst().get()
    }

    @MainActor func threadsNextPage(
        endpoint: String, assertion: String, group: MobileWorkThreadGroup, cursor: String,
        dispatchGate: NativeDispatchGate
    ) async throws -> MobileWorkThreadsNextPageResponse {
        guard dispatchGate() else { throw NativeDispatchBlocked() }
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
        return try eventsQueue.removeFirst().get()
    }

    @MainActor func sendReply(
        endpoint: String, assertion: String, threadID: String, request: MobileWorkReplyRequest,
        dispatchGate: NativeDispatchGate
    ) async throws -> MobileWorkReplyResponse {
        guard dispatchGate() else { throw NativeDispatchBlocked() }
        recordedReplies.append(request)
        return try replyResult!.get()
    }

    @MainActor func submitAnswer(
        endpoint: String, assertion: String, threadID: String, requestID: String, wireBody: Data,
        dispatchGate: NativeDispatchGate
    ) async throws -> MobileWorkAnswerResponse {
        guard dispatchGate() else { throw NativeDispatchBlocked() }
        recordedAnswerBodies.append(wireBody)
        return try answerResult!.get()
    }

    @MainActor func requestChallenge(
        endpoint: String, assertion: String, threadID: String, requestID: String, dispatchGate: NativeDispatchGate
    ) async throws -> MobileWorkChallengeResponse {
        guard dispatchGate() else { throw NativeDispatchBlocked() }
        challengeCalls += 1
        return try challengeResult!.get()
    }

    @MainActor func submitDecision(
        endpoint: String, assertion: String, threadID: String, requestID: String,
        request: MobileWorkDecisionRequest, dispatchGate: NativeDispatchGate
    ) async throws -> MobileWorkDecisionResponse {
        guard dispatchGate() else { throw NativeDispatchBlocked() }
        decisionCalls += 1
        recordedDecisions.append(request)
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

    // MARK: - Helpers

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
