import Foundation
import Security

// REQ-T3-MOBILE-LITERAL-GRAFT-01 P1-D2: the platform adapter behind
// `WorkGraftNativeStorage` (plan §3.4). Paths stay inside the app container
// and never follow a symlink out of it; Keychain queries only name T3's own
// keys, services and tags; cookies are removed for the exact tunnel host only,
// never for a parent domain and never by clearing a whole store.

public enum WorkGraftKeychainItem: Hashable, Sendable {
    /// A generic password by account name, in any service (T3's `t3code.*` keys).
    case account(String)
    /// Every generic password of one service (the graft's SecureStore services).
    case service(String)
    /// A key by application tag (reserved for `T3DpopKeys`).
    case keyTag(String)
}

public protocol WorkGraftKeychain: Sendable {
    func delete(_ item: WorkGraftKeychainItem) throws
    /// Only `errSecItemNotFound` is absence; a locked Keychain throws.
    func exists(_ item: WorkGraftKeychainItem) throws -> Bool
}

/// Cookie stores the graft's networking may write to for a tunnel origin.
@MainActor
public protocol WorkGraftCookieStore: AnyObject, Sendable {
    func removeCookies(forHost host: String) async throws
    func hasCookies(forHost host: String) async throws -> Bool
}

public enum WorkGraftStorageError: Error, Equatable, Sendable {
    case outsideContainer, keychain(OSStatus), unscopedKey, file(Int32)
}

public struct WorkGraftSecurityKeychain: WorkGraftKeychain {
    public init() {}

    private func query(_ item: WorkGraftKeychainItem) throws -> [String: Any] {
        switch item {
        case .account(let account):
            guard account.hasPrefix("t3code.") else { throw WorkGraftStorageError.unscopedKey }
            return [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: account]
        case .service(let service):
            return [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        case .keyTag(let tag):
            return [kSecClass as String: kSecClassKey, kSecAttrApplicationTag as String: Data(tag.utf8)]
        }
    }

    public func delete(_ item: WorkGraftKeychainItem) throws {
        let status = SecItemDelete(try query(item) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw WorkGraftStorageError.keychain(status)
        }
    }

    public func exists(_ item: WorkGraftKeychainItem) throws -> Bool {
        var match = try query(item)
        match[kSecMatchLimit as String] = kSecMatchLimitOne
        match[kSecReturnAttributes as String] = true
        let status = SecItemCopyMatching(match as CFDictionary, nil)
        switch status {
        case errSecSuccess: return true
        case errSecItemNotFound: return false
        default: throw WorkGraftStorageError.keychain(status)
        }
    }
}

/// `HTTPCookieStorage.shared`, which React Native's networking may write to.
@MainActor
public final class WorkGraftSharedHTTPCookies: WorkGraftCookieStore {
    private let storage: HTTPCookieStorage

    public init(storage: HTTPCookieStorage = .shared) { self.storage = storage }

    public func removeCookies(forHost host: String) async throws {
        for cookie in matching(host) { storage.deleteCookie(cookie) }
    }

    public func hasCookies(forHost host: String) async throws -> Bool { !matching(host).isEmpty }

    private func matching(_ host: String) -> [HTTPCookie] {
        (storage.cookies ?? []).filter { WorkGraftSystemStorage.cookie(domain: $0.domain, matchesHost: host) }
    }
}

@MainActor
public final class WorkGraftSystemStorage: WorkGraftNativeStorage {
    private let root: URL
    private let keychain: any WorkGraftKeychain
    private let cookieStores: [any WorkGraftCookieStore]
    private let urlCache: URLCache

    /// `root` is the app container (`NSHomeDirectory()`); manifest paths are relative to it.
    public init(root: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
                keychain: any WorkGraftKeychain = WorkGraftSecurityKeychain(),
                cookieStores: [any WorkGraftCookieStore] = [], urlCache: URLCache = .shared) {
        self.root = root
        self.keychain = keychain
        self.cookieStores = cookieStores.isEmpty ? [WorkGraftSharedHTTPCookies()] : cookieStores
        self.urlCache = urlCache
    }

