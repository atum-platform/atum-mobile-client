import AtumExtensionCore
import Foundation
import os

/// One per published runtime. A flight shares completion, never authorization.
/// Every waiter (including the initiating request) must prove its own scope,
/// rejection and validity again after the spend has settled.
@MainActor public final class MatrixRefreshAuthority {
    public enum Event: Sendable { case recovered, refused, unavailable }
    private let store: MatrixSessionKeychain
    private let ticket: MatrixCustodyTicket
    private let marker: OIDCInstallationMarker
    private let transport: MASHTTP
    private let current: @MainActor () -> Bool
    private let foreground: @MainActor () -> Bool
    private let beginAssertion: @MainActor () -> (@MainActor () -> Void)
    private let notify: @MainActor (Event) -> Void
    private let flight = MobileSharedFlight<Void>()
    // Cancellation handlers can run off the main actor. Only the last
    // departure before dispatch can prevent a spend. The journal owns it
    // thereafter, independent of all waiter lifetimes.
    private let waiters = OSAllocatedUnfairLock(initialState: Set<UUID>())
    private var refusal: UUID?
    private var retired = false
    private var suspended = false
    private var issued: (token: MatrixBearerRejection, until: Date)?
    public private(set) var lastRecovery: Date?
    public private(set) var retryAt = Date.distantPast

    public init(ticket: MatrixCustodyTicket, store: MatrixSessionKeychain, marker: OIDCInstallationMarker,
                transport: MASHTTP, current: @escaping @MainActor () -> Bool,
                foreground: @escaping @MainActor () -> Bool,
                beginAssertion: @escaping @MainActor () -> (@MainActor () -> Void) = { {} },
                notify: @escaping @MainActor (Event) -> Void = { _ in }) {
        self.ticket = ticket
        self.store = store
        self.marker = marker
        self.transport = transport
        self.current = current
        self.foreground = foreground
        self.beginAssertion = beginAssertion
        self.notify = notify
    }

    public func suspend() { suspended = true }
    public func retire() { retired = true }
    public func drain() async { _ = try? await flight.joinIfRunning() }

    public func reopen() throws {
        guard !retired, current() else { throw CancellationError() }
        try store.validateLocalTeardown(ticket, marker: marker)
        suspended = false
        if refusal != nil { publish(.refused) }
    }

    public var confirmedRefusal: Bool {
        guard let refusal, !flight.isRunning, !retired, !suspended, current(),
              let pending = try? store.localTeardownTicket(matching: ticket, marker: marker) else { return false }
        return pending.hasPendingAttempt(refusal)
    }

    private func validate() throws {
        try Task.checkCancellation()
        guard !retired, !suspended, current() else { throw CancellationError() }
        try store.validateLocalTeardown(ticket, marker: marker)
    }

    public func stored(minimumValidity: TimeInterval = 0,
                       rejecting rejection: MatrixBearerRejection? = nil, combinedOnly: Bool = false) throws -> String {
        guard !combinedOnly || ticket.usesCombinedGrant else { throw OIDCGrantFailure.reauthenticationRequired }
        try validate()
        guard !flight.isRunning, refusal == nil else { throw MatrixRefreshFailure.busy }
        let session = try store.readyTicket(matching: ticket, marker: marker).session
        guard session.expiresAt > Date().addingTimeInterval(max(0, minimumValidity)),
              rejection?.matches(session.accessToken) != true else { throw MatrixCustodyFailure.refreshRequired }
        return session.accessToken
    }

    public func accessToken(rejecting rejection: MatrixBearerRejection? = nil,
                            minimumValidity: TimeInterval = 0, combinedOnly: Bool = false) async throws -> String {
        guard !combinedOnly || ticket.usesCombinedGrant else { throw OIDCGrantFailure.reauthenticationRequired }
        try validate()
        if !flight.isRunning, let token = try? stored(minimumValidity: minimumValidity, rejecting: rejection) {
            return token
        }
        let id = UUID()
        let waiters = waiters
        waiters.withLock { _ = $0.insert(id) }
        defer { waiters.withLock { _ = $0.remove(id) } }
        try await withTaskCancellationHandler {
            do {
                if flight.isRunning {
                    _ = try await flight.joinIfRunning()
                } else {
                    guard refusal == nil else { throw MatrixRefreshFailure.unavailable }
                    try await flight.run { [self] in
                        try await pull(rejection, minimumValidity: max(0, minimumValidity), combinedOnly: combinedOnly)
                    }
                }
            } catch {
                try validate()
                throw error
            }
        } onCancel: {
            waiters.withLock { _ = $0.remove(id) }
        }
        return try stored(minimumValidity: minimumValidity, rejecting: rejection)
    }

    private func pull(_ rejection: MatrixBearerRejection?, minimumValidity: TimeInterval,
                      combinedOnly: Bool) async throws {
        let end = beginAssertion()
        defer { end() }
        do {
            let token = try await store.pull(marker: marker, bound: ticket, combinedOnly: combinedOnly,
                minimumValidity: minimumValidity, rejecting: rejection, using: transport, validate: validate,
                refused: { [self] attempt in refusal = attempt }) { [self] in
                    try validate()
                    let now = Date()
                    guard waiters.withLock({ !$0.isEmpty }) else { throw CancellationError() }
                    guard foreground(), now >= retryAt else { throw MatrixRefreshFailure.unavailable }
                    let active = try store.localTeardownTicket(matching: ticket, marker: marker)
                    if let issued, now < issued.until, now < active.session.expiresAt,
                       issued.token.matches(active.session.accessToken),
                       rejection?.matches(active.session.accessToken) == true {
                        throw MatrixCustodyFailure.refreshRequired
                    }
                }
            try validate()
            lastRecovery = Date()
            issued = (.init(accessToken: token), Date().addingTimeInterval(30))
            retryAt = .distantPast
            publish(.recovered)
        } catch {
            if refusal != nil {
                publish(.refused)
            } else if !(error is CancellationError) {
                if let failure = error as? OIDCRefreshFailure {
                    let minimum = failure.canRecoverLostResponse ? 30 : 3
                    retryAt = Date().addingTimeInterval(Double(max(minimum, failure.retryAfterSeconds ?? 0)))
                } else if error as? MatrixRefreshFailure != .unavailable,
                          error as? MatrixCustodyFailure != .refreshRequired {
                    retryAt = Date().addingTimeInterval(3)
                }
                publish(.unavailable)
            }
            throw error
        }
    }

    private func publish(_ event: Event) {
        // Never re-enter the SDK or teardown from a refresh callback.
        Task { @MainActor [weak self] in
            guard let self else { return }
            await drain()
            guard !retired, !suspended, current() else { return }
            notify(event)
        }
    }
}
