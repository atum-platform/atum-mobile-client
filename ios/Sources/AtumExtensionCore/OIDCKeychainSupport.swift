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

    public func copy(_ query: [String: Any]) -> (OSStatus, CFTypeRef?) {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result)
    }
    public func add(_ attributes: [String: Any]) -> OSStatus { SecItemAdd(attributes as CFDictionary, nil) }
    public func update(_ query: [String: Any], attributes: [String: Any]) -> OSStatus {
        SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    }
    public func delete(_ query: [String: Any]) -> OSStatus { SecItemDelete(query as CFDictionary) }
}
