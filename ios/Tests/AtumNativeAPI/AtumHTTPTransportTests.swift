@testable import AtumNativeAPI
import Foundation
import XCTest

@MainActor
final class AtumHTTPTransportTests: XCTestCase {
    override func tearDown() {
        TransportTestProtocol.state.reset()
        super.tearDown()
    }

    // MARK: - Ephemeral Session Pool & No-Redirect

    func testSharedSessionReusesPoolAndDisablesCookiesCacheAndCredentials() {
        let first = AtumHTTPTransport.sharedSession(requestTimeout: 30, resourceTimeout: 60)
        let second = AtumHTTPTransport.sharedSession(requestTimeout: 30, resourceTimeout: 60)
        XCTAssertTrue(first === second, "Same timeout policy must reuse one pooled URLSession")

        XCTAssertFalse(first === AtumHTTPTransport.sharedSession(refuseNonServerTrustChallenge: true))

        let config = AtumHTTPTransport.ephemeralConfiguration(requestTimeout: 15, resourceTimeout: 25)
        XCTAssertNil(config.httpCookieStorage)
        XCTAssertFalse(config.httpShouldSetCookies)
        XCTAssertNil(config.urlCredentialStorage)
        XCTAssertNil(config.urlCache)
        XCTAssertEqual(config.requestCachePolicy, .reloadIgnoringLocalAndRemoteCacheData)
        XCTAssertEqual(config.timeoutIntervalForRequest, 15)
        XCTAssertEqual(config.timeoutIntervalForResource, 25)
        XCTAssertFalse(config.waitsForConnectivity)
    }

    func testRedirectIsRefusedWithoutFollowingOrLeakingBearer() async throws {
        let redirectTarget = URL(string: "https://other.atum.test/steal")!
        TransportTestProtocol.state.handler = { _ in
            .init(redirect: redirectTarget)
        }
        var request = URLRequest(url: URL(string: "https://api.atum.test/v1/resource")!)
        request.setValue("Bearer fixture-secret-token", forHTTPHeaderField: "Authorization")

        let policy = AtumHTTPRequestPolicy(protocolClasses: [TransportTestProtocol.self])
        do {
            _ = try await AtumHTTPTransport.send(request, policy: policy)
            XCTFail("Expected redirect to be refused")
        } catch let error as AtumHTTPTransportError {
            XCTAssertEqual(error, .redirectRefused)
            XCTAssertFalse(String(describing: error).contains("fixture-secret-token"))
            XCTAssertFalse(String(reflecting: error).contains("fixture-secret-token"))
        }
        XCTAssertEqual(TransportTestProtocol.state.requests.count, 1)
        XCTAssertEqual(TransportTestProtocol.state.requests.first?.url?.host, "api.atum.test")
    }

    // MARK: - Bounded Body Caps & Media Type

    func testBoundedBodyRejectsOversizedContentLengthAndStreamingChunks() async throws {
        let policy = AtumHTTPRequestPolicy(
            maximumBodyBytes: 16,
            protocolClasses: [TransportTestProtocol.self]
        )
        let request = URLRequest(url: URL(string: "https://api.atum.test/v1/bounded")!)

        // 1. Oversized Content-Length header rejected immediately.
        TransportTestProtocol.state.handler = { _ in
            .init(status: 200, headers: ["Content-Length": "17"], chunks: [Data(repeating: 0x41, count: 17)])
        }
        do {
            _ = try await AtumHTTPTransport.send(request, policy: policy)
            XCTFail("Expected responseTooLarge from Content-Length")
        } catch let error as AtumHTTPTransportError {
            XCTAssertEqual(error, .responseTooLarge)
        }

        // 2. Oversized streamed chunks without Content-Length rejected mid-stream.
        TransportTestProtocol.state.handler = { _ in
            .init(status: 200, headers: [:], chunks: [
                Data(repeating: 0x41, count: 10),
                Data(repeating: 0x42, count: 7),
            ])
        }
        do {
            _ = try await AtumHTTPTransport.send(request, policy: policy)
            XCTFail("Expected responseTooLarge from streaming chunks")
        } catch let error as AtumHTTPTransportError {
            XCTAssertEqual(error, .responseTooLarge)
        }

        // 3. Exact boundary (16 bytes) succeeds.
        TransportTestProtocol.state.handler = { _ in
            .init(status: 200, headers: [:], chunks: [
                Data(repeating: 0x41, count: 8),
                Data(repeating: 0x42, count: 8),
            ])
        }
        let ok = try await AtumHTTPTransport.send(request, policy: policy)
        XCTAssertEqual(ok.status, 200)
        XCTAssertEqual(ok.body.count, 16)
    }

