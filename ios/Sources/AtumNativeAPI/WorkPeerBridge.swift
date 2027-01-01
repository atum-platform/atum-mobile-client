import CryptoKit
import Foundation

/// Per-Mac recovery policy metadata persisted in the host's account-scoped
/// directory (`peer-policy.json`), atomically wiped on sign-out/account switch.
public struct WorkPeerPolicyRecord: Codable, Equatable, Sendable {
    public var reconnectRequired = false
    public var pairedEnrollment: Int64?
    public var lastEvent: UInt64?
    public var attempts: [Int64] = []
    public var cooldownUntil: Int64 = 0

    public init(reconnectRequired: Bool = false, pairedEnrollment: Int64? = nil,
                lastEvent: UInt64? = nil, attempts: [Int64] = [], cooldownUntil: Int64 = 0) {
        self.reconnectRequired = reconnectRequired; self.pairedEnrollment = pairedEnrollment
        self.lastEvent = lastEvent; self.attempts = attempts; self.cooldownUntil = cooldownUntil
    }
}

@MainActor
public protocol WorkPeerPolicyStore: Sendable {
    func loadPolicies() throws -> [String: WorkPeerPolicyRecord]
    func savePolicies(_ policies: [String: WorkPeerPolicyRecord]) throws
    func clearPolicies() throws
}

@MainActor
public final class WorkInMemoryPeerPolicyStore: WorkPeerPolicyStore {
    public var policies: [String: WorkPeerPolicyRecord]
    public init(policies: [String: WorkPeerPolicyRecord] = [:]) { self.policies = policies }
    public func loadPolicies() throws -> [String: WorkPeerPolicyRecord] { policies }
    public func savePolicies(_ policies: [String: WorkPeerPolicyRecord]) throws { self.policies = policies }
    public func clearPolicies() throws { policies.removeAll() }
}

/// One bridge per bound account. The lifecycle owner calls invalidate() synchronously
/// when it bumps its generation, before binding a new platform client.
@MainActor
public final class WorkPeerBridge {
    // MARK: - Closed wire types (atum.work.peers/1)

    public struct Snapshot: Encodable, Sendable {
        public let contract = "atum.work.peers/1"
        public let generation: UInt64
        public let seq: UInt64
        public let revision: String
        public let observedAtMs: Int64
        public let peers: [PeerRecord]

        private enum CodingKeys: String, CodingKey {
            case contract, generation, seq, revision, observedAtMs, peers
        }
    }

    public enum Status: String, Encodable, Sendable {
        case ready, connecting, sleeping, offline, restricted, unavailable
        case needsUpdate = "needs_update"
    }

    public struct PeerRecord: Encodable, Sendable, Equatable {
        public let deviceServiceId: String
        public let displayName: String
        public let livenessState: WorkMobileSyncLivenessState
        public let reachable: Bool
        public fileprivate(set) var status: Status
        public fileprivate(set) var reconnectRequired: Bool
        public let environmentId: String?
        public let httpBaseUrl: String?
        public let wsBaseUrl: String?
        public let enrollmentEpoch: Int64
        public let routeEpoch: Int64?
        public let routeExpiresAtMs: Int64?

        private enum CodingKeys: String, CodingKey {
            case deviceServiceId, displayName, livenessState, reachable, status, reconnectRequired
            case environmentId, httpBaseUrl, wsBaseUrl, enrollmentEpoch, routeEpoch, routeExpiresAtMs
        }

