import Foundation

public enum WorkGraftRuntimeState: Equatable, Sendable {
    case absent
    case ready(generation: UInt64, ownerToken: String)
    case tearingDown(generation: UInt64)
    case locked(WorkGraftLockReason)
}

public enum WorkGraftLockReason: Sendable {
    case cleanupPending, relaunchRequired
}

public enum WorkGraftTeardownReason: Sendable {
    case signOut, accountSwitch, entitlementLost, ownerMismatch, retry
}

public enum WorkGraftRetryTrigger: Sendable {
    case launch, foreground, protectedDataDidBecomeAvailable, beforeMount
}

/// The host creates a UUID when binding an account and restores it from that
/// account's private session on launch. Never derive it from the Matrix ID or
/// use the last Work fence as the signed-in account's source of truth.
public struct WorkGraftAccess: Sendable {
    public let ownerToken: UUID?
    public let denial: WorkGraftTeardownReason?

    /// Call once per binding, not on every eligibility update.
    public static func newOwnerToken() -> UUID { UUID() }

    public init(ownerToken: UUID?, workRelayEntitled: Bool, betaEnabled: Bool,
                signOutInProgress: Bool, accountAccessFenced: Bool) {
        self.ownerToken = ownerToken
        if ownerToken == nil || signOutInProgress {
            denial = .signOut
        } else if !workRelayEntitled || !betaEnabled || accountAccessFenced {
            denial = .entitlementLost
        } else {
            denial = nil
        }
    }
}

@MainActor
public protocol WorkGraftRuntime: AnyObject, Sendable {
    func initialize()
    func initializeInstance()
    func detachViewController() throws
    func cleanupPreviousInstance() throws
}

@MainActor
public protocol WorkGraftBridge: AnyObject, Sendable {
    /// Cancel outstanding requests and reject their callbacks as stale.
    func invalidateGeneration(_ generation: UInt64)
    /// Enqueue account.teardown for the outgoing generation without blocking.
    func requestTeardown(generation: UInt64, completion: @escaping @Sendable () -> Void) throws
}

public enum WorkGraftStorageLocation: Hashable, Sendable {
    case keychainKey(String), keychainService(String), keychainTag(String)
    case file(String), directory(String), temporaryPrefix(String)
    case tunnelCookies(URL), urlCache(since: Date)
}

/// Platform adapters must scope paths to the named sandbox root, never follow
/// symlinks out of it, and restrict Keychain queries to the graft access group.
/// Removal is idempotent. Only confirmed absence counts as empty (in particular
/// errSecInteractionNotAllowed must throw). Never clear the shared WebKit store.
public protocol WorkGraftNativeStorage: Sendable {
    func remove(_ location: WorkGraftStorageLocation) async throws
    func isEmpty(_ location: WorkGraftStorageLocation) async throws -> Bool
}

/// The bundle supplies the exact paths, service and T3DpopKeys tags. File
/// paths are relative to the app container. The HTTP cutoff is a reference
/// to the persisted first mount, never the time of the current cleanup.
///
/// `temporaryUploadPatterns` holds every `<root>/t3-<name>*` prefix the bundle
/// writes directly under a sandbox root. The host always unions the prefixes
/// Phase 0 verified on device (`verifiedTemporaryPrefixes`), so a bundle
/// whose manifest predates them is still wiped completely. Tunnel cookie
/// origins in the manifest must be validated `.atumplatform.com` origins; the
/// per-Mac origins the host connected to are unioned at run time from the
/// fence (`WorkGraftLifecycle.recordTunnelOrigin`).
public struct WorkGraftStorageManifest: Decodable, Sendable {
    private enum Cutoff: String, Decodable { case firstWorkMount }

    private struct Inventory: Decodable, Sendable {
        let keychainKeys, keychainServices, keychainTags: [String]
        let sqliteDatabase: String
        let draftDirectories, attachmentDirectories, temporaryUploadPatterns: [String]
        let outboxDirectories, outboxFiles: [String]
        let previewDirectories, diagramDirectories, pdfDirectories, imageVideoDirectories: [String]
        let otherFiles, otherDirectories: [String]
        let tunnelCookieOrigins: [String]
        let urlCacheSince: Cutoff
    }

    private static let requiredKeys: Set<String> = [
        "t3code.connection-catalog.v1", "t3code.connections", "t3code.cloud.dpop-proof-key",
        "t3code.cloud.relay-access-tokens", "t3code.preferences", "t3code.preferences.fallback",
        "t3code.agent-awareness.device-id", "t3code.analytics.device-id",
        "t3code.agent-awareness.registration", "t3code.recent-thread-shortcuts"
    ]

