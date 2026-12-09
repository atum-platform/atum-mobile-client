import Foundation
#if canImport(Darwin)
import Darwin
#endif
#if canImport(os)
import os
#endif

/// Stage A4-S2I (master spec §3 Slice A4-S2, T10): privacy-safe P0 device
/// timing, memory, crash and idle telemetry for the in-app browser sheet
/// (`AppContentBrowser`), mirroring desktop `electron/app-view/telemetry.ts`.
///
/// Every emitted field is closed-vocabulary (a Swift enum, so an
/// out-of-vocabulary value cannot be constructed) or a bounded non-negative
/// integer. Zero URLs, zero paths, zero query/fragment strings, zero
/// account/user/room/session/view IDs, zero app slugs and zero free text ever
/// reach a record or a log line: the record type has no field that could hold
/// one.
///
/// The numbers exist to decide empirically whether one parked view (T10) or a
/// future authority-verified warm reauth is ever warranted; until then the
/// sheet keeps exactly one visible `WKWebView` and no parked pool.

/// How the visible container served the open.
public enum AppContentBrowserTelemetryRung: String, CaseIterable, Equatable, Sendable {
    /// A brand-new non-persistent `WKWebView` (first open, reopen after any
    /// continuity loss, or a route switch the live container could not serve).
    case coldCreate = "cold_create"
    /// A route switch loaded a fresh signed launch into the live container.
    case reuseNavigate = "reuse_navigate"
    /// `WKWebView.reload()` of a replay-safe committed document.
    case reloadInPlace = "reload_in_place"
}

/// What happened.
public enum AppContentBrowserTelemetryEvent: String, CaseIterable, Equatable, Sendable {
    case openComplete = "open_complete"
    case openFailed = "open_failed"
    case crash
    case teardown
}

/// Closed outcome class. Never a raw error string.
public enum AppContentBrowserTelemetryOutcome: String, CaseIterable, Equatable, Sendable {
    case ready
    /// The sheet was closed or swipe-dismissed.
    case closed
    /// A newer intent (route switch, relaunch) replaced this one.
    case superseded
    /// A4-S0 `LinkPolicy` opaque hold.
    case policyHold = "policy_hold"
    /// Account, account generation, app or binding continuity changed.
    case revoked
    /// WebKit's web content process terminated.
    case crashed
    /// The signed launch could not be minted.
    case mintFailed = "mint_failed"
    /// The launch endpoint refused the launch (`atum-launch-error`).
    case launchFailed = "launch_failed"
    /// The main-frame load failed.
    case loadFailed = "load_failed"
    /// The device is offline.
    case networkOffline = "network_offline"
    /// The app account is not linked (`atum-launch-error: unlinked`).
    case unlinked
    /// The app cannot launch right now (`atum-launch-error`).
    case temporarilyUnavailable = "temporarily_unavailable"
    /// Desktop parity vocabulary (not produced by the phone today).
    case rateLimited = "rate_limited"
    case securityFailure = "security_failure"
    /// The signed-in account went away while the sheet was open.
    case accountUnavailable = "account_unavailable"

    /// The closed outcome for a native failure notice.
    public init(failure: AppContentLoadFailure) {
        switch failure {
        case .launchUnavailable: self = .mintFailed
        case let .launchError(error):
            switch error {
            case .unlinked: self = .unlinked
            case .temporarilyUnavailable: self = .temporarilyUnavailable
            case .launchFailed: self = .launchFailed
            }
        case .offline: self = .networkOffline
        case .loadFailed: self = .loadFailed
        case .contentProcessTerminated: self = .crashed
        }
    }
}

/// One telemetry record. Metrics are sanitized on construction: a negative
/// value is dropped (nil, desktop parity) and an overflow is clamped to
/// `maximumMetric`.
public struct AppContentBrowserTelemetryRecord: Equatable, Sendable {
    /// Upper bound for every metric (2^31 - 1: ~24.8 days in ms, ~2 TiB in KiB).
    public static let maximumMetric = Int(Int32.max)