        // Optional fields are required keys with explicit JSON null values.
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(deviceServiceId, forKey: .deviceServiceId)
            try c.encode(displayName, forKey: .displayName)
            try c.encode(livenessState, forKey: .livenessState)
            try c.encode(reachable, forKey: .reachable)
            try c.encode(status, forKey: .status)
            try c.encode(reconnectRequired, forKey: .reconnectRequired)
            try c.encode(environmentId, forKey: .environmentId)
            try c.encode(httpBaseUrl, forKey: .httpBaseUrl)
            try c.encode(wsBaseUrl, forKey: .wsBaseUrl)
            try c.encode(enrollmentEpoch, forKey: .enrollmentEpoch)
            try c.encode(routeEpoch, forKey: .routeEpoch)
            try c.encode(routeExpiresAtMs, forKey: .routeExpiresAtMs)
        }
    }

    public struct Credential: Encodable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
        public let bootstrapToken: String
        public let expiresAtMs: Int64
        public let environmentId: String
        public let httpBaseUrl: String
        public let deviceServiceId: String
        public let enrollmentEpoch: Int64
        public let routeEpoch: Int64

        private enum CodingKeys: String, CodingKey {
            case bootstrapToken, expiresAtMs, environmentId, httpBaseUrl, deviceServiceId, enrollmentEpoch, routeEpoch
        }
        public var description: String { "WorkPeerBridge.Credential(<redacted>)" }
        public var debugDescription: String { description }
    }

    public enum Code: String, Sendable, CaseIterable {
        case offline, unreachable, restricted, denied, unavailable
        case needsUpdate = "needs_update"
        case rateLimited = "rate_limited"
        case budgetExhausted = "budget_exhausted"
        case staleGeneration = "stale_generation"
    }

    /// Native diagnostics retain the failing hop and sanitized platform code.
    /// Only the closed reply code goes to JS.
    public struct Failure: Error, Equatable, Encodable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
        public enum Source: String, Sendable { case hosts, assertion, tunnel, bridge, probe }
        public let code: Code
        public let source: Source
        public let platformCode: WorkMobileSyncServerErrorCode?

        init(_ code: Code, _ source: Source = .bridge, _ platformCode: WorkMobileSyncServerErrorCode? = nil) {
            self.code = code
            self.source = source
            self.platformCode = platformCode
        }

        private enum CodingKeys: String, CodingKey { case ok, code }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(false, forKey: .ok)
            try c.encode(code.rawValue, forKey: .code)
        }
        public var description: String { "WorkPeerBridge.\(source.rawValue).\(code.rawValue)" }
        public var debugDescription: String { description }
    }

    public struct Issued: Encodable, Sendable {
        public let ok = true
        public let credential: Credential
        private enum CodingKeys: String, CodingKey { case ok, credential }
    }

    public enum Reason: String, Sendable {
        case firstPair = "first_pair"
        case expired
        case renewalRejected = "renewal_rejected"
        case credentialUnusable = "credential_unusable"
        case userReconnect = "user_reconnect"
    }

    /// Validated probe outcome passed directly on `peers.issueCredential`.
    /// Event IDs increase monotonically per recovery, survive reloads, and
    /// stay fixed across retries.
    public enum Probe: Sendable, Equatable {
        case expired(event: UInt64)
        case credentialUnusable(event: UInt64) // key/token mismatch or invalid proof only
        case revoked, ambiguous, clockSkew, denied, needsUpdate, restricted, healthy
    }
    public enum RefreshReason: Sendable { case discovery, foreground, networkRestored, transportFailed, staleRoute }

    private let generation: UInt64
    private let platform: any WorkMobileSyncPlatformAPI
    private let tunnel: any WorkMobileSyncTunnelAPI
    private let policyStore: any WorkPeerPolicyStore
    private let owner: UUID
    private let now: @MainActor @Sendable () -> Int64
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private let jitter: @Sendable () -> Double
    private let emit: @MainActor @Sendable (Snapshot) -> Void
    private var valid = true
    private var background = false
    private var refresh: Flight<Snapshot>?
    private var issues: [String: Flight<Issued>] = [:]
    private var denials: [String: Failure] = [:]
    private var policyCache: [String: WorkPeerPolicyRecord]
    // A recovery for one Mac cannot clear the fence for other Macs whose
    // records were lost. This reserved key cannot collide with an owner digest.
    private static let unknownPolicy = "require-reconnect-for-unknown-peers"
    public private(set) var snapshot: Snapshot?

    public init(
        generation: UInt64, owner: UUID, platform: any WorkMobileSyncPlatformAPI,
        tunnel: (any WorkMobileSyncTunnelAPI)? = nil,
        policyStore: (any WorkPeerPolicyStore)? = nil,
        nowMs: @escaping @MainActor @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        jitter: @escaping @Sendable () -> Double = { Double.random(in: 0.8...1.2) },
        onSnapshot: @escaping @MainActor @Sendable (Snapshot) -> Void = { _ in }
    ) {
        self.generation = generation
        self.owner = owner
        self.platform = platform
        self.tunnel = tunnel ?? WorkMobileSyncClient()
        let store = policyStore ?? WorkInMemoryPeerPolicyStore()
        self.policyStore = store
        do {
            self.policyCache = try store.loadPolicies()
        } catch {
            self.policyCache = [Self.unknownPolicy: .init(reconnectRequired: true)]
        }
        self.now = nowMs
        self.sleep = sleep
        self.jitter = jitter
        self.emit = onSnapshot
    }

    public func invalidate() {
        valid = false
        policyCache.removeAll()
        snapshot = nil
        denials.removeAll()
        refresh?.cancel(.staleGeneration)
        refresh = nil
        for flight in issues.values { flight.cancel(.staleGeneration) }
        issues.removeAll()
    }

    func cancelUserReconnects() {
        for (environment, flight) in issues where flight.reason == .userReconnect {
            issues.removeValue(forKey: environment)
            flight.cancel(.budgetExhausted)
        }
    }

    public func enterBackground() {
        background = true
        refresh?.cancel(.unavailable)
        refresh = nil
    }

    private static func safe(_ n: Int64) -> Bool { (0...9_007_199_254_740_991).contains(n) }

    private func record(_ host: WorkMobileSyncHost, at time: Int64) -> PeerRecord? {
        guard !host.deviceServiceId.isEmpty, Self.safe(host.enrollmentEpoch),
              host.routeEpoch.map(Self.safe) != false, host.expiresAtMs.map(Self.safe) != false else { return nil }
        let url = try? WorkMobileSyncEndpointValidator.validatedOriginURL(from: host.endpoint ?? "")
        let environment = host.environmentId.flatMap { $0.isEmpty ? nil : $0 }
        let status: Status
        if host.endpoint != nil && url == nil { status = .unavailable }
        else if host.livenessState == .sleeping { status = .sleeping }
        else if host.livenessState == .offline { status = .offline }
        else if url == nil || environment == nil || host.routeEpoch == nil || (host.expiresAtMs ?? .max) <= time {
            status = .unavailable
        } else { status = host.isOnlineAndReachable ? .ready : .connecting }
        return PeerRecord(
            deviceServiceId: host.deviceServiceId,
            displayName: String(host.displayName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(256)),
            livenessState: host.livenessState, reachable: host.reachable, status: status,
            reconnectRequired: policy(host.deviceServiceId).reconnectRequired,
            environmentId: environment, httpBaseUrl: url?.absoluteString,
            wsBaseUrl: url?.host.map { "wss://" + $0 }, enrollmentEpoch: host.enrollmentEpoch,
            routeEpoch: host.routeEpoch, routeExpiresAtMs: host.expiresAtMs
        )
    }

    // MARK: - Discovery and recovery

    private func check(_ seq: UInt64? = nil) throws {
        guard valid else { throw Failure(.staleGeneration) }
        guard !Task.isCancelled, seq == nil || seq == snapshot?.seq else { throw Failure(.unavailable) }
    }

    private func gate(_ flight: Flight<Issued>? = nil) -> NativeDispatchGate {
        { [weak self] in
            guard let self else { return false }
            return self.valid && !Task.isCancelled && (flight == nil || self.snapshot?.seq == flight?.seq)
        }
    }

    @discardableResult
    public func refreshHosts(reason: RefreshReason) async throws -> Snapshot {
        try check()
        if reason == .foreground {
            background = false
            if refresh?.backingOff == true {
                refresh?.cancel(.unavailable)
                refresh = nil
            }
        }
        guard !background else { throw Failure(.unavailable) }
        if let refresh { return try await receive(refresh) }
        let flight = Flight<Snapshot> { [weak self] flight in
            guard let self else { throw Failure(.unavailable) }
            defer { if self.refresh === flight { self.refresh = nil } }
            return try await self.fetch(reason, flight)
        }
        refresh = flight
        return try await receive(flight)
    }

    private func fetch(_ reason: RefreshReason, _ flight: Flight<Snapshot>) async throws -> Snapshot {
        // Attempt 0 is always immediate (including transport.failed route rotation).
        // Backoff applies only on subsequent retries.
        let retryDelays: [TimeInterval] = [1, 2, 4, 8, 15]
        let maxAttempts = retryDelays.count + 1
        for attempt in 0..<maxAttempts {
            try check()
            if attempt > 0 {
                let delay = retryDelays[attempt - 1]
                flight.backingOff = true
                do { try await sleep(delay * min(1.2, max(0.8, jitter()))) }
                catch { throw Failure(.unavailable) }
                flight.backingOff = false
                try check()
            }
            let response: WorkMobileSyncHostsResponse
            do { response = try await platform.fetchWorkMobileSyncHosts(dispatchGate: gate()) }
            catch {
                try check()
                let failure = Self.map(error, .hosts)
                if reason == .staleRoute || attempt == maxAttempts - 1 || !Self.transient(error) { throw failure }
                continue
            }
            try check()
            let time = now()
            let seq = (snapshot?.seq ?? 0) + 1
            guard generation <= 9_007_199_254_740_991, seq <= 9_007_199_254_740_991, Self.safe(time)
            else { throw Failure(.unavailable) }
            let result = Snapshot(generation: generation, seq: seq, revision: response.revision,
                                  observedAtMs: time, peers: response.hosts.compactMap { record($0, at: time) })
            // An immediate transport retry for Mac A must not discard Mac B's
            // successful exchange. Only carry forward an identical, unique target.
            if reason == .transportFailed, let prior = snapshot {
                for (environment, flight) in issues where flight.seq == prior.seq {
                    guard let row = prior.peers.first(where: { $0.environmentId == environment }),
                          result.peers.filter({ $0.environmentId == environment || $0.deviceServiceId == row.deviceServiceId }) == [row]
                    else { continue }
                    flight.seq = seq
                }
            }
            snapshot = result
            denials.removeAll()
            emit(result)
            return result
        }
        throw Failure(.unavailable, .hosts)
    }

    private static func transient(_ error: Error) -> Bool {
        switch error as? WorkMobileSyncError {
        case .transportUnavailable, .server(.unavailable), .server(.signerUnavailable): return true
        default: return error is URLError && (error as? URLError)?.code != .cancelled
        }
    }

    private static func map(_ error: Error, _ source: Failure.Source) -> Failure {
        let sync = error as? WorkMobileSyncError
        if source == .tunnel && transient(error) { return Failure(.unreachable, source) }
        guard case let .server(server) = sync else { return Failure(.unavailable, source) }
        let code: Code
        switch server {
        case .capabilityOff, .callerDenied:
            code = source == .tunnel ? .budgetExhausted : .denied
        case .unauthenticated:
            // Tunnel 401/403 is a stale/rejected peer exchange -> prompt Reconnect.
            // Platform 401 is a stale/missing bearer token -> retryable unavailable,
            // never an account-level "Work isn't available for this account" dead end.
            code = source == .tunnel ? .budgetExhausted : .unavailable
        case .companyHostRestricted: code = .restricted
        case .targetOffline: code = .offline
        case .rateLimited: code = .rateLimited
        default: code = .unavailable
        }
        return Failure(code, source, source == .tunnel ? nil : server)
    }

    // MARK: - Per-Mac recovery policy (in-memory cached, account-scoped JSON store)

    private func key(_ device: String) -> String {
        let digest = SHA256.hash(data: Data((owner.uuidString + "/" + device).utf8))
        return "atum.work.peer." + Data(digest).base64EncodedString()
    }

    private func policy(_ device: String) -> WorkPeerPolicyRecord {
        let name = key(device)
        if let cached = policyCache[name] { return cached }
        return policyCache[Self.unknownPolicy] ?? WorkPeerPolicyRecord()
    }

    private func save(_ policy: WorkPeerPolicyRecord, _ device: String) throws {
        var next = policyCache
        next[key(device)] = policy
        do {
            try policyStore.savePolicies(next)
            policyCache = next
        } catch {
            throw Failure(.unavailable)
        }
    }

    /// Record a revocation even when JS correctly refrains from requesting
    /// issuance. Revoke outstanding work before acknowledging the decision.
    public func requireReconnect(generation: UInt64, deviceServiceId: String, environmentId: String) throws {
        guard valid, self.generation == generation else { throw Failure(.staleGeneration) }
        // A saved session can be revoked before discovery or while its Mac
        // is absent. This operation only denies access. Never cancel another
        // Mac's exchange on the strength of a JS-supplied environment ID.
        guard !deviceServiceId.isEmpty, !environmentId.isEmpty else { throw Failure(.unavailable) }
        if let peer = snapshot?.peers.first(where: { $0.deviceServiceId == deviceServiceId }),
           let current = peer.environmentId {
            guard current == environmentId else { throw Failure(.unavailable) }
            issues.removeValue(forKey: current)?.cancel(.budgetExhausted)
        }
        try fence(deviceServiceId)
    }

    private func fence(_ deviceServiceId: String) throws {
        var saved = policy(deviceServiceId)
        saved.reconnectRequired = true
        // A full disk must not reopen automatic pairing in this process.
        policyCache[key(deviceServiceId)] = saved
        updatePeer(deviceServiceId) { guard !$0.reconnectRequired else { return false }; $0.reconnectRequired = true; return true }
        try save(saved, deviceServiceId)
    }

    private func authorize(_ peer: PeerRecord, _ reason: Reason, _ probeOutcome: Probe?) throws -> UInt64? {
        if reason == .userReconnect { return nil }
        let device = peer.deviceServiceId
        let saved = policy(device)
        guard !saved.reconnectRequired else { throw Failure(.budgetExhausted) }
        if reason == .firstPair {
            guard saved.pairedEnrollment != peer.enrollmentEpoch else { throw Failure(.budgetExhausted) }
            return nil
        }
        let verdict = probeOutcome ?? .ambiguous
        switch verdict {
        case .revoked, .ambiguous:
            try fence(device)
            throw Failure(.budgetExhausted, .probe)
        case .expired(let event) where reason == .expired || reason == .renewalRejected:
            return event
        case .credentialUnusable(let event) where reason == .credentialUnusable:
            return event
        case .needsUpdate: throw Failure(.needsUpdate, .probe)
        case .restricted: throw Failure(.restricted, .probe)
        case .denied: throw Failure(.denied, .probe)
        case .clockSkew: throw Failure(.unavailable, .probe)
        default: throw Failure(.unavailable, .probe)
        }
    }

    private func budget(_ peer: PeerRecord, event: UInt64?, consume: Bool) throws {
        let device = peer.deviceServiceId
        var saved = policy(device)
        let time = now()
        guard !saved.reconnectRequired else { throw Failure(.budgetExhausted) }
        guard time >= saved.cooldownUntil else { throw Failure(.rateLimited) }
        saved.attempts.removeAll { $0 <= time - 3_600_000 }
        guard saved.attempts.count < 3 else { throw Failure(.budgetExhausted) }
        if let event {
            if let previous = saved.lastEvent, event <= previous { throw Failure(.budgetExhausted) }
            saved.lastEvent = event
        } else {
            guard saved.pairedEnrollment != peer.enrollmentEpoch else { throw Failure(.budgetExhausted) }
        }
        if consume {
            // For recovery (event != nil), record pairedEnrollment so a failed
            // recovery cannot be retried by relabelling it first_pair.
            // For first_pair (event == nil), persist pairedEnrollment ONLY after
            // tunnel.exchangeDesktopPeer succeeds so transient 502/timeouts never
            // permanently self-lock auto-pair.
            if event != nil {
                saved.pairedEnrollment = peer.enrollmentEpoch
            }
            saved.attempts.append(time)
            try save(saved, device)
        }
    }

    // MARK: - Lazy issuance

    /// `nativeReconnectTap` is native-only confirmation evidence, never a field
    /// decoded from a JS message.
    public func issueCredential(
        generation: UInt64, deviceServiceId: String, environmentId: String, reason: Reason,
        probeOutcome: Probe? = nil, nativeReconnectTap: Bool = false
    ) async throws -> Issued {
        guard generation == self.generation else { throw Failure(.staleGeneration) }
        try check()
        guard reason != .userReconnect || nativeReconnectTap else { throw Failure(.budgetExhausted) }
        if reason != .userReconnect, policy(deviceServiceId).reconnectRequired { throw Failure(.budgetExhausted) }
        if reason == .userReconnect {
            denials.removeValue(forKey: deviceServiceId)
        } else if let failure = denials[deviceServiceId] {
            throw failure
        }
        let peer = try lookup(deviceServiceId, environmentId)
        if let flight = issues[environmentId] {
            guard flight.reason == reason, flight.seq == snapshot?.seq else { throw Failure(.unavailable) }
            return try await receive(flight)
        }

        let seq = snapshot?.seq
        let flight = Flight<Issued>(reason: reason, seq: seq) { [weak self] flight in
            guard let self else { throw Failure(.unavailable) }
            defer { if self.issues[environmentId] === flight { self.issues[environmentId] = nil } }
            try self.check(flight.seq)
            do {
                return try await self.issue(peer, environmentId, reason, probeOutcome, flight)
            } catch let failure as Failure {
                try self.check()
                if failure.source == .assertion,
                   let platformCode = failure.platformCode,
                   [.capabilityOff, .callerDenied, .companyHostRestricted].contains(platformCode) {
                    self.denials[deviceServiceId] = failure
                }
                if failure.code == .restricted || failure.code == .needsUpdate {
                    let next: Status = failure.code == .restricted ? .restricted : .needsUpdate
                    self.updatePeer(deviceServiceId) { guard $0.status != next else { return false }; $0.status = next; return true }
                }
                if failure.code == .unreachable {
                    Task { _ = try? await self.refreshHosts(reason: .transportFailed) }
                }
                throw failure
            }
        }
        issues[environmentId] = flight
        return try await receive(flight)
    }

    @discardableResult
    private func updatePeer(_ device: String, _ change: (inout PeerRecord) -> Bool) -> UInt64? {
        guard let previous = snapshot, previous.seq < 9_007_199_254_740_991,
              let index = previous.peers.firstIndex(where: { $0.deviceServiceId == device }) else { return nil }
        var peers = previous.peers
        guard change(&peers[index]) else { return nil }
        let updated = Snapshot(generation: generation, seq: previous.seq + 1, revision: previous.revision,
                               observedAtMs: previous.observedAtMs, peers: peers)
        for (environment, flight) in issues where environment != peers[index].environmentId && flight.seq == previous.seq {
            flight.seq = updated.seq
        }
        snapshot = updated
        emit(updated)
        return updated.seq
    }

    private func receive<T>(_ flight: Flight<T>) async throws -> T {
        let result = try await flight.value()
        try check(flight.seq)
        return result
    }

    private func lookup(_ device: String, _ environment: String) throws -> PeerRecord {
        let matches = snapshot?.peers.filter { $0.environmentId == environment || $0.deviceServiceId == device }
        guard matches?.count == 1, let row = matches?.first,
              row.environmentId == environment, row.deviceServiceId == device else { throw Failure(.unavailable) }
        switch row.status {
        case .ready: return row
        case .offline, .sleeping: throw Failure(.offline)
        case .restricted: throw Failure(.restricted)
        case .needsUpdate: throw Failure(.needsUpdate)
        case .connecting, .unavailable: throw Failure(.unavailable)
        }
    }

    private func issue(_ peer: PeerRecord, _ environment: String, _ reason: Reason, _ probeOutcome: Probe?,
                       _ flight: Flight<Issued>) async throws -> Issued {
        let device = peer.deviceServiceId
        guard (peer.routeExpiresAtMs ?? .max) > now() else {
            try await refreshHosts(reason: .staleRoute)
            throw Failure(.unavailable)
        }
        let event = try authorize(peer, reason, probeOutcome)
        try check(flight.seq)
        if reason != .userReconnect { try budget(peer, event: event, consume: false) }

        let assertion: WorkMobileSyncAssertionResponse
        do {
            assertion = try await platform.mintWorkMobileSyncAssertion(
                targetDeviceServiceId: device, dispatchGate: gate(flight)
            )
        } catch {
            try check(flight.seq)
            throw Self.map(error, .assertion)
        }
        try check(flight.seq)
        guard assertion.targetDeviceServiceId == device, assertion.targetEnrollmentEpoch == peer.enrollmentEpoch,
              assertion.environmentId == environment, !assertion.assertion.isEmpty, assertion.expiresAt > now() / 1000,
              let origin = try? WorkMobileSyncEndpointValidator.validatedOriginURL(from: assertion.endpoint)
        else { throw Failure(.unavailable) }

        var current = peer
        if assertion.targetRouteEpoch != peer.routeEpoch || origin.absoluteString != peer.httpBaseUrl {
            let updated = try await refreshHosts(reason: .staleRoute)
            try check(updated.seq)
            current = try lookup(device, environment)
            flight.seq = updated.seq
        }
        guard current.enrollmentEpoch == peer.enrollmentEpoch, current.routeEpoch == assertion.targetRouteEpoch,
              current.httpBaseUrl == origin.absoluteString, (current.routeExpiresAtMs ?? .max) > now(),
              assertion.expiresAt > now() / 1000 else { throw Failure(.unavailable) }

        if reason != .userReconnect { try budget(current, event: event, consume: true) }
        let exchange: WorkMobileSyncExchangeResponse
        do {
            exchange = try await tunnel.exchangeDesktopPeer(
                originURL: origin, assertion: assertion.assertion, dispatchGate: gate(flight)
            )
        } catch {
            try check(flight.seq)
            let failure = Self.map(error, .tunnel)
            // Only transient first-pair failures may retry unattended. A
            // rejected tunnel exchange requires a new native confirmation.
            if failure.code == .budgetExhausted { try fence(device) }
            if failure.code == .rateLimited {
                var saved = policy(device)
                saved.cooldownUntil = now() + 60_000
                try save(saved, device)
            }
            throw failure
        }
        try check(flight.seq)
        guard exchange.environmentId == environment, !exchange.bootstrapToken.isEmpty,
              Self.safe(exchange.expiresAtMs), exchange.expiresAtMs > now(),
              (current.routeExpiresAtMs ?? .max) > now() else { throw Failure(.unavailable) }
        var saved = policy(device)
        saved.pairedEnrollment = peer.enrollmentEpoch
        if reason == .userReconnect { saved.reconnectRequired = false }
        try save(saved, device)
        if reason == .userReconnect,
           let nextSeq = updatePeer(device, { guard $0.reconnectRequired else { return false }; $0.reconnectRequired = false; return true }) {
            flight.seq = nextSeq
        }
        return Issued(credential: Credential(
            bootstrapToken: exchange.bootstrapToken, expiresAtMs: exchange.expiresAtMs, environmentId: environment,
            httpBaseUrl: origin.absoluteString, deviceServiceId: device, enrollmentEpoch: peer.enrollmentEpoch,
            routeEpoch: assertion.targetRouteEpoch
        ))
    }

    /// One shared operation. Each caller must be independently resumable:
    /// awaiting a shared Task.value alone cannot wake a cancelled waiter.
    @MainActor
    private final class Flight<T: Sendable> {
        let reason: Reason?
        var seq: UInt64?
        var backingOff = false
        private var work: Task<Void, Never>?
        private var waiters: [UUID: CheckedContinuation<T, Error>] = [:]
        private var settled: Result<T, Error>?

        init(reason: Reason? = nil, seq: UInt64? = nil,
             work: @escaping @MainActor (Flight<T>) async throws -> T) {
            self.reason = reason
            self.seq = seq
            self.work = Task { [weak self] in
                guard let self else { return }
                do { self.finish(.success(try await work(self))) }
                catch { self.finish(.failure(error as? Failure ?? Failure(.unavailable))) }
            }
        }

        func value() async throws -> T {
            let id = UUID()
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    if let settled { continuation.resume(with: settled) }
                    else { waiters[id] = continuation }
                }
            } onCancel: {
                Task { @MainActor in
                    guard let waiter = self.waiters.removeValue(forKey: id) else { return }
                    waiter.resume(throwing: Failure(.unavailable))
                    if self.waiters.isEmpty { self.cancel(.unavailable) }
                }
            }
        }

        func cancel(_ code: Code) {
            work?.cancel()
            finish(.failure(Failure(code)))
        }

        private func finish(_ value: Result<T, Error>) {
            guard settled == nil else { return }
            settled = value
            work = nil
            for waiter in waiters.values { waiter.resume(with: value) }
            waiters.removeAll()
        }
    }
}