    func testStreamEnforcesDeclaredAndActualLimits() async throws {
        let request = URLRequest(url: URL(string: "https://api.atum.test/stream")!)
        let policy = AtumHTTPRequestPolicy(maximumBodyBytes: 4, protocolClasses: [TransportTestProtocol.self])
        for headers in [["Content-Length": "5"], [:]] {
            TransportTestProtocol.state.handler = { _ in
                .init(headers: headers, chunks: [Data(count: 3), Data(count: 2)])
            }
            do {
                _ = try await AtumHTTPTransport.stream(request, policy: policy, onResponse: { _, _ in },
                    onChunk: { _ in }, onComplete: { XCTFail("Oversized stream completed") })
                XCTFail("Oversized stream accepted")
            } catch let error as AtumHTTPTransportError {
                XCTAssertEqual(error, .responseTooLarge)
            }
        }
    }

    func testCancellationDuringStreamSetupCleansUpAfterCallback() async throws {
        let request = URLRequest(url: URL(string: "https://api.atum.test/stage")!)
        let policy = AtumHTTPRequestPolicy(protocolClasses: [TransportTestProtocol.self])
        let (events, signal) = AsyncStream<String>.makeStream()
        let release = DispatchSemaphore(value: 0)
        TransportTestProtocol.state.handler = { _ in .init(chunks: [Data(count: 1)]) }
        let task = Task {
            try await AtumHTTPTransport.stream(request, policy: policy, onResponse: { _, _ in
                signal.yield("opening")
                XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
                signal.yield("opened")
            }, onChunk: { _ in XCTFail("Received data after cancellation") },
            onComplete: { XCTFail("Cancelled stream completed") },
            onFailure: { signal.yield("cleanup") })
        }
        var iterator = events.makeAsyncIterator()
        let first = await iterator.next()
        XCTAssertEqual(first, "opening")
        task.cancel()
        release.signal()
        do {
            _ = try await task.value
            XCTFail("Cancelled stream succeeded")
        } catch let error as AtumHTTPTransportError {
            XCTAssertEqual(error, .cancelled)
        }
        signal.finish()
        var remaining: [String] = []
        while let event = await iterator.next() { remaining.append(event) }
        XCTAssertEqual(remaining, ["opened", "cleanup"])
    }

    func testExpectedMediaTypeRejectsNonJSONAndAcceptsCharsetParameter() async throws {
        let policy = AtumHTTPRequestPolicy(
            expectedMediaType: "application/json",
            protocolClasses: [TransportTestProtocol.self]
        )
        let request = URLRequest(url: URL(string: "https://api.atum.test/v1/json")!)

        TransportTestProtocol.state.handler = { _ in
            .init(status: 200, headers: ["Content-Type": "text/html"], chunks: [Data("<html></html>".utf8)])
        }
        do {
            _ = try await AtumHTTPTransport.send(request, policy: policy)
            XCTFail("Expected invalidResponse for text/html")
        } catch let error as AtumHTTPTransportError {
            XCTAssertEqual(error, .invalidResponse)
        }

        TransportTestProtocol.state.handler = { _ in
            .init(status: 200, headers: ["Content-Type": "application/json; charset=utf-8"], chunks: [Data("{}".utf8)])
        }
        let ok = try await AtumHTTPTransport.send(request, policy: policy)
        XCTAssertEqual(ok.body, Data("{}".utf8))
    }

