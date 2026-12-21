import Foundation
import Observation

/// Manifest reads for the current account share a flight and cache by app version.
@available(macOS 14.0, *)
@MainActor @Observable
public final class AppWorkspaceReads {
    public typealias Fetch = @MainActor (String) async throws -> AppWorkspaceSnapshot

    private struct Key: Hashable {
        let appID: AppCatalogID
        let versionID: AppCatalogID
        let slug: String

        init(_ app: AppDescriptor) {
            appID = app.appID
            versionID = app.appVersionID
            slug = app.app
        }

        var diskKey: String { appID.rawValue + "-" + versionID.rawValue + "-" + slug }

        var lookSlot: NativeDisplaySnapshots.Slot<LookPack> {
            .init(path: "app-look/" + diskKey, maximumBytes: 64 * 1024, maximumAge: lookAge,
                  accepts: { $0.publisher == .app(appID.rawValue) })
        }
    }

    private struct CachedWorkspace {
        let value: AppWorkspaceSnapshot
        let readAt: Date
    }

    private struct Flight {
        let id: UUID
        let task: Task<Bool, Never>
    }

    // The platform allows 120 manifest reads per account per hour. A background
    // pass can cover a full catalog of 100 and still leave room for direct reads.
    private static let prefetchWindow: TimeInterval = 60 * 60
    private static let prefetchLimit = 100
    nonisolated private static let lookAge: TimeInterval = 7 * 24 * 60 * 60
    private let now: @MainActor () -> Date
    private var cache = [Key: CachedWorkspace]()
    private var lastKnownLooks = [Key: NativeDisplayValue<LookPack>]()
    private var withdrawnLooks = Set<Key>()
    @ObservationIgnored private var seededLookKeys = Set<Key>()
    @ObservationIgnored private var displayCache: (NativeDisplaySnapshots, NativeDisplaySnapshots.Generation)?
    @ObservationIgnored private var catalogKeys = Set<Key>()
    @ObservationIgnored private var flights = [Key: Flight]()
    @ObservationIgnored private var retryAt: Date?
    @ObservationIgnored private var prefetchAttempts = [Date]()
    @ObservationIgnored private(set) var prefetchTask: Task<Void, Never>?

    public convenience init() { self.init(now: { Date() }) }

    init(now: @escaping @MainActor () -> Date) { self.now = now }

    public func workspace(for app: AppDescriptor) -> AppWorkspaceSnapshot? {
        cache[Key(app)]?.value
    }

    public func look(for app: AppDescriptor) -> LookPack? {
        // Resolve against the published descriptor every time. A matching
        // workspace can supply pages after an explicit catalog withdrawal.
        if app.hasLookProjection { return app.look }
        let key = Key(app)
        guard !withdrawnLooks.contains(key) else { return nil }
        if let workspace = workspace(for: app), workspace.hasLookProjection { return workspace.look }
        guard let (snapshots, generation) = displayCache, snapshots.isCurrent(generation),
              let entry = lastKnownLooks[key], (0..<Self.lookAge).contains(now().timeIntervalSince(entry.observedAt))
        else { return nil }
        return entry.value
    }

    /// Bind ahead of the first live catalog. The saved packs only become
    /// eligible after a matching live descriptor is published.
    public func bindDisplayCache(_ snapshots: NativeDisplaySnapshots, generation: NativeDisplaySnapshots.Generation) {
        guard displayCache?.1 != generation else { return }
        reset()
        displayCache = (snapshots, generation)
    }

    /// Call only when a catalog is published or cleared. A failed catalog
    /// read leaves its last good catalog and matching manifest flights in place.
    public func updateCatalog(_ catalog: AppCatalogResponse?, withdrawDisplay: Bool = false) {
        prefetchTask?.cancel()
        prefetchTask = nil
        catalogKeys = Set((catalog?.apps ?? []).filter(\.hasSurface).map(Key.init))
        cache = cache.filter { catalogKeys.contains($0.key) }
        updateLookCache(catalog, withdrawDisplay: withdrawDisplay)
        for key in Array(flights.keys) where !catalogKeys.contains(key) {
            flights.removeValue(forKey: key)?.task.cancel()
        }
    }

    /// A replacement domain client must start its own requests.
    public func cancelReads() {
        prefetchTask?.cancel()
        prefetchTask = nil
        for flight in flights.values { flight.task.cancel() }
        flights.removeAll()
    }

    public func reset() {
        cancelReads()
        catalogKeys.removeAll()
        cache.removeAll()
        displayCache = nil
        lastKnownLooks.removeAll()
        withdrawnLooks.removeAll()
        seededLookKeys.removeAll()
        retryAt = nil
        prefetchAttempts.removeAll()
    }

    public func refresh(_ app: AppDescriptor, fetch: @escaping Fetch) async -> Bool {
        await read(app, prefetch: false, fetch: fetch)
    }

