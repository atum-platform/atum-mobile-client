import Foundation

/// Admits one holder at a time so the notification extension never keeps two
/// SDK clients alive inside its memory budget. Later callers wait in arrival
/// order, up to `maxWaiters`; a full queue fails at once with `Full`.
/// A waiter whose task is cancelled (the delivery deadline or OS expiry
/// cancels its fetch) leaves the queue and throws `CancellationError`.
public actor NotificationFetchGate {
    public struct Full: Error, Equatable { public init() {} }

    private let maxWaiters: Int
    private var busy = false
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, any Error>)] = []

    public init(maxWaiters: Int = 4) { self.maxWaiters = maxWaiters }

    package var waitingCount: Int { waiters.count }
    package var isBusy: Bool { busy }
    public var hasWaiters: Bool { !waiters.isEmpty }
    public var isIdle: Bool { !busy && waiters.isEmpty }

    public func run<T: Sendable>(_ body: @Sendable () async throws -> T) async throws -> T {
        try await acquire()
        defer { release() }
        try Task.checkCancellation()
        return try await body()
    }

    private func acquire() async throws {
        try Task.checkCancellation()
        guard busy else { busy = true; return }
        guard waiters.count < maxWaiters else { throw Full() }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                self.enqueue(id, continuation)
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    /// Runs on this actor, so the cancelled check and the append are atomic
    /// with respect to `cancel(_:)`, which also runs here.
    private func enqueue(_ id: UUID, _ continuation: CheckedContinuation<Void, any Error>) {
        if Task.isCancelled { continuation.resume(throwing: CancellationError()) }
        else { waiters.append((id, continuation)) }
    }

    /// Hands the slot straight to the oldest waiter, so `busy` stays set.
    private func release() {
        if waiters.isEmpty { busy = false } else { waiters.removeFirst().continuation.resume() }
    }

    /// A waiter already handed the slot is gone from the queue; `run` sees its
    /// cancellation and releases the slot again.
    private func cancel(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }
}