    // MARK: - Dispatch Gate & Single-Flight 401 Retry

    func testDispatchGateBlocksInitialSendAnd401Retry() async throws {
        let policy = AtumHTTPRequestPolicy(protocolClasses: [TransportTestProtocol.self])
        let url = URL(string: "https://api.atum.test/v1/gated")!

        // 1. Gate false before initial send -> zero wire requests.
        TransportTestProtocol.state.handler = { _ in
            XCTFail("Network must not run when dispatch gate is false")
            return .init(status: 200)
        }
        do {
            _ = try await AtumHTTPTransport.sendAuthorized(
                policy: policy,
                isCurrent: { false },
                authorize: { _ in "fixture-bearer-1" },
                buildRequest: { _ in URLRequest(url: url) }
            )
            XCTFail("Expected dispatchBlocked")
        } catch let error as AtumHTTPTransportError {
            XCTAssertEqual(error, .dispatchBlocked)
        }
        XCTAssertTrue(TransportTestProtocol.state.requests.isEmpty)

        // 2. Gate flips false during 401 refresh -> retry never hits wire.
        var gateOpen = true
        TransportTestProtocol.state.handler = { _ in .init(status: 401) }
        do {
            _ = try await AtumHTTPTransport.sendAuthorized(
                policy: policy,
                isCurrent: { gateOpen },
                authorize: { rejected in
                    if rejected != nil {
                        gateOpen = false
                        return "fixture-bearer-2"
                    }
                    return "fixture-bearer-1"
                },
                buildRequest: { _ in URLRequest(url: url) }
            )
            XCTFail("Expected dispatchBlocked on retry")
        } catch let error as AtumHTTPTransportError {
            XCTAssertEqual(error, .dispatchBlocked)
        }
        XCTAssertEqual(TransportTestProtocol.state.requests.count, 1)
    }

    func testOverlappingRejectedTokensKeepIndependentFlights() async throws {
        let coordinator = AtumSingleFlightBearerRefresh()
        var pending: CheckedContinuation<String, Never>?
        let first = Task {
            try await coordinator.refresh(rejecting: "a") { _ in
                await withCheckedContinuation { pending = $0 }
            }
        }
        while pending == nil { await Task.yield() }
        let other = try await coordinator.refresh(rejecting: "b") { _ in "successor-b" }
        XCTAssertEqual(other, "successor-b")
        first.cancel()
        Task { @MainActor in pending?.resume(returning: "successor-a") }
        let successor = try await coordinator.refresh(rejecting: "a") { _ in
            XCTFail("Another rejected token displaced the first flight")
            return "wrong"
        }
        XCTAssertEqual(successor, "successor-a")
        _ = await first.result
    }

    func testSingleFlight401RefreshCoalescesConcurrentRequestsAndReportsRepeated401() async throws {
        let singleFlight = AtumSingleFlightBearerRefresh()
        let policy = AtumHTTPRequestPolicy(protocolClasses: [TransportTestProtocol.self])
        let url = URL(string: "https://api.atum.test/v1/coalesced")!

        TransportTestProtocol.state.handler = { request in
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer stale-token" {
                return .init(status: 401)
            }
            return .init(status: 200, headers: ["Content-Type": "application/json"], chunks: [Data("{\"ok\":true}".utf8)])
        }

        var refreshCount = 0
        var resumeRefresh: CheckedContinuation<String, any Error>?
        let authorize: @MainActor @Sendable (MatrixBearerRejection?) async throws -> String = { rejected in
            guard rejected != nil else { return "stale-token" }
            refreshCount += 1
            guard refreshCount == 1 else { return "fresh-token" }
            return try await withCheckedThrowingContinuation { continuation in
                resumeRefresh = continuation
            }
        }

