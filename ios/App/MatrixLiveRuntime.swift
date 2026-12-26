import Foundation
import AtumNativeAPI
import MatrixRustSDK

enum MatrixLiveRuntimeFailure: Error {
    case identityMismatch
    case unexpectedSessionMutation
    case invalidRecoveryKey
    case recoveryNotReady
    case founderUnavailable
}

enum MatrixSDKLoginFailure: Error, Equatable {
    case clientBuild, authorization, exchange, session
}

struct CombinedSDKAuthorization {
    let deviceID: String
    let clientID: String
    /// The Welcome screen's chosen way in. Added as `atum_entry` only after
    /// the SDK's URL passes `checkedCombinedAuthorizationURL`; nil adds nothing.
    var entry: SignInEntry? = nil
    let ephemeral = true

    /// The URL the browser opens: the checked SDK URL, plus `atum_entry`.
    func browserURL(_ checked: URL) -> URL {
        entry.map { MASProduction.withEntry(checked, $0) } ?? checked
    }

    func makeAuthorization(on client: Client, metadata: MASMetadata) async throws -> OAuthAuthorizationData {
        let homeserver = client.homeserver()
        let config = OAuthConfiguration(clientName: "Atum", redirectUri: MASPublicClients.callback.absoluteString,
            clientUri: homeserver, logoUri: nil, tosUri: nil, policyUri: nil,
            staticRegistrations: [homeserver: clientID, metadata.issuer: clientID])
        return try await client.urlForCombinedOauth(oauthConfiguration: config, deviceId: deviceID)
    }
}

extension MatrixSDKExchangeStore.Pending {
    func exchangeForRecovery() throws -> OAuthPendingExchange {
        var recovered = OAuthPendingExchange(attemptId: attemptID.uuidString, authorizationCode: authorizationCode,
            pkceVerifier: pkceVerifier, redirectUri: redirectURI, clientId: clientID,
            tokenEndpoint: tokenEndpoint, deviceId: deviceID, authorizationStartedAtMs: authorizationStartedAtMs,
            lastPreparedAtMs: lastPreparedAtMs)
        recovered.cleanupOnly = requiresCleanupOnly
        return recovered
    }
}

/// UniFFI may call from any executor. Serialize the durable write and
/// installation check with the app's other Keychain custody operations.
@MainActor final class MatrixSDKTokenCustody: OAuthIssuedTokenCustody, OAuthExchangeJournal {
    private enum Owner {
        case active(OIDCInstallation, OIDCInstallationMarker)
        case archived(MatrixSDKExchangeStore.Pending)
    }

    let attemptID: UUID
    private let journal: OIDCRevocationJournal
    private let exchanges: MatrixSDKExchangeStore
    private let owner: Owner
    private let clients: MASPublicClients
    private let metadata: MASMetadata
    private var issuedPair: (access: String, refresh: String?)?

    init(journal: OIDCRevocationJournal, exchanges: MatrixSDKExchangeStore, installation: OIDCInstallation,
         marker: OIDCInstallationMarker, clients: MASPublicClients, metadata: MASMetadata, attemptID: UUID = UUID()) {
        self.attemptID = attemptID
        self.journal = journal
        self.exchanges = exchanges
        owner = .active(installation, marker)
        self.clients = clients
        self.metadata = metadata
    }

    init(journal: OIDCRevocationJournal, exchanges: MatrixSDKExchangeStore, archived: MatrixSDKExchangeStore.Pending,
         clients: MASPublicClients, metadata: MASMetadata) {
        attemptID = archived.attemptID
        self.journal = journal
        self.exchanges = exchanges
        owner = .archived(archived)
        self.clients = clients
        self.metadata = metadata
    }

    func stage(attemptId: String, accessToken: String, refreshToken: String?) async throws {
        do {
            try requireCurrent(attemptId)
            switch owner {
            case let .active(installation, _):
                try journal.stageSDKGrant(attempt: attemptID, installation: installation, accessToken: accessToken,
                                          refreshToken: refreshToken, clients: clients, metadata: metadata)
                issuedPair = (accessToken, refreshToken)
            case let .archived(record):
                try journal.stageSDKGrant(attempt: attemptID, generation: record.generation, accessToken: accessToken,
                                          refreshToken: refreshToken, clients: clients, metadata: metadata)
            }
        } catch {
            throw OAuthError.CustodyFailed
        }
    }

    func write(attemptId: String, exchange: OAuthPendingExchange?) async throws {
        do {
            try requireCurrent(attemptId)
            guard case let .active(installation, _) = owner else {
                try writeArchived(exchange)
                return
            }
            if let exchange {
                guard exchange.attemptId == attemptId, exchange.clientId == clients.matrix else {
                    throw OAuthError.CustodyFailed
                }
                let combined = clients.matrix == MASProduction.combinedMatrixClientID
                guard !combined || exchange.cleanupOnly else { throw OAuthError.CustodyFailed }
                let cleanupOnly = exchange.cleanupOnly
                let pending = MatrixSDKExchangeStore.Pending(installation: installation, attemptID: attemptID,
                    authorizationCode: exchange.authorizationCode, pkceVerifier: exchange.pkceVerifier,
                    redirectURI: exchange.redirectUri, clientID: exchange.clientId, tokenEndpoint: exchange.tokenEndpoint,
                    deviceID: exchange.deviceId, authorizationStartedAtMs: exchange.authorizationStartedAtMs,
                    lastPreparedAtMs: exchange.lastPreparedAtMs, cleanupOnly: cleanupOnly)
                try exchanges.save(pending, installation: installation)
            } else {
                if clients.matrix == MASProduction.combinedMatrixClientID {
                    guard try journal.hasStagedSDKGrant(attempt: attemptID, generation: installation.generation,
                                                        clientID: clients.matrix) else { throw OAuthError.CustodyFailed }
                }
                try exchanges.clear(attemptID: attemptID, installation: installation)
            }
        } catch {
            throw OAuthError.CustodyFailed
        }
    }

    private func writeArchived(_ exchange: OAuthPendingExchange?) throws {
        guard let record = try exchanges.archived(attemptID) else { throw OAuthError.CustodyFailed }
        if let exchange {
            var expected = try record.exchangeForRecovery()
            expected.lastPreparedAtMs = exchange.lastPreparedAtMs
            guard expected == exchange else { throw OAuthError.CustodyFailed }
            try exchanges.rearmArchived(record, lastPreparedAtMs: exchange.lastPreparedAtMs)
        } else {
            guard try exchanges.clearArchivedIfStaged(record, journal: journal) else { throw OAuthError.CustodyFailed }
        }
    }

    private func requireCurrent(_ attemptId: String) throws {
        guard attemptId == attemptID.uuidString else { throw OAuthError.CustodyFailed }
        switch owner {
        case let .active(installation, marker):
            guard try marker.load() == installation else { throw OAuthError.CustodyFailed }
        case let .archived(original):
            guard clients.matrix == MASProduction.combinedMatrixClientID,
                  let current = try exchanges.archived(attemptID),
                  current.installationID == original.installationID, current.generation == original.generation else {
                throw OAuthError.CustodyFailed
            }
        }
    }

    func matches(_ session: Session) -> Bool {
        guard let issuedPair else { return false }
        return issuedPair.access == session.accessToken && issuedPair.refresh == session.refreshToken
    }

    private var endpoints: OAuthValidatedEndpoints {
        OAuthValidatedEndpoints(issuer: metadata.issuer,
            authorizationEndpoint: metadata.authorizationEndpoint.absoluteString,
            tokenEndpoint: metadata.tokenEndpoint.absoluteString,
            revocationEndpoint: metadata.revocationEndpoint.absoluteString)
    }

    func exchange(client: Client, callback: URL) async throws {
        guard case .active = owner, clients.matrix != MASProduction.combinedMatrixClientID else { throw OAuthError.CustodyFailed }
        try await client.loginWithOauthCallbackWithJournal(callbackUrl: callback.absoluteString, endpoints: endpoints,
                                                          attemptId: attemptID.uuidString, custody: self, journal: self)
    }

