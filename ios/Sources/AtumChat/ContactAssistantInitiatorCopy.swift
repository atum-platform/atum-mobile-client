import Foundation

/// `REQ-A-TALKS-TO-B-BOT-INITIATOR-01`: Locked five-locale copy table for
/// starting a direct chat with a contact’s assistant from Personal Contacts.
///
/// Sits in `AtumChat` with zero SwiftUI, UIKit, or wire imports. Every string
/// is strictly Unicode NFC-normalized across `en`, `vi`, `ja`, `zh`, and
/// `zh-Hant`, uses positional printf tokens (`%1$@`), and carries zero
/// technical jargon or banned App Review vocabulary.
///
/// Once `ios/Vendor/AtumDesign` exports these keys under
/// `src.matrix.contact-assistant-initiator-copy.copies.*`, the pinned export
/// wins via `text(_:locale:arguments:exported:)`.
public enum ContactAssistantInitiatorCopy {
    public typealias Argument = ContactsDiscoveryReachPendingCopy.Argument
    public typealias ArgumentKind = ContactsDiscoveryReachPendingCopy.ArgumentKind

    public enum Key: String, CaseIterable, Sendable {
        case messageAssistantAction
        case messageContactAssistantAccessibility
        case messageContactAssistantSubtitle
        case openingAssistantChat
        case preparingAssistantChat
        case errorNotAllowed
        case errorNoAssistantAvailable
        case errorRateLimited
        case errorUnavailable
        case errorSignInRequired

        public static let namespace = "src.matrix.contact-assistant-initiator-copy.copies."
        public var exportKey: String { Self.namespace + rawValue }

        /// Positional arguments taken by the key in 1-based order.
        public var argumentKinds: [ArgumentKind] {
            switch self {
            case .messageContactAssistantAccessibility, .messageContactAssistantSubtitle:
                return [.text]
            case .messageAssistantAction,
                 .openingAssistantChat,
                 .preparingAssistantChat,
                 .errorNotAllowed,
                 .errorNoAssistantAvailable,
                 .errorRateLimited,
                 .errorUnavailable,
                 .errorSignInRequired:
                return []
            }
        }
    }

    public static let locales = ContactsDiscoveryReachPendingCopy.locales

    static let tables: [String: [Key: String]] = AtumCopyTable.load(
        named: "ContactAssistantInitiatorCopy", bundle: AtumCopyTable.resourceBundle
    ).byLocale()

    public static func template(_ key: Key, locale: String) -> String {
        let code = normalized(locale)
        return tables[code]?[key] ?? tables["en"]?[key] ?? key.rawValue
    }

    public static func text(_ key: Key, locale: String, arguments: [Argument] = []) -> String {
        format(template(key, locale: locale), arguments: arguments)
    }

    /// Pinned-export-wins lookup: when `exported` returns a non-empty value for
    /// `key.exportKey`, it is returned; otherwise the locked table is used.
    public static func text(_ key: Key, locale: String, arguments: [Argument] = [],
                            exported: (_ exportKey: String, _ arguments: [Argument]) -> String?) -> String {
        if let value = exported(key.exportKey, arguments), !value.isEmpty { return value }
        return text(key, locale: locale, arguments: arguments)
    }

    public static func normalized(_ locale: String) -> String {
        ContactsDiscoveryReachPendingCopy.normalized(locale)
    }

    public static func format(_ template: String, arguments: [Argument]) -> String {
        ContactsDiscoveryReachPendingCopy.format(template, arguments: arguments)
    }
}
