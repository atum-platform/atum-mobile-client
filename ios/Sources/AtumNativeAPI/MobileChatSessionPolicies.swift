import Foundation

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
    /// after verified recovery. Each item is retried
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

/// Shares one operation that returns a value or throws. Concurrent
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
/// then `trigger`).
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

    /// The scheduled task is ready. True when it should read now. While
    /// another refresh is still running the request stays pending, so the
    /// next trigger runs it.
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