        let first = Task { @MainActor in
            try await AtumHTTPTransport.sendAuthorized(
                policy: policy,
                singleFlight: singleFlight,
                authorize: authorize,
                buildRequest: { _ in URLRequest(url: url) }
            )
        }
        let second = Task { @MainActor in
            try await AtumHTTPTransport.sendAuthorized(
                policy: policy,
                singleFlight: singleFlight,
                authorize: authorize,
                buildRequest: { _ in URLRequest(url: url) }
            )
        }

        // Wait until both concurrent callers have hit 401 and entered the single-flight refresh.
        for _ in 0..<200 {
            if TransportTestProtocol.state.requests.count >= 2 && resumeRefresh != nil { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(refreshCount, 1, "Concurrent 401s for the same token must share one refresh flight")
        resumeRefresh?.resume(returning: "fresh-token")

        let (r1, r2) = try await (first.value, second.value)
        XCTAssertEqual(r1.status, 200)
        XCTAssertEqual(r2.status, 200)
        XCTAssertEqual(refreshCount, 1)

        // Repeated 401 invokes onRepeatedUnauthorized once with the refreshed token.
        TransportTestProtocol.state.reset()
        TransportTestProtocol.state.handler = { _ in .init(status: 401) }
        var reportedToken: String?
        let repeated = try await AtumHTTPTransport.sendAuthorized(
            policy: policy,
            singleFlight: singleFlight,
            authorize: { $0 == nil ? "stale-a" : "fresh-b" },
            onRepeatedUnauthorized: { reportedToken = $0 },
            buildRequest: { _ in URLRequest(url: url) }
        )
        XCTAssertEqual(repeated.status, 401)
        XCTAssertEqual(reportedToken, "fresh-b")
        XCTAssertEqual(TransportTestProtocol.state.requests.count, 2)
    }

    // MARK: - MatrixHomeserverHTTP Auth, Path Hardening & Zero Token Echo

    func testMatrixHomeserverHTTPBuildsValidatedRequestsAndEncodesOpaqueQueryTokens() throws {
        let encodedRoom = try XCTUnwrap(MatrixHomeserverHTTP.encodePathSegment("!room:matrix.atum.test"))
        XCTAssertEqual(encodedRoom, "%21room%3Amatrix.atum.test")

        let request = try MatrixHomeserverHTTP.makeRequest(
            homeserver: "https://matrix.atum.test/hs/",
            percentEncodedPath: "/_matrix/client/v3/search",
            method: "POST",
            accessToken: "fixture-matrix-bearer",
            queryItems: [URLQueryItem(name: "next_batch", value: "tok+en/1")],
            body: Data("{}".utf8),
            contentType: "application/json"
        )
        XCTAssertEqual(
            request.url?.absoluteString,
            "https://matrix.atum.test/hs/_matrix/client/v3/search?next_batch=tok%2Ben/1"
        )
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-matrix-bearer")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")

        let mediaURL = try MatrixHomeserverHTTP.url(
            homeserver: "https://matrix.atum.test",
            percentEncodedPath: "/_matrix/media/v3/upload"
        )
        XCTAssertEqual(mediaURL.absoluteString, "https://matrix.atum.test/_matrix/media/v3/upload")

        let versionsURL = try MatrixHomeserverHTTP.url(
            homeserver: "https://matrix.atum.test",
            percentEncodedPath: "/_matrix/client/versions"
        )
        XCTAssertEqual(versionsURL.absoluteString, "https://matrix.atum.test/_matrix/client/versions")

        let unstableURL = try MatrixHomeserverHTTP.url(
            homeserver: "https://matrix.atum.test",
            percentEncodedPath: "/_matrix/client/unstable/uk.tcpip.msc4133/profile/%40agent%3Aatum.test"
        )
        XCTAssertEqual(
            unstableURL.absoluteString,
            "https://matrix.atum.test/_matrix/client/unstable/uk.tcpip.msc4133/profile/%40agent%3Aatum.test"
        )
    }