    /// Only the picker or a room with an unresolved pack needs legacy manifests.
    /// Share the hourly budget with prefetch, leaving capacity for panel opens.
    public func loadLegacyLooks(_ catalog: AppCatalogResponse, fetch: @escaping Fetch) async -> Bool {
        var succeeded = true
        for app in catalog.apps where app.hasSurface && !app.hasLookProjection {
            guard !Task.isCancelled, !isBackingOff(at: now()) else { return false }
            if await !read(app, prefetch: true, fetch: fetch) { succeeded = false }
        }
        return succeeded
    }

    public func prefetch(_ catalog: AppCatalogResponse, fetch: @escaping Fetch) {
        prefetchTask?.cancel()
        prefetchTask = Task(priority: .background) { [weak self] in
            // Legacy entries need look data. Linked bots also use manifest routes.
            for app in catalog.apps where app.hasSurface && (
                !app.hasLookProjection || (app.bot != nil && app.link.state == .linked)
            ) {
                guard let self, !Task.isCancelled, !self.isBackingOff(at: self.now()) else { return }
                _ = await self.read(app, prefetch: true, fetch: fetch)
            }
        }
    }

    private func isBackingOff(at date: Date) -> Bool {
        retryAt.map { date < $0 } ?? false
    }

    private func read(_ app: AppDescriptor, prefetch: Bool, fetch: @escaping Fetch) async -> Bool {
        let key = Key(app)
        guard !Task.isCancelled, catalogKeys.contains(key) else { return false }
        let date = now()
        let freshness = prefetch ? Self.prefetchWindow : 60
        if let cached = cache[key], date.timeIntervalSince(cached.readAt) < freshness { return true }
        if let flight = flights[key] {
            let success = await flight.task.value
            return success && !Task.isCancelled && cache[key] != nil
        }
        guard !isBackingOff(at: date) else { return false }
        if prefetch {
            prefetchAttempts.removeAll { date.timeIntervalSince($0) >= Self.prefetchWindow }
            guard prefetchAttempts.count < Self.prefetchLimit else { return false }
            prefetchAttempts.append(date)
        }

        let id = UUID()
        let purchaseRouteID = app.bot?.purchaseRouteID
        let task = Task { [weak self] in
            let result: Result<AppWorkspaceSnapshot, Error>
            do {
                try Task.checkCancellation()
                result = .success(try await fetch(key.slug))
            } catch {
                result = .failure(error)
            }
            return self?.finish(result, for: key, id: id, purchaseRouteID: purchaseRouteID) ?? false
        }
        flights[key] = Flight(id: id, task: task)
        let success = await task.value
        return success && !Task.isCancelled && cache[key] != nil
    }

    private func finish(_ result: Result<AppWorkspaceSnapshot, Error>, for key: Key, id: UUID,
                        purchaseRouteID: String?) -> Bool {
        guard flights[key]?.id == id else { return false }
        flights[key] = nil
        switch result {
        case .success(let workspace):
            guard workspace.slug == key.slug, workspace.appVersionID == key.versionID else { return false }
            cache[key] = CachedWorkspace(value: workspace, readAt: now())
            // REL-B4 (fix round r19): links to this app's checkout pages are
            // held in every room, not only in its own chat.
            workspace.recordCommerceOrigin(purchaseRouteID: purchaseRouteID)
            withdrawnLooks.remove(key)
            if workspace.hasLookProjection { saveLook(workspace.look, key: key) }
            return true
        case .failure(let error):
            if NativeDisplaySnapshots.wasWithdrawn(error) {
                withdrawnLooks.insert(key)
                saveLook(nil, key: key)
            }
            if case let .http(http)? = error as? NativeDomainClientFailure,
               http.response.error == .rateLimited, let seconds = http.retryAfterSeconds {
                let end = now().addingTimeInterval(TimeInterval(max(1, seconds)))
                retryAt = max(retryAt ?? end, end)
            }
            return false
        }
    }

    private func updateLookCache(_ catalog: AppCatalogResponse?, withdrawDisplay: Bool) {
        let legacy = Set((catalog?.apps ?? []).filter { $0.hasSurface && !$0.hasLookProjection }.map(Key.init))
        lastKnownLooks = lastKnownLooks.filter { legacy.contains($0.key) }
        withdrawnLooks.formIntersection(legacy)
        seededLookKeys.formIntersection(legacy)
        guard catalog != nil || withdrawDisplay, let (snapshots, generation) = displayCache,
              snapshots.isCurrent(generation) else { return }
        snapshots.retainFiles(in: "app-look", names: Set(legacy.map(\.diskKey)), generation: generation)
        for key in legacy {
            if seededLookKeys.insert(key).inserted {
                lastKnownLooks[key] = snapshots.read(key.lookSlot, in: generation)
            }
        }
    }

    private func saveLook(_ pack: LookPack?, key: Key) {
        guard seededLookKeys.contains(key), let (snapshots, generation) = displayCache,
              snapshots.isCurrent(generation) else { return }
        if let pack, key.lookSlot.accepts(pack) {
            let entry = NativeDisplayValue(value: pack, observedAt: now())
            snapshots.write(entry, to: key.lookSlot, in: generation)
            lastKnownLooks[key] = entry
        } else {
            snapshots.remove(key.lookSlot.path, in: generation)
            lastKnownLooks[key] = nil
        }
    }
}
