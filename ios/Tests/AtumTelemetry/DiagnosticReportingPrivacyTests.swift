import XCTest
@testable import AtumTelemetry

final class CrashContextScrubberTests: XCTestCase {
    typealias Value = ScrubbableCrashEvent.ContextValue

    func testContextKeepsOnlyTechnicalFields() {
        let event = ScrubbableCrashEvent(contexts: [
            "os": ["name": .string("iOS"), "version": .string("26.2"), "build": .string("23C55"),
                   "kernel_version": .string("Darwin Kernel Version 25.2.0: root:xnu"), "rooted": .bool(false)],
            "device": ["family": .string("iOS"), "model": .string("iPhone17,1"), "model_id": .string("D93AP"),
                       "arch": .string("arm64e"), "simulator": .bool(false), "memory_size": .int(8_000_000_000),
                       "free_memory": .int(123), "thermal_state": .string("nominal"),
                       "locale": .string("vi_VN"), "screen_width_pixels": .double(1206)],
            "app": ["app_version": .string("1.0.15"), "app_build": .string("1"), "build_type": .string("app_store"),
                    "in_foreground": .bool(true), "device_app_hash": .string("0123456789abcdef0123"),
                    "app_id": .string("4C4C4C4C-1111-2222-3333-444444444444"), "app_name": .string("Atum"),
                    "app_identifier": .string("com.example.app"), "app_start_time": .string("2026-12-10T10:00:00Z")],
            "culture": ["locale": .string("vi_VN"), "timezone": .string("Asia/Ho_Chi_Minh")],
            "runtime": ["name": .string("iOS App on Mac")],
            "exception": ["NSLocalizedDescription": .string("Alice could not open !room:example.org")],
            "user_info": ["account": .string("alice")]
        ])

        let clean = CrashEventScrubber.scrub(event)

        XCTAssertEqual(Set(clean.contexts.keys), ["os", "device", "app"])
        XCTAssertEqual(clean.contexts["os"], ["name": .string("iOS"), "version": .string("26.2"),
                                              "build": .string("23C55")])
        XCTAssertNil(clean.contexts["device"]?["locale"])
        XCTAssertNil(clean.contexts["device"]?["screen_width_pixels"])
        XCTAssertEqual(clean.contexts["device"]?["model"], .string("iPhone17,1"))
        XCTAssertEqual(clean.contexts["device"]?["memory_size"], .int(8_000_000_000))
        XCTAssertEqual(clean.contexts["app"], ["app_version": .string("1.0.15"), "app_build": .string("1"),
                                               "build_type": .string("app_store"), "in_foreground": .bool(true)])
        XCTAssertEqual(CrashEventScrubber.scrub(clean), clean)
    }

    func testUnsafeStringsInAllowedFieldsAreDropped() {
        let clean = CrashEventScrubber.scrub(ScrubbableCrashEvent(contexts: [
            "device": ["model": .string("Alice's iPhone"), "arch": .string("/private/var/x"),
                       "thermal_state": .string(String(repeating: "a", count: 41)), "family": .string("iOS")]
        ]))
        XCTAssertEqual(clean.contexts, ["device": ["family": .string("iOS")]])

        let empty = CrashEventScrubber.scrub(ScrubbableCrashEvent(contexts: ["app": ["device_app_hash": .string("x")]]))
        XCTAssertTrue(empty.contexts.isEmpty, "a context with no surviving field is removed")
    }
}

final class CrashExceptionTypeTests: XCTestCase {
    func testAppDefinedExceptionNamesBecomeGeneric() {
        let clean = CrashEventScrubber.scrub(ScrubbableCrashEvent(exceptions: [
            .init(type: "AliceSyncFailedForRoomException", value: "room !abc:example.org",
                  mechanism: .init(type: "nsexception")),
            .init(type: "AtumChat.TimelineError.missingRoom(\"!abc\")", value: nil,
                  mechanism: .init(type: "Alice's mechanism"))
        ]))
        XCTAssertEqual(clean.exceptions.map(\.type), ["Exception", "Exception"])
        XCTAssertEqual(clean.exceptions.map(\.value), ["Exception", "Exception"])
        XCTAssertEqual(clean.exceptions.first?.mechanism?.type, "nsexception")
        XCTAssertEqual(clean.exceptions.last?.mechanism?.type, "generic")
    }

