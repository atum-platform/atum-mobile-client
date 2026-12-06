import Foundation

/// Authorization result, before SDK/store custody. Domain failure has no API
/// that can remove this Matrix grant or its encrypted identity.
public struct OIDCMatrixSignIn: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let device: MatrixAuthenticatedDevice
    public let delivery: MASCodeDelivery
    fileprivate init(device: MatrixAuthenticatedDevice, delivery: MASCodeDelivery) {
        self.device = device; self.delivery = delivery
    }
    public var description: String { "OIDCMatrixSignIn(<identity and secrets redacted>)" }
    public var debugDescription: String { description }
}

@MainActor public struct OIDCDomainSignIn: CustomStringConvertible, CustomDebugStringConvertible {
    public let binding: OIDCAccountBinding
    public let refresh: OIDCGrantRefresh
    public let betaFeatures: Bool
    init(binding: OIDCAccountBinding, refresh: OIDCGrantRefresh, betaFeatures: Bool) {
        self.binding = binding
        self.refresh = refresh
        self.betaFeatures = betaFeatures
    }
    public nonisolated var description: String { "OIDCDomainSignIn(<identity and secrets redacted>)" }
    public nonisolated var debugDescription: String { description }
}

@MainActor public struct OIDCDriveSignIn: CustomStringConvertible, CustomDebugStringConvertible {
    public let refresh: OIDCGrantRefresh
    fileprivate init(refresh: OIDCGrantRefresh) { self.refresh = refresh }
    public nonisolated var description: String { "OIDCDriveSignIn(<identity and secrets redacted>)" }
    public nonisolated var debugDescription: String { description }
}

/// Joins real browser authorization and bounded HTTP adapters. Configuration
/// comes from the provider delivery; fixture registrations never select it.
/// The caller owns Matrix SDK preparation and the explicit installation marker.
@MainActor public final class OIDCSignIn {
    public typealias Authorize = @MainActor (OIDCFlow) async throws -> OIDCAcceptedCallback
    private let clients: MASPublicClients
    private let metadata: MASMetadata
    private let flows: OIDCFlows
    private let transport: MASHTTP
    private let authorize: Authorize
    private let revocations: OIDCRevocationJournal?
    private var busy = false
    public init(clients: MASPublicClients, metadata: MASMetadata, flows: OIDCFlows,
                transport: MASHTTP, revocations: OIDCRevocationJournal? = nil, authorize: @escaping Authorize) {
        self.clients = clients; self.metadata = metadata; self.flows = flows
        self.transport = transport; self.revocations = revocations; self.authorize = authorize
    }

    /// Starts an explicit first sign-in only after copy-only custody inventory
    /// proves that no Matrix record survives. Recovery and sign-out own every
    /// nonempty state; opening a browser must never be the first discovery of it.
    public func matrix(deviceID: String, sessionReader: MatrixSessionReader,
                       entry: SignInEntry? = nil) async throws -> OIDCMatrixSignIn {
        guard !busy else { throw OIDCFailure.browserBusy }
        try sessionReader.requireAbsent()
        busy = true; defer { busy = false }
        var issued: OIDCRevocationGrant?
        do {
            let delivery = try await grant(.matrix(deviceID: deviceID), entry: entry) { issued = $0 }
            let device = try await transport.matrixWhoami(grant: delivery.grant)
            try Task.checkCancellation()
            return OIDCMatrixSignIn(device: device, delivery: delivery)
        } catch {
            if let issued, let revocations {
                await revocations.cleanUp(issued, metadata: metadata, using: transport)
            }
            throw error
        }
    }

    /// The SDK binding endpoint requires the independent account grant first.
    /// Stage it privately without authorizing any product calls.
    public func stageAccountForSDKBinding(installation: OIDCInstallation,
                                          store: OIDCDomainKeychain,
                                          requireCurrent: () throws -> Void) async throws -> OIDCVerifiedGrant {
        guard !busy else { throw OIDCFailure.browserBusy }
        busy = true; defer { busy = false }
        return try await stageDomain(matrixSubject: nil, installation: installation, store: store,
                                     requireCurrent: requireCurrent)
    }

    public func finishAccountForSDKBinding(matrix: MatrixCustodyTicket, installation: OIDCInstallation,
                                           store: OIDCDomainKeychain,
                                           requireCurrent: () throws -> Void) async throws -> OIDCDomainSignIn {
        guard !busy else { throw OIDCFailure.browserBusy }
        guard matrix.envelope.sdkOAuth == true, matrix.envelope.phase == .prepared,
              matrix.envelope.installationID == installation.id, matrix.generation == installation.generation,
              matrix.envelope.issuer == metadata.issuer, matrix.session.clientID == clients.matrix,
              matrix.session.expiresAt > Date() else { throw OIDCGrantFailure.invalidIdentity }
        busy = true; defer { busy = false }
        guard let result = try await store.finishPendingBinding(matrixSubject: matrix.envelope.subject,
            installation: installation, using: transport, revocations: revocations, requireCurrent: requireCurrent) else {
            throw OIDCGrantFailure.storageUnavailable
        }
        return result
    }

    /// Resume the independent domain grant from a ready Matrix custody ticket.
    /// This is the relaunch path after a denied, cancelled or interrupted domain
    /// browser flow; it cannot create or replace the encrypted Matrix identity.
    public func domain(matrix: MatrixCustodyTicket, installation: OIDCInstallation,
                       store: OIDCDomainKeychain,
                       requireCurrent: () throws -> Void = {}) async throws -> OIDCDomainSignIn {
        guard !busy else { throw OIDCFailure.browserBusy }
        guard matrix.envelope.generation == installation.generation,
              matrix.envelope.installationID == installation.id else {
            throw MatrixCustodyFailure.recoveryRequired
        }
        _ = try matrix.requiredDeviceKeys()
        guard matrix.envelope.issuer == metadata.issuer,
              matrix.envelope.session.clientID == clients.matrix else {
            throw OIDCGrantFailure.invalidIdentity
        }
        return try await domain(matrixSubject: matrix.envelope.subject, installation: installation,
                                store: store, requireCurrent: requireCurrent)
    }