    /// Phase 0 storage manifest (sha256 d4e3dc44…): `lib/attachmentUpload.ts`
    /// stages uploads in Caches, `T3NativeImageViewer.swift` writes
    /// `t3-save-*` and `T3NativeFilePresentation.swift` writes `t3-preview-*`
    /// into the temporary directory.
    public static let verifiedTemporaryPrefixes = [
        "tmp/t3-upload-", "Library/Caches/t3-upload-", "tmp/t3-save-", "tmp/t3-preview-"
    ]
    private static let roots = ["Documents/", "Library/Caches/", "Library/Application Support/", "tmp/"]

    private let locations: [WorkGraftStorageLocation]

    public init(from decoder: Decoder) throws {
        let item = try Inventory(from: decoder)
        let directories = [item.draftDirectories, item.attachmentDirectories, item.outboxDirectories,
                           item.previewDirectories, item.diagramDirectories, item.pdfDirectories,
                           item.imageVideoDirectories, item.otherDirectories]
        let files = item.outboxFiles + item.otherFiles
        let paths = directories.flatMap { $0 } + files + [item.sqliteDatabase]
        let keychain = [item.keychainKeys, item.keychainServices, item.keychainTags]
        guard (directories + keychain).allSatisfy({ !$0.isEmpty }),
              Self.requiredKeys.isSubset(of: item.keychainKeys),
              keychain.joined().allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              paths.allSatisfy(Self.validPath),
              item.sqliteDatabase.hasSuffix("/t3code-client.db"),
              item.draftDirectories.count >= 2,
              item.draftDirectories.contains(where: { $0.hasSuffix("/pull-request-drafts") }),
              item.attachmentDirectories.contains("Documents/t3-composer-attachments"),
              item.attachmentDirectories.contains(where: { $0.hasPrefix("Library/Caches/") }),
              item.temporaryUploadPatterns.contains("tmp/t3-upload-*"),
              item.temporaryUploadPatterns.allSatisfy(Self.validTemporaryPattern),
              item.outboxDirectories.contains(where: { $0.hasSuffix("/thread-outbox") }),
              item.outboxFiles.contains(where: { $0.hasSuffix("/thread-triage-outbox.json") }),
              item.previewDirectories.contains(where: { $0.hasSuffix("/t3-composer-previews") }),
              item.diagramDirectories.contains(where: { $0.hasSuffix("/t3-diagrams") }),
              item.otherFiles.contains(where: { $0.hasSuffix("/voice-audio-grant-id") }),
              item.otherFiles.contains(where: { $0.hasSuffix("/t3-diff-highlight-trace.jsonl") })
        else { throw Failure.invalidManifest }

        var targets = item.keychainKeys.map(WorkGraftStorageLocation.keychainKey)
        targets += item.keychainServices.map(WorkGraftStorageLocation.keychainService)
        targets += item.keychainTags.map(WorkGraftStorageLocation.keychainTag)
        targets += ["", "-wal", "-shm", "-journal"].map { .file(item.sqliteDatabase + $0) }
        targets += directories.joined().map(WorkGraftStorageLocation.directory)
        targets += files.map(WorkGraftStorageLocation.file)
        let prefixes = item.temporaryUploadPatterns.map { String($0.dropLast()) } + Self.verifiedTemporaryPrefixes
        targets += prefixes.map(WorkGraftStorageLocation.temporaryPrefix)
        for origin in item.tunnelCookieOrigins {
            guard let url = Self.tunnelOrigin(origin) else { throw Failure.invalidManifest }
            targets.append(.tunnelCookies(url))
        }
        var seen = Set<WorkGraftStorageLocation>()
        locations = targets.filter { seen.insert($0).inserted }
    }

    /// A bare `https://<label>.atumplatform.com` origin, exactly as the tunnel
    /// validator normalises it. Anything else (another host, a path, a port,
    /// userinfo, an unnormalised spelling) is refused.
    static func tunnelOrigin(_ raw: String) -> URL? {
        guard let url = try? WorkMobileSyncEndpointValidator.validatedOriginURL(from: raw),
              url.absoluteString == raw else { return nil }
        return url
    }