    func exchangeCombined(client: Client, callback: URL, nonce: String, transport: MASHTTP) async throws
        -> VerifiedCombinedSDKIdentity {
        guard case .active = owner, clients.matrix == MASProduction.combinedMatrixClientID else { throw OAuthError.CustodyFailed }
        let verifier = MatrixSDKCombinedVerifier(custody: self, nonce: nonce, metadata: metadata, transport: transport)
        try await client.loginWithCombinedOauthCallback(callbackUrl: callback.absoluteString, endpoints: endpoints,
            attemptId: attemptID.uuidString, custody: self, journal: self, verifier: verifier)
        guard let verified = verifier.identity else { throw OAuthError.IdTokenVerificationFailed }
        return verified
    }

    fileprivate func requireStagedBearer(_ accessToken: String) throws {
        try requireCurrent(attemptID.uuidString)
        guard issuedPair?.access == accessToken else { throw OAuthError.CustodyFailed }
    }

    func recover(_ record: MatrixSDKExchangeStore.Pending) async throws -> OAuthExchangeRecovery {
        let pending = try record.exchangeForRecovery()
        try requireCurrent(pending.attemptId)
        let client = try await ClientBuilder().homeserverUrl(url: MatrixAuthenticatedDevice.homeserver)
            .disableWellKnownLookup(disableWellKnownLookup: true)
            .disableAutomaticTokenRefresh()
            .autoEnableCrossSigning(autoEnableCrossSigning: false)
            .autoEnableBackups(autoEnableBackups: false)
            .slidingSyncVersionBuilder(versionBuilder: .unstable)
            .build()
        try Task.checkCancellation()
        let result = try await client.recoverLostOauthExchange(exchange: pending,
            tokenEndpoint: metadata.tokenEndpoint.absoluteString, clientId: clients.matrix,
            redirectUri: MASPublicClients.callback.absoluteString, custody: self, journal: self)
        if result == .signedIn {
            try? await client.pause()
            guard !record.requiresCleanupOnly else { throw OAuthError.CustodyFailed }
        }
        return result
    }
}

@MainActor private final class MatrixSDKCombinedVerifier: OAuthCombinedIdTokenVerifier {
    private let custody: MatrixSDKTokenCustody
    private let nonce: String
    private let metadata: MASMetadata
    private let transport: MASHTTP
    private(set) var identity: VerifiedCombinedSDKIdentity?

    init(custody: MatrixSDKTokenCustody, nonce: String, metadata: MASMetadata, transport: MASHTTP) {
        self.custody = custody
        self.nonce = nonce
        self.metadata = metadata
        self.transport = transport
    }

    func verify(idToken: String, expectedNonce: String, authorizationCode: String, accessToken: String) async throws {
        do {
            guard expectedNonce == nonce else { throw OAuthError.IdTokenVerificationFailed }
            try custody.requireStagedBearer(accessToken)
            let verified = try await transport.verifyCombinedSDKIdentity(idToken, expectedNonce: nonce,
                authorizationCode: authorizationCode, accessToken: accessToken, metadata: metadata)
            try custody.requireStagedBearer(accessToken)
            identity = verified
        } catch {
            throw OAuthError.IdTokenVerificationFailed
        }
    }
}

enum MatrixLiveRecoveryStatus: Equatable, Sendable {
    case unknown
    case ready
    case available
    case unavailable
}

struct MatrixLiveRecoverySnapshot: Equatable, Sendable {
    let recovery: MatrixLiveRecoveryStatus

    /// Closed log code for this snapshot; no identifiers.
    var logCode: String {
        switch recovery {
        case .ready: "ready"
        case .available: "incomplete"
        case .unavailable: "unavailable"
        case .unknown: "unknown"
        }
    }
}

/// The signed-in person's own profile, as shown in Settings.
struct MatrixOwnProfile: Equatable, Sendable {
    let displayName: String?
    let avatarURL: String?
}

/// The one live Matrix client owned by the main app. It uses the SDK's
/// encrypted SQLite stores and multi-process lease; no second app lock or token
/// store is introduced here.
@MainActor
final class MatrixLiveRuntime {
    let client: Client
    let ticket: MatrixCustodyTicket
    let isLocalSearchAvailable: Bool
    private let reader: MatrixSessionReader
    private let delegate: MatrixLiveSessionDelegate
    private let sessionStore: MatrixSessionKeychain
    private let marker: OIDCInstallationMarker
    private let recoveryStore: MatrixRecoveryKeychain
    private let recoverySaveStore: MatrixRecoverySaveStore
    private var securityPaused = false
    private(set) var refreshAuthority: MatrixRefreshAuthority?

    func bindRefresh(transport: MASHTTP, current: @escaping @MainActor () -> Bool,
                     foreground: @escaping @MainActor () -> Bool,
                     notify: @escaping @MainActor (MatrixRefreshAuthority.Event) -> Void) {
        guard !securityPaused, refreshAuthority == nil else { return }
        let authority = MatrixRefreshAuthority(ticket: ticket, store: sessionStore, marker: marker,
            transport: transport, current: { [weak self] in
                guard let self, current(), !securityPaused else { return false }
                return (try? delegate.requireUnchangedSession()) != nil
            }, foreground: foreground, beginAssertion: {
                let assertion = LiveBackgroundAssertion(name: "atum.matrix-refresh")
                return { assertion.end() }
            }, notify: notify)
        refreshAuthority = authority
        delegate.owner = authority
    }

    func accessToken(rejecting: MatrixBearerRejection? = nil, combinedOnly: Bool = false) async throws -> String {
        guard let refreshAuthority else { throw MatrixRefreshFailure.unavailable }
        return try await refreshAuthority.accessToken(rejecting: rejecting, combinedOnly: combinedOnly)
    }

    func retireRefresh() {
        guard !securityPaused else { return }
        securityPaused = true
        refreshAuthority?.retire()
        delegate.fenceSDKLogin()
        client.retireExternalOauthRefresh()
    }
    let recoveryOperations: MatrixRecoveryOperationGate
    private var pendingProvision: (id: UUID, progress: MatrixRecoverySetupProgress)?
    private var verificationController: MatrixSASVerification?
    private var recoveryObserver: MatrixLiveRecoveryObserver?
    private var recoveryStateStream: TaskHandle?
    private var recoverySink: (@MainActor @Sendable (MatrixLiveRecoverySnapshot) -> Void)?
    private weak var rosterAuthenticationSession: LiveMatrixSession?
    private var rosterAuthenticationStream: TaskHandle?
    /// Set on resume when this phone's device keys no longer match the ones
    /// recorded at sign-in: old encrypted history cannot open here, so the
    /// optional "restore messages" entry is not offered. Never blocking.
    fileprivate(set) var oldHistoryUnavailable = false

    private init(client: Client, ticket: MatrixCustodyTicket, isLocalSearchAvailable: Bool,
                 reader: MatrixSessionReader, delegate: MatrixLiveSessionDelegate,
                 sessionStore: MatrixSessionKeychain, marker: OIDCInstallationMarker,
                 recoveryStore: MatrixRecoveryKeychain,
                 recoverySaveStore: MatrixRecoverySaveStore? = nil,
                 recoveryOperations: MatrixRecoveryOperationGate = MatrixRecoveryOperationGate()) {
        self.client = client
        self.ticket = ticket
        self.isLocalSearchAvailable = isLocalSearchAvailable
        self.reader = reader
        self.delegate = delegate
        self.sessionStore = sessionStore
        self.marker = marker
        self.recoveryStore = recoveryStore
        self.recoverySaveStore = recoverySaveStore ?? MatrixRecoverySaveStore(ticket: ticket)
        self.recoveryOperations = recoveryOperations
    }

    deinit {
        rosterAuthenticationStream?.cancel()
    }

