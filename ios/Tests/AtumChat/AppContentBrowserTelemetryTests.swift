import Foundation
import XCTest
@testable import AtumChat

/// Stage A4-S2I: privacy-safe P0 device telemetry for the in-app browser
/// sheet (`AppContentBrowserTelemetry.swift`), desktop-parity closed
/// vocabulary, bounded integers, and zero URLs/paths/IDs/slugs/free text.
final class AppContentBrowserTelemetryTests: XCTestCase {
    // MARK: Closed vocabulary

    func testRungsEventsAndOutcomesAreTheClosedWireVocabulary() {
        XCTAssertEqual(AppContentBrowserTelemetryRung.allCases.map(\.rawValue),
                       ["cold_create", "reuse_navigate", "reload_in_place"])
        XCTAssertEqual(AppContentBrowserTelemetryEvent.allCases.map(\.rawValue),
                       ["open_complete", "open_failed", "crash", "teardown"])
        XCTAssertEqual(AppContentBrowserTelemetryOutcome.allCases.map(\.rawValue), [
            "ready", "closed", "superseded", "policy_hold", "revoked", "crashed", "mint_failed",
            "launch_failed", "load_failed", "network_offline", "unlinked", "temporarily_unavailable",
            "rate_limited", "security_failure", "account_unavailable",
        ])
        XCTAssertNil(AppContentBrowserTelemetryOutcome(rawValue: "The operation couldn't be completed."))
    }

    func testFailuresMapOntoClosedOutcomesNeverRawErrors() {
        XCTAssertEqual(AppContentBrowserTelemetryOutcome(failure: .launchUnavailable), .mintFailed)
        XCTAssertEqual(AppContentBrowserTelemetryOutcome(failure: .launchError(.unlinked)), .unlinked)
        XCTAssertEqual(AppContentBrowserTelemetryOutcome(failure: .launchError(.temporarilyUnavailable)),
                       .temporarilyUnavailable)
        XCTAssertEqual(AppContentBrowserTelemetryOutcome(failure: .launchError(.launchFailed)), .launchFailed)
        XCTAssertEqual(AppContentBrowserTelemetryOutcome(failure: .offline), .networkOffline)
        XCTAssertEqual(AppContentBrowserTelemetryOutcome(failure: .loadFailed), .loadFailed)
        XCTAssertEqual(AppContentBrowserTelemetryOutcome(failure: .contentProcessTerminated), .crashed)
    }

    // MARK: Bounded integers

    func testMetricsDropNegativesAndClampOverflow() {
        let max = AppContentBrowserTelemetryRecord.maximumMetric
        XCTAssertEqual(max, 2_147_483_647)
        XCTAssertNil(AppContentBrowserTelemetryRecord.sanitize(-1))
        XCTAssertNil(AppContentBrowserTelemetryRecord.sanitize(Int.min))
        XCTAssertNil(AppContentBrowserTelemetryRecord.sanitize(nil))
        XCTAssertEqual(AppContentBrowserTelemetryRecord.sanitize(0), 0)
        XCTAssertEqual(AppContentBrowserTelemetryRecord.sanitize(42), 42)
        XCTAssertEqual(AppContentBrowserTelemetryRecord.sanitize(Int.max), max)

        let record = AppContentBrowserTelemetryRecord(
            event: .openComplete, rung: .coldCreate, outcome: .ready,
            mintMs: -5, loadToCommitMs: Int.max, loadToFinishMs: 10, totalMs: -1,
            idleMs: max + 1, residentMemoryKb: -100)
        XCTAssertNil(record.mintMs)
        XCTAssertEqual(record.loadToCommitMs, max)
        XCTAssertEqual(record.loadToFinishMs, 10)
        XCTAssertNil(record.totalMs)
        XCTAssertEqual(record.idleMs, max)
        XCTAssertNil(record.residentMemoryKb)
        XCTAssertNil(record.withResidentMemoryKb(-1).residentMemoryKb)
        XCTAssertEqual(record.withResidentMemoryKb(Int.max).residentMemoryKb, max)
    }

    func testElapsedIsNilForMissingOrBackwardsStampsAndClampsHugeSpans() {
        XCTAssertEqual(AppContentBrowserTelemetryRecord.elapsed(from: 100, to: 350), 250)
        XCTAssertEqual(AppContentBrowserTelemetryRecord.elapsed(from: 100, to: 100), 0)
        XCTAssertNil(AppContentBrowserTelemetryRecord.elapsed(from: 350, to: 100))
        XCTAssertNil(AppContentBrowserTelemetryRecord.elapsed(from: nil, to: 100))
        XCTAssertNil(AppContentBrowserTelemetryRecord.elapsed(from: 100, to: nil))
        XCTAssertEqual(AppContentBrowserTelemetryRecord.elapsed(from: 0, to: UInt64.max),
                       AppContentBrowserTelemetryRecord.maximumMetric)
    }