    /// `<root>t3-<name>*` directly under one sandbox root: one trailing star,
    /// no separator, traversal or NUL in the name. An unscoped prefix (`tmp/*`,
    /// `t3-upload-*`) or a nested one would let a manifest sweep Atum's own files.
    private static func validTemporaryPattern(_ pattern: String) -> Bool {
        guard pattern.hasSuffix("*"), pattern.filter({ $0 == "*" }).count == 1,
              let root = roots.first(where: pattern.hasPrefix) else { return false }
        let name = pattern.dropFirst(root.count).dropLast()
        return name.hasPrefix("t3-") && name.count > 3 && name.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".")
        }
    }

    private static func validPath(_ path: String) -> Bool {
        roots.contains(where: path.hasPrefix) && !path.contains("*") && !path.contains("\0")
            && path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
                !$0.isEmpty && $0 != "." && $0 != ".."
            }
    }

    fileprivate func wipe(using storage: any WorkGraftNativeStorage, since cutoff: Date?,
                          origins: [URL] = [],
                          beforeVerification: @MainActor @Sendable () throws -> Void) async throws {
        var targets = locations
        for origin in origins where !targets.contains(.tunnelCookies(origin)) {
            targets.append(.tunnelCookies(origin))
        }
        if let cutoff { targets.append(.urlCache(since: cutoff)) }
        // A locked Keychain must not leave the files and cookies untouched.
        // An error still blocks remount even if a subsequent read returns empty.
        var failed = false
        for target in targets {
            do { try await storage.remove(target) } catch { failed = true }
        }
        try await beforeVerification()
        for target in targets {
            do {
                if try await !storage.isEmpty(target) { failed = true }
            } catch { failed = true }
        }
        if failed { throw Failure.cleanupIncomplete }
    }

    fileprivate enum Failure: Error { case invalidManifest, cleanupIncomplete }
}

/// `tunnelOrigins` are the validated `.atumplatform.com` origins the host
/// connected to for this owner. They are added to the cookie wipe set at the
/// next cleanup, even after a crash. Older fence files decode without them.
public struct WorkGraftFence: Codable, Equatable, Sendable {
    public let ownerToken: UUID
    public let firstWorkMount: Date
    public let tunnelOrigins: [String]

    public init(ownerToken: UUID, firstWorkMount: Date, tunnelOrigins: [String] = []) {
        self.ownerToken = ownerToken
        self.firstWorkMount = firstWorkMount
        self.tunnelOrigins = tunnelOrigins
    }

    private enum CodingKeys: String, CodingKey { case ownerToken, firstWorkMount, tunnelOrigins }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ownerToken = try c.decode(UUID.self, forKey: .ownerToken)
        firstWorkMount = try c.decode(Date.self, forKey: .firstWorkMount)
        tunnelOrigins = try c.decodeIfPresent([String].self, forKey: .tunnelOrigins) ?? []
    }
}

public struct WorkGraftCleanupMarker: Codable, Equatable, Sendable {
    public enum Step: String, Codable, Sendable {
        case stopJS, disposeRuntime, wipe, verify, clear
    }
    public let pending: Bool
    public let step: Step
}

@MainActor
public protocol WorkGraftMarkerStore: Sendable {
    func hasMarker() throws -> Bool
    func saveMarker(_ marker: WorkGraftCleanupMarker) throws
    func clearMarker() throws
    func loadFence() throws -> WorkGraftFence?
    func saveFence(_ fence: WorkGraftFence?) throws
}

/// Use a private Application Support directory outside all graft wipe paths.
/// Marker presence alone means pending, even for corrupt or obsolete contents.
@MainActor
public final class WorkGraftFileMarkerStore: WorkGraftMarkerStore, WorkPeerPolicyStore {
    private let directory: URL
    private let legacyDefaults: UserDefaults
    private var directoryPrepared = false
    private var marker: URL { directory.appendingPathComponent("cleanup.json") }
    private var fence: URL { directory.appendingPathComponent("owner.json") }
    private var peerPolicy: URL { directory.appendingPathComponent("peer-policy.json") }

    public init(directory: URL, legacyDefaults: UserDefaults = .standard) {
        self.directory = directory
        self.legacyDefaults = legacyDefaults
    }