    #if DEBUG
    // Tests inject a loopback client and receipt storage for unsigned simulator runs.
    convenience init(loopbackClient: Client, ticket: MatrixCustodyTicket, reader: MatrixSessionReader,
                     sessionStore: MatrixSessionKeychain, recoverySaveStore: MatrixRecoverySaveStore,
                     recoveryOperations: MatrixRecoveryOperationGate, marker: OIDCInstallationMarker,
                     refreshDelegate: MatrixLiveSessionDelegate? = nil) throws {
        let delegate = try refreshDelegate ?? MatrixLiveSessionDelegate(session: loopbackClient.session())
        try delegate.activate(reader: reader, ticket: ticket, marker: marker)
        self.init(client: loopbackClient, ticket: ticket, isLocalSearchAvailable: false, reader: reader,
                  delegate: delegate, sessionStore: sessionStore,
                  marker: marker,
                  recoveryStore: MatrixRecoveryKeychain(), recoverySaveStore: recoverySaveStore,
                  recoveryOperations: recoveryOperations)
    }
    #endif

    static func create(prepared: MatrixCustodyTicket,
                       store: MatrixSessionKeychain,
                       marker: OIDCInstallationMarker,
                       recoveryStore: MatrixRecoveryKeychain,
                       directories: MatrixStoreDirectory,
                       reader: MatrixSessionReader,
                       onReadyWrite: () -> Void) async throws -> MatrixLiveRuntime {
        let paths = try directories.createPrepared(generation: prepared.generation)
        let session = try sdkSession(prepared.session)
        let delegate = MatrixLiveSessionDelegate(session: session)
        let (client, searchAvailable) = try await build(paths: paths, ticket: prepared, delegate: delegate)
        do {
            try store.recheck(prepared, marker: marker)
            try await client.restoreSession(session: session)
            try store.recheck(prepared, marker: marker)
            guard try client.session() == session,
                  try client.userId() == session.userId,
                  try client.deviceId() == session.deviceId,
                  let curve = await client.encryption().curve25519Key(),
                  let ed = await client.encryption().ed25519Key() else {
                throw MatrixLiveRuntimeFailure.identityMismatch
            }
            _ = try directories.requireExisting(generation: prepared.generation)
            let ready = try store.commitPrepared(prepared, marker: marker,
                                                 curve25519: curve, ed25519: ed, onReadyWrite: onReadyWrite)
            try client.activateExternalOauthRefresh()
            guard try client.session().refreshToken == nil else { throw MatrixLiveRuntimeFailure.identityMismatch }
            try delegate.activate(reader: reader, ticket: ready, marker: marker)
            try delegate.requireUnchangedSession()
            return MatrixLiveRuntime(client: client, ticket: ready, isLocalSearchAvailable: searchAvailable,
                                     reader: reader, delegate: delegate,
                                     sessionStore: store, marker: marker,
                                     recoveryStore: recoveryStore)
        } catch {
            delegate.fenceSDKLogin()
            client.retireExternalOauthRefresh()
            try? await client.pause()
            throw error
        }
    }

    typealias CombinedGrantPreparation = @MainActor (MatrixSDKGrant, VerifiedCombinedSDKIdentity, String) async throws
        -> (ticket: MatrixCustodyTicket, account: OIDCRestoredAccount, betaFeatures: Bool)

    static func createFromSDK(request: CombinedSDKAuthorization, clients: MASPublicClients,
                              metadata: MASMetadata, transport: MASHTTP, presenter: MASWebAuthPresenter,
                              installation: OIDCInstallation, store: MatrixSessionKeychain,
                              marker: OIDCInstallationMarker, recoveryStore: MatrixRecoveryKeychain,
                              directories: MatrixStoreDirectory, reader: MatrixSessionReader,
                              revocations: OIDCRevocationJournal, exchanges: MatrixSDKExchangeStore,
                              onCustodyOwnsGrant: () -> Void,
                              prepareGrant: CombinedGrantPreparation
    ) async throws -> (MatrixLiveRuntime, OIDCRestoredAccount, Bool) {
        try Task.checkCancellation()
        let homeserver = MatrixAuthenticatedDevice.homeserver
        let passphrase = try store.reserveSDKStore(marker: marker)
        let paths = try directories.createPrepared(generation: installation.generation)
        let delegate = MatrixLiveSessionDelegate(session: nil)
        let (client, searchAvailable): (Client, Bool)
        do {
            (client, searchAvailable) = try await build(paths: paths, homeserver: homeserver,
                passphrase: passphrase, generation: installation.generation, delegate: delegate)
        } catch { throw sdkLoginError(error, as: .clientBuild) }
        let authorization: OAuthAuthorizationData
        do {
            guard client.homeserver() == homeserver else { throw OIDCFailure.invalidConfiguration }
            authorization = try await request.makeAuthorization(on: client, metadata: metadata)
        } catch {
            delegate.fenceSDKLogin()
            client.retireExternalOauthRefresh()
            try? await client.pause()
            throw sdkLoginError(error, as: .authorization)
        }
        let custody = MatrixSDKTokenCustody(journal: revocations, exchanges: exchanges, installation: installation,
                                           marker: marker, clients: clients, metadata: metadata)
        var committing: MatrixCustodyTicket?
        var custodyOwnsGrant = false
        do {
            let (checked, state, nonce) = try MASProduction.checkedCombinedAuthorizationURL(authorization.loginUrl(),
                deviceID: request.deviceID, endpoint: metadata.authorizationEndpoint)
            let callback = try await presenter.authorizeSDK(request.browserURL(checked), state: state, issuer: metadata.issuer,
                                                           ephemeral: request.ephemeral)
            try Task.checkCancellation()
            guard try marker.load() == installation else { throw MatrixCustodyFailure.recoveryRequired }
            let verified: VerifiedCombinedSDKIdentity
            do {
                verified = try await custody.exchangeCombined(client: client, callback: callback, nonce: nonce,
                                                              transport: transport)
            } catch { throw sdkLoginError(error, as: .exchange) }
            let session = try sdkLoginSession(client)
            guard let refresh = session.refreshToken, let oauthData = session.oauthData,
                  custody.matches(session),
                  let registration = try? JSONDecoder().decode(SDKOAuthRegistration.self, from: Data(oauthData.utf8)),
                  registration.clientID == clients.matrix, session.slidingSyncVersion == .unstable else {
                throw MatrixSDKBindingFailure.mismatch
            }
            let grant = MatrixSDKGrant(accessToken: session.accessToken, refreshToken: refresh, userID: session.userId,
                                       deviceID: session.deviceId, homeserver: session.homeserverUrl, clientID: clients.matrix)
            let (proven, account, betaFeatures) = try await prepareGrant(grant, verified, passphrase)
            try Task.checkCancellation()
            guard try sdkLoginSession(client) == session,
                  let curve = await client.encryption().curve25519Key(),
                  let ed = await client.encryption().ed25519Key() else { throw MatrixLiveRuntimeFailure.identityMismatch }
            _ = try directories.requireExisting(generation: installation.generation)
            try Task.checkCancellation()
            try delegate.confirmInitialSession(session)
            committing = proven
            let ready = try store.commitPrepared(proven, marker: marker, curve25519: curve, ed25519: ed) {
                custodyOwnsGrant = true
                onCustodyOwnsGrant()
            }
            try client.activateExternalOauthRefresh()
            guard try client.session().refreshToken == nil else { throw MatrixLiveRuntimeFailure.identityMismatch }
            try delegate.activate(reader: reader, ticket: ready, marker: marker)
            try delegate.requireUnchangedSession()
            let runtime = MatrixLiveRuntime(client: client, ticket: ready, isLocalSearchAvailable: searchAvailable,
                reader: reader, delegate: delegate, sessionStore: store, marker: marker, recoveryStore: recoveryStore)
            return (runtime, account, betaFeatures)
        } catch {
            delegate.fenceSDKLogin()
            client.retireExternalOauthRefresh()
            Task {
                await client.abortOauthAuth(authorizationData: authorization)
                try? await client.pause()
            }
            // An ambiguous ready write also belongs to bootstrap until a
            // fresh read proves that the exact prepared record still owns it.
            if !custodyOwnsGrant, let committing, !store.stillOwnsUncommittedGrant(committing, marker: marker) {
                onCustodyOwnsGrant()
            }
            throw error
        }
    }

