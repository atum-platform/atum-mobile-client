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
        let transport = MASHTTP()
        return try await current(
            reader: try MatrixSessionReader.notificationReader(),
            expectedIssuer: MASProduction.issuer,
            clients: try MASProduction.clients(),
            acquireLease: { try MatrixRefreshLease.acquire() },
            requireStore: { generation in
                do { _ = try MatrixStoreDirectory().requireExisting(generation: generation) }
                catch let error as MatrixStoreFailure { throw error }
                catch { throw MatrixStoreFailure.unavailable }
            },
            makeKeychain: { generation, clients, metadata in
                MatrixSessionKeychain(generation: generation, clients: clients, metadata: metadata)
            },
            discoverMetadata: { try await MASProduction.metadata(using: transport) },
            exchange: { request, metadata in try await transport.refresh(request, metadata: metadata) }
        )
    }

    @MainActor package static func current(
        bound: Double = defaultBound,
        now: @escaping @Sendable () -> Date = { Date() },
        reader: MatrixSessionReader,
        expectedIssuer: String,
        clients: MASPublicClients,
        acquireLease: @escaping @MainActor @Sendable () throws -> MatrixRefreshLease,
        requireStore: @escaping @MainActor @Sendable (UUID) throws -> Void,
        makeKeychain: @escaping @MainActor @Sendable (UUID, MASPublicClients, MASMetadata) -> MatrixSessionKeychain,
        discoverMetadata: @escaping @MainActor @Sendable () async throws -> MASMetadata,
        exchange: @escaping @MainActor @Sendable (URLRequest, MASMetadata) async throws -> OIDCRefreshReply
    ) async throws -> MatrixCustodyTicket {
        let latestSpendStart = ContinuousClock.now.advanced(by: latestSpendStartDelay)
        return try await bounded(seconds: bound) {
            let ticket: MatrixCustodyTicket
            do {
                let lease = try acquireLease()
                defer { withExtendedLifetime(lease) {} }
                ticket = try reader.loadForRefresh()
            }
            // Refuse an inaccessible/missing store before risking a token spend.
            try requireStore(ticket.generation)
            if ticket.session.expiresAt > now().addingTimeInterval(30) { return ticket }

            @MainActor func runRefresh(using metadata: MASMetadata, allowEndpointFallback: Bool) async throws -> Bool {
                let keychain = makeKeychain(ticket.generation, clients, metadata)
                let resume = try keychain.resumeGrantForNotificationRefresh(ticket: ticket)
                let refresh = try OIDCGrantRefresh(resuming: resume)
                var shouldFallbackToDiscovery = false
                do {
                    _ = try await refresh.accessToken(now: now(), minimumValidity: 30, preflight: {
                        // Do not journal a spend at the tail of the deadline after slow
                        // discovery. Leave at least four seconds for POST/JWKS/save.
                        guard ContinuousClock.now < latestSpendStart else { throw MatrixRefreshFailure.timedOut }
                    }) { request in
                        do {
                            return try await exchange(request, metadata)
                        } catch let failure as OIDCRefreshFailure
                            where allowEndpointFallback && Self.shouldFallbackToDiscovery(for: failure) {
                            shouldFallbackToDiscovery = true
                            // Roll the spend journal back cleanly because the token endpoint
                            // was not reached or rejected the cached path before spending.
                            throw OIDCRefreshFailure(.notSent, stage: failure.stage, status: failure.status)
                        }
                    }
                    return false
                } catch {
                    if shouldFallbackToDiscovery { return true }
                    throw error
                }
            }

            if let cached = ticket.envelope.cachedMASMetadata?.masMetadata(expectedIssuer: expectedIssuer) {
                let fallbackToDiscovery = try await runRefresh(using: cached, allowEndpointFallback: true)
                if fallbackToDiscovery {
                    try Task.checkCancellation()
                    let live = try await discoverMetadata()
                    try Task.checkCancellation()
                    guard live.tokenEndpoint != cached.tokenEndpoint || live.jwksURI != cached.jwksURI else {
                        throw OIDCRefreshFailure(.notSent, stage: .token)
                    }
                    _ = try await runRefresh(using: live, allowEndpointFallback: false)
                }
            } else {
                // Reachability and verified issuer metadata before the spend journal.
                let metadata = try await discoverMetadata()
                try Task.checkCancellation()
                _ = try await runRefresh(using: metadata, allowEndpointFallback: false)
            }
            try Task.checkCancellation()
            let updated = try reader.loadCurrent(now: now())
            guard updated.generation == ticket.generation,
                  updated.envelope.installationID == ticket.envelope.installationID else {
                throw MatrixRefreshFailure.recordChanged
            }
            return updated
        }
    }

    private static func shouldFallbackToDiscovery(for failure: OIDCRefreshFailure) -> Bool {
        if failure.dispatch == .notSent && failure.stage == .token { return true }
        guard failure.stage == .token, failure.dispatch == .responded, let status = failure.status else {
            return false
        }
        return status == 404 || status == 405 || status == 410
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