    func testPolicySupports304WithoutContentTypeAllowNonJSONStatusesAndHeaderFastFail() async throws {
        struct FastFailMarker: Error, Equatable {}
        let url = URL(string: "https://api.atum.test/v1/bootstrap")!
        let request = URLRequest(url: url)

        // RFC 9110: 304 Not Modified without Content-Type succeeds even when JSON is expected.
        TransportTestProtocol.state.handler = { _ in
            .init(status: 304, headers: ["ETag": "\"v1\""], chunks: [])
        }
        let notModified = try await AtumHTTPTransport.send(
            request,
            policy: AtumHTTPRequestPolicy(expectedMediaType: "application/json", protocolClasses: [TransportTestProtocol.self])
        )
        XCTAssertEqual(notModified.status, 304)
        XCTAssertEqual(notModified.header("ETag"), "\"v1\"")

        // allowNonJSONStatuses permits HTML 404 when declared.
        TransportTestProtocol.state.handler = { _ in
            .init(status: 404, headers: ["Content-Type": "text/html"], chunks: [Data("not found".utf8)])
        }
        let allowed404 = try await AtumHTTPTransport.send(
            request,
            policy: AtumHTTPRequestPolicy(
                expectedMediaType: "application/json",
                allowNonJSONStatuses: [404],
                protocolClasses: [TransportTestProtocol.self]
            )
        )
        XCTAssertEqual(allowed404.status, 404)

        // onResponseHeaders fast-fails at header time before body/media-type checks.
        TransportTestProtocol.state.handler = { _ in
            .init(status: 403, headers: ["Content-Type": "text/html"], chunks: [Data("denied".utf8)])
        }
        do {
            _ = try await AtumHTTPTransport.send(
                request,
                policy: AtumHTTPRequestPolicy(
                    expectedMediaType: "application/json",
                    protocolClasses: [TransportTestProtocol.self],
                    onResponseHeaders: { status, _ in
                        if status == 403 { throw FastFailMarker() }
                    }
                )
            )
            XCTFail("Expected FastFailMarker")
        } catch let error as FastFailMarker {
            XCTAssertEqual(error, FastFailMarker())
        }
    }

