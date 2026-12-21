import AtumChat
import Foundation

/// Team Space › Workspace settings words for the company logo and the channel
/// creation policy, and Team Space › People words for the owner's admin toggle
/// and ownership transfer, locked by the copy owner (Gemini 4 Neon) for en, vi,
/// ja, zh-Hans and zh-Hant. Kept beside the contract so the package tests check
/// every locale; the app reads it with `design.locale`.
public enum CompanyWorkspaceAdminCopy {
    public enum Key: String, CaseIterable, Sendable {
        case logoTitle, logoBody, chooseLogo, replaceLogo, saveLogo, logoSaved
        case logoPrepareFailed, logoUploadFailed
        case policyTitle, policyEveryone, policyAdmins, policyHint, policySaved
        case policyConflict, policyForbidden, policyFailed
        case memberAccessTitle, makeAdminAction, removeAdminAction, transferOwnershipAction, memberAccessHint
        case transferConfirmTitle, transferConfirmBody, transferConfirmAction, cancelAction
        case rolePromotedNotice, roleDemotedNotice, ownershipTransferredNotice
        case memberRoleConflict, memberRoleForbidden, memberRoleFailed, transferFailed
    }

    public static let locales = ["en", "vi", "ja", "zh-Hans", "zh-Hant"]

    /// The table's locale for the app's (`zh` is the export's Simplified Chinese).
    public static func tableLocale(_ locale: String) -> String {
        CompanyMarketplaceCopy.tableLocale(locale)
    }

    public static func text(_ key: Key, locale: String) -> String {
        let row = tables[key]
        return row?[tableLocale(locale)] ?? row?["en"] ?? key.rawValue
    }

    /// The segment label for one policy value.
    public static func policy(_ policy: CompanyChannelCreationPolicy, locale: String) -> String {
        switch policy {
        case .members: text(.policyEveryone, locale: locale)
        case .adminsOnly: text(.policyAdmins, locale: locale)
        }
    }

    public static let tables: [Key: [String: String]] = AtumCopyTable.load(
        named: "CompanyWorkspaceAdminCopy", bundle: AtumCopyTable.nativeAPIBundle
    ).byKey()
}