    private var legacyKeys: [String] {
        legacyDefaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("atum.work.peer.") }
    }

    public func hasMarker() throws -> Bool { try read(marker) != nil }
    public func saveMarker(_ value: WorkGraftCleanupMarker) throws { try write(value, to: marker) }
    public func clearMarker() throws {
        directoryPrepared = false
        try FileManager.default.removeItem(at: marker)
    }

    public func loadFence() throws -> WorkGraftFence? {
        try read(fence).map { try JSONDecoder().decode(WorkGraftFence.self, from: $0) }
    }

    public func saveFence(_ value: WorkGraftFence?) throws {
        if let value {
            try write(value, to: fence)
        } else {
            if try read(fence) != nil {
                try FileManager.default.removeItem(at: fence)
            }
            try clearPolicies()
        }
    }

    public func loadPolicies() throws -> [String: WorkPeerPolicyRecord] {
        let decoder = JSONDecoder()
        var policies = try read(peerPolicy).map {
            try decoder.decode([String: WorkPeerPolicyRecord].self, from: $0)
        } ?? [:]
        // The former defaults keys already include the owner and device digest.
        // Never forget a revocation on upgrade, or replay it after a confirmed reconnect.
        let keys = legacyKeys
        if !keys.isEmpty {
            for key in keys where policies[key] == nil {
                policies[key] = legacyDefaults.data(forKey: key).flatMap {
                    try? decoder.decode(WorkPeerPolicyRecord.self, from: $0)
                } ?? .init(reconnectRequired: true)
            }
            try savePolicies(policies)
            for key in keys { legacyDefaults.removeObject(forKey: key) }
        }
        return policies
    }

    public func savePolicies(_ policies: [String: WorkPeerPolicyRecord]) throws {
        try write(policies, to: peerPolicy)
        var file = peerPolicy
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try file.setResourceValues(values)
    }

    public func clearPolicies() throws {
        directoryPrepared = false
        for key in legacyKeys { legacyDefaults.removeObject(forKey: key) }
        if try read(peerPolicy) != nil {
            try FileManager.default.removeItem(at: peerPolicy)
        }
    }

    private func read(_ url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    private func prepareDirectory() throws {
        guard !directoryPrepared else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        var location = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try location.setResourceValues(values)
        directoryPrepared = true
    }

    private func write<T: Encodable>(_ value: T, to url: URL) throws {
        try prepareDirectory()
        do {
            try JSONEncoder().encode(value).write(to: url, options: .atomic)
        } catch {
            directoryPrepared = false
            throw error
        }
    }
}

/// One host-owned instance per process, with the same lifetime as the
/// Brownfield singleton. Construct a controller only for a ready generation.
@MainActor
public final class WorkGraftLifecycle {
    public private(set) var state: WorkGraftRuntimeState = .absent
    public private(set) var generation: UInt64 = 0
    public private(set) var hasInitializedOnce = false

    private let runtime: any WorkGraftRuntime
    private let bridge: any WorkGraftBridge
    private let store: any WorkGraftMarkerStore
    private let policyStore: (any WorkPeerPolicyStore)?
    private let storage: any WorkGraftNativeStorage
    private let manifestData: @MainActor () throws -> Data
    private let requiresRelaunchAfterDisposal: Bool
    private var cleanup: Task<Void, Never>?
    /// A recovery check can interrupt sign-out. Keep the fence and the
    /// owner's drafts until sign-out commits or access is withdrawn.
    private var retainingOwner: UUID?
    private var wipeRecorded = false
    private var mountedGeneration: UInt64?
    private var verifiedEmpty = false
    private var cachedManifest: WorkGraftStorageManifest?
    private var cachedFence: WorkGraftFence?
    private var persistedOrigins: Set<String> = []
    /// Every origin recorded in this process. Kept in memory as well, so a
    /// fence write that fails (disk full) still has the origin wiped here.
    private var recordedOrigins: [URL] = []

    public init(runtime: any WorkGraftRuntime, bridge: any WorkGraftBridge,
                store: any WorkGraftMarkerStore, storage: any WorkGraftNativeStorage,
                policyStore: (any WorkPeerPolicyStore)? = nil,
                requiresRelaunchAfterDisposal: Bool = false,
                manifestData: @escaping @MainActor () throws -> Data) {
        self.runtime = runtime
        self.bridge = bridge
        self.store = store
        self.storage = storage
        self.policyStore = policyStore ?? (store as? any WorkPeerPolicyStore)
        self.requiresRelaunchAfterDisposal = requiresRelaunchAfterDisposal
        self.manifestData = manifestData
    }

    public func accepts(generation candidate: UInt64) -> Bool {
        guard case .ready(let current, _) = state else { return false }
        return candidate == current
    }