    public let event: AppContentBrowserTelemetryEvent
    public let rung: AppContentBrowserTelemetryRung
    public let outcome: AppContentBrowserTelemetryOutcome
    /// Intent start to signed launch URL in hand.
    public let mintMs: Int?
    /// Load issued to first main-frame commit.
    public let loadToCommitMs: Int?
    /// Load issued to main-frame `didFinish`.
    public let loadToFinishMs: Int?
    /// Intent start to terminal event (finish or failure).
    public let totalMs: Int?
    /// Since the last ready document or user interaction (teardown only).
    public let idleMs: Int?
    /// The host process's physical footprint in KiB at emission (WebKit's
    /// content process is out of process and not readable from the app).
    public let residentMemoryKb: Int?

    public init(
        event: AppContentBrowserTelemetryEvent,
        rung: AppContentBrowserTelemetryRung,
        outcome: AppContentBrowserTelemetryOutcome,
        mintMs: Int? = nil,
        loadToCommitMs: Int? = nil,
        loadToFinishMs: Int? = nil,
        totalMs: Int? = nil,
        idleMs: Int? = nil,
        residentMemoryKb: Int? = nil
    ) {
        self.event = event
        self.rung = rung
        self.outcome = outcome
        self.mintMs = Self.sanitize(mintMs)
        self.loadToCommitMs = Self.sanitize(loadToCommitMs)
        self.loadToFinishMs = Self.sanitize(loadToFinishMs)
        self.totalMs = Self.sanitize(totalMs)
        self.idleMs = Self.sanitize(idleMs)
        self.residentMemoryKb = Self.sanitize(residentMemoryKb)
    }

    /// Bounded non-negative integer or nil.
    public static func sanitize(_ value: Int?) -> Int? {
        guard let value, value >= 0 else { return nil }
        return min(value, maximumMetric)
    }

    /// Whole milliseconds between two monotonic millisecond stamps; nil when
    /// either is missing or the clock went backwards.
    public static func elapsed(from start: UInt64?, to end: UInt64?) -> Int? {
        guard let start, let end, end >= start else { return nil }
        return sanitize(Int(clamping: end - start))
    }

    /// The same record with the memory sample attached (sanitized).
    public func withResidentMemoryKb(_ value: Int?) -> AppContentBrowserTelemetryRecord {
        AppContentBrowserTelemetryRecord(
            event: event, rung: rung, outcome: outcome,
            mintMs: mintMs, loadToCommitMs: loadToCommitMs, loadToFinishMs: loadToFinishMs,
            totalMs: totalMs, idleMs: idleMs, residentMemoryKb: value
        )
    }

    /// Closed-code log line:
    /// `[Atum] app browser event=<event> rung=<rung> outcome=<outcome> [metrics...]`.
    /// Strictly zero identifiers, URLs, paths, slugs or free text: every token
    /// is an enum raw value or an integer.
    public var logLine: String {
        var parts = [
            "[Atum] app browser",
            "event=\(event.rawValue)",
            "rung=\(rung.rawValue)",
            "outcome=\(outcome.rawValue)",
        ]
        if let mintMs { parts.append("mint_ms=\(mintMs)") }
        if let loadToCommitMs { parts.append("load_to_commit_ms=\(loadToCommitMs)") }
        if let loadToFinishMs { parts.append("load_to_finish_ms=\(loadToFinishMs)") }
        if let totalMs { parts.append("total_ms=\(totalMs)") }
        if let idleMs { parts.append("idle_ms=\(idleMs)") }
        if let residentMemoryKb { parts.append("resident_memory_kb=\(residentMemoryKb)") }
        return parts.joined(separator: " ")
    }
}

/// The pure timing state machine for one sheet presentation. Callers pass
/// monotonic millisecond stamps; the tracker returns the records to emit
/// (without memory samples, which the sink attaches at emission).
///
/// Each navigation intent (open, route switch, relaunch, reload) completes at
/// most once: `open_complete` on its first main-frame finish, or `open_failed`
/// when it fails, is superseded or is torn down first.
public struct AppContentBrowserTelemetryTracker: Equatable, Sendable {
    public private(set) var rung: AppContentBrowserTelemetryRung?
    /// An intent is in flight (started, not yet complete or failed).
    public private(set) var isIntentPending = false
    private var intentStartMs: UInt64?
    /// The pending intent waits for a signed launch mint (not a static entry
    /// or a reload, which load immediately).
    private var awaitsMint = false
    private var mintEndMs: UInt64?
    private var loadStartMs: UInt64?
    private var commitMs: UInt64?
    private var lastActivityMs: UInt64?

    public init() {}