    // MARK: Timing state machine

    func testColdSignedOpenReportsMintLoadAndTotalTimingsOnce() {
        var tracker = AppContentBrowserTelemetryTracker()
        XCTAssertNil(tracker.beginIntent(.coldCreate, nowMs: 1_000, loadsImmediately: false))
        tracker.mintFinished(nowMs: 1_250)
        tracker.committed(nowMs: 1_400)
        tracker.committed(nowMs: 1_450) // later commits do not move the first
        let record = tracker.finished(nowMs: 1_600)
        XCTAssertEqual(record, AppContentBrowserTelemetryRecord(
            event: .openComplete, rung: .coldCreate, outcome: .ready,
            mintMs: 250, loadToCommitMs: 150, loadToFinishMs: 350, totalMs: 600))
        XCTAssertNil(tracker.finished(nowMs: 1_700), "open_complete at most once per intent")
        XCTAssertFalse(tracker.isIntentPending)

        // When loadStarted marks actual WKWebView.load issuance after SwiftUI
        // mount latency, load timings measure WebKit's load cleanly while
        // totalMs still covers the entire open.
        var mounted = AppContentBrowserTelemetryTracker()
        mounted.beginIntent(.coldCreate, nowMs: 2_000, loadsImmediately: false)
        mounted.mintFinished(nowMs: 2_200)
        mounted.loadStarted(nowMs: 2_240)
        mounted.committed(nowMs: 2_340)
        let mountedRecord = mounted.finished(nowMs: 2_500)
        XCTAssertEqual(mountedRecord, AppContentBrowserTelemetryRecord(
            event: .openComplete, rung: .coldCreate, outcome: .ready,
            mintMs: 200, loadToCommitMs: 100, loadToFinishMs: 260, totalMs: 500))
    }

    func testStaticAndReloadOpensHaveNoMintTiming() {
        var tracker = AppContentBrowserTelemetryTracker()
        tracker.beginIntent(.reloadInPlace, nowMs: 50, loadsImmediately: true)
        tracker.mintFinished(nowMs: 60) // no mint for a reload: ignored
        tracker.committed(nowMs: 80)
        let record = tracker.finished(nowMs: 100)
        XCTAssertEqual(record, AppContentBrowserTelemetryRecord(
            event: .openComplete, rung: .reloadInPlace, outcome: .ready,
            loadToCommitMs: 30, loadToFinishMs: 50, totalMs: 50))

        var staticOpen = AppContentBrowserTelemetryTracker()
        staticOpen.beginIntent(.coldCreate, nowMs: 0, loadsImmediately: true)
        staticOpen.committed(nowMs: 30)
        let opened = staticOpen.finished(nowMs: 90)
        XCTAssertNil(opened?.mintMs)
        XCTAssertEqual(opened?.loadToCommitMs, 30)
        XCTAssertEqual(opened?.loadToFinishMs, 90)
        XCTAssertEqual(opened?.totalMs, 90)
    }

    func testReuseSwitchSupersedesAPendingIntent() {
        var tracker = AppContentBrowserTelemetryTracker()
        tracker.beginIntent(.coldCreate, nowMs: 0, loadsImmediately: false)
        tracker.mintFinished(nowMs: 10)
        tracker.finished(nowMs: 40)
        XCTAssertNil(tracker.beginIntent(.reuseNavigate, nowMs: 100, loadsImmediately: false),
                     "nothing pending: no superseded record")
        let superseded = tracker.beginIntent(.reuseNavigate, nowMs: 130, loadsImmediately: false)
        XCTAssertEqual(superseded, AppContentBrowserTelemetryRecord(
            event: .openFailed, rung: .reuseNavigate, outcome: .superseded, totalMs: 30))
        tracker.mintFinished(nowMs: 180)
        tracker.committed(nowMs: 200)
        let record = tracker.finished(nowMs: 260)
        XCTAssertEqual(record, AppContentBrowserTelemetryRecord(
            event: .openComplete, rung: .reuseNavigate, outcome: .ready,
            mintMs: 50, loadToCommitMs: 20, loadToFinishMs: 80, totalMs: 130))
    }

    func testFailureIsReportedOnceWithElapsedTimings() {
        var tracker = AppContentBrowserTelemetryTracker()
        tracker.beginIntent(.coldCreate, nowMs: 0, loadsImmediately: false)
        tracker.mintFinished(nowMs: 70)
        let failed = tracker.failed(.unlinked, nowMs: 120)
        XCTAssertEqual(failed, AppContentBrowserTelemetryRecord(
            event: .openFailed, rung: .coldCreate, outcome: .unlinked, mintMs: 70, totalMs: 120))
        XCTAssertNil(tracker.failed(.loadFailed, nowMs: 130))
        XCTAssertNil(tracker.finished(nowMs: 140))

        var mintFailure = AppContentBrowserTelemetryTracker()
        mintFailure.beginIntent(.coldCreate, nowMs: 0, loadsImmediately: false)
        let refused = mintFailure.failed(.mintFailed, nowMs: 90)
        XCTAssertNil(refused?.mintMs)
        XCTAssertNil(refused?.loadToCommitMs)
        XCTAssertEqual(refused?.totalMs, 90)
    }