    private static func sdkLoginSession(_ client: Client) throws -> Session {
        do {
            let session = try client.session()
            guard try client.userId() == session.userId, try client.deviceId() == session.deviceId else {
                throw MatrixSDKLoginFailure.session
            }
            return session
        } catch { throw sdkLoginError(error, as: .session) }
    }

    private static func sdkLoginError(_ error: any Error, as failure: MatrixSDKLoginFailure) -> any Error {
        if error is CancellationError || Task.isCancelled { return CancellationError() }
        return failure
    }

    private struct SDKOAuthRegistration: Decodable {
        let clientID: String
        enum CodingKeys: String, CodingKey { case clientID = "client_id" }
    }

    static func resume(ticket: MatrixCustodyTicket,
                       store: MatrixSessionKeychain,
                       marker: OIDCInstallationMarker,
                       recoveryStore: MatrixRecoveryKeychain,
                       directories: MatrixStoreDirectory,
                       reader: MatrixSessionReader,
                       recoveryOperations: MatrixRecoveryOperationGate = MatrixRecoveryOperationGate()) async throws -> MatrixLiveRuntime {
        let session = try sdkSession(ticket.session)
        let delegate = MatrixLiveSessionDelegate(session: session)
        try delegate.activate(reader: reader, ticket: ticket, marker: marker)
        let paths = try directories.requireExisting(generation: ticket.generation)
        let (client, searchAvailable) = try await build(paths: paths, ticket: ticket, delegate: delegate)
        do {
            try store.validateLocalTeardown(ticket, marker: marker)
            _ = try ticket.requiredDeviceKeys()
            try await client.restoreSession(session: session)
            guard try client.userId() == session.userId,
                  try client.deviceId() == session.deviceId,
                  let curve = await client.encryption().curve25519Key(),
                  let ed = await client.encryption().ed25519Key() else {
                throw MatrixLiveRuntimeFailure.identityMismatch
            }
            try delegate.requireUnchangedSession()
            // A hash reload can import a successor during restore. Only the
            // exact input or current same-identity access-only session is valid.
            let fresh = try store.readyTicket(matching: ticket, marker: marker)
            try reader.recheck(fresh)
            let restored = try client.session()
            let latest = try sdkSession(fresh.session)
            guard restored == session || restored == latest else { throw MatrixLiveRuntimeFailure.identityMismatch }
            try client.activateExternalOauthRefresh()
            guard try client.session().refreshToken == nil else { throw MatrixLiveRuntimeFailure.identityMismatch }
            let runtime = MatrixLiveRuntime(client: client, ticket: fresh, isLocalSearchAvailable: searchAvailable,
                                            reader: reader, delegate: delegate,
                                            sessionStore: store, marker: marker,
                                            recoveryStore: recoveryStore, recoveryOperations: recoveryOperations)
            // The device keys must still be the ones recorded at sign-in. A
            // mismatch only means old encrypted history cannot open on this
            // phone; plain chats keep working, so it never blocks the app.
            do {
                try ticket.verifyDeviceKeys(curve25519: curve, ed25519: ed)
                LiveFlowLog.session(.resumeKeys, outcome: "match")
            } catch {
                runtime.oldHistoryUnavailable = true
                LiveFlowLog.session(.resumeKeys, outcome: "mismatch_history_unavailable")
            }
            return runtime
        } catch {
            delegate.fenceSDKLogin()
            client.retireExternalOauthRefresh()
            try? await client.pause()
            throw error
        }
    }

    var isPaused: Bool { securityPaused }

    func requireCurrent() throws {
        guard !securityPaused else { throw MatrixSecurityFailure.sessionUnavailable }
        try sessionStore.validateLocalTeardown(ticket, marker: marker)
        try delegate.requireUnchangedSession()
    }

