import Foundation

/// The NSE uses the app's journaled OIDC rotation, never the SDK's automatic
/// refresh. Only the shared Matrix record is writable; identity/store selection
/// comes from custody, never from the push. Ten seconds covers discovery,
/// one token POST, optional JWKS, verification and durable token readback on
/// a slow or waking network; it stays well inside `NotificationService`'s
/// 20-second delivery deadline, which still cancels the whole fetch.
public enum MatrixNotificationSession {
    /// The whole custody read and any refresh (`bounded`'s default).
    package static let defaultBound: Double = 10
    /// No refresh spend is journaled after this much of the bound has gone,
    /// leaving at least four seconds for POST, JWKS and the durable save.
    package static let latestSpendStartDelay: Duration = .seconds(6)

    @MainActor public static func current() async throws -> MatrixCustodyTicket {
        let latestSpendStart = ContinuousClock.now.advanced(by: latestSpendStartDelay)
        return try await bounded {
            let reader = try MatrixSessionReader.notificationReader()
            let ticket: MatrixCustodyTicket
            do {
                let lease = try MatrixRefreshLease.acquire()
                defer { withExtendedLifetime(lease) {} }
                ticket = try reader.loadForRefresh()
            }
            // Refuse an inaccessible/missing store before risking a token spend.
            do { _ = try MatrixStoreDirectory().requireExisting(generation: ticket.generation) }
            catch let error as MatrixStoreFailure { throw error }
            catch { throw MatrixStoreFailure.unavailable }
            if ticket.session.expiresAt > Date().addingTimeInterval(30) { return ticket }
            let transport = MASHTTP()
            // Reachability and verified issuer metadata before the spend journal.
            let metadata = try await MASProduction.metadata(using: transport)
            try Task.checkCancellation()
            let keychain = MatrixSessionKeychain(generation: ticket.generation,
                clients: try MASProduction.clients(), metadata: metadata)
            let resume = try keychain.resumeGrantForNotificationRefresh(ticket: ticket)
            let refresh = try OIDCGrantRefresh(resuming: resume)
            _ = try await refresh.accessToken(now: Date(), minimumValidity: 30, preflight: {
                // Do not journal a spend at the tail of the deadline after slow
                // discovery. Leave at least four seconds for POST/JWKS/save.
                guard ContinuousClock.now < latestSpendStart else { throw MatrixRefreshFailure.timedOut }
            }) { request in
                try await transport.refresh(request, metadata: metadata)
            }
            try Task.checkCancellation()
            let updated = try reader.loadCurrent()
            guard updated.generation == ticket.generation,
                  updated.envelope.installationID == ticket.envelope.installationID else {
                throw MatrixRefreshFailure.recordChanged
            }
            return updated
        }
    }

    @MainActor package static func bounded<T: Sendable>(seconds: Double = defaultBound,
        operation: @escaping @MainActor @Sendable () async throws -> T) async throws -> T {
        let work = Task { try await operation() }
        let deadline = Task {
            try await Task.sleep(for: .seconds(seconds))
            work.cancel()
        }
        defer { deadline.cancel() }
        return try await withTaskCancellationHandler {
            do { return try await work.value }
            catch {
                if work.isCancelled { throw MatrixRefreshFailure.timedOut }
                throw error
            }
        } onCancel: { work.cancel() }
    }
}