    func testSystemAndSDKNamesSurvive() {
        for name in ["EXC_BAD_ACCESS", "EXC_BREAKPOINT", "SIGSEGV", "SIGABRT", "NSInvalidArgumentException",
                     "NSRangeException", "Fatal App Hang Fully Blocked", "App Hanging", "WatchdogTermination",
                     "MXHangDiagnostic", "NSException", "C++ Exception"] {
            XCTAssertEqual(CrashEventScrubber.exceptionType(name), name)
        }
        for name in ["exc_bad_access", "SIGNAL_FROM_ALICE", "EXC_", "SIG", "SIGTOOLONGNAME", "MyError", "EXC_MADE_UP", "SIGUSR1", "EXC_BAD_ACCESS_ALICE"] {
            XCTAssertEqual(CrashEventScrubber.exceptionType(name), "Exception", name)
        }
    }
}


/// Stands in for the network behind the egress protocol: records each request
/// that reached it and answers 200 "ok".
final class StubSentryServer: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var storedBodies: [Data] = []

    static var bodies: [Data] { lock.withLock { storedBodies } }
    static func reset() { lock.withLock { storedBodies = [] } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = request.httpBody ?? request.httpBodyStream.map(DiagnosticEgressProtocol.read) ?? Data()
        Self.lock.withLock { Self.storedBodies.append(body) }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("ok".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class DiagnosticEgressProtocolTests: XCTestCase {
    private let dsn = "https://publickey@o1.ingest.sentry.example/42"
    private let envelopeURL = URL(string: "https://o1.ingest.sentry.example/api/42/envelope/")!

    override func setUp() {
        super.setUp()
        StubSentryServer.reset()
        let forwarding = URLSessionConfiguration.ephemeral
        forwarding.protocolClasses = [StubSentryServer.self]
        DiagnosticEgress.setForwardingConfiguration(forwarding)
    }

    override func tearDown() {
        DiagnosticEgress.setForwardingConfiguration(nil)
        super.tearDown()
    }

    private func post(_ session: URLSession, body: String) -> (Data?, URLResponse?, Error?) {
        var request = URLRequest(url: envelopeURL)
        request.httpMethod = "POST"
        request.httpBody = Data(body.utf8)
        let done = expectation(description: "request")
        nonisolated(unsafe) var result: (Data?, URLResponse?, Error?) = (nil, nil, nil)
        session.dataTask(with: request) { data, response, error in
            result = (data, response, error)
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 10)
        return result
    }

    func testOpenGatePassesRequestsWithTheirBody() {
        DiagnosticEgress.configure(dsn: dsn, gate: DiagnosticReportingGate())
        let (data, response, error) = post(DiagnosticEgress.makeSession(), body: "envelope-bytes")
        XCTAssertNil(error)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(data, Data("ok".utf8))
        XCTAssertEqual(StubSentryServer.bodies, [Data("envelope-bytes".utf8)])
    }

    func testRevokedGateFailsRequestsBeforeAnythingLeaves() {
        let gate = DiagnosticReportingGate()
        DiagnosticEgress.configure(dsn: dsn, gate: gate)
        let session = DiagnosticEgress.makeSession()
        XCTAssertNil(post(session, body: "first").2)

        gate.revoke()
        let (_, response, error) = post(session, body: "queued-before-opt-out")
        XCTAssertNil(response)
        XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet)
        XCTAssertEqual(StubSentryServer.bodies, [Data("first".utf8)], "nothing reached the network after revoke")
    }

    func testOnlyTheDSNHostIsHandled() {
        DiagnosticEgress.configure(dsn: dsn, gate: DiagnosticReportingGate())
        XCTAssertTrue(DiagnosticEgressProtocol.canInit(with: URLRequest(url: envelopeURL)))
        XCTAssertTrue(DiagnosticEgressProtocol.canInit(with: URLRequest(url: URL(string: "https://O1.INGEST.SENTRY.EXAMPLE/x")!)))
        XCTAssertFalse(DiagnosticEgressProtocol.canInit(with: URLRequest(url: URL(string: "https://matrix.example.org/_matrix")!)))
        XCTAssertFalse(DiagnosticEgressProtocol.canInit(with: URLRequest(url: URL(string: "https://sentry.example/x")!)))
    }

    func testSessionPutsTheEgressProtocolFirst() {
        DiagnosticEgress.configure(dsn: dsn, gate: DiagnosticReportingGate())
        let classes = DiagnosticEgress.makeSession().configuration.protocolClasses ?? []
        XCTAssertTrue(classes.first == DiagnosticEgressProtocol.self)
        XCTAssertNil(DiagnosticEgress.makeSession().configuration.httpCookieStorage)
    }
}

final class DiagnosticRunPolicyTests: XCTestCase {
    func testOptOutThenOptInInTheSameProcessDoesNotRestart() {
        var policy = DiagnosticRunPolicy()
        XCTAssertEqual(policy.launch(consented: true), .start)
        XCTAssertEqual(policy.consentChanged(false), .stop)
        XCTAssertEqual(policy.consentChanged(true), .none, "the opt-in takes effect at the next launch")
        XCTAssertEqual(policy.consentChanged(false), .none)
        XCTAssertEqual(policy.consentChanged(true), .none)
        XCTAssertTrue(policy.revokedThisProcess)

        var nextLaunch = DiagnosticRunPolicy()
        XCTAssertEqual(nextLaunch.launch(consented: true), .start)
    }

    func testLaunchWithConsentOffPurgesAndAFirstOptInStarts() {
        var policy = DiagnosticRunPolicy()
        XCTAssertEqual(policy.launch(consented: false), .purge)
        XCTAssertEqual(policy.consentChanged(true), .start, "no earlier run exists in this process")
        XCTAssertEqual(policy.consentChanged(true), .none)
        XCTAssertEqual(policy.consentChanged(false), .stop)
        XCTAssertEqual(policy.consentChanged(true), .none)
    }
}

final class DiagnosticCacheStoreTests: XCTestCase {
    private var caches: URL!
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUpWithError() throws {
        caches = FileManager.default.temporaryDirectory
            .appending(path: "DiagnosticCacheStoreTests-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
        suite = "DiagnosticCacheStoreTests." + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: caches)
        defaults.removePersistentDomain(forName: suite)
    }

    private func touch(_ path: String) throws {
        let url = caches.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
    }

    private func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: caches.appending(path: path).path)
    }

    func testRevocationBumpsTheGeneration() {
        XCTAssertEqual(DiagnosticCacheStore.generation(defaults), 0)
        XCTAssertEqual(DiagnosticCacheStore.directory(caches: caches, defaults: defaults).lastPathComponent, "sentry-v2-g0")
        XCTAssertEqual(DiagnosticCacheStore.bumpGeneration(defaults), 1)
        XCTAssertEqual(DiagnosticCacheStore.bumpGeneration(defaults), 2)
        XCTAssertEqual(DiagnosticCacheStore.directory(caches: caches, defaults: defaults).lastPathComponent, "sentry-v2-g2")
    }

    func testStartupDeletesEveryOtherGenerationAndTheSDKsCachesFiles() throws {
        try touch("AtumDiagnostics/sentry-v2-g0/io.sentry/abc/envelopes/1.json")
        try touch("AtumDiagnostics/sentry-v2-g0/io.sentry/abc/app.hang.event.json")
        try touch("AtumDiagnostics/sentry-v2/SentryCrash/Atum/Reports/report.json")
        try touch("io.sentry/abc/session.current")
        try touch("SentryCrash/Atum/Reports/report.json")
        try touch("INSTALLATION")
        try touch("async.log")
        try touch("com.example.unrelated/keep.db")
        DiagnosticCacheStore.bumpGeneration(defaults)

        let directory = DiagnosticCacheStore.prepare(caches: caches, defaults: defaults)

        XCTAssertEqual(directory.lastPathComponent, "sentry-v2-g1")
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))
        let remaining = try FileManager.default.contentsOfDirectory(atPath: caches.appending(path: "AtumDiagnostics").path)
        XCTAssertEqual(remaining, ["sentry-v2-g1"])
        for path in ["io.sentry", "SentryCrash", "INSTALLATION", "async.log"] {
            XCTAssertFalse(exists(path), path)
        }
        XCTAssertTrue(exists("com.example.unrelated/keep.db"), "other caches are untouched")
    }

    func testStartupKeepsTheCurrentGenerationAcrossConsentedLaunches() throws {
        let directory = DiagnosticCacheStore.prepare(caches: caches, defaults: defaults)
        let report = directory.appending(path: "SentryCrash/Atum/Reports/report.json")
        try FileManager.default.createDirectory(at: report.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: report)

        DiagnosticCacheStore.prepare(caches: caches, defaults: defaults)

        XCTAssertTrue(FileManager.default.fileExists(atPath: report.path),
                      "a crash stored under consent is still sent on the next consented launch")
    }

    func testPurgeAllDeletesEverySentryStore() throws {
        DiagnosticCacheStore.prepare(caches: caches, defaults: defaults)
        try touch("io.sentry/abc/envelopes/1.json")
        try touch("async.log")
        try touch("com.example.unrelated/keep.db")

        DiagnosticCacheStore.purgeAll(caches: caches)

        XCTAssertFalse(exists("AtumDiagnostics"))
        XCTAssertFalse(exists("io.sentry"))
        XCTAssertFalse(exists("async.log"))
        XCTAssertTrue(exists("com.example.unrelated/keep.db"))
    }
}