    /// Host-only matching: a cookie for the tunnel host itself, never one a
    /// parent domain (`.atumplatform.com`) shares with Atum's own services.
    public nonisolated static func cookie(domain: String, matchesHost host: String) -> Bool {
        var value = domain.lowercased()
        if value.hasPrefix(".") { value.removeFirst() }
        return value == host.lowercased()
    }

    public func remove(_ location: WorkGraftStorageLocation) async throws {
        switch location {
        case .keychainKey(let key): try keychain.delete(.account(key))
        case .keychainService(let service): try keychain.delete(.service(service))
        case .keychainTag(let tag): try keychain.delete(.keyTag(tag))
        case .file(let path), .directory(let path):
            let url = try resolve(path)
            if try exists(url) { try FileManager.default.removeItem(at: url) }
        case .temporaryPrefix(let prefix):
            for url in try entries(prefix) { try FileManager.default.removeItem(at: url) }
        case .tunnelCookies(let origin):
            guard let host = origin.host else { throw WorkGraftStorageError.outsideContainer }
            for store in cookieStores { try await store.removeCookies(forHost: host) }
        case .urlCache(let since):
            urlCache.removeCachedResponses(since: since)
        }
    }

    public func isEmpty(_ location: WorkGraftStorageLocation) async throws -> Bool {
        switch location {
        case .keychainKey(let key): return try !keychain.exists(.account(key))
        case .keychainService(let service): return try !keychain.exists(.service(service))
        case .keychainTag(let tag): return try !keychain.exists(.keyTag(tag))
        case .file(let path), .directory(let path): return try !exists(resolve(path))
        case .temporaryPrefix(let prefix): return try entries(prefix).isEmpty
        case .tunnelCookies(let origin):
            guard let host = origin.host else { throw WorkGraftStorageError.outsideContainer }
            for store in cookieStores where try await store.hasCookies(forHost: host) { return false }
            return true
        case .urlCache:
            // URLCache cannot enumerate by date; the removal above is the guarantee.
            return true
        }
    }

    /// No parent may redirect a wipe, even to another Atum directory in
    /// this container. The final component is unlinked without following it.
    private func resolve(_ relative: String) throws -> URL {
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard !relative.isEmpty, !relative.hasPrefix("/"), !relative.contains("\0"),
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw WorkGraftStorageError.outsideContainer
        }
        var parent = root
        for part in parts.dropLast() {
            parent.appendPathComponent(String(part), isDirectory: false)
            try rejectSymlink(parent)
        }
        return root.appendingPathComponent(relative, isDirectory: false)
    }

    private func rejectSymlink(_ url: URL) throws {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            if errno == ENOENT || errno == ENOTDIR { return }
            throw WorkGraftStorageError.file(errno)
        }
        if info.st_mode & S_IFMT == S_IFLNK { throw WorkGraftStorageError.outsideContainer }
    }

    private func exists(_ url: URL) throws -> Bool {
        var info = stat()
        if lstat(url.path, &info) == 0 { return true }
        if errno == ENOENT || errno == ENOTDIR { return false }
        throw WorkGraftStorageError.file(errno)
    }

    private func entries(_ prefix: String) throws -> [URL] {
        guard let slash = prefix.lastIndex(of: "/") else { throw WorkGraftStorageError.outsideContainer }
        let name = String(prefix[prefix.index(after: slash)...])
        guard name.hasPrefix("t3-"), name.count > 3, !name.contains("*") else {
            throw WorkGraftStorageError.outsideContainer
        }
        let directory = try resolve(String(prefix[..<slash]))
        guard try exists(directory) else { return [] }
        // Listing follows the directory itself.
        try rejectSymlink(directory)
        return try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix(name) }
            .map { directory.appendingPathComponent($0) }
    }
}
