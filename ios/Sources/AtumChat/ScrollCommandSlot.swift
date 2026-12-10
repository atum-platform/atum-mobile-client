import Observation

/// A scroll position written by two parties: the app's own scroll commands
/// and the view framework's write-backs (v1.0.14 transcript watchdog kills,
/// `docs/session-log/2026-12-10-v1014-scroll-update-loop.md`).
///
/// SwiftUI writes a bound `ScrollPosition` back each time it processes a
/// scroll request (`ScrollToScrollStateRequest.update` → the binding's
/// setter). The transcript's position used to be an observed property, so
/// each write-back invalidated the view that read it. The view then read the
/// binding again, SwiftUI queued the request again and wrote it back again.
/// All of this ran inside one transaction flush and never ended. The main
/// thread spun until the watchdog killed the app (`TranscriptViewportState
/// .position.setter` → `ObservationRegistrar.withMutation` →
/// `GraphHost.flushTransactions`).
///
/// - `position` is not observed. Write-backs and reads re-render nothing.
/// - `commands` changes only in `command(_:)`, the app's own scroll
///   requests. The view that hands the position to the framework reads
///   `commands`, so it reads the position again exactly once per request.
///   It does so under the request's transaction, so an animated request
///   still animates.
@available(macOS 14.0, iOS 17.0, *)
@MainActor
@Observable
public final class ScrollCommandSlot<Position> {
    /// The framework's side: what it last wrote back, or the latest command.
    @ObservationIgnored public var position: Position
    /// Counts the app's scroll commands. The only observed property.
    public private(set) var commands: UInt64 = 0

    public init(_ position: Position) {
        self.position = position
    }

    /// The app asks for a scroll: the position changes and readers of
    /// `commands` hand it to the framework once.
    public func command(_ change: (inout Position) -> Void) {
        change(&position)
        commands &+= 1
    }
}