    /// Invoke directly from the main-actor session observer, even while the
    /// Work tab is hidden. Invalidation precedes the first suspension.
    @discardableResult
    public func accessChanged(_ access: WorkGraftAccess) -> Task<Void, Never>? {
        if let denial = access.denial { return teardown(reason: denial) }
        if let retainingOwner, access.ownerToken == retainingOwner { return nil }
        if case .ready(_, let token) = state, token == access.ownerToken?.uuidString { return nil }
        if state == .absent, let token = access.ownerToken {
            do {
                guard let fence = try store.loadFence(), fence.ownerToken != token else { return nil }
            } catch {
                return teardown(reason: .retry)
            }
        }
        return teardown(reason: .accountSwitch)
    }

    /// No automatic mount on retry. Recheck eligibility at the host before
    /// presenting the view, and discard the result if the generation changed.
    @discardableResult
    public func mount(_ access: WorkGraftAccess) async -> Bool {
        if let denial = access.denial {
            await teardown(reason: denial).value
            return false
        }
        guard let owner = access.ownerToken, cleanup == nil, state != .locked(.relaunchRequired)
        else { return false }

        do {
            let pending = try store.hasMarker()
            let fence = try store.loadFence()
            if !pending, case .ready(_, let token) = state,
               token == owner.uuidString, fence?.ownerToken == owner { return true }

            // Missing ownership on a cold start may mean a reinstall with
            // surviving Keychain entries. Treat unowned storage as foreign.
            let foreign = fence.map { $0.ownerToken != owner } ?? !verifiedEmpty
            var prior = fence
            if pending || state != .absent || foreign {
                let operation = teardown(reason: foreign ? .ownerMismatch : .retry)
                let expected = generation
                await operation.value
                guard state == .absent, generation == expected else { return false }
                prior = nil
            }
            guard !Task.isCancelled else { return false }
            _ = try manifest()
            let activeFence: WorkGraftFence
            if let prior {
                activeFence = prior
            } else {
                activeFence = .init(ownerToken: owner, firstWorkMount: Date())
                try store.saveFence(activeFence)
            }
            cachedFence = activeFence
            persistedOrigins = Set(activeFence.tunnelOrigins)
            verifiedEmpty = false
            if hasInitializedOnce {
                runtime.initializeInstance()
            } else {
                runtime.initialize()
                hasInitializedOnce = true
            }
            mountedGeneration = generation
            state = .ready(generation: generation, ownerToken: owner.uuidString)
            return true
        } catch {
            await lockAfterPreflightFailure()
            return false
        }
    }

    public enum OriginRecordingError: Error, Sendable { case staleGeneration, invalidOrigin, notPersisted }

    /// Record a tunnel origin before any credential, snapshot or address for
    /// it reaches JS. Only a validated `.atumplatform.com` origin of the ready
    /// generation is accepted. A throw means the caller must not hand it out.
    @discardableResult
    public func recordTunnelOrigin(_ raw: String, generation candidate: UInt64) throws -> URL {
        guard accepts(generation: candidate), case .ready(_, let token) = state
        else { throw OriginRecordingError.staleGeneration }
        guard let origin = WorkGraftStorageManifest.tunnelOrigin(raw) else {
            throw OriginRecordingError.invalidOrigin
        }
        if persistedOrigins.contains(origin.absoluteString) { return origin }
        if !recordedOrigins.contains(origin) { recordedOrigins.append(origin) }
        do {
            let loaded = try cachedFence ?? store.loadFence()
            guard let fence = loaded, fence.ownerToken.uuidString == token else {
                throw OriginRecordingError.notPersisted
            }
            if fence.tunnelOrigins.contains(origin.absoluteString) {
                cachedFence = fence
                persistedOrigins.insert(origin.absoluteString)
                return origin
            }
            let updated = WorkGraftFence(ownerToken: fence.ownerToken, firstWorkMount: fence.firstWorkMount,
                                         tunnelOrigins: fence.tunnelOrigins + [origin.absoluteString])
            try store.saveFence(updated)
            cachedFence = updated
            persistedOrigins.insert(origin.absoluteString)
        } catch {
            throw OriginRecordingError.notPersisted
        }
        return origin
    }

    public func retryCleanup(on trigger: WorkGraftRetryTrigger) async {
        if let cleanup { return await cleanup.value }
        guard state != .locked(.relaunchRequired) else { return }
        do {
            let pending = try store.hasMarker()
            if !pending && state != .locked(.cleanupPending) { return }
        } catch {
            return await lockAfterPreflightFailure()
        }
        await teardown(reason: .retry).value
    }

