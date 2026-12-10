import XCTest
import AtumTelemetry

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
        for name in ["exc_bad_access", "SIGNAL_FROM_ALICE", "EXC_", "SIG", "SIGTOOLONGNAME", "MyError"] {
            XCTAssertEqual(CrashEventScrubber.exceptionType(name), "Exception", name)
        }
    }
}

final class DiagnosticUploadSessionTests: XCTestCase {
    /// Port 9 (discard) on loopback refuses quickly; the point is only to tell
    /// a cancelled task from one that was allowed to try.
    private let target = URL(string: "http://127.0.0.1:9/api/1/envelope/")!

    func testOpenSessionLetsRequestsTry() {
        let uploads = DiagnosticUploadSession()
        let done = expectation(description: "completed")
        let task = uploads.session.dataTask(with: target) { _, _, error in
            XCTAssertNotEqual((error as? URLError)?.code, .cancelled)
            done.fulfill()
        }
        task.resume()
        wait(for: [done], timeout: 10)
    }

    func testClosedSessionCancelsEveryNewTask() {
        let uploads = DiagnosticUploadSession()
        _ = uploads.session
        uploads.close()
        XCTAssertFalse(uploads.isOpen)
        let done = expectation(description: "cancelled")
        let task = uploads.session.dataTask(with: target) { _, _, error in
            XCTAssertEqual((error as? URLError)?.code, .cancelled)
            done.fulfill()
        }
        task.resume()
        wait(for: [done], timeout: 10)
    }

    func testEachRunGetsItsOwnSession() {
        let first = DiagnosticUploadSession()
        first.close()
        let second = DiagnosticUploadSession()
        XCTAssertTrue(second.isOpen)
        XCTAssertFalse(first.session === second.session)
    }
}

final class DiagnosticCacheStoreTests: XCTestCase {
    private var caches: URL!

    override func setUpWithError() throws {
        caches = FileManager.default.temporaryDirectory
            .appending(path: "DiagnosticCacheStoreTests-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: caches)
    }

    private func touch(_ path: String) throws {
        let url = caches.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
    }

    private func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: caches.appending(path: path).path)
    }

    func testPrepareStartsTheCurrentPolicyEmptyOfOlderState() throws {
        try touch("io.sentry/abc/envelopes/1.json")
        try touch("io.sentry/abc/session.current")
        try touch("SentryCrash/Atum/Reports/report.json")
        try touch("INSTALLATION")
        try touch("AtumDiagnostics/sentry-v1/io.sentry/abc/app.hang.event.json")
        try touch("com.example.unrelated/keep.db")

        let directory = DiagnosticCacheStore.prepare(caches: caches)

        XCTAssertEqual(directory.lastPathComponent, DiagnosticCacheStore.policyVersion)
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertFalse(exists("io.sentry"))
        XCTAssertFalse(exists("SentryCrash"))
        XCTAssertFalse(exists("INSTALLATION"))
        XCTAssertFalse(exists("AtumDiagnostics/sentry-v1"))
        XCTAssertTrue(exists("com.example.unrelated/keep.db"), "other caches are untouched")
    }

    func testPrepareKeepsTheCurrentStoreAcrossLaunches() throws {
        let directory = DiagnosticCacheStore.prepare(caches: caches)
        let report = directory.appending(path: "SentryCrash/Atum/Reports/report.json")
        try FileManager.default.createDirectory(at: report.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: report)

        DiagnosticCacheStore.prepare(caches: caches)

        XCTAssertTrue(FileManager.default.fileExists(atPath: report.path),
                      "a crash stored under consent is still sent on the next consented launch")
    }

    func testPurgeDeletesEverySentryStore() throws {
        let directory = DiagnosticCacheStore.prepare(caches: caches)
        try Data("x".utf8).write(to: directory.appending(path: "INSTALLATION"))
        try touch("io.sentry/abc/envelopes/1.json")
        try touch("com.example.unrelated/keep.db")

        DiagnosticCacheStore.purge(caches: caches)

        XCTAssertFalse(exists("AtumDiagnostics"))
        XCTAssertFalse(exists("io.sentry"))
        XCTAssertTrue(exists("com.example.unrelated/keep.db"))
    }
}