    /// A new intent begins. A still-pending prior intent is reported as
    /// `open_failed` / `superseded`.
    @discardableResult
    public mutating func beginIntent(
        _ rung: AppContentBrowserTelemetryRung,
        nowMs: UInt64,
        loadsImmediately: Bool
    ) -> AppContentBrowserTelemetryRecord? {
        let superseded = failPending(.superseded, nowMs: nowMs)
        self.rung = rung
        isIntentPending = true
        intentStartMs = nowMs
        awaitsMint = !loadsImmediately
        mintEndMs = nil
        loadStartMs = loadsImmediately ? nowMs : nil
        commitMs = nil
        lastActivityMs = nowMs
        return superseded
    }

    /// A reuse intent turned out unservable by the live container (continuity
    /// changed at mint): it is reported as a cold create.
    public mutating func demote(to rung: AppContentBrowserTelemetryRung) {
        guard isIntentPending else { return }
        self.rung = rung
    }

    /// The signed launch URL arrived. Sets `loadStartMs` as a fallback until
    /// `loadStarted(nowMs:)` marks when WebKit actually receives `load`.
    public mutating func mintFinished(nowMs: UInt64) {
        guard isIntentPending, awaitsMint, mintEndMs == nil else { return }
        mintEndMs = nowMs
        loadStartMs = nowMs
    }

    /// WebKit actually received `load(_:)` for the pending signed launch, so
    /// `loadToCommitMs` and `loadToFinishMs` exclude SwiftUI mount latency.
    public mutating func loadStarted(nowMs: UInt64) {
        guard isIntentPending, commitMs == nil else { return }
        loadStartMs = nowMs
    }

    /// The first main-frame commit of the pending intent.
    public mutating func committed(nowMs: UInt64) {
        guard isIntentPending, commitMs == nil else { return }
        commitMs = nowMs
    }

    /// The pending intent's main frame finished: `open_complete` once.
    @discardableResult
    public mutating func finished(nowMs: UInt64) -> AppContentBrowserTelemetryRecord? {
        lastActivityMs = nowMs
        guard isIntentPending, let rung else { return nil }
        isIntentPending = false
        return AppContentBrowserTelemetryRecord(
            event: .openComplete,
            rung: rung,
            outcome: .ready,
            mintMs: AppContentBrowserTelemetryRecord.elapsed(from: mintEndMs == nil ? nil : intentStartMs, to: mintEndMs),
            loadToCommitMs: AppContentBrowserTelemetryRecord.elapsed(from: loadStartMs, to: commitMs ?? nowMs),
            loadToFinishMs: AppContentBrowserTelemetryRecord.elapsed(from: loadStartMs, to: nowMs),
            totalMs: AppContentBrowserTelemetryRecord.elapsed(from: intentStartMs, to: nowMs)
        )
    }

    /// The pending intent failed: `open_failed` once.
    @discardableResult
    public mutating func failed(
        _ outcome: AppContentBrowserTelemetryOutcome,
        nowMs: UInt64
    ) -> AppContentBrowserTelemetryRecord? {
        failPending(outcome, nowMs: nowMs)
    }

    /// WebKit's content process terminated.
    public mutating func crashed(nowMs: UInt64) -> AppContentBrowserTelemetryRecord {
        AppContentBrowserTelemetryRecord(
            event: .crash,
            rung: rung ?? .coldCreate,
            outcome: .crashed,
            totalMs: AppContentBrowserTelemetryRecord.elapsed(from: intentStartMs, to: nowMs),
            idleMs: AppContentBrowserTelemetryRecord.elapsed(from: lastActivityMs, to: nowMs)
        )
    }

    /// A user interaction (Back, Forward, page switch, Reload) resets idle.
    public mutating func noteInteraction(nowMs: UInt64) {
        lastActivityMs = nowMs
    }

    /// The visible container is destroyed. A pending intent is reported first
    /// as `open_failed` with the same outcome (unless `endsPendingIntent` is
    /// false: a reuse switch demoted to a cold create keeps its intent); the
    /// `teardown` record carries the idle time since the last ready document
    /// or interaction.
    @discardableResult
    public mutating func teardown(
        _ outcome: AppContentBrowserTelemetryOutcome,
        nowMs: UInt64,
        endsPendingIntent: Bool = true
    ) -> [AppContentBrowserTelemetryRecord] {
        var records: [AppContentBrowserTelemetryRecord] = []
        if endsPendingIntent, let failed = failPending(outcome, nowMs: nowMs) { records.append(failed) }
        records.append(AppContentBrowserTelemetryRecord(
            event: .teardown,
            rung: rung ?? .coldCreate,
            outcome: outcome,
            idleMs: AppContentBrowserTelemetryRecord.elapsed(from: lastActivityMs, to: nowMs)
        ))
        return records
    }

