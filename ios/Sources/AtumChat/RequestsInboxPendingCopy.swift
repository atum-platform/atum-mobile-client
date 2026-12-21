import Foundation

/// Words for Home's Requests inbox and the safe invite preview (Messaging
/// slice 2).
///
/// PENDING-COPY: none of these keys is in the pinned design export yet. Each
/// key is the proposed export key; the app reads the export first, so the
/// next re-pin replaces a value with no wording change. Strings the export
/// already carries (Accept, Decline, Retry, Done, "Assistant", Block's body)
/// are read from the export directly and are not repeated here.
/// en: written for this slice; vi, ja, zh and zh-Hant: phone-proposed,
/// pending desktop's translation. `%1$@` is the one argument.
public enum RequestsInboxPendingCopy {
    public enum Key: String, CaseIterable, Sendable {
        /// The banner above Chats; the count is drawn beside it.
        case requests = "requests"
        case requestsExpand = "requestsExpand"
        case requestsCollapse = "requestsCollapse"
        /// "{inviter} wants to chat with you" (a direct invitation).
        case invitedDirect = "invitedDirect"
        /// "{inviter} invited you to join" (a group; its title is shown above).
        case invitedGroup = "invitedGroup"
        /// No readable inviter.
        case invitedUnknown = "invitedUnknown"
        /// The warm note under a friend's assistant.
        case assistantAttribution = "assistantAttribution"
        case declineAndBlock = "declineAndBlock"
        case loadFailed = "loadFailed"
        case noLongerInvited = "noLongerInvited"
        case actionFailed = "actionFailed"

        public var exportKey: String { "src.matrix.mobile-copy.mobileChatCopy.home.requests." + rawValue }
    }

    public static let locales = ["en", "vi", "ja", "zh", "zh-Hant"]

    /// The value in `locale` (English for a locale without a table), with
    /// `argument` in place of `%1$@`.
    public static func text(_ key: Key, locale: String, argument: String? = nil) -> String {
        let template = tables[normalized(locale)]?[key] ?? tables["en"]?[key] ?? key.rawValue
        guard let argument else { return template }
        return template.replacingOccurrences(of: "%1$@", with: argument)
    }

    /// en, vi, ja, zh or zh-Hant from any spelling of the app language.
    public static func normalized(_ locale: String) -> String {
        let code = locale.lowercased().replacingOccurrences(of: "_", with: "-")
        if code.hasPrefix("zh-hant") || code.hasPrefix("zh-tw") || code.hasPrefix("zh-hk") { return "zh-Hant" }
        return String(code.prefix(2))
    }

    static let tables: [String: [Key: String]] = AtumCopyTable.load(
        named: "RequestsInboxPendingCopy", bundle: AtumCopyTable.resourceBundle
    ).byLocale()
}
