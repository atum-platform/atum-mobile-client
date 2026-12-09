import Foundation
import Observation
import os

/// One derived value that several views share, built once per change of the
/// observed state it reads (S3). Observation has no derived-value cache of
/// its own, so each view that needed the chat list's rows built them again.
///
/// - `value` is always what `compute` would return now. It is rebuilt only
///   after something `compute` read has changed.
/// - A view that reads a value the memo already holds tracks `revision`
///   alone. `revision` moves only when a rebuilt value differs, so a change
///   that leaves the value equal re-runs no such reader.
/// - A view whose own read did the rebuild tracks what `compute` read
///   instead (tracking inside a tracked read joins the reader's), for that
///   one pass. The memo normally rebuilds first, on the main-actor turn
///   after a change.
///
/// `compute` must read main-actor state. Capture the owner weakly in it: the
/// memo keeps `compute` for its whole life.
@available(macOS 14.0, iOS 17.0, *)
@MainActor
@Observable
public final class ObservedMemo<Value: Equatable> {
    /// Moves once each time a rebuilt value differs from the one readers hold.
    public private(set) var revision: UInt64 = 0
    /// Moves on `reset`. Every reader tracks it.
    public private(set) var resets: UInt64 = 0
    @ObservationIgnored private let compute: @MainActor () -> Value
    @ObservationIgnored private var cached: Value?
    /// A reader rebuilt a different value; the other readers are told on the
    /// next main-actor turn, never inside that reader's view update.
    @ObservationIgnored private var owesRevision = false
    /// Set by Observation's change callback, on the thread that makes the change.
    private nonisolated let stale = OSAllocatedUnfairLock(initialState: true)

    public init(_ compute: @escaping @MainActor () -> Value) {
        self.compute = compute
    }

    public var value: Value {
        _ = resets
        if let cached, !stale.withLock({ $0 }) {
            _ = revision
            return cached
        }
        // This reader now tracks what `compute` reads, so the revision owed
        // to the others must not run it a second time for the same value.
        return rebuild()
    }

    /// Forgets the value (sign-out, another account, a replaced session). The
    /// next read builds it again, and every reader is told.
    public func reset() {
        let hadValue = cached != nil
        cached = nil
        owesRevision = false
        stale.withLock { $0 = true }
        if hadValue { resets &+= 1 }
    }

    private func rebuild() -> Value {
        stale.withLock { $0 = false }
        let fresh = withObservationTracking {
            compute()
        } onChange: { [weak self] in
            self?.inputWillChange()
        }
        if let cached, cached != fresh { owesRevision = true }
        cached = fresh
        return fresh
    }

    /// Observation calls this once, before the change lands. The value is
    /// rebuilt after it, on the main actor.
    private nonisolated func inputWillChange() {
        stale.withLock { $0 = true }
        Task { @MainActor [weak self] in self?.settle() }
    }

    private func settle() {
        // Nothing has read the value since the change: rebuild it here, so
        // readers hear about a different value. After `reset` nobody holds one.
        if cached != nil, stale.withLock({ $0 }) { _ = rebuild() }
        guard owesRevision else { return }
        owesRevision = false
        revision &+= 1
    }
}