    func observeRosterAuthentication(for session: LiveMatrixSession) throws {
        guard !securityPaused else { throw MatrixSecurityFailure.sessionUnavailable }
        // The Rust client installs its delegate once. Sync restarts reuse that
        // client and leave its authentication stream running.
        if rosterAuthenticationStream == nil {
            rosterAuthenticationStream = try client.setDelegate(delegate: RosterAuthenticationListener { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.refreshAuthority?.confirmedRefusal == true else { return }
                    self.rosterAuthenticationSession?.rosterAuthenticationWasWithdrawn()
                }
            })
        }
        rosterAuthenticationSession = session
    }

    func stopObservingRosterAuthentication(for session: LiveMatrixSession) {
        if rosterAuthenticationSession === session { rosterAuthenticationSession = nil }
    }

    /// Observe only the SDK-owned recovery value required by S6's optional
    /// restore row. The retired comparison state never enters the UI.
    func observeRecovery(
        onChange: @escaping @MainActor @Sendable (MatrixLiveRecoverySnapshot) -> Void
    ) {
        stopObservingRecovery()
        recoverySink = onChange
        let observer = MatrixLiveRecoveryObserver(runtime: self)
        let encryption = client.encryption()
        recoveryObserver = observer
        recoveryStateStream = encryption.recoveryStateListener(listener: observer)
        Task { @MainActor [weak self] in await self?.publishRecoverySnapshot() }
    }

    func stopObservingRecovery() {
        recoveryStateStream?.cancel()
        recoveryObserver = nil
        recoveryStateStream = nil
        recoverySink = nil
    }

    fileprivate func publishRecoverySnapshot() async {
        guard let recoverySink else { return }
        guard let snapshot = try? await recoverySnapshot() else { return }
        recoverySink(snapshot)
    }

    /// Profile text is presentation only. The verified custody user ID remains
    /// authoritative, and a network/profile failure cannot switch identity or
    /// make a signed-in session unavailable.
    func currentProfile() async -> MatrixOwnProfile? {
        do {
            try requireCurrent()
            let userID = ticket.session.userID
            let profile = try await client.getProfile(userId: userID)
            try requireCurrent()
            guard profile.userId == userID else { return nil }
            return MatrixOwnProfile(displayName: Self.presentableName(profile.displayName),
                                    avatarURL: Self.presentableAvatar(profile.avatarUrl))
        } catch {
            return nil
        }
    }

    func currentDisplayName() async -> String? {
        await currentProfile()?.displayName
    }

    /// The person's own display name, the same write as the desktop profile
    /// editor's `client.setDisplayName`. Callers validate the name first.
    func setOwnDisplayName(_ name: String) async throws {
        try requireCurrent()
        try await client.setDisplayName(name: name)
        try requireCurrent()
    }

    /// The person's own photo: the SDK uploads it to the media repository and
    /// points the profile at it (the desktop's `uploadContent` + `setAvatarUrl`).
    /// Nil removes it. Returns the avatar the profile now holds.
    func setOwnAvatar(mimeType: String, data: Data?) async throws -> String? {
        try requireCurrent()
        if let data {
            try await client.uploadAvatar(mimeType: mimeType, data: data)
        } else {
            try await client.removeAvatar()
        }
        try requireCurrent()
        let current = try? await client.avatarUrl()
        try requireCurrent()
        return Self.presentableAvatar(current ?? nil)
    }

    private static func presentableName(_ value: String?) -> String? {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              (1...128).contains(raw.unicodeScalars.count),
              !raw.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            return nil
        }
        return raw
    }

    private static func presentableAvatar(_ value: String?) -> String? {
        guard let value, value.lowercased().hasPrefix("mxc://") else { return nil }
        return value
    }

    /// Register this phone's Matrix pusher. The fields come from the
    /// contract-b body (`MobilePush.pusherFields`): event IDs only and the
    /// generic alert, so the push gateway never receives message text.
    func setPusher(_ fields: MobilePusherFields) async throws {
        try requireCurrent()
        guard fields.format == "event_id_only" else { throw MatrixLiveRuntimeFailure.identityMismatch }
        try await client.setPusher(
            identifiers: PusherIdentifiers(pushkey: fields.pushkey, appId: fields.appID),
            kind: .http(data: HttpPusherData(url: fields.url, format: .eventIdOnly,
                                             defaultPayload: fields.defaultPayloadJSON)),
            appDisplayName: fields.appDisplayName,
            deviceDisplayName: fields.deviceDisplayName,
            profileTag: nil,
            lang: fields.lang,
            append: false
        )
        try requireCurrent()
    }

    /// Delete this phone's pusher by its contract identifiers. Used on token
    /// rotation (after the new pusher is set) and on sign-out, while the
    /// session still authenticates.
    func removePusher(pushkey: String, appID: String) async throws {
        try requireCurrent()
        try await client.deletePusher(identifiers: PusherIdentifiers(pushkey: pushkey, appId: appID))
        try requireCurrent()
    }

    /// The desktop's durable pointer to this person's one room with an app
    /// bot, read from the SDK's account-data store. Nil when absent or when
    /// the read fails; the caller falls back and logs which branch it took.
    func appBotPointerRoomID(appID: String, botUserID: String) async -> String? {
        do {
            try requireCurrent()
            let content = try await client.accountData(
                eventType: MobileAppBotRoomPolicy.pointerEventType(appID: appID)
            )
            try requireCurrent()
            return MobileAppBotRoomPolicy.pointerRoomID(contentJSON: content, botUserID: botUserID)
        } catch {
            LiveFlowLog.botRoom(.pointer, outcome: "read_failed", roomID: nil)
            return nil
        }
    }

    /// The room an app's pointer names, whichever bot it is for, for exit
    /// protection only (`MobileBotRoomExitPolicy`). Throws when the read
    /// fails, so a failure is never taken for "no pointer".
    func appBotPointerNamedRoomID(appID: String) async throws -> String? {
        try requireCurrent()
        let content = try await client.accountData(
            eventType: MobileAppBotRoomPolicy.pointerEventType(appID: appID)
        )
        try requireCurrent()
        return try MobileAppBotRoomPolicy.pointerNamedRoomID(contentJSON: content)
    }

    /// The person's explicit global app-shortcut preference from the same
    /// synchronized SDK account-data store the desktop writes. This is a
    /// cache read, not a network request: nil content means "no event" only
    /// after this local session is ready and has completed its initial sync.
    /// Before that point, and on any failed, stale-session or malformed read,
    /// the result is `unknown` so the roster never substitutes a guessed
    /// default. The pinned SDK exposes only closed account-data observers, so
    /// callers re-read this on the existing product/foreground/session-ready
    /// refresh and fence the result to the current runtime and account.
    func appShortcutState(appID: String, canReadCachedAccountData: Bool) async -> MobileAppShortcutState {
        guard canReadCachedAccountData else {
            return .unknown
        }
        guard let eventType = MobileAppShortcutPolicy.eventType(appID: appID) else {
            return .unknown
        }
        do {
            try requireCurrent()
            let content = try await client.accountData(eventType: eventType)
            try requireCurrent()
            return MobileAppShortcutPolicy.state(contentJSON: content)
        } catch {
            return .unknown
        }
    }

    /// The person's Founder-chat record from the synchronized SDK account-data
    /// store. A nil cache entry is authoritative absence only after the local
    /// session is ready and its initial sync has completed; before that point
    /// every result stays `unknown` and no read is attempted.
    func founderChatMarker(canReadCachedAccountData: Bool) async -> MobileFounderPolicy.ChatMarker {
        guard canReadCachedAccountData else { return .unknown }
        do {
            try requireCurrent()
            let content = try await client.accountData(eventType: MobileFounderPolicy.markerEventType)
            try requireCurrent()
            return MobileFounderPolicy.marker(accountDataJSON: content)
        } catch {
            return .unknown
        }
    }

    /// The canonical post-write Founder marker as the homeserver has it now.
    /// The selected `.atum.2` binding routes this one event type through the
    /// SDK's authenticated client; it exposes neither credentials nor an
    /// arbitrary HTTP surface. Failure stays unknown and never authorizes a
    /// second room or destructive loser cleanup.
    func fetchFounderChatMarker(roomID: String) async -> MobileFounderPolicy.ChatMarker {
        do {
            try requireCurrent()
            guard let room = try client.getRoom(roomId: roomID) else { return .unknown }
            let content = try await room.fetchGlobalAccountDataRaw(
                eventType: MobileFounderPolicy.markerEventType
            )
            try requireCurrent()
            return MobileFounderPolicy.marker(accountDataJSON: content)
        } catch {
            return .unknown
        }
    }

    /// Records the one canonical account-data marker. A present record, even
    /// one an older build cannot read, is the durable no-recreate authority.
    func writeFounderChatMarker(founder: String, roomID: String,
                                atMilliseconds: Int64) async throws {
        guard let content = MobileFounderPolicy.accountRecordJSON(
            founder: founder, roomID: roomID, atMilliseconds: atMilliseconds
        ) else {
            throw MatrixLiveRuntimeFailure.founderUnavailable
        }
        try requireCurrent()
        try await client.setAccountData(eventType: MobileFounderPolicy.markerEventType,
                                        content: content)
        try requireCurrent()
    }

    /// The canonical new-room recipe: plain, private, direct, one Founder
    /// invite and shared history. The room-state marker is sent immediately
    /// afterwards because the pinned `CreateRoomParameters` has no initial
    /// state field. The room is never encrypted here, so an existing encrypted
    /// legacy Founder room is only ever re-used, never downgraded.
    func createFounderChat(founder: String) async throws -> String {
        guard MobileFounderPolicy.roomMarkJSON(founder: founder) != nil else {
            throw MatrixLiveRuntimeFailure.founderUnavailable
        }
        try requireCurrent()
        let roomID = try await client.createRoom(request: CreateRoomParameters(
            name: nil,
            isEncrypted: false,
            isDirect: true,
            visibility: .private,
            preset: .privateChat,
            invite: [founder],
            historyVisibilityOverride: .shared
        ))
        try requireCurrent()
        // The account marker is the no-recreate authority. The room marker is
        // still written for canonical adoption, but a refusal after the room
        // exists must not strand an unrecorded room that the next pass would
        // duplicate.
        if let room = try? client.getRoom(roomId: roomID),
           let mark = MobileFounderPolicy.roomMarkJSON(founder: founder) {
            do {
                _ = try await room.sendStateEventRaw(eventType: MobileFounderPolicy.markerEventType,
                                                     stateKey: "", content: mark)
            } catch {
                LiveFlowLog.creation(.founder, outcome: "room_marker_refused", code: "matrix")
            }
        }
        try requireCurrent()
        return roomID
    }

    /// The room-state facts canonical adoption requires. A custom state type is
    /// only available from the SDK's cache when the sliding-sync subscription
    /// asked for it; an empty marker therefore fails closed instead of guessing
    /// from a room name or avatar.
    func founderRoomCandidate(roomID: String, ownUserID: String) async -> MobileFounderPolicy.RoomCandidate? {
        guard let room = try? client.getRoom(roomId: roomID) else { return nil }
        let createEvents = (try? await room.stateEvents(eventType: .roomCreate)) ?? []
        let create = createEvents.first { $0.stateKey.isEmpty }
        let markEvents = (try? await room.stateEvents(
            eventType: stateEventTypeFromString(s: MobileFounderPolicy.markerEventType)
        )) ?? []
        let mark = markEvents.first { $0.stateKey.isEmpty }
        let members = await Self.cachedMembership(room: room)
        let memberIDs = members?
            .filter { $0.value == .join || $0.value == .invite }
            .map(\.key)
            .sorted() ?? []
        return MobileFounderPolicy.RoomCandidate(
            roomID: roomID,
            creatorUserID: create?.sender,
            markerSenderUserID: mark?.sender,
            markerFounderUserID: mark.flatMap { MobileFounderPolicy.roomMark(JSON: $0.contentJson) },
            isJoined: room.membership() == .joined,
            memberCount: UInt64(memberIDs.count),
            memberUserIDs: memberIDs,
            createdAtMilliseconds: create?.timestamp.flatMap { Int64(exactly: $0) },
            membershipKnown: members != nil
        )
    }

    /// Desktop's room-usability rule: this account is joined, and the Founder
    /// is joined or invited. A missing room/membership cache is unknown, not a
    /// left room and never permission to create a replacement.
    func founderRoomUsability(roomID: String, founder: String)
        async -> MobileFounderPolicy.RoomUsability {
        guard let candidate = await founderRoomCandidate(
            roomID: roomID, ownUserID: ticket.session.userID
        ) else { return .unknown }
        return MobileFounderPolicy.roomUsability(candidate, founder: founder)
    }

    /// The oldest room this account created and marked for the same Founder,
    /// with exactly the owner and Founder in it. No heuristic fallback.
    func adoptableFounderRoom(founder: String, ownUserID: String,
                              candidateRoomIDs: [String]) async -> String? {
        var candidates = [MobileFounderPolicy.RoomCandidate]()
        for roomID in candidateRoomIDs {
            guard (try? requireCurrent()) != nil else { return nil }
            if let candidate = await founderRoomCandidate(roomID: roomID, ownUserID: ownUserID) {
                candidates.append(candidate)
            }
        }
        guard (try? requireCurrent()) != nil else { return nil }
        return MobileFounderPolicy.adoptableRoomID(candidates, founder: founder,
                                                   ownUserID: ownUserID)
    }

    /// Membership of a two-person Founder room, joined or invited, from the
    /// SDK cache. `nil` means the cache could not answer, so adoption fails
    /// closed.
    private static func cachedMembership(
        room: Room
    ) async -> [String: MembershipState]? {
        do {
            let iterator = try await room.membersNoSync()
            let maximum = min(Int(iterator.len()), 1_000)
            var result = [String: MembershipState]()
            while result.count < maximum,
                  let chunk = iterator.nextChunk(chunkSize: UInt32(min(100, maximum - result.count))),
                  !chunk.isEmpty {
                for member in chunk {
                    result[member.userId] = member.membership
                }
            }
            return result
        } catch {
            return nil
        }
    }

    /// Current SDK-owned recovery fact for the optional S6 restore row.
    func recoverySnapshot() async throws -> MatrixLiveRecoverySnapshot {
        try requireCurrent()
        let recovery: MatrixLiveRecoveryStatus = switch client.encryption().recoveryState() {
        case .enabled: .ready
        case .incomplete: .available
        case .disabled: .unavailable
        case .unknown: .unknown
        }
        try requireCurrent()
        return MatrixLiveRecoverySnapshot(recovery: recovery)
    }

    /// Import only a key the owner explicitly supplied. The SDK validates it
    /// and downloads the account backup; no device comparison UI is involved.
    func recover(using recoveryKey: String) async throws -> MatrixLiveRecoverySnapshot {
        try beginRecoveryOperation()
        defer { recoveryOperations.endOperation() }
        let keyID = try? await currentRecoveryStorageKeyID()
        try requireSecurityCurrent()
        let snapshot = try await recoverAndPersist(recoveryKey: recoveryKey)
        try requireSecurityCurrent()
        if let keyID, (try? await currentRecoveryStorageKeyID()) == keyID,
           client.encryption().backupState() == .enabled {
            try requireSecurityCurrent()
            // Existing restoration must still succeed if local receipt storage
            // is unavailable. Private creation remains unavailable in that case.
            try? recoverySaveStore.write(
                id: UUID(), storageKeyID: keyID, pendingKey: nil
            )
        }
        return snapshot
    }

    func pause() async {
        retireRefresh()
        await refreshAuthority?.drain()
        verificationController?.invalidate()
        stopObservingRecovery()
        rosterAuthenticationSession = nil
        rosterAuthenticationStream?.cancel()
        try? await client.pause()
    }

    var deviceVerification: MatrixSASVerification {
        if let verificationController { return verificationController }
        let controller = MatrixSASVerification(
            userID: ticket.session.userID, deviceID: ticket.session.deviceID,
            requireCurrent: { [weak self] in
                guard let self else { throw MatrixSecurityFailure.sessionUnavailable }
                try self.requireSecurityCurrent()
            },
            load: { [weak self] in
                guard let self else { throw MatrixSecurityFailure.sessionUnavailable }
                try self.requireSecurityCurrent()
                return try await self.client.getSessionVerificationController()
            }
        )
        verificationController = controller
        return controller
    }

    func securitySnapshot() async throws -> MatrixSecuritySnapshot {
        try requireSecurityCurrent()
        let keyID = try? await currentRecoveryStorageKeyID()
        try requireSecurityCurrent()
        let receipt = try? recoverySaveStore.read()
        let encryption = client.encryption()
        return MatrixSecuritySnapshot(
            sessionVerified: encryption.verificationState() == .verified,
            recoveryEnabled: encryption.recoveryState() == .enabled,
            backupEnabled: encryption.backupState() == .enabled,
            recoveryKeyConfirmed: keyID != nil && receipt?.storageKeyID == keyID && receipt?.pendingKey == nil,
            pendingSaveID: receipt?.pendingSaveID
        )
    }

    /// The existing sign-out confirmation can inspect the local receipt even
    /// when the SDK has not loaded recovery account data yet.
    func recoverySignOutInterruption() async throws -> RecoverySignOutInterruption? {
        let timedOut: Bool
        do {
            try await recoveryOperations.waitForOperation()
            timedOut = false
        } catch RecoverySignOutInterruption.operationTimedOut {
            timedOut = true
        }
        if let id = try pendingRecoverySaveID() { return .pendingSave(id) }
        return timedOut ? .operationTimedOut : nil
    }

    func beginRecoverySignOut(allowUnfinishedRecovery: Bool) async throws {
        do {
            try await recoveryOperations.beginSignOut(allowUnfinishedRecovery: allowUnfinishedRecovery)
        } catch RecoverySignOutInterruption.operationTimedOut {
            if let id = try pendingRecoverySaveID() { throw RecoverySignOutInterruption.pendingSave(id) }
            throw RecoverySignOutInterruption.operationTimedOut
        }
    }

    private func pendingRecoverySaveID() throws -> UUID? {
        try sessionStore.validateLocalTeardown(ticket, marker: marker)
        return try recoverySignOutRecord()?.pendingSaveID
    }

    func endRecoverySignOut() { recoveryOperations.endSignOut() }

    func requireRecoverySignOutReceipt(allowUnfinishedRecovery: Bool,
                                       retainingPendingRecovery: UUID? = nil) throws -> Bool {
        try sessionStore.validateLocalTeardown(ticket, marker: marker)
        return try recoveryOperations.requireSignOutReceipt(allowUnfinishedRecovery: allowUnfinishedRecovery,
                                                             retainingPendingRecovery: retainingPendingRecovery) {
            try recoverySignOutRecord()
        }
    }

    private func recoverySignOutRecord() throws -> MatrixRecoverySaveStore.Record? {
        let record = try recoverySaveStore.read()
        // The SDK can report the key while its final readiness refresh is
        // still stuck. Give that key the same custody as a returned result.
        guard !securityPaused, record?.pendingSaveID == nil, let pendingProvision,
              let key = pendingProvision.progress.keyAfterPartialSetup() else { return record }
        try recoverySaveStore.write(id: pendingProvision.id, storageKeyID: nil, pendingKey: key)
        return try recoverySaveStore.read()
    }

    /// Explicit Security setup for an already cross-signed phone. The pinned
    /// FFI has no non-destructive cross-signing bootstrap on a live client
    /// without interactive OAuth/UIAA identity reset.
    func setupRecovery() async throws -> UUID {
        try beginRecoveryOperation()
        defer { recoveryOperations.endOperation() }
        // A pending receipt can be saved again without consulting the server.
        // An unreadable store still permits the server-side refusal checks.
        if let id = try? recoverySaveStore.read()?.pendingSaveID { return id }
        let encryption = client.encryption()
        await encryption.waitForE2eeInitializationTasks()
        try requireSecurityCurrent()
        if encryption.verificationState() != .verified {
            do {
                let existing = try await encryption.userIdentity(
                    userId: ticket.session.userID, fallbackToServer: true
                )
                try requireSecurityCurrent()
                throw existing == nil
                    ? MatrixSecurityFailure.crossSigningBootstrapUnavailable
                    : MatrixSecurityFailure.verificationRequired
            } catch let error as MatrixSecurityFailure {
                throw error
            } catch {
                throw MatrixSecurityFailure.recoveryNotReady
            }
        }
        guard encryption.recoveryState() == .disabled else {
            throw encryption.recoveryState() == .unknown
                ? MatrixSecurityFailure.recoveryNotReady : MatrixSecurityFailure.existingRecovery
        }
        try await Self.requireNoServerBackup(encryption)
        try requireRecoveryProvisioning(encryption)
        let progress = MatrixRecoverySetupProgress()

        // Check again at the write boundary. The pinned SDK has no atomic
        // create-if-absent, so another device can still create a backup
        // between the last negative response and the SDK's creation request.
        try await Self.requireNoServerBackup(encryption)
        try requireRecoveryProvisioning(encryption)
        if let id = try recoverySaveStore.read()?.pendingSaveID { return id }
        let id = UUID()
        pendingProvision = (id, progress)
        defer { pendingProvision = nil }
        let key: String
        do {
            key = try await encryption.enableRecovery(
                waitForBackupsToUpload: false, key: nil, progressListener: progress
            )
        } catch RecoveryError.BackupExistsOnServer {
            throw MatrixSecurityFailure.existingRecovery
        } catch {
            // Rust can emit the key before its final readiness refresh fails.
            guard let generated = progress.keyAfterPartialSetup() else {
                throw MatrixSecurityFailure.recoveryNotReady
            }
            key = generated
        }
        // A caller cancellation after the write must still leave a receipt.
        // A runtime that has already paused for sign-out must not write one.
        guard !securityPaused else { throw MatrixSecurityFailure.sessionUnavailable }
        do { try requireCurrent() }
        catch { throw MatrixSecurityFailure.sessionUnavailable }
        try recoverySaveStore.write(id: id, storageKeyID: nil, pendingKey: key)
        return id
    }

    private static func requireNoServerBackup(_ encryption: Encryption) async throws {
        guard let exists = try? await encryption.backupExistsOnServer() else {
            throw MatrixSecurityFailure.recoveryNotReady
        }
        if exists { throw MatrixSecurityFailure.existingRecovery }
    }

    private func requireRecoveryProvisioning(_ encryption: Encryption) throws {
        try requireSecurityCurrent()
        try recoveryOperations.requireProvisioningAllowed()
        guard encryption.verificationState() == .verified else {
            throw MatrixSecurityFailure.verificationRequired
        }
        switch encryption.recoveryState() {
        case .disabled: break
        case .unknown: throw MatrixSecurityFailure.recoveryNotReady
        default: throw MatrixSecurityFailure.existingRecovery
        }
    }

    /// The caller uses the secret only for this explicit presentation or
    /// local-only Copy action. It does not belong in observable model state.
    func withRecoveryKey<T>(_ id: UUID, use: (String) throws -> T) throws -> T {
        try requireSecurityCurrent()
        return try use(pendingRecoveryKey(id))
    }

    /// A platform save completion or the user's explicit fallback confirmation
    /// permits the key custody receipt. A Copy tap alone does not.
    func saveRecoveryKey(
        _ id: UUID, using save: @MainActor (String) async throws -> Void
    ) async throws {
        try beginRecoveryOperation()
        defer { recoveryOperations.endOperation() }
        let key = try pendingRecoveryKey(id)
        let keyID = try await validatePendingRecoveryKey(key)
        try requireSecurityCurrent()
        do { try await save(key) }
        catch is CancellationError { throw MatrixSecurityFailure.saveCancelled }
        catch { throw MatrixSecurityFailure.platformSaveUnavailable }
        try await recordRecoveryKeyConfirmation(id: id, keyID: keyID)
    }

    func confirmRecoveryKeySaved(_ id: UUID) async throws {
        try await saveRecoveryKey(id) { _ in }
    }

    /// UI projections are advisory. The actual private create path rechecks
    /// the SDK state and exact key custody receipt at the mutation boundary.
    func requirePrivateChatReadiness() async throws {
        let state = try await securitySnapshot()
        guard state.canCreatePrivateChat, !recoveryOperations.operationInFlight else {
            throw MatrixSecurityFailure.recoveryNotReady
        }
    }

    private func beginRecoveryOperation() throws {
        try requireSecurityCurrent()
        try recoveryOperations.beginOperation()
    }

    private func requireSecurityCurrent() throws {
        guard !securityPaused, !oldHistoryUnavailable, !Task.isCancelled else {
            throw MatrixSecurityFailure.sessionUnavailable
        }
        do {
            try requireCurrent()
            // Before publication no authority follows custody. A rotated,
            // journaled or expired record leaves this client's bearer stale,
            // so it must not present or confirm a recovery key.
            if refreshAuthority == nil { try reader.recheck(ticket) }
        } catch { throw MatrixSecurityFailure.sessionUnavailable }
    }

    private func currentRecoveryStorageKeyID() async throws -> String? {
        try requireSecurityCurrent()
        let data: String?
        do { data = try await client.accountData(eventType: "m.secret_storage.default_key") }
        catch { throw MatrixSecurityFailure.recoveryNotReady }
        try requireSecurityCurrent()
        return MatrixRecoverySaveStore.defaultKeyID(in: data)
    }

    private func pendingRecoveryKey(_ id: UUID) throws -> String {
        let record = try recoverySaveStore.read()
        guard record?.id == id, let key = record?.pendingKey else {
            throw MatrixSecurityFailure.recoveryKeyUnavailable
        }
        return key
    }

    private func validatePendingRecoveryKey(_ key: String) async throws -> String {
        let encryption = client.encryption()
        do {
            guard let keyID = try await currentRecoveryStorageKeyID() else {
                throw MatrixSecurityFailure.recoveryNotReady
            }
            // The awaited native setup return and sync echo can race with a
            // desktop key change. Let the SDK check the exact key before use.
            try await encryption.recover(recoveryKey: key)
            try requireSecurityCurrent()
            try await encryption.waitForBackupUploadSteadyState(progressListener: nil)
            try requireSecurityCurrent()
            guard encryption.recoveryState() == .enabled,
                  encryption.backupState() == .enabled else {
                throw MatrixSecurityFailure.recoveryNotReady
            }
            return keyID
        } catch let error as MatrixSecurityFailure {
            throw error
        } catch {
            throw MatrixSecurityFailure.recoveryNotReady
        }
    }

    private func recordRecoveryKeyConfirmation(id: UUID, keyID: String) async throws {
        guard try await currentRecoveryStorageKeyID() == keyID,
              client.encryption().recoveryState() == .enabled,
              client.encryption().backupState() == .enabled else {
            throw MatrixSecurityFailure.recoveryNotReady
        }
        guard try recoverySaveStore.read()?.id == id else { throw MatrixSecurityFailure.recoveryKeyUnavailable }
        try requireSecurityCurrent()
        try recoverySaveStore.write(id: id, storageKeyID: keyID, pendingKey: nil)
    }

    private func recoverAndPersist(
        recoveryKey: String
    ) async throws -> MatrixLiveRecoverySnapshot {
        let value = recoveryKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...MobileOwnerRecoveryProtocol.maximumRecoveryKeyBytes).contains(value.utf8.count),
              value.unicodeScalars.allSatisfy({ scalar in
                  scalar.isASCII && (scalar == " " || CharacterSet.alphanumerics.contains(scalar))
              })
        else {
            throw MatrixLiveRuntimeFailure.invalidRecoveryKey
        }

        // Stock SDK: the SDK validates the key, keeps the backup key in its own
        // store and reports readiness.
        try requireSecurityCurrent()
        try await client.encryption().recover(recoveryKey: value)
        try requireSecurityCurrent()
        var lastStockSnapshot: MatrixLiveRecoverySnapshot?
        for _ in 0..<MobileOwnerRecoveryTiming.readinessPollCount {
            try requireSecurityCurrent()
            let snapshot = try await recoverySnapshot()
            lastStockSnapshot = snapshot
            if snapshot.recovery == .ready {
                LiveFlowLog.recovery(.readiness, outcome: "ready", code: snapshot.logCode)
                return snapshot
            }
            try await Task.sleep(
                for: .seconds(MobileOwnerRecoveryTiming.readinessPollIntervalSeconds)
            )
        }
        LiveFlowLog.recovery(.readiness, outcome: "timeout", code: lastStockSnapshot?.logCode)
        throw MatrixLiveRuntimeFailure.recoveryNotReady
    }

    nonisolated fileprivate static func sdkSession(_ stored: MatrixStoredSession) throws -> Session {
        let oauth = try JSONSerialization.data(withJSONObject: ["client_id": stored.clientID],
                                               options: .sortedKeys)
        guard let oauthData = String(data: oauth, encoding: .utf8) else {
            throw MatrixLiveRuntimeFailure.identityMismatch
        }
        return Session(accessToken: stored.accessToken,
                       refreshToken: nil,
                       userId: stored.userID,
                       deviceId: stored.deviceID,
                       homeserverUrl: stored.homeserver,
                       oauthData: oauthData,
                       slidingSyncVersion: .unstable)
    }

    private static func build(paths: MatrixStorePaths, ticket: MatrixCustodyTicket,
                              delegate: MatrixLiveSessionDelegate) async throws -> (Client, Bool) {
        try await build(paths: paths, homeserver: ticket.session.homeserver, passphrase: ticket.passphrase,
                        generation: ticket.generation, delegate: delegate)
    }

    private static func build(paths: MatrixStorePaths, homeserver: String, passphrase: String, generation: UUID,
                              delegate: MatrixLiveSessionDelegate) async throws -> (Client, Bool) {
        let sqlite = SqliteStoreBuilder(dataPath: paths.data.path,
                                        cachePath: paths.cache.path)
            .passphrase(passphrase: passphrase)
        let builder = ClientBuilder()
            .homeserverUrl(url: homeserver)
            .disableWellKnownLookup(disableWellKnownLookup: true)
            .sqliteStore(config: sqlite)
            .enableAutomaticBackPagination(enableAutomaticBackPagination: true)
            .setOauthTokenRefresher(refresher: delegate)
            // The pinned signing initializer cannot retry a rejected cached
            // identity. The backup flag can create a backup without a user
            // recovery key even when signing failed or an identity already exists.
            .autoEnableCrossSigning(autoEnableCrossSigning: false)
            .autoEnableBackups(autoEnableBackups: false)
            .slidingSyncVersionBuilder(versionBuilder: .unstable)
            .crossProcessLockConfig(crossProcessLockConfig: .multiProcess(
                holderName: "atum-main-" + generation.uuidString))
            .setSessionDelegate(sessionDelegate: delegate)
            .requestConfig(config: RequestConfig(retryLimit: 2,
                                                  timeout: 30_000,
                                                  maxConcurrentRequests: 8,
                                                  maxRetryTime: 30_000))
        return try await MatrixLocalSearchStore.build(builder, cacheDirectory: paths.cache,
                                                     sessionSecret: passphrase)
    }
}