    func testMatrixHomeserverHTTPRejectsUnsafeOriginsPathsAndTokensWithoutEchoingSecrets() async {
        let secret = "fixture-super-secret-matrix-token-value"

        // Non-HTTPS homeserver
        XCTAssertThrowsError(try MatrixHomeserverHTTP.makeRequest(
            homeserver: "http://matrix.atum.test",
            percentEncodedPath: "/_matrix/client/v3/devices",
            accessToken: secret
        )) { error in
            XCTAssertEqual(error as? MatrixHomeserverHTTP.Error, .invalidEndpoint)
            XCTAssertFalse(String(describing: error).contains(secret))
            XCTAssertFalse(String(reflecting: error).contains(secret))
        }

        // Embedded credentials in homeserver URL
        XCTAssertThrowsError(try MatrixHomeserverHTTP.makeRequest(
            homeserver: "https://user:pass@matrix.atum.test",
            percentEncodedPath: "/_matrix/client/v3/devices",
            accessToken: secret
        )) { error in
            XCTAssertEqual(error as? MatrixHomeserverHTTP.Error, .invalidEndpoint)
        }

        // Non-Matrix path & dot-segment traversal
        for badPath in ["/api/v1/other", "/_matrix/client/v3/../../secret", "/_matrix/client/v3/%2e%2e/secret",
                        "/_matrix/client/v3/id%2F..%2Fsecret", "/_matrix/client/v3/%2E.%5csecret",
                        "/_matrix/client/v3/%xx", "/_matrix/client/v3/["] {
            XCTAssertThrowsError(try MatrixHomeserverHTTP.makeRequest(
                homeserver: "https://matrix.atum.test",
                percentEncodedPath: badPath,
                accessToken: secret
            )) { error in
                XCTAssertEqual(error as? MatrixHomeserverHTTP.Error, .invalidPath)
            }
        }

        // Header-injecting token
        let badToken = secret + "\r\nX-Evil: 1"
        XCTAssertThrowsError(try MatrixHomeserverHTTP.makeRequest(
            homeserver: "https://matrix.atum.test",
            percentEncodedPath: "/_matrix/client/v3/devices",
            accessToken: badToken
        )) { error in
            XCTAssertEqual(error as? MatrixHomeserverHTTP.Error, .invalidToken)
            XCTAssertFalse(String(describing: error).contains(secret))
            XCTAssertFalse(String(reflecting: error).contains(secret))
        }

        // Unexpected HTTP status & redirect never echo bearer token or server body.
        TransportTestProtocol.state.handler = { _ in
            .init(status: 403, chunks: [Data(("leaked:" + secret).utf8)])
        }
        do {
            _ = try await MatrixHomeserverHTTP.send(
                homeserver: "https://matrix.atum.test",
                percentEncodedPath: "/_matrix/client/v3/devices",
                accessToken: secret,
                acceptedStatuses: [200],
                protocolClasses: [TransportTestProtocol.self]
            )
            XCTFail("Expected unexpectedStatus(403)")
        } catch let error as MatrixHomeserverHTTP.Error {
            XCTAssertEqual(error, .unexpectedStatus(403))
            XCTAssertFalse(String(describing: error).contains(secret))
            XCTAssertFalse(String(reflecting: error).contains(secret))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        TransportTestProtocol.state.handler = { _ in
            .init(redirect: URL(string: "https://other.atum.test/_matrix/client/v3/devices")!)
        }
        do {
            _ = try await MatrixHomeserverHTTP.send(
                homeserver: "https://matrix.atum.test",
                percentEncodedPath: "/_matrix/client/v3/devices",
                accessToken: secret,
                acceptedStatuses: [200],
                protocolClasses: [TransportTestProtocol.self]
            )
            XCTFail("Expected redirectRefused")
        } catch let error as MatrixHomeserverHTTP.Error {
            XCTAssertEqual(error, .redirectRefused)
            XCTAssertFalse(String(describing: error).contains(secret))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}

private final class TransportTestProtocol: URLProtocol {
    struct Reply: @unchecked Sendable {
        var status = 200
        var headers = [String: String]()
        var chunks = [Data]()
        var error: (any Error)?
        var redirect: URL?
    }

    final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var block: ((URLRequest) -> Reply)?
        private var observed = [URLRequest]()

        var handler: ((URLRequest) -> Reply)? {
            get { lock.withLock { block } }
            set { lock.withLock { block = newValue } }
        }

        var requests: [URLRequest] { lock.withLock { observed } }

        func receive(_ request: URLRequest) -> Reply {
            let action = lock.withLock {
                observed.append(request)
                return block
            }
            return action?(request) ?? .init(error: URLError(.unsupportedURL))
        }

        func reset() {
            lock.withLock {
                block = nil
                observed = []
            }
        }
    }

    static let state = State()

    override class func canInit(with request: URLRequest) -> Bool {
        ["api.atum.test", "matrix.atum.test", "other.atum.test"].contains(request.url?.host)
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let reply = Self.state.receive(request)
        if let error = reply.error {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        if let target = reply.redirect {
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 302,
                httpVersion: nil,
                headerFields: ["Location": target.absoluteString]
            )!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            return
        }
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: reply.status,
            httpVersion: nil,
            headerFields: reply.headers
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in reply.chunks {
            client?.urlProtocol(self, didLoad: chunk)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
