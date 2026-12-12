import Foundation

/// Pure rules behind the 2026-10-10 phone chat hotfix (revamp plan §5.1, C1).
/// They hold no SDK state, credentials or message content, so the live
/// adapter and the host tests share them.

/// The Matrix access token lives about 300 s and the SDK's own refresh is off
/// (custody owns the one-time refresh-token spend). While the app is in the
/// foreground the phone renews the session shortly before expiry, through the
/// same runtime replacement pull-to-refresh uses.
public enum MobileMatrixSessionKeepAlivePolicy {
    /// Renew this long before the access token expires.
    public static let refreshLeadSeconds: TimeInterval = 60
    /// Two renewal attempts (successful or not) are at least this far apart,
    /// so an offline phone or a grant shorter than the lead cannot spin.
    public static let attemptSpacingSeconds: TimeInterval = 30
    /// The loop never sleeps for less than this between checks.
    public static let minimumWaitSeconds: TimeInterval = 5

    public enum Step: Equatable, Sendable {
        case renewNow
        case rebuildStored
        case wait(seconds: TimeInterval)
    }

    /// True when the token is expired or inside the renewal lead.
    public static func needsRefresh(expiresAt: Date, now: Date) -> Bool {
        let remaining = expiresAt.timeIntervalSince(now)
        return !remaining.isFinite || remaining <= refreshLeadSeconds
    }

    public static func isExpired(expiresAt: Date, now: Date) -> Bool {
        let remaining = expiresAt.timeIntervalSince(now)
        return !remaining.isFinite || remaining <= 0
    }

    /// What the foreground keep-alive does next.
    public static func nextStep(expiresAt: Date, now: Date, lastAttemptAt: Date?, hasReadySuccessor: Bool = false) -> Step {
        let remaining = hasReadySuccessor ? 0 : expiresAt.timeIntervalSince(now)
        guard remaining.isFinite else { return .renewNow }
        if remaining > refreshLeadSeconds {
            return .wait(seconds: max(minimumWaitSeconds, remaining - refreshLeadSeconds))
        }
        if let lastAttemptAt {
            let elapsed = now.timeIntervalSince(lastAttemptAt)
            if elapsed.isFinite, elapsed >= 0, elapsed < attemptSpacingSeconds {
                return .wait(seconds: max(minimumWaitSeconds, attemptSpacingSeconds - elapsed))
            }
        }
        return hasReadySuccessor ? .rebuildStored : .renewNow
    }

    /// A session that reported itself invalid is renewed automatically only
    /// when the reason is plain expiry, the app is in the foreground and no
    /// attempt ran in the last `attemptSpacingSeconds`. Any other invalid
    /// state keeps today's behaviour (custody decides on the next refresh).
    public static func renewsInvalidSession(expiresAt: Date, now: Date, isForeground: Bool,
                                            lastAttemptAt: Date?) -> Bool {
        guard isForeground, isExpired(expiresAt: expiresAt, now: now) else { return false }
        return nextStep(expiresAt: expiresAt, now: now, lastAttemptAt: lastAttemptAt) == .renewNow
    }
}

/// Failed sends (SDK `EventSendState.sendingFailed(error:isRecoverable:)`).
public enum MobileSendRecoveryPolicy {
    public enum RetryAction: Equatable, Sendable {
        /// A recoverable failure disabled the room's send queue; re-enabling
        /// it resends the room's queue in order.
        case enableRoomQueue
        /// An unrecoverable failure parked the request; only an explicit
        /// retry of that item unparks it.
        case retryParkedRequest
    }

    public static func retryAction(isRecoverable: Bool) -> RetryAction {
        isRecoverable ? .enableRoomQueue : .retryParkedRequest
    }

    /// A request parked because the access token was rejected is retried once
    /// on a renewed session without asking: the SDK only unparks these on its
    /// own token refresh, which the phone does not use. Each item is retried
    /// at most once per session, so a still-rejected token cannot loop.
    public static func autoRetriesAfterRenewal(failureIsExpiredToken: Bool, isRecoverable: Bool,
                                               alreadyRetried: Bool) -> Bool {
        failureIsExpiredToken && !isRecoverable && !alreadyRetried
    }
}

