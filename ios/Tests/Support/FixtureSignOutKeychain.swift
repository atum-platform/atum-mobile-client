import Foundation
import Security
@testable import AtumExtensionCore

final class FixtureSignOutKeychain: OIDCKeychainOperations, MatrixKeychainReading, @unchecked Sendable {
    private let lock = NSLock()
    nonisolated(unsafe) private var records = [[String: Any]]()
    nonisolated(unsafe) private var copies = 0
    private let failedAddService: String?
    private let mismatchedReadbackService: String?

    var failArchiveService: String?

    init(failedAddService: String? = nil, mismatchedReadbackService: String? = nil) {
        self.failedAddService = failedAddService
        self.mismatchedReadbackService = mismatchedReadbackService
    }

    func values(service: String) -> [[String: Any]] {
        lock.withLock { records.filter { $0[kSecAttrService as String] as? String == service } }
    }

    var isEmpty: Bool { lock.withLock { records.isEmpty } }
    var copyCount: Int { lock.withLock { copies } }

    nonisolated func copy(_ query: [String: Any]) -> (OSStatus, CFTypeRef?) {
        lock.withLock {
            copies += 1
            let found = records.filter { matches($0, query) }
            guard let first = found.first else { return (errSecItemNotFound, nil) }
            if query[kSecMatchLimit as String] as? String == kSecMatchLimitAll as String {
                return (errSecSuccess, found as CFArray)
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
        if let failedAddService, attributes[kSecAttrService as String] as? String == failedAddService {
            return errSecInteractionNotAllowed
        }
        return lock.withLock {
            guard !records.contains(where: { matches($0, attributes) }) else { return errSecDuplicateItem }
            records.append(attributes)
            return errSecSuccess
        }
    }

    func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus {
        if let service = failArchiveService, query[kSecAttrService as String] as? String == service {
            return errSecInteractionNotAllowed
        }
        return lock.withLock {
            guard let index = records.firstIndex(where: { matches($0, query) }) else { return errSecItemNotFound }
            records[index].merge(attributes) { _, new in new }
            return errSecSuccess
        }
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        lock.withLock {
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