/// Recovery callbacks may arrive off the main actor. The runtime cancels the
/// handle before pause or replacement.
private final class MatrixLiveRecoveryObserver: RecoveryStateListener, @unchecked Sendable {
    private weak var runtime: MatrixLiveRuntime?

    init(runtime: MatrixLiveRuntime) { self.runtime = runtime }

    func onUpdate(status _: RecoveryState) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await runtime?.publishRecoverySnapshot()
        }
    }
}

/// SDK callbacks are synchronous and may arrive off the main actor. During the
/// first local restore no network/sync operation is exposed; after the custody
/// record is promoted, every retrieval rechecks that exact ready envelope.
final class MatrixLiveSessionDelegate: ClientSessionDelegate, OAuthTokenRefresher, @unchecked Sendable {
    @MainActor weak var owner: MatrixRefreshAuthority?

    func refresh(userId: String, rejectedAccessToken: String) async throws -> OAuthTokenRefreshOutcome {
        let rejection = MatrixBearerRejection(accessToken: rejectedAccessToken)
        guard lock.withLock({ !unexpectedMutation && authority?.1.session.userID == userId }),
              let owner = await owner else { throw OAuthError.CustodyFailed }
        do {
            let token = try await owner.accessToken(rejecting: rejection)
            try Task.checkCancellation()
            return .accessToken(accessToken: token)
        } catch {
            if !Task.isCancelled, await owner.confirmedRefusal { return .sessionRejected }
            throw OAuthError.CustodyFailed
        }
    }