/// Instant send: the composer clears before the SDK call. A send the phone
/// refused before it reached the SDK puts its text back in the composer. If
/// the person already typed something new, the refused text goes after it on
/// a new line (chained sends are refused in tap order, so their order holds).
/// Text refused after the person left the room is not put into another
/// room's composer; the caller logs that case.
public enum MobileComposerDraftPolicy {
    public struct Outcome: Equatable, Sendable {
        public let draft: String
        public let droppedRefusedText: Bool
    }

    public static func draftAfterRefusedSend(currentDraft: String, sentBody: String,
                                             sameRoomOpen: Bool) -> Outcome {
        guard sameRoomOpen else { return Outcome(draft: currentDraft, droppedRefusedText: !sentBody.isEmpty) }
        guard !currentDraft.isEmpty else { return Outcome(draft: sentBody, droppedRefusedText: false) }
        guard !sentBody.isEmpty else { return Outcome(draft: currentDraft, droppedRefusedText: false) }
        return Outcome(draft: currentDraft + "\n" + sentBody, droppedRefusedText: false)
    }
}

/// A renewed session reopens the room with a new timeline that starts with
/// only its latest events and pages older ones in. While that runs, the rows
/// already on screen that are older than everything the new timeline has
/// stay above it, so the transcript neither shrinks nor moves under a person
/// reading further up. Identity is the stable row ID (Matrix event ID).
public enum MobileTimelineHandoverPolicy {
    public static func rows<Row, ID: Equatable>(displayed: [Row], incoming: [Row],
                                               id: (Row) -> ID) -> [Row] {
        // An empty first publish never blanks a transcript that had rows.
        guard let oldestIncoming = incoming.first.map(id) else { return displayed }
        // The new timeline does not overlap what is shown: show it as is.
        guard let overlap = displayed.firstIndex(where: { id($0) == oldestIncoming }) else { return incoming }
        return Array(displayed[..<overlap]) + incoming
    }
}

/// Single flight for the Matrix runtime renewal. The refresh token is
/// one-time: a second replacement started while one is spending would strand
/// custody. A caller that arrives while a run is in progress waits for that
/// run and does not start its own.
@MainActor
public final class MobileSingleFlight {
    private var current: (id: UInt64, task: Task<Void, Never>)?
    private var nextID: UInt64 = 0

    public init() {}

    public var isRunning: Bool { current != nil }

    /// Waits for the run in progress, if any. Returns false when none was.
    public func joinIfRunning() async -> Bool {
        guard let current else { return false }
        await current.task.value
        return true
    }

    /// Returns true when this call ran `operation`, false when it joined a
    /// run that was already in progress.
    @discardableResult
    public func run(_ operation: @escaping @MainActor () async -> Void) async -> Bool {
        if let current {
            await current.task.value
            return false
        }
        nextID &+= 1
        let id = nextID
        let task = Task { @MainActor [weak self] in
            await operation()
            // Cleared inside the run, so no caller can join a finished run.
            if self?.current?.id == id { self?.current = nil }
        }
        current = (id, task)
        await task.value
        return true
    }
}

/// `MobileSingleFlight` for an operation that returns a value or throws:
/// callers that arrive while a run is in progress share its result instead
/// of starting their own. `onSettled` fires once per run with how many
/// callers shared it and whether it failed, so a herd shows as one log line.
@MainActor
public final class MobileSharedFlight<Value: Sendable> {
    private var current: (id: UInt64, task: Task<Value, any Error>, callers: Int)?
    private var nextID: UInt64 = 0
    private let onSettled: @MainActor (_ callers: Int, _ failure: (any Error)?) -> Void

    public init(onSettled: @escaping @MainActor (_ callers: Int, _ failure: (any Error)?) -> Void = { _, _ in }) {
        self.onSettled = onSettled
    }

    public var isRunning: Bool { current != nil }

    /// Shares the run in progress, if any (nil when none is). A caller that
    /// arrives mid-run joins it before touching state the run is changing.
    public func joinIfRunning() async throws -> Value? {
        guard let running = current else { return nil }
        current?.callers += 1
        return try await running.task.value
    }