    private mutating func failPending(
        _ outcome: AppContentBrowserTelemetryOutcome,
        nowMs: UInt64
    ) -> AppContentBrowserTelemetryRecord? {
        guard isIntentPending, let rung else { return nil }
        isIntentPending = false
        return AppContentBrowserTelemetryRecord(
            event: .openFailed,
            rung: rung,
            outcome: outcome,
            mintMs: AppContentBrowserTelemetryRecord.elapsed(from: mintEndMs == nil ? nil : intentStartMs, to: mintEndMs),
            loadToCommitMs: AppContentBrowserTelemetryRecord.elapsed(from: commitMs == nil ? nil : loadStartMs, to: commitMs),
            totalMs: AppContentBrowserTelemetryRecord.elapsed(from: intentStartMs, to: nowMs)
        )
    }
}

/// Emission: attaches a fail-safe memory sample, writes the closed-code line
/// to `os.Logger`, and forwards the record to an injectable callback.
public struct AppContentBrowserTelemetrySink: Sendable {
    /// Monotonic milliseconds.
    public var now: @Sendable () -> UInt64
    /// Physical footprint in KiB, nil when unavailable.
    public var residentMemoryKb: @Sendable () -> Int?
    /// Writes the record's closed-code line (defaults to `os.Logger`). Takes
    /// the record, never a string, so nothing caller-supplied can be logged.
    public var log: @Sendable (AppContentBrowserTelemetryRecord) -> Void
    /// Deterministic test hook / future upload seam.
    public var onTelemetry: (@Sendable (AppContentBrowserTelemetryRecord) -> Void)?

    public init(
        now: @escaping @Sendable () -> UInt64 = AppContentBrowserTelemetrySink.monotonicMilliseconds,
        residentMemoryKb: @escaping @Sendable () -> Int? = AppContentBrowserTelemetrySink.sampleResidentMemoryKb,
        log: @escaping @Sendable (AppContentBrowserTelemetryRecord) -> Void = AppContentBrowserTelemetrySink.writeToSystemLog,
        onTelemetry: (@Sendable (AppContentBrowserTelemetryRecord) -> Void)? = nil
    ) {
        self.now = now
        self.residentMemoryKb = residentMemoryKb
        self.log = log
        self.onTelemetry = onTelemetry
    }

    /// Emits `records` (nil entries skipped). Memory is sampled once per call.
    @discardableResult
    public func emit(_ records: [AppContentBrowserTelemetryRecord?]) -> [AppContentBrowserTelemetryRecord] {
        let present = records.compactMap { $0 }
        guard !present.isEmpty else { return [] }
        let memory = AppContentBrowserTelemetryRecord.sanitize(residentMemoryKb())
        let sampled = present.map { $0.withResidentMemoryKb(memory) }
        for record in sampled {
            log(record)
            onTelemetry?(record)
        }
        return sampled
    }

    @discardableResult
    public func emit(_ record: AppContentBrowserTelemetryRecord?) -> [AppContentBrowserTelemetryRecord] {
        emit([record])
    }

    @Sendable
    public static func monotonicMilliseconds() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds / 1_000_000
    }

    /// Darwin `task_info(TASK_VM_INFO).phys_footprint` in KiB, fail-safe.
    @Sendable
    public static func sampleResidentMemoryKb() -> Int? {
        #if canImport(Darwin)
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return AppContentBrowserTelemetryRecord.sanitize(Int(clamping: info.phys_footprint / 1024))
        #else
        return nil
        #endif
    }

    #if canImport(os)
    private static let logger = Logger(subsystem: "com.atum.mobile", category: "app-browser")
    #endif

    /// The line is built only from closed-vocabulary enum raw values and
    /// integers (`AppContentBrowserTelemetryRecord.logLine`), so it is safe to
    /// mark public; nothing caller-supplied can reach it.
    @Sendable
    public static func writeToSystemLog(_ record: AppContentBrowserTelemetryRecord) {
        #if canImport(os)
        logger.info("\(record.logLine, privacy: .public)")
        #endif
    }
}