    func testCrashRecordCarriesIdleAndTotal() {
        var tracker = AppContentBrowserTelemetryTracker()
        tracker.beginIntent(.coldCreate, nowMs: 0, loadsImmediately: false)
        tracker.mintFinished(nowMs: 10)
        tracker.finished(nowMs: 100)
        let crash = tracker.crashed(nowMs: 400)
        XCTAssertEqual(crash, AppContentBrowserTelemetryRecord(
            event: .crash, rung: .coldCreate, outcome: .crashed, totalMs: 400, idleMs: 300))
    }

    func testTeardownReportsPendingIntentThenIdleSinceLastReadyOrInteraction() {
        var tracker = AppContentBrowserTelemetryTracker()
        tracker.beginIntent(.coldCreate, nowMs: 0, loadsImmediately: false)
        XCTAssertEqual(tracker.teardown(.closed, nowMs: 50), [
            AppContentBrowserTelemetryRecord(event: .openFailed, rung: .coldCreate, outcome: .closed, totalMs: 50),
            AppContentBrowserTelemetryRecord(event: .teardown, rung: .coldCreate, outcome: .closed, idleMs: 50),
        ])

        var idle = AppContentBrowserTelemetryTracker()
        idle.beginIntent(.coldCreate, nowMs: 0, loadsImmediately: false)
        idle.mintFinished(nowMs: 10)
        idle.finished(nowMs: 100)
        XCTAssertEqual(idle.teardown(.revoked, nowMs: 1_100), [
            AppContentBrowserTelemetryRecord(event: .teardown, rung: .coldCreate, outcome: .revoked, idleMs: 1_000),
        ])
        idle.noteInteraction(nowMs: 2_000)
        XCTAssertEqual(idle.teardown(.policyHold, nowMs: 2_250).last?.idleMs, 250)
    }

    func testDemotedReuseKeepsItsIntentAcrossTheOldContainersTeardown() {
        var tracker = AppContentBrowserTelemetryTracker()
        tracker.beginIntent(.coldCreate, nowMs: 0, loadsImmediately: false)
        tracker.mintFinished(nowMs: 5)
        tracker.finished(nowMs: 20)
        tracker.beginIntent(.reuseNavigate, nowMs: 100, loadsImmediately: false)
        let teardown = tracker.teardown(.revoked, nowMs: 150, endsPendingIntent: false)
        XCTAssertEqual(teardown.map(\.event), [.teardown])
        XCTAssertTrue(tracker.isIntentPending)
        tracker.demote(to: .coldCreate)
        tracker.mintFinished(nowMs: 150)
        tracker.committed(nowMs: 170)
        let record = tracker.finished(nowMs: 200)
        XCTAssertEqual(record?.rung, .coldCreate)
        XCTAssertEqual(record?.mintMs, 50)
        XCTAssertEqual(record?.totalMs, 100)
    }

    // MARK: Log line

    func testLogLineFormatIsClosedCodeOnly() {
        let full = AppContentBrowserTelemetryRecord(
            event: .openComplete, rung: .reuseNavigate, outcome: .ready,
            mintMs: 1, loadToCommitMs: 2, loadToFinishMs: 3, totalMs: 4, idleMs: 5, residentMemoryKb: 6)
        XCTAssertEqual(full.logLine,
                       "[Atum] app browser event=open_complete rung=reuse_navigate outcome=ready "
                       + "mint_ms=1 load_to_commit_ms=2 load_to_finish_ms=3 total_ms=4 idle_ms=5 resident_memory_kb=6")
        let bare = AppContentBrowserTelemetryRecord(event: .teardown, rung: .coldCreate, outcome: .policyHold)
        XCTAssertEqual(bare.logLine, "[Atum] app browser event=teardown rung=cold_create outcome=policy_hold")
    }