    public func run(_ operation: @escaping @MainActor () async throws -> Value) async throws -> Value {
        if let running = current {
            current?.callers += 1
            return try await running.task.value
        }
        nextID &+= 1
        let id = nextID
        let task = Task { @MainActor [weak self] () async throws -> Value in
            let result: Result<Value, any Error>
            do { result = .success(try await operation()) }
            catch { result = .failure(error) }
            // Cleared inside the run, so no caller can join a finished run.
            if let self, let settled = self.current, settled.id == id {
                self.current = nil
                if case let .failure(error) = result { self.onSettled(settled.callers, error) }
                else { self.onSettled(settled.callers, nil) }
            }
            return try result.get()
        }
        current = (id, task, 1)
        return try await task.value
    }
}

/// Waits for `operation` at most `limit`. Returns true when it finished in
/// time. A late operation is not cancelled (a renewal or read in progress
/// must be allowed to finish); the caller just stops waiting for it.
public enum MobileBoundedWait {
    @MainActor
    public static func run(atMost limit: Duration,
                           _ operation: @escaping @MainActor () async -> Void) async -> Bool {
        let once = Once()
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let timer = Task { @MainActor in
                try? await Task.sleep(for: limit)
                once.finish(false, continuation)
            }
            Task { @MainActor in
                await operation()
                timer.cancel()
                once.finish(true, continuation)
            }
        }
    }

    @MainActor private final class Once {
        private var done = false
        func finish(_ value: Bool, _ continuation: CheckedContinuation<Bool, Never>) {
            guard !done else { return }
            done = true
            continuation.resume(returning: value)
        }
    }
}

/// One coalesced re-run of the domain reads. A read that failed on a
/// transient auth error marks it pending until auth recovers (`markFailed`
/// then `trigger`); a read whose successful response was discarded because a
/// runtime renewal replaced the session asks for it at once (`request`).
/// Any number of requests while one is pending or scheduled run as one, and
/// a request stays pending until a reread actually starts.
public struct MobileDomainRereadGate: Sendable {
    public private(set) var pending = false
    public private(set) var scheduled = false

    public init() {}

    /// A read failed; reread once auth recovers.
    public mutating func markFailed() { pending = true }

    /// Auth recovered (or a superseded read asked). True when the caller
    /// should schedule the reread task now.
    public mutating func trigger() -> Bool {
        guard pending, !scheduled else { return false }
        scheduled = true
        return true
    }

    /// `markFailed` and `trigger` together: for a response discarded by a swap.
    public mutating func request() -> Bool {
        markFailed()
        return trigger()
    }

    /// The scheduled task is ready. True when it should read now. While
    /// another refresh is still running the request stays pending, so the
    /// next trigger (or that refresh's own swap request) runs it.
    public mutating func start(busy: Bool) -> Bool {
        scheduled = false
        guard pending, !busy else { return false }
        pending = false
        return true
    }

    public mutating func reset() {
        pending = false
        scheduled = false
    }
}

/// What to do with a domain read's response once it arrives. The runtime
/// guards stay: a response is published only to the runtime that asked.
/// When a renewal swapped the runtime (same installation, same client,
/// not signing out) the response is discarded and the read runs again on
/// the new runtime instead of leaving the projection stale.
public enum MobileDomainReadPublication: Equatable, Sendable {
    case publish, rereadAfterRuntimeSwap, drop

    public static func decide(sameInstallation: Bool, sameRuntime: Bool, sameClient: Bool,
                              signingOut: Bool, cancelled: Bool = false) -> Self {
        guard sameInstallation, sameClient, !signingOut else { return .drop }
        if !sameRuntime { return .rereadAfterRuntimeSwap }
        return cancelled ? .drop : .publish
    }
}

/// Runs a step on the current session. When the session was replaced
/// while the step ran (a runtime renewal) and the step failed, runs it
/// once more on the replacement. Every gate of the step runs again there;
/// nothing from the first run carries over.
public enum MobileSessionSwapRetry {
    @MainActor
    public static func run<Session: AnyObject, Value>(
        current: @MainActor () -> Session?,
        onRetry: @MainActor () -> Void = {},
        _ step: @MainActor (Session) async throws -> Value
    ) async throws -> Value {
        guard let first = current() else { throw CancellationError() }
        do {
            return try await step(first)
        } catch {
            guard let next = current(), next !== first else { throw error }
            onRetry()
            return try await step(next)
        }
    }
}
