import Foundation
import XCTest
@testable import AtumNativeAPI

// MARK: - Deterministic URLProtocol Stub

private final class WorkMobileSyncStubURLProtocol: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?

    static func install(_ newHandler: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)) {
        lock.withLock { handler = newHandler }
    }

    static func clear() {
        lock.withLock { handler = nil }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let current = Self.lock.withLock { Self.handler }
        guard let current else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        var requestCopy = request
        if requestCopy.httpBody == nil, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count > 0 { data.append(buffer, count: count) } else { break }
            }
            requestCopy.httpBody = data
        }
        do {
            let (response, data) = try current(requestCopy)
            if (300..<400).contains(response.statusCode),
               let location = response.value(forHTTPHeaderField: "Location"),
               let redirectURL = URL(string: location, relativeTo: requestCopy.url)?.absoluteURL {
                client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: redirectURL), redirectResponse: response)
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty {
                client?.urlProtocol(self, didLoad: data)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

// MARK: - Scripted Test Doubles for Store Tests

private final class ScriptedMobileSyncPlatform: WorkMobileSyncPlatformAPI, @unchecked Sendable {
    var hostsResult: Result<WorkMobileSyncHostsResponse, any Error> = .success(
        WorkMobileSyncHostsResponse(revision: "rev-1", hosts: [])
    )
    var assertionHandler: (@MainActor (String) async throws -> WorkMobileSyncAssertionResponse)?
    var hostsCalls = 0
    var mintCalls = 0

    @MainActor func fetchWorkMobileSyncHosts(
        dispatchGate: @escaping NativeDispatchGate
    ) async throws -> WorkMobileSyncHostsResponse {
        guard dispatchGate() else { throw WorkMobileSyncError.cancelled }
        hostsCalls += 1
        return try hostsResult.get()
    }

    @MainActor func mintWorkMobileSyncAssertion(
        targetDeviceServiceId: String,
        dispatchGate: @escaping NativeDispatchGate
    ) async throws -> WorkMobileSyncAssertionResponse {
        guard dispatchGate() else { throw WorkMobileSyncError.cancelled }
        mintCalls += 1
        if let assertionHandler {
            return try await assertionHandler(targetDeviceServiceId)
        }
        return WorkMobileSyncAssertionResponse(
            assertion: "synthetic-assertion-\(mintCalls)",
            expiresAt: 1_797_775_890,
            endpoint: "https://\(targetDeviceServiceId).atumplatform.com",
            environmentId: "env-\(targetDeviceServiceId)",
            targetDeviceServiceId: targetDeviceServiceId,
            targetEnrollmentEpoch: 1,
            targetRouteEpoch: 1
        )
    }
}

private final class ScriptedMobileSyncTunnel: WorkMobileSyncTunnelAPI, @unchecked Sendable {
    var exchangeCalls = 0
    var browserSessionCalls = 0
    var exchangeHandler: (@MainActor (URL, String) async throws -> WorkMobileSyncExchangeResponse)?

    @MainActor func exchangeDesktopPeer(
        originURL: URL,
        assertion: String,
        dispatchGate: @escaping NativeDispatchGate
    ) async throws -> WorkMobileSyncExchangeResponse {
        guard dispatchGate() else { throw WorkMobileSyncError.cancelled }
        exchangeCalls += 1
        if let exchangeHandler {
            return try await exchangeHandler(originURL, assertion)
        }
        return WorkMobileSyncExchangeResponse(
            bootstrapToken: "bt-\(exchangeCalls)",
            environmentId: "env-\(originURL.host!.split(separator: ".")[0])",
            expiresAtMs: 1_797_778_800_000
        )
    }

    @MainActor func establishBrowserSession(
        originURL: URL,
        bootstrapToken: String,
        dispatchGate: @escaping NativeDispatchGate
    ) async throws -> WorkMobileSyncCookies {
        guard dispatchGate() else { throw WorkMobileSyncError.cancelled }
        browserSessionCalls += 1
        return try WorkMobileSyncCookies(headers: [
            "Set-Cookie": "t3_session=session-\(browserSessionCalls); HttpOnly; Path=/; SameSite=Lax; Secure"
        ], originURL: originURL)
    }
}

// MARK: - Tests

@available(macOS 14.0, *)
final class WorkMobileSyncTests: XCTestCase {
    override func tearDown() {
        WorkMobileSyncStubURLProtocol.clear()
        super.tearDown()
    }

    // MARK: 1. Decoding Fixtures

    func testDecodeHostsFixtureWithOnlineSleepingAndOfflineNilFields() throws {
        let json = """
        {
          "revision": "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08",
          "hosts": [
            {
              "deviceServiceId": "11111111-1111-4111-8111-111111111111",
              "displayName": "Work MacBook Air",
              "enrollmentEpoch": 1,
              "livenessState": "online",
              "lastSeenAt": "2026-12-20T14:00:00.000Z",
              "reachable": true,
              "endpoint": "https://mac-air.atumplatform.com",
              "environmentId": "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
              "routeEpoch": 1,
              "expiresAtMs": 1797778800000
            },
            {
              "deviceServiceId": "22222222-2222-4222-8222-222222222222",
              "displayName": "Studio Mac",
              "enrollmentEpoch": 2,
              "livenessState": "sleeping",
              "lastSeenAt": "2026-12-20T13:30:00.000Z",
              "reachable": false,
              "endpoint": null,
              "environmentId": null,
              "routeEpoch": null,
              "expiresAtMs": null
            },
            {
              "deviceServiceId": "33333333-3333-4333-8333-333333333333",
              "displayName": "Old Mac",
              "enrollmentEpoch": 1,
              "livenessState": "offline",
              "reachable": false
            }
          ]
        }
        """
        let decoded = try JSONDecoder().decode(WorkMobileSyncHostsResponse.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.revision, "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08")
        XCTAssertEqual(decoded.hosts.count, 3)
        XCTAssertTrue(decoded.hosts[0].isOnlineAndReachable)
        XCTAssertEqual(decoded.hosts[0].endpoint, "https://mac-air.atumplatform.com")
        XCTAssertEqual(decoded.hosts[0].expiresAtMs, 1_797_778_800_000)

        XCTAssertEqual(decoded.hosts[1].livenessState, .sleeping)
        XCTAssertFalse(decoded.hosts[1].isOnlineAndReachable)
        XCTAssertNil(decoded.hosts[1].endpoint)
        XCTAssertNil(decoded.hosts[1].environmentId)
        XCTAssertNil(decoded.hosts[1].routeEpoch)
        XCTAssertNil(decoded.hosts[1].expiresAtMs)

        XCTAssertEqual(decoded.hosts[2].livenessState, .offline)
        XCTAssertNil(decoded.hosts[2].lastSeenAt)
        XCTAssertFalse(decoded.hosts[2].reachable)
    }

    func testDecodeAssertionAndExchangeAndRedactedDescriptions() throws {
        let assertionJSON = """
        {
          "assertion": "synthetic-assertion-secret-value",
          "expiresAt": 1797775890,
          "endpoint": "https://mac-air.atumplatform.com",
          "environmentId": "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
          "targetDeviceServiceId": "11111111-1111-4111-8111-111111111111",
          "targetEnrollmentEpoch": 1,
          "targetRouteEpoch": 1
        }
        """
        let assertion = try JSONDecoder().decode(WorkMobileSyncAssertionResponse.self, from: Data(assertionJSON.utf8))
        XCTAssertEqual(assertion.targetDeviceServiceId, "11111111-1111-4111-8111-111111111111")
        XCTAssertFalse(assertion.description.contains("synthetic-assertion-secret-value"))
        XCTAssertFalse(assertion.debugDescription.contains("synthetic-assertion-secret-value"))

        let exchangeJSON = """
        {
          "bootstrapToken": "top-secret-bootstrap-token",
          "environmentId": "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
          "expiresAtMs": 1797778800000
        }
        """
        let exchange = try JSONDecoder().decode(WorkMobileSyncExchangeResponse.self, from: Data(exchangeJSON.utf8))
        XCTAssertEqual(exchange.bootstrapToken, "top-secret-bootstrap-token")
        XCTAssertFalse(exchange.description.contains("top-secret-bootstrap-token"))
        XCTAssertFalse(exchange.debugDescription.contains("top-secret-bootstrap-token"))
    }

    // MARK: 2. Endpoint Validator

    func testEndpointValidatorAcceptsValidSubdomainsAndRejectsUnsafeInputs() throws {
        let normalized = try WorkMobileSyncEndpointValidator.validatedOriginURL(from: "https://ABC-123.atumplatform.com/")
        XCTAssertEqual(normalized.absoluteString, "https://abc-123.atumplatform.com")

        let nested = try WorkMobileSyncEndpointValidator.validatedOriginURL(from: "https://mac.tunnel.atumplatform.com")
        XCTAssertEqual(nested.absoluteString, "https://mac.tunnel.atumplatform.com")

        let invalidEndpoints = [
            "",
            "http://abc.atumplatform.com",
            "https://atumplatform.com",
            "https://.atumplatform.com",
            "https://evilatumplatform.com",
            "https://abc.atumplatform.com.evil.com",
            "https://user:pass" + "@abc.atumplatform.com",
            "https://abc.atumplatform.com:8443",
            "https://abc.atumplatform.com:",
            "https://abc.atumplatform.com:443",
            "https://a.-b.atumplatform.com",
            "https://a-.b.atumplatform.com",
            "https://%61bc.atumplatform.com",
            "https://abc.atumplatform.com/%2F",
            "https://abc.atumplatform.com//",
            "https://abc.atumplatform.com/api",
            "https://abc.atumplatform.com?foo=bar",
            "https://abc.atumplatform.com#frag",
            "https://-bad.atumplatform.com",
            "https://bad-.atumplatform.com",
            "https://a..b.atumplatform.com",
            " https://abc.atumplatform.com",
        ]
        for raw in invalidEndpoints {
            XCTAssertThrowsError(try WorkMobileSyncEndpointValidator.validatedOriginURL(from: raw),
                                 "Expected rejection for \(raw)") { error in
                XCTAssertEqual(error as? WorkMobileSyncError, .invalidEndpoint)
            }
        }

        for raw in ["https://abc-123.atumplatform.com:443/", "https://abc-123.atumplatform.com:8443/",
                    "https://abc-123.atumplatform.com.evil.com/", "https://user" + "@abc-123.atumplatform.com/",
                    "javascript:alert(1)", "file:///pair", "https://abc-123.atumplatform.com:/"] {
            XCTAssertFalse(WorkMobileSyncEndpointValidator.isSameOrigin(try XCTUnwrap(URL(string: raw)),
                                                                        origin: normalized), raw)
        }
        XCTAssertTrue(WorkMobileSyncEndpointValidator.isSameOrigin(
            URL(string: "https://abc-123.atumplatform.com/threads/42")!, origin: normalized
        ))
        XCTAssertFalse(WorkMobileSyncEndpointValidator.isSameOrigin(
            URL(string: "https://other.atumplatform.com/")!, origin: normalized
        ))
        XCTAssertFalse(WorkMobileSyncEndpointValidator.isSameOrigin(
            URL(string: "http://abc-123.atumplatform.com/")!, origin: normalized
        ))
    }

    // MARK: 3. NativeDomainClient Platform Routes & Error Codes

    @MainActor
    func testPlatformHostsAndAssertionRequestsAndErrorCodeMapping() async throws {
        let client = NativeDomainClient(
            testAuthorization: { forceRefresh in forceRefresh ? "refreshed-token" : "initial-token" },
            protocolClasses: [WorkMobileSyncStubURLProtocol.self]
        )

        WorkMobileSyncStubURLProtocol.install { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.atumplatform.com/api/matrix/v1/work/mobile-sync/hosts")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer initial-token")
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Origin"))
            XCTAssertNil(request.value(forHTTPHeaderField: "x-atum-work-phone-contract"))
            let body = Data("""
            {"revision":"rev-abc","hosts":[{"deviceServiceId":"11111111-1111-4111-8111-111111111111","displayName":"Mac Air","enrollmentEpoch":1,"livenessState":"online","reachable":true,"endpoint":"https://mac-air.atumplatform.com","environmentId":"env-1","routeEpoch":1,"expiresAtMs":1797778800000}]}
            """.utf8)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json", "Cache-Control": "no-store"]
            )!
            return (response, body)
        }

        let hostsResponse = try await client.fetchWorkMobileSyncHosts()
        XCTAssertEqual(hostsResponse.revision, "rev-abc")
        XCTAssertEqual(hostsResponse.hosts.count, 1)

        WorkMobileSyncStubURLProtocol.install { request in
            XCTAssertEqual(request.url?.absoluteString, "https://api.atumplatform.com/api/matrix/v1/work/mobile-sync/assertion")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer initial-token")
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Origin"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            let decodedBody = try JSONDecoder().decode([String: String].self, from: request.httpBody ?? Data())
            XCTAssertEqual(decodedBody["targetDeviceServiceId"], "11111111-1111-4111-8111-111111111111")
            let body = Data("""
            {"assertion":"jwt-ok","expiresAt":1797775890,"endpoint":"https://mac-air.atumplatform.com","environmentId":"env-1","targetDeviceServiceId":"11111111-1111-4111-8111-111111111111","targetEnrollmentEpoch":1,"targetRouteEpoch":1}
            """.utf8)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, body)
        }

        let assertion = try await client.mintWorkMobileSyncAssertion(targetDeviceServiceId: "11111111-1111-4111-8111-111111111111")
        XCTAssertEqual(assertion.assertion, "jwt-ok")

        let errorCases: [(Int, String, WorkMobileSyncServerErrorCode)] = [
            (400, "invalid", .invalid),
            (401, "unauthenticated", .unauthenticated),
            (403, "capability_off", .capabilityOff),
            (403, "caller_denied", .callerDenied),
            (403, "company_host_restricted", .companyHostRestricted),
            (404, "target_unknown", .targetUnknown),
            (409, "target_offline", .targetOffline),
            (409, "target_unavailable", .targetUnavailable),
            (429, "rate_limited", .rateLimited),
            (503, "unavailable", .unavailable),
            (503, "signer_unavailable", .signerUnavailable),
        ]
        for (status, code, expected) in errorCases {
            WorkMobileSyncStubURLProtocol.install { request in
                let response = HTTPURLResponse(
                    url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                )!
                return (response, Data("{\"error\":\"\(code)\"}".utf8))
            }
            do {
                _ = try await client.mintWorkMobileSyncAssertion(targetDeviceServiceId: "11111111-1111-4111-8111-111111111111")
                XCTFail("Expected error for status \(status) \(code)")
            } catch let error as WorkMobileSyncError {
                XCTAssertEqual(error, .server(expected), "Mismatch for \(status) \(code)")
            }
        }
    }

    // MARK: 4. Direct Tunnel Exchange, Browser Session Cookie Extraction, and Redirect Refusal

    @MainActor
    func testDirectTunnelExchangeAndBrowserSessionCookieExtractionAndRedirectRefusal() async throws {
        let tunnelClient = WorkMobileSyncClient(protocolClasses: [WorkMobileSyncStubURLProtocol.self])
        let origin = try WorkMobileSyncEndpointValidator.validatedOriginURL(from: "https://mac-air.atumplatform.com")

        WorkMobileSyncStubURLProtocol.install { request in
            XCTAssertEqual(request.url?.absoluteString, "https://mac-air.atumplatform.com/api/atum/desktop-peer/exchange")
            XCTAssertEqual(request.httpMethod, "POST")
            let body = try JSONDecoder().decode([String: String].self, from: request.httpBody ?? Data())
            XCTAssertEqual(body, ["assertion": "jwt-123"])
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, Data(#"{"bootstrapToken":"bt-xyz","environmentId":"env-1","expiresAtMs":1797778800000}"#.utf8))
        }

        let exchange = try await tunnelClient.exchangeDesktopPeer(originURL: origin, assertion: "jwt-123")
        XCTAssertEqual(exchange.bootstrapToken, "bt-xyz")

        // Browser session returning 204 with Set-Cookie must extract cookie without leaking to shared storage.
        let sharedCountBefore = HTTPCookieStorage.shared.cookies(for: origin)?.count ?? 0
        WorkMobileSyncStubURLProtocol.install { request in
            XCTAssertEqual(request.url?.absoluteString, "https://mac-air.atumplatform.com/api/auth/browser-session")
            XCTAssertEqual(request.httpMethod, "POST")
            let body = try JSONDecoder().decode([String: String].self, from: request.httpBody ?? Data())
            XCTAssertEqual(body, ["credential": "bt-xyz"])
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 204, httpVersion: "HTTP/1.1",
                headerFields: ["Set-Cookie": "t3_session=abc123; HttpOnly; Path=/; SameSite=Lax; Secure"]
            )!
            return (response, Data())
        }

        let cookieHeaders = try await tunnelClient.establishBrowserSession(originURL: origin, bootstrapToken: "bt-xyz")
        let cookies = cookieHeaders.cookies
        XCTAssertEqual(cookies.count, 1)
        XCTAssertEqual(cookies[0].name, "t3_session")
        XCTAssertEqual(cookies[0].value, "abc123")
        XCTAssertTrue(cookies[0].isSecure)
        XCTAssertTrue(cookies[0].isHTTPOnly)
        XCTAssertEqual(cookies[0].path, "/")
        XCTAssertEqual(HTTPCookieStorage.shared.cookies(for: origin)?.count ?? 0, sharedCountBefore)

        // Redirect must be strictly refused.
        WorkMobileSyncStubURLProtocol.install { request in
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 302, httpVersion: "HTTP/1.1",
                headerFields: ["Location": "https://evil.example.com/steal"]
            )!
            return (response, Data())
        }
        do {
            _ = try await tunnelClient.exchangeDesktopPeer(originURL: origin, assertion: "jwt-123")
            XCTFail("Expected redirectRefused")
        } catch let error as WorkMobileSyncError {
            XCTAssertEqual(error, .redirectRefused)
        }
    }

    func testOnlyLiveHostScopedWorkCookiesSurviveFoldedFields() throws {
        let origin = try XCTUnwrap(URL(string: "https://air.atumplatform.com"))
        let flags = "Path=/; Secure; HttpOnly; SameSite=Lax"
        let expiry = "Expires=Wed, 21 Oct 2037 07:28:00 GMT"
        let cookies = try WorkMobileSyncCookies(headers: [
            "set-cookie": "other=ignored; \(expiry); \(flags), t3_session_3773=secret; \(expiry); \(flags)",
            "Set-Cookie": "t3_session_abcdef123456=second; \(flags), t3_session=; Max-Age=0; \(flags)"
        ], originURL: origin)
        XCTAssertEqual(Set(cookies.cookies.map(\.name)), ["t3_session_3773", "t3_session_abcdef123456"])
        XCTAssertTrue(cookies.cookies.allSatisfy { $0.domain == origin.host && $0.path == "/" })
        XCTAssertFalse(String(reflecting: cookies).contains("secret"))
        for invalid in ["other=secret; \(flags)", "t3_session=; \(flags)",
                        "t3_session=secret; Domain=.atumplatform.com; \(flags)",
                        "t3_session=secret; Domain=air.atumplatform.com; \(flags)",
                        "t3_session=secret; HttpOnly; Secure; SameSite=Lax; Path=/api",
                        "t3_session=secret; Path=/; HttpOnly; SameSite=Lax",
                        "t3_session=secret; Path=/; Secure; SameSite=Lax",
                        "t3_session=secret; Path=/; Secure; HttpOnly; SameSite=None",
                        "t3_session=secret; Expires=Thu, 01 Jan 1970 00:00:00 GMT; \(flags)"] {
            XCTAssertThrowsError(try WorkMobileSyncCookies(headers: ["Set-Cookie": invalid], originURL: origin)) {
                XCTAssertEqual($0 as? WorkMobileSyncError, .missingSessionCookie)
            }
        }
    }

    @MainActor
    func testWrongDeviceOrEnvironmentStopsBeforeNextCredential() async {
        let platform = ScriptedMobileSyncPlatform()
        let tunnel = ScriptedMobileSyncTunnel()
        platform.hostsResult = .success(.init(revision: "r1", hosts: [
            .init(deviceServiceId: "mac-a", displayName: "Mac", enrollmentEpoch: 1,
                  livenessState: .online, reachable: true)
        ]))
        let store = WorkMobileSyncStore(tunnel: tunnel)
        store.bind(accountID: "@owner:atum.test", platform: platform)
        platform.assertionHandler = { _ in
            .init(assertion: "secret", expiresAt: 1, endpoint: "https://mac-b.atumplatform.com",
                  environmentId: "env-b", targetDeviceServiceId: "mac-b",
                  targetEnrollmentEpoch: 1, targetRouteEpoch: 1)
        }
        await store.loadAndConnect()
        XCTAssertEqual(store.phase, .failed(.invalidResponse))
        XCTAssertEqual(tunnel.exchangeCalls, 0)
        platform.assertionHandler = nil
        tunnel.exchangeHandler = { _, _ in
            .init(bootstrapToken: "token", environmentId: "env-b", expiresAtMs: 1)
        }
        await store.reload()
        XCTAssertEqual(store.phase, .failed(.invalidResponse))
        XCTAssertEqual(tunnel.browserSessionCalls, 0)
    }

    @MainActor
    func testCancelledRequestLeavesRetryAvailable() async {
        let platform = ScriptedMobileSyncPlatform()
        platform.hostsResult = .failure(WorkMobileSyncError.cancelled)
        let store = WorkMobileSyncStore(tunnel: ScriptedMobileSyncTunnel())
        store.bind(accountID: "@owner:atum.test", platform: platform)
        await store.loadAndConnect()
        XCTAssertEqual(store.phase, .failed(.cancelled))
        platform.hostsResult = .success(.init(revision: "r", hosts: []))
        await store.reload()
        XCTAssertEqual(store.phase, .noHosts)
    }

    // MARK: 5. Store Behavior Tests

    @MainActor
    func testStoreAutoSelectsFirstReachableOnlineMac() async {
        let platform = ScriptedMobileSyncPlatform()
        let tunnel = ScriptedMobileSyncTunnel()
        platform.hostsResult = .success(WorkMobileSyncHostsResponse(revision: "r1", hosts: [
            WorkMobileSyncHost(deviceServiceId: "mac-sleep", displayName: "Sleeping Mac",
                               enrollmentEpoch: 1, livenessState: .sleeping, reachable: false),
            WorkMobileSyncHost(deviceServiceId: "mac-online", displayName: "Online Mac",
                               enrollmentEpoch: 1, livenessState: .online, reachable: true,
                               endpoint: "https://mac-online.atumplatform.com"),
        ]))
        let store = WorkMobileSyncStore(tunnel: tunnel)
        store.bind(accountID: "@owner:atum.test", platform: platform)

        await store.loadAndConnect()

        XCTAssertEqual(store.selectedHostID, "mac-online")
        guard case let .ready(session) = store.phase else {
            return XCTFail("Expected .ready, got \(store.phase)")
        }
        XCTAssertEqual(session.hostID, "mac-online")
        XCTAssertEqual(session.originURL.absoluteString, "https://mac-online.atumplatform.com")
        XCTAssertEqual(session.makeCookies().first?.name, "t3_session")
    }

    @MainActor
    func testStoreMacSwitchCancelsStaleInFlightHandshake() async {
        let platform = ScriptedMobileSyncPlatform()
        let tunnel = ScriptedMobileSyncTunnel()
        platform.hostsResult = .success(WorkMobileSyncHostsResponse(revision: "r1", hosts: [
            WorkMobileSyncHost(deviceServiceId: "mac-a", displayName: "Mac A",
                               enrollmentEpoch: 1, livenessState: .online, reachable: true,
                               endpoint: "https://mac-a.atumplatform.com"),
            WorkMobileSyncHost(deviceServiceId: "mac-b", displayName: "Mac B",
                               enrollmentEpoch: 1, livenessState: .online, reachable: true,
                               endpoint: "https://mac-b.atumplatform.com"),
        ]))

        var releaseMacA: CheckedContinuation<Void, Never>?
        platform.assertionHandler = { targetID in
            if targetID == "mac-a" {
                await withCheckedContinuation { continuation in
                    releaseMacA = continuation
                }
            }
            return WorkMobileSyncAssertionResponse(
                assertion: "jwt-\(targetID)",
                expiresAt: 1_797_775_890,
                endpoint: "https://\(targetID).atumplatform.com",
                environmentId: "env-\(targetID)",
                targetDeviceServiceId: targetID,
                targetEnrollmentEpoch: 1,
                targetRouteEpoch: 1
            )
        }

        let store = WorkMobileSyncStore(tunnel: tunnel)
        store.bind(accountID: "@owner:atum.test", platform: platform)

        let loadTask = Task { await store.loadAndConnect() }
        while releaseMacA == nil {
            await Task.yield()
        }

        // Switch to Mac B while Mac A's handshake is suspended.
        await store.selectHost("mac-b")
        // Now release stale Mac A completion — it must NOT overwrite Mac B!
        releaseMacA?.resume()
        await loadTask.value

        XCTAssertEqual(store.selectedHostID, "mac-b")
        guard case let .ready(session) = store.phase else {
            return XCTFail("Expected .ready for mac-b, got \(store.phase)")
        }
        XCTAssertEqual(session.hostID, "mac-b")
        XCTAssertEqual(store.activeSession?.hostID, "mac-b")
    }

    @MainActor
    func testStoreAccountResetWipesStateAndRejectsStaleCompletion() async {
        let platform = ScriptedMobileSyncPlatform()
        let tunnel = ScriptedMobileSyncTunnel()
        platform.hostsResult = .success(WorkMobileSyncHostsResponse(revision: "r1", hosts: [
            WorkMobileSyncHost(deviceServiceId: "mac-a", displayName: "Mac A",
                               enrollmentEpoch: 1, livenessState: .online, reachable: true,
                               endpoint: "https://mac-a.atumplatform.com"),
        ]))

        var releaseAssertion: CheckedContinuation<Void, Never>?
        platform.assertionHandler = { targetID in
            await withCheckedContinuation { continuation in
                releaseAssertion = continuation
            }
            return WorkMobileSyncAssertionResponse(
                assertion: "jwt-stale",
                expiresAt: 1_797_775_890,
                endpoint: "https://\(targetID).atumplatform.com",
                environmentId: "env-a",
                targetDeviceServiceId: targetID,
                targetEnrollmentEpoch: 1,
                targetRouteEpoch: 1
            )
        }

        let store = WorkMobileSyncStore(tunnel: tunnel)
        store.bind(accountID: "@alice:atum.test", platform: platform)
        let genBefore = store.accountGeneration

        let inFlight = Task { await store.loadAndConnect() }
        while releaseAssertion == nil {
            await Task.yield()
        }

        store.reset()
        XCTAssertEqual(store.accountGeneration, genBefore + 1)
        XCTAssertNil(store.accountID)
        XCTAssertTrue(store.hosts.isEmpty)
        XCTAssertNil(store.selectedHostID)
        XCTAssertNil(store.activeSession)
        XCTAssertEqual(store.phase, .idle)

        releaseAssertion?.resume()
        await inFlight.value

        XCTAssertTrue(store.hosts.isEmpty)
        XCTAssertNil(store.activeSession)
        XCTAssertEqual(store.phase, .idle)
    }

    @MainActor
    func testStorePairRedirectSilentRebootstrapGuardsAtMostOneRetry() async {
        let platform = ScriptedMobileSyncPlatform()
        let tunnel = ScriptedMobileSyncTunnel()
        platform.hostsResult = .success(WorkMobileSyncHostsResponse(revision: "r1", hosts: [
            WorkMobileSyncHost(deviceServiceId: "mac-a", displayName: "Mac A",
                               enrollmentEpoch: 1, livenessState: .online, reachable: true,
                               endpoint: "https://mac-a.atumplatform.com"),
        ]))

        let store = WorkMobileSyncStore(tunnel: tunnel)
        store.bind(accountID: "@owner:atum.test", platform: platform)
        await store.loadAndConnect()

        guard let firstSession = store.activeSession else {
            return XCTFail("Expected initial session")
        }
        XCTAssertEqual(platform.mintCalls, 1)

        // First /pair redirect: silently re-mints + re-exchanges with a fresh sessionNonce.
        let document = Task { await store.handleSessionExpired(for: firstSession.sessionNonce) }
        let spa = Task { await store.handleSessionExpired(for: firstSession.sessionNonce) }
        await document.value
        await spa.value
        guard let secondSession = store.activeSession else {
            return XCTFail("Expected refreshed session after first /pair redirect")
        }
        XCTAssertGreaterThan(secondSession.sessionNonce, firstSession.sessionNonce)
        XCTAssertEqual(platform.mintCalls, 2)

        // Second /pair redirect in same session: loop guard refuses automatic retry!
        await store.handleSessionExpired(for: secondSession.sessionNonce)
        XCTAssertNil(store.activeSession)
        XCTAssertEqual(store.phase, .failed(.server(.unauthenticated)))
        XCTAssertEqual(platform.mintCalls, 2)

        // Explicit user reload resets the retry guard cleanly.
        await store.reload()
        XCTAssertNotNil(store.activeSession)
        XCTAssertEqual(platform.mintCalls, 3)
    }

    // MARK: 6. Mac Priority Ranks and Peer Invalidation (REQ-MULTIMAC-T3-FAILOVER-01)

    private static let macA = "11111111-1111-4111-8111-111111111111"
    private static let macB = "22222222-2222-4222-8222-222222222222"

    private static func host(_ id: String, _ name: String, epoch: Int64 = 1,
                             state: WorkMobileSyncLivenessState = .online) -> WorkMobileSyncHost {
        WorkMobileSyncHost(deviceServiceId: id, displayName: name, enrollmentEpoch: epoch, livenessState: state,
                           reachable: state == .online, endpoint: "https://\(id).atumplatform.com")
    }

    private static func verdict(_ id: String, enrollment: Int64 = 1, route: Int64 = 1) -> WorkMobileSyncAssertionResponse {
        WorkMobileSyncAssertionResponse(
            assertion: "synthetic", expiresAt: 1_797_775_890, endpoint: "https://\(id).atumplatform.com",
            environmentId: "env-11111111", targetDeviceServiceId: id,
            targetEnrollmentEpoch: enrollment, targetRouteEpoch: route)
    }

    /// A store with Mac A open and Mac B beside it.
    @MainActor
    private func openStore() async throws -> (WorkMobileSyncStore, ScriptedMobileSyncPlatform, ScriptedMobileSyncTunnel) {
        let platform = ScriptedMobileSyncPlatform(), tunnel = ScriptedMobileSyncTunnel()
        platform.hostsResult = .success(WorkMobileSyncHostsResponse(
            revision: "r1", hosts: [Self.host(Self.macA, "Mac A"), Self.host(Self.macB, "Mac B")]))
        platform.assertionHandler = { Self.verdict($0) }
        tunnel.exchangeHandler = { _, _ in
            WorkMobileSyncExchangeResponse(bootstrapToken: "bt", environmentId: "env-11111111",
                                           expiresAtMs: 1_797_778_800_000)
        }
        let store = WorkMobileSyncStore(tunnel: tunnel)
        store.bind(accountID: "@owner:atum.test", platform: platform)
        await store.loadAndConnect()
        XCTAssertEqual(store.activeSession?.hostID, Self.macA)
        return (store, platform, tunnel)
    }

    @MainActor
    func testANewPriorityReordersTheMacsAndKeepsTheOneInUse() async throws {
        let (store, platform, _) = try await openStore()
        let session = store.activeSession
        store.applyPriority([try NativeID(Self.macB), try NativeID(Self.macA)])
        XCTAssertEqual(store.orderedHosts.map(\.deviceServiceId), [Self.macB, Self.macA])
        XCTAssertEqual(store.ranks.rank(Self.macB), 1)
        XCTAssertEqual(store.selectedHostID, Self.macA)
        XCTAssertEqual(store.activeSession, session)
        XCTAssertEqual(platform.mintCalls, 1)
        // Not known, or Automatic, ranks nothing.
        for order in [nil, [NativeID]()] {
            store.applyPriority(order)
            XCTAssertEqual(store.orderedHosts, store.hosts)
            XCTAssertNil(store.ranks.rank(Self.macB))
        }
        // A reload keeps the explicit choice whatever the ranks say.
        store.applyPriority([try NativeID(Self.macB)])
        await store.reload()
        XCTAssertEqual(store.selectedHostID, Self.macA)
    }

    @MainActor
    func testAnUnchangedPeerKeepsItsPage() async throws {
        let (store, platform, tunnel) = try await openStore()
        let session = store.activeSession
        await store.revalidateActivePeer()
        XCTAssertEqual(store.activeSession, session)
        XCTAssertEqual(platform.mintCalls, 2)
        XCTAssertEqual(tunnel.exchangeCalls, 1, "a check never opens another session")
        for passing in [WorkMobileSyncServerErrorCode.targetOffline, .targetUnavailable, .rateLimited] {
            platform.assertionHandler = { _ in throw WorkMobileSyncError.server(passing) }
            await store.revalidateActivePeer()
            XCTAssertEqual(store.activeSession, session, passing.rawValue)
        }
    }

    @MainActor
    func testAnInvalidatedPeerEndsTheSessionAsWhatItIs() async throws {
        let cases: [(WorkMobileSyncError, WorkPeerControlState?)] = [
            (.server(.targetUnknown), .accessRevoked), (.server(.bindingRevoked), .accessRevoked),
            (.server(.unauthenticated), .sessionExpired), (.server(.companyHostRestricted), nil),
            (.server(.callerDenied), nil), (.server(.unavailable), .temporarilyUnavailable),
            (.server(.signerUnavailable), .temporarilyUnavailable), (.transportUnavailable, .temporarilyUnavailable),
        ]
        for (error, state) in cases {
            let (store, platform, _) = try await openStore()
            platform.assertionHandler = { _ in throw error }
            await store.revalidateActivePeer()
            XCTAssertNil(store.activeSession, "\(error): the page, its cookies and storage go")
            XCTAssertEqual(store.phase, .failed(error))
            XCTAssertEqual(store.controlState, state, "\(error)")
            XCTAssertEqual(store.controlHostName, "Mac A")
        }
    }

    @MainActor
    func testAReplacedEnrollmentOrRouteNeedsANewSession() async throws {
        for next in [Self.verdict(Self.macA, enrollment: 2), Self.verdict(Self.macA, route: 2)] {
            let (store, platform, _) = try await openStore()
            platform.assertionHandler = { _ in next }
            await store.revalidateActivePeer()
            XCTAssertNil(store.activeSession)
            XCTAssertEqual(store.controlState, .sessionExpired)
        }
    }

    @MainActor
    func testOneFailedRequestAfterAWakeIsAskedAgain() async throws {
        let (store, platform, _) = try await openStore()
        var calls = 0
        platform.assertionHandler = {
            calls += 1
            if calls == 1 { throw WorkMobileSyncError.transportUnavailable }
            return Self.verdict($0)
        }
        await store.revalidateActivePeer()
        XCTAssertNotNil(store.activeSession)
        XCTAssertEqual(calls, 2)
    }

    @MainActor
    func testARemovedMacIsSaidToBeRemovedAndNotSwappedForAnother() async throws {
        let (store, platform, _) = try await openStore()
        platform.hostsResult = .success(WorkMobileSyncHostsResponse(revision: "r2", hosts: [Self.host(Self.macB, "Mac B")]))
        await store.reload()
        XCTAssertNil(store.activeSession)
        XCTAssertEqual(store.controlState, .accessRevoked)
        XCTAssertEqual(store.controlHostName, "Mac A")
        // Asked again, it opens a Mac the owner still has.
        await store.reload()
        XCTAssertEqual(store.activeSession?.hostID, Self.macB)
        XCTAssertNil(store.endedHostName)
    }

    @MainActor
    func testALateExchangeNeverBringsAnEndedSessionBack() async throws {
        for ends in ["sign-out", "switch"] {
            let (store, _, tunnel) = try await openStore()
            var release: CheckedContinuation<Void, Never>?
            tunnel.exchangeHandler = { _, _ in
                await withCheckedContinuation { release = $0 }
                return WorkMobileSyncExchangeResponse(bootstrapToken: "late", environmentId: "env-11111111",
                                                      expiresAtMs: 1_797_778_800_000)
            }
            let nonce = try XCTUnwrap(store.activeSession?.sessionNonce)
            let renewal = Task { await store.handleSessionExpired(for: nonce) }
            while release == nil { await Task.yield() }
            XCTAssertEqual(store.controlState, .reconnecting)
            if ends == "sign-out" {
                store.reset()
            } else {
                store.bind(accountID: "@other:atum.test", platform: ScriptedMobileSyncPlatform())
            }
            release?.resume()
            await renewal.value
            XCTAssertNil(store.activeSession, ends)
            XCTAssertEqual(store.phase, .idle, ends)
            XCTAssertNil(store.controlHostName, ends)
        }
    }

    @MainActor
    func testAnOutdatedMacAndARefusalAreReadFromTheMacsOwnAnswer() async throws {
        let client = WorkMobileSyncClient(protocolClasses: [WorkMobileSyncStubURLProtocol.self])
        let origin = try WorkMobileSyncEndpointValidator.validatedOriginURL(from: "https://mac-a.atumplatform.com")
        let cases: [(Int, String, WorkMobileSyncError)] = [
            (404, "", .peerUpdateRequired), (405, "", .peerUpdateRequired), (426, "", .peerUpdateRequired),
            (401, #"{"error":"unauthenticated"}"#, .server(.unauthenticated)), (403, "nope", .server(.unauthenticated)),
            (403, #"{"error":"binding_revoked"}"#, .server(.bindingRevoked)),
            (403, #"{"error":"company_host_restricted"}"#, .server(.companyHostRestricted)),
            (503, #"{"error":"binding_revoked"}"#, .server(.unavailable)),
        ]
        for (status, body, expected) in cases {
            WorkMobileSyncStubURLProtocol.install { request in
                (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                 headerFields: ["Content-Type": "application/json"])!, Data(body.utf8))
            }
            do {
                _ = try await client.exchangeDesktopPeer(originURL: origin, assertion: "synthetic")
                XCTFail("\(status)")
            } catch { XCTAssertEqual(error as? WorkMobileSyncError, expected, "\(status) \(body)") }
        }
    }

    @MainActor
    func testARouteThatIsMissingIsNotARemovedMac() async {
        let client = NativeDomainClient(testAuthorization: { _ in "native-token" },
                                        protocolClasses: [WorkMobileSyncStubURLProtocol.self])
        WorkMobileSyncStubURLProtocol.install { request in
            XCTAssertNil(request.value(forHTTPHeaderField: "x-atum-caller-kind"))
            XCTAssertFalse(String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains("callerKind"),
                           "the phone never declares its own kind")
            return (HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: "HTTP/1.1",
                                    headerFields: ["Content-Type": "application/json"])!, Data("{}".utf8))
        }
        do {
            _ = try await client.mintWorkMobileSyncAssertion(targetDeviceServiceId: Self.macA)
            XCTFail("a missing route")
        } catch { XCTAssertNotEqual(error as? WorkMobileSyncError, .server(.targetUnknown)) }
    }
}