    private let lock = NSLock()
    private var session: Session?
    private var authority: (MatrixSessionReader, MatrixCustodyTicket, OIDCInstallationMarker)?
    private var unexpectedMutation = false

    init(session: Session?) { self.session = session }

    func confirmInitialSession(_ session: Session) throws {
        try lock.withLock {
            guard self.session == nil, !unexpectedMutation else {
                throw MatrixLiveRuntimeFailure.unexpectedSessionMutation
            }
            self.session = session
        }
    }

    func fenceSDKLogin() {
        lock.withLock {
            session = nil
            authority = nil
            unexpectedMutation = true
        }
    }

    func activate(reader: MatrixSessionReader, ticket: MatrixCustodyTicket, marker: OIDCInstallationMarker) throws {
        try reader.recheck(ticket)
        let accessOnly = try MatrixLiveRuntime.sdkSession(ticket.session)
        lock.withLock {
            session = accessOnly
            authority = (reader, ticket, marker)
        }
    }

    func retrieveSessionFromKeychain(userId: String) throws -> Session {
        let (session, authority) = lock.withLock { (self.session, self.authority) }
        guard let session, userId == session.userId else { throw MatrixCustodyFailure.invalidIdentity }
        let result: Session
        if let (reader, ticket, marker) = authority {
            let fresh = try reader.loadCurrent()
            try ticket.requireSameIdentity(as: fresh)
            try ticket.requireInstallation(marker.load())
            result = try MatrixLiveRuntime.sdkSession(fresh.session)
        } else {
            guard session.refreshToken == nil else { throw MatrixCustodyFailure.invalidIdentity }
            result = session
        }
        guard lock.withLock({ !unexpectedMutation && self.session != nil }) else {
            throw MatrixCustodyFailure.invalidIdentity
        }
        return result
    }

    func saveSessionInKeychain(session value: Session) {
        lock.withLock { if value != session { unexpectedMutation = true } }
    }

    /// The runtime checks its stored ticket through the reader. Here it also
    /// needs to know whether the SDK tried to replace the activated session.
    fileprivate func requireUnchangedSession() throws {
        try lock.withLock {
            guard !unexpectedMutation else { throw MatrixLiveRuntimeFailure.unexpectedSessionMutation }
            guard authority != nil else { throw MatrixCustodyFailure.interruptedPreparation }
        }
    }
}

/// The S3 push lifecycle talks to the live client through this transport.
extension MatrixLiveRuntime: MobilePusherTransport {}
