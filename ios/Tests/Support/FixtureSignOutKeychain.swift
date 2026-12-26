import Foundation
import Security
@testable import AtumExtensionCore

final class FixtureSignOutKeychain: OIDCKeychainOperations, MatrixKeychainReading, @unchecked Sendable {
    private let lock = NSLock()
    nonisolated(unsafe) private var records = [[String: Any]]()
    nonisolated(unsafe) private var copies = 0
    nonisolated(unsafe) private var callLog = [String]()
    nonisolated(unsafe) private var queryLog = [[String: Any]]()
    private let mismatchedReadbackService: String?

    var failedAddService: String?
    var failArchiveService: String?
    nonisolated(unsafe) var matchAttributes = true
    nonisolated(unsafe) var stripValueDataOnLimitAll = false
    nonisolated(unsafe) var copyOverride: (([String: Any]) -> (OSStatus, CFTypeRef?)?)?
    var addOverride: (([String: Any]) -> OSStatus?)?
    var updateOverride: (([String: Any], [String: Any]) -> OSStatus?)?
    var deleteOverride: (([String: Any]) -> OSStatus?)?
    var onUpdate: (() -> Void)?

    init(failedAddService: String? = nil, mismatchedReadbackService: String? = nil) {
        self.failedAddService = failedAddService
        self.mismatchedReadbackService = mismatchedReadbackService
    }

    nonisolated var items: [[String: Any]] {
        get { lock.withLock { records } }
        set { lock.withLock { records = newValue } }
    }
    nonisolated var item: [String: Any]? {
        get { lock.withLock { records.first } }
        set { lock.withLock { records = newValue.map { [$0] } ?? [] } }
    }
    nonisolated var calls: [String] {
        get { lock.withLock { callLog } }
        set { lock.withLock { callLog = newValue } }
    }
    nonisolated var queries: [[String: Any]] {
        get { lock.withLock { queryLog } }
        set { lock.withLock { queryLog = newValue } }
    }
    nonisolated func values(service: String) -> [[String: Any]] {
        lock.withLock { records.filter { $0[kSecAttrService as String] as? String == service } }
    }
    nonisolated var isEmpty: Bool { lock.withLock { records.isEmpty } }
    nonisolated var copyCount: Int { lock.withLock { copies } }

    nonisolated func copy(_ query: [String: Any]) -> (OSStatus, CFTypeRef?) {
        lock.withLock { copies += 1; callLog.append("read"); queryLog.append(query) }
        if let result = copyOverride?(query) { return result }
        return lock.withLock {
            let found = matchAttributes ? records.filter { matches($0, query) } : records
            guard let first = found.first else { return (errSecItemNotFound, nil) }
            if query[kSecMatchLimit as String] as? String == kSecMatchLimitAll as String {
                let items = stripValueDataOnLimitAll ? found.map { var c = $0; c.removeValue(forKey: kSecValueData as String); return c } : found
                return (errSecSuccess, items as CFArray)
            }
            if query[kSecReturnData as String] as? Bool == true,
               query[kSecReturnAttributes as String] as? Bool != true,
               let data = first[kSecValueData as String] as? Data {
                if let mismatchedReadbackService, query[kSecAttrService as String] as? String == mismatchedReadbackService {
                    return (errSecSuccess, Data([0]) as CFData)
                }
                return (errSecSuccess, data as CFData)
            }
            return (errSecSuccess, first as CFDictionary)
        }
    }

    func add(_ attributes: [String: Any]) -> OSStatus {
        lock.withLock { callLog.append("add"); queryLog.append(attributes) }
        if let status = addOverride?(attributes) { return status }
        if let failedAddService, attributes[kSecAttrService as String] as? String == failedAddService {
            return errSecInteractionNotAllowed
        }
        return lock.withLock {
            guard matchAttributes ? !records.contains(where: { matches($0, attributes) }) : records.isEmpty else { return errSecDuplicateItem }
            records.append(attributes)
            return errSecSuccess
        }
    }

    func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus {
        lock.withLock { callLog.append("update"); queryLog.append(query) }
        if let status = updateOverride?(query, attributes) { return status }
        if let service = failArchiveService, query[kSecAttrService as String] as? String == service {
            return errSecInteractionNotAllowed
        }
        let status: OSStatus = lock.withLock {
            let index = matchAttributes ? records.firstIndex(where: { matches($0, query) }) : (records.isEmpty ? nil : 0)
            guard let index else { return errSecItemNotFound }
            records[index].merge(attributes) { _, new in new }
            return errSecSuccess
        }
        if status == errSecSuccess { onUpdate?() }
        return status
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        lock.withLock { callLog.append("delete"); queryLog.append(query) }
        if let status = deleteOverride?(query) { return status }
        return lock.withLock {
            if !matchAttributes { records.removeAll(); return errSecSuccess }
            guard let index = records.firstIndex(where: { matches($0, query) }) else { return errSecItemNotFound }
            records.remove(at: index)
            return errSecSuccess
        }
    }

    private nonisolated func matches(_ item: [String: Any], _ query: [String: Any]) -> Bool {
        [kSecAttrService, kSecAttrAccount, kSecAttrAccessGroup].allSatisfy { key in
            guard let expected = query[key as String] as? String else { return true }
            return item[key as String] as? String == expected
        }
    }
}
