import Foundation
import Security

public struct OIDCRestoredAccount: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public let issuer, subject: String
    public let principal: NativeID
    package init(issuer: String, subject: String, principal: NativeID) {
        self.issuer = issuer; self.subject = subject; self.principal = principal
    }
    public var description: String { "OIDCRestoredAccount(<identity redacted>)" }
    public var debugDescription: String { description }
    public func reconcile(_ me: OIDCMe) throws {
        guard me.issuer == issuer, me.subject == subject, me.principal == principal else { throw OIDCFailure.subjectMismatch }
    }
    public func reconcile(matrix: MatrixCustodyTicket) throws {
        guard matrix.envelope.issuer == issuer,
              matrix.envelope.subject == subject else { throw OIDCFailure.subjectMismatch }
    }
}

// Shared by the native credential stores and the app's recovery receipt store.
// Production uses Apple's APIs. Tests inject operations to exercise queries and failures.
@MainActor public protocol OIDCKeychainOperations {
    func copy(_ query: [String: Any]) -> (OSStatus, CFTypeRef?)
    func add(_ attributes: [String: Any]) -> OSStatus
    func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus
    func delete(_ query: [String: Any]) -> OSStatus
}

@MainActor public final class SystemOIDCKeychain: OIDCKeychainOperations {
    public init() {}

    public func copy(_ query: [String: Any]) -> (OSStatus, CFTypeRef?) { AtumKeychainStore.copyMatching(query) }
    public func add(_ attributes: [String: Any]) -> OSStatus { AtumKeychainStore.add(attributes) }
    public func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus {
        AtumKeychainStore.update(query, attributes: attributes)
    }
    public func delete(_ query: [String: Any]) -> OSStatus { AtumKeychainStore.delete(query) }
}

/// Shared non-isolated Keychain query & CRUD helpers for `kSecClassGenericPassword`
/// and `kSecClassKey` items. Callers supply their exact existing service, account,
/// access-group, synchronizable, and accessibility attributes so upgrades never
/// orphan persisted items.
public enum AtumKeychainStore {
    public static func copyMatching(_ query: [String: Any]) -> (OSStatus, CFTypeRef?) {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result)
    }

    @discardableResult
    public static func add(_ attributes: [String: Any]) -> OSStatus {
        SecItemAdd(attributes as CFDictionary, nil)
    }

    @discardableResult
    public static func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus {
        SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    }

    @discardableResult
    public static func delete(_ query: [String: Any]) -> OSStatus {
        SecItemDelete(query as CFDictionary)
    }

    public static func genericPasswordQuery(
        service: String, account: String? = nil, synchronizable: Bool = false
    ) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: synchronizable,
        ]
        if let account { query[kSecAttrAccount as String] = account }
        return query
    }

    @discardableResult
    public static func upsertGenericPassword(
        query: [String: Any], data: Data, accessible: CFString
    ) -> OSStatus {
        let updateStatus = update(query, attributes: [kSecValueData as String: data])
        if updateStatus == errSecSuccess || updateStatus != errSecItemNotFound { return updateStatus }
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = accessible
        return add(attributes)
    }

    public static func loadGenericPasswordData(query: [String: Any]) -> Data? {
        var read = query
        read[kSecMatchLimit as String] = kSecMatchLimitOne
        read[kSecReturnData as String] = true
        let (status, value) = copyMatching(read)
        guard status == errSecSuccess, let data = value as? Data else { return nil }
        return data
    }

    public static func listGenericPasswordAccounts(query: [String: Any], maximum: Int) -> [String] {
        var list = query
        list[kSecMatchLimit as String] = kSecMatchLimitAll
        list[kSecReturnAttributes as String] = true
        let (status, value) = copyMatching(list)
        guard status == errSecSuccess, let items = value as? [[String: Any]] else { return [] }
        return Array(items.compactMap { $0[kSecAttrAccount as String] as? String }.prefix(maximum))
    }

    public static func ecKeyQuery(tag: Data) -> [String: Any] {
        [kSecClass as String: kSecClassKey,
         kSecAttrApplicationTag as String: tag,
         kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom]
    }

    public static func copyECKey(tag: Data, authenticationContext: AnyObject) -> (OSStatus, SecKey?) {
        var query = ecKeyQuery(tag: tag)
        query[kSecReturnRef as String] = true
        query[kSecUseAuthenticationContext as String] = authenticationContext
        let (status, value) = copyMatching(query)
        guard status == errSecSuccess, let value else { return (status, nil) }
        return (status, (value as! SecKey))
    }

    public static func ecKeyStatus(tag: Data, authenticationUI: CFString? = nil,
                                   authenticationContext: AnyObject? = nil) -> OSStatus {
        var lookup = ecKeyQuery(tag: tag)
        lookup[kSecReturnAttributes as String] = true
        if let authenticationUI { lookup[kSecUseAuthenticationUI as String] = authenticationUI }
        if let authenticationContext { lookup[kSecUseAuthenticationContext as String] = authenticationContext }
        return SecItemCopyMatching(lookup as CFDictionary, nil)
    }

    public static func listECKeyTags(prefix: Data, authenticationContext: AnyObject) -> [Data]? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecUseAuthenticationContext as String: authenticationContext,
        ]
        let (status, result) = copyMatching(query)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else { return nil }
        return items.compactMap { $0[kSecAttrApplicationTag as String] as? Data }.filter { $0.starts(with: prefix) }
    }
}