    func testNoRecordOrLineCanCarryURLsPathsIDsSlugsOrFreeText() throws {
        // The record type itself has no field that could hold free text.
        let sample = AppContentBrowserTelemetryRecord(
            event: .openFailed, rung: .coldCreate, outcome: .launchFailed,
            mintMs: 1, loadToCommitMs: 2, loadToFinishMs: 3, totalMs: 4, idleMs: 5, residentMemoryKb: 6)
        for child in Mirror(reflecting: sample).children {
            switch child.value {
            case is AppContentBrowserTelemetryEvent, is AppContentBrowserTelemetryRung,
                 is AppContentBrowserTelemetryOutcome, is Int?:
                continue
            default:
                XCTFail("unexpected telemetry field \(child.label ?? "?")")
            }
        }

        let pattern = try NSRegularExpression(pattern: #"^\[Atum\] app browser( [a-z_]+=[a-z0-9_]+)+$"#)
        let secrets = ["https", "http", "app.example.test", "launch/panel", "code=", "?", "#", "/", "@",
                       "acct-key", "moon", "!room", "atum_start_param", "session"]
        for event in AppContentBrowserTelemetryEvent.allCases {
            for rung in AppContentBrowserTelemetryRung.allCases {
                for outcome in AppContentBrowserTelemetryOutcome.allCases {
                    for metric in [nil, -1, 0, 1_234, Int.max] as [Int?] {
                        let line = AppContentBrowserTelemetryRecord(
                            event: event, rung: rung, outcome: outcome,
                            mintMs: metric, loadToCommitMs: metric, loadToFinishMs: metric,
                            totalMs: metric, idleMs: metric, residentMemoryKb: metric).logLine
                        let range = NSRange(line.startIndex..., in: line)
                        XCTAssertEqual(pattern.numberOfMatches(in: line, range: range), 1, line)
                        let body = line.replacingOccurrences(of: "[Atum] app browser", with: "")
                        for secret in secrets {
                            XCTAssertFalse(body.contains(secret), "\(secret) in \(line)")
                        }
                    }
                }
            }
        }
    }

    // MARK: Sink

    func testSinkAttachesOneFailSafeMemorySampleLogsAndForwards() {
        let logged = LockedBox<[String]>([])
        let forwarded = LockedBox<[AppContentBrowserTelemetryRecord]>([])
        let samples = LockedBox<Int>(0)
        let sink = AppContentBrowserTelemetrySink(
            now: { 7 },
            residentMemoryKb: { samples.mutate { $0 += 1 }; return 2_048 },
            log: { record in logged.mutate { $0.append(record.logLine) } },
            onTelemetry: { record in forwarded.mutate { $0.append(record) } }
        )
        let records = sink.emit([
            AppContentBrowserTelemetryRecord(event: .openFailed, rung: .coldCreate, outcome: .closed),
            nil,
            AppContentBrowserTelemetryRecord(event: .teardown, rung: .coldCreate, outcome: .closed, idleMs: 3),
        ])
        XCTAssertEqual(samples.value, 1, "memory is sampled once per emission")
        XCTAssertEqual(records.map(\.residentMemoryKb), [2_048, 2_048])
        XCTAssertEqual(forwarded.value, records)
        XCTAssertEqual(logged.value, [
            "[Atum] app browser event=open_failed rung=cold_create outcome=closed resident_memory_kb=2048",
            "[Atum] app browser event=teardown rung=cold_create outcome=closed idle_ms=3 resident_memory_kb=2048",
        ])
        XCTAssertEqual(sink.now(), 7)

        XCTAssertTrue(sink.emit(nil as AppContentBrowserTelemetryRecord?).isEmpty)
        XCTAssertEqual(samples.value, 1, "no records: no sample, no log")

        let failing = AppContentBrowserTelemetrySink(residentMemoryKb: { -1 }, log: { _ in })
        XCTAssertNil(failing.emit(AppContentBrowserTelemetryRecord(
            event: .crash, rung: .coldCreate, outcome: .crashed)).first?.residentMemoryKb)
        let unavailable = AppContentBrowserTelemetrySink(residentMemoryKb: { nil }, log: { _ in })
        XCTAssertNil(unavailable.emit(AppContentBrowserTelemetryRecord(
            event: .crash, rung: .coldCreate, outcome: .crashed)).first?.residentMemoryKb)
    }

    func testDefaultSamplersAreFailSafe() {
        let memory = AppContentBrowserTelemetrySink.sampleResidentMemoryKb()
        #if canImport(Darwin)
        XCTAssertNotNil(memory)
        XCTAssertGreaterThan(memory ?? 0, 0)
        #endif
        XCTAssertLessThanOrEqual(memory ?? 0, AppContentBrowserTelemetryRecord.maximumMetric)
        let first = AppContentBrowserTelemetrySink.monotonicMilliseconds()
        let second = AppContentBrowserTelemetrySink.monotonicMilliseconds()
        XCTAssertGreaterThanOrEqual(second, first)
    }
}

/// A tiny thread-safe box for `@Sendable` test closures.
private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        lock.lock(); defer { lock.unlock() }
        return stored
    }

    func mutate(_ body: (inout Value) -> Void) {
        lock.lock(); defer { lock.unlock() }
        body(&stored)
    }
}