    /// Starts the separate Drive public-client flow only for the subject that
    /// the current Matrix/domain binding already verified.
    public func drive(account: OIDCRestoredAccount, installation: OIDCInstallation,
                      store: OIDCDriveKeychain) async throws -> OIDCDriveSignIn {
        guard !busy else { throw OIDCFailure.browserBusy }
        try store.requireEmptyForSignIn()
        busy = true
        defer { busy = false }
        let delivery = try await grant(.drive)
        do {
            guard delivery.grant.identity.issuer == account.issuer,
                  delivery.grant.identity.subject == account.subject,
                  delivery.grant.identity.audience == MASPublicClients.drive,
                  delivery.grant.identity.isAuthorizationCode else {
                throw OIDCFailure.subjectMismatch
            }
            let refresh = try OIDCGrantRefresh(
                store: store,
                metadata: metadata,
                grant: delivery.grant,
                generation: installation.generation,
                kind: .drive,
                clients: clients
            )
            try refresh.install(now: delivery.requestStartedAt)
            try Task.checkCancellation()
            return OIDCDriveSignIn(refresh: refresh)
        } catch {
            let record = OIDCStoredGrant(
                generation: installation.generation,
                issuer: metadata.issuer,
                clientID: MASPublicClients.drive,
                subject: delivery.grant.identity.subject,
                accessToken: delivery.grant.response.accessToken,
                refreshToken: delivery.grant.refreshToken,
                expiresAt: delivery.requestStartedAt,
                phase: .ready,
                attempt: nil
            )
            _ = try? await Task {
                _ = try? store.withdraw()
                try await transport.revokeDomain(record, metadata: metadata)
            }.value
            throw error
        }
    }

    private func domain(matrixSubject: String, installation: OIDCInstallation,
                        store: OIDCDomainKeychain, requireCurrent: () throws -> Void = {}) async throws -> OIDCDomainSignIn {
        busy = true; defer { busy = false }
        if let pending = try await store.finishPendingBinding(matrixSubject: matrixSubject, installation: installation,
                                                              using: transport, revocations: revocations, requireCurrent: requireCurrent) {
            return pending
        }
        _ = try await stageDomain(matrixSubject: matrixSubject, installation: installation, store: store,
                                  requireCurrent: requireCurrent)
        guard let result = try await store.finishPendingBinding(matrixSubject: matrixSubject, installation: installation,
                                                                using: transport, revocations: revocations, requireCurrent: requireCurrent) else {
            throw OIDCGrantFailure.storageUnavailable
        }
        return result
    }

    private func stageDomain(matrixSubject: String?, installation: OIDCInstallation, store: OIDCDomainKeychain,
                             requireCurrent: () throws -> Void) async throws -> OIDCVerifiedGrant {
        // Do not authorize over a surviving grant, pending cleanup or prior
        // account. The explicit recovery/revocation path resolves it first.
        try store.requireEmptyForSignIn(installation: installation, clients: clients, metadata: metadata)
        var issued: OIDCRevocationGrant?
        let delivery: MASCodeDelivery
        do {
            delivery = try await grant(.domain) { issued = $0 }
        } catch {
            if let issued {
                if let revocations { await revocations.cleanUp(issued, metadata: metadata, using: transport) }
                else { await Task { try? await transport.revoke(issued, metadata: metadata) }.value }
            }
            throw error
        }
        let record = OIDCStoredGrant(generation: installation.generation, issuer: metadata.issuer,
            clientID: clients.domain, subject: delivery.grant.identity.subject,
            accessToken: delivery.grant.response.accessToken, refreshToken: delivery.grant.refreshToken,
            expiresAt: delivery.requestStartedAt, phase: .ready, attempt: nil)
        do {
            try requireCurrent()
            let subject = delivery.grant.identity.subject
            guard matrixSubject == nil || matrixSubject == subject else { throw OIDCFailure.subjectMismatch }
            try Task.checkCancellation()
            let refresh = try OIDCGrantRefresh(store: store, metadata: metadata, grant: delivery.grant,
                generation: installation.generation, kind: .domain, clients: clients)
            try store.stageBinding(refresh.initialRecord(now: delivery.requestStartedAt),
                                   authorization: delivery.grant, installation: installation, matrixSubject: subject)
        } catch {
            await Task {
                await store.cleanUpFailedGrant(record, using: transport, revocations: revocations)
            }.value
            throw error
        }
        return delivery.grant
    }

    private func grant(_ kind: OIDCFlow.Kind, entry: SignInEntry? = nil,
                       onIssued: ((OIDCRevocationGrant) -> Void)? = nil) async throws -> MASCodeDelivery {
        try Task.checkCancellation()
        let flow = try flows.begin(kind, clients: clients, metadata: metadata, entry: entry)
        defer { flows.cancel(flow.state) }
        let callback = try await authorize(flow)
        try Task.checkCancellation()
        guard callback.flow.state == flow.state, callback.flow.kind == kind,
              callback.flow.clientID == flow.clientID else { throw OIDCFailure.unknownOrUsedState }
        return try await transport.exchange(callback, metadata: metadata, onIssued: onIssued)
    }
}
