import Foundation

/// Bounded image-byte cache shared by Matrix thumbnails and look pack art.
@MainActor
public final class AccountImageByteCache {
    public struct Scope: Equatable, Sendable {
        fileprivate let account: UUID
        fileprivate let lifetime = UUID()
    }

    private(set) var scope: Scope?
    private let memory: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.countLimit = 128
        cache.totalCostLimit = 16 * 1_024 * 1_024
        return cache
    }()

    public init() {}

    public func beginAccountScope(_ account: UUID) -> Scope {
        if let scope, scope.account == account { return scope }
        let active = Scope(account: account)
        memory.removeAllObjects()
        scope = active
        return active
    }

    public func endAccountScope() {
        scope = nil
        memory.removeAllObjects()
    }

    public func data(key: String, scope loadScope: Scope, fetch: () async -> Data?) async -> Data? {
        guard scope == loadScope else { return nil }
        let cacheKey = key as NSString
        if let cached = memory.object(forKey: cacheKey) { return cached as Data }
        guard let data = await fetch(), scope == loadScope else { return nil }
        if !data.isEmpty {
            memory.setObject(data as NSData, forKey: cacheKey, cost: data.count)
        }
        return data
    }
}