    private func lockAfterPreflightFailure() async {
        if mountedGeneration != nil {
            await teardown(reason: .retry).value
        } else {
            // Do not erase a possibly valid session on an ambiguous read.
            // The next explicit retry must perform the entire cleanup.
            state = .locked(.cleanupPending)
            try? mark(.wipe)
        }
    }

    /// Synchronous front half. The retained task owns cleanup independently
    /// of the calling view or sign-out task's lifetime.
    @discardableResult
    public func teardown(reason: WorkGraftTeardownReason) -> Task<Void, Never> {
        retire(retaining: nil)
    }

    /// Stop a running session without committing a deletion. A foreign
    /// session, account change, or actual denial always takes the wipe path.
    func beginSignOutPreflight(owner: UUID) -> Task<Void, Never>? {
        guard case .ready(_, let token) = state else { return nil }
        return retire(retaining: token == owner.uuidString ? owner : nil)
    }

    private func retire(retaining owner: UUID?) -> Task<Void, Never> {
        let outgoing = generation
        generation += 1
        cachedFence = nil
        persistedOrigins.removeAll()
        let relaunch = state == .locked(.relaunchRequired)
        if !relaunch { state = .tearingDown(generation: generation) }
        bridge.invalidateGeneration(outgoing)
        if let cleanup, retainingOwner == nil { return cleanup }
        if relaunch, retainingOwner == nil { return Task {} }

        // A real sign-out may arrive while the runtime is still stopping.
        // Record the deletion now and let that same operation finish it.
        retainingOwner = owner
        wipeRecorded = owner == nil && ((try? mark(.stopJS)) != nil || (try? mark(.stopJS)) != nil)
        if let cleanup { return cleanup }
        if relaunch { return Task {} }
        let operation = Task {
            defer { cleanup = nil; cachedManifest = nil }
            do {
                try await finishCleanup()
            } catch {
                state = .locked(retainingOwner == nil ? .cleanupPending : .relaunchRequired)
            }
        }
        cleanup = operation
        return operation
    }

    private func finishCleanup() async throws {
        if let mountedGeneration {
            await stopJS(generation: mountedGeneration)
            // Marker presence already means pending; a failed step update
            // must not keep the outgoing account's runtime alive.
            if wipeRecorded { try? mark(.disposeRuntime) }
            try runtime.detachViewController()
            try runtime.cleanupPreviousInstance()
            self.mountedGeneration = nil
            if requiresRelaunchAfterDisposal {
                state = .locked(.relaunchRequired)
                return
            }
        }
        if retainingOwner != nil {
            retainingOwner = nil
            state = .absent
            return
        }
        guard wipeRecorded else {
            state = .locked(.cleanupPending)
            return
        }
        try mark(.wipe)
        let fence = try store.loadFence()
        var origins = recordedOrigins
        for raw in fence?.tunnelOrigins ?? [] {
            if let origin = WorkGraftStorageManifest.tunnelOrigin(raw), !origins.contains(origin) {
                origins.append(origin)
            }
        }
        try await manifest().wipe(using: storage, since: fence?.firstWorkMount, origins: origins) {
            try self.mark(.verify)
        }
        try mark(.clear)
        try store.saveFence(nil)
        try policyStore?.clearPolicies()
        persistedOrigins.removeAll()
        try store.clearMarker()
        recordedOrigins.removeAll { origins.contains($0) }
        verifiedEmpty = true
        state = .absent
    }

    private func manifest() throws -> WorkGraftStorageManifest {
        if let cachedManifest { return cachedManifest }
        let decoded = try JSONDecoder().decode(WorkGraftStorageManifest.self, from: manifestData())
        cachedManifest = decoded
        return decoded
    }

    private func mark(_ step: WorkGraftCleanupMarker.Step) throws {
        try store.saveMarker(.init(pending: true, step: step))
    }

    private func stopJS(generation: UInt64) async {
        // A task group would wait forever for an uncooperative JS child.
        // Instead, either the acknowledgement or the deadline closes the
        // stream. Late/duplicate callbacks cannot resume a later generation.
        let (stream, signal) = AsyncStream<Void>.makeStream()
        let deadline = ContinuousClock.now + .milliseconds(500)
        let timeout = Task {
            try? await Task.sleep(until: deadline, clock: .continuous)
            signal.finish()
        }
        defer { timeout.cancel() }
        do {
            try bridge.requestTeardown(generation: generation) { signal.finish() }
            for await _ in stream {}
        } catch {
            // Best effort only. Native disposal and wipe are mandatory.
        }
    }
}
