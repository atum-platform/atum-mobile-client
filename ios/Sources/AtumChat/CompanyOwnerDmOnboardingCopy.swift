import Foundation

/// Localized copy for `REQ-TEAMSPACE-SIMPLE-BASE-01` Slices S4 (owner-DM
/// onboarding preparing/retry destination) and S5 (named Company Bot DM row
/// status, retiring legacy "Private Chief of Staff" / "Setting up…" copy).
public enum CompanyOwnerDmOnboardingCopy {
    public enum Key: String, CaseIterable, Sendable {
        case preparingTitle
        case preparingBody
        case preparingSendGated
        case retryTitle
        case retryBody
        case retryAction
        case unfundedHint
        case botStatusPaused
        case botStatusNotAvailable
    }

    public static let locales: [String] = ["en", "vi", "ja", "zh", "zh-Hant"]

    private static let tables: [String: [Key: String]] = AtumCopyTable.load(
        named: "CompanyOwnerDmOnboardingCopy", bundle: AtumCopyTable.resourceBundle
    ).byLocale()

    public static func text(_ key: Key, locale: String, botName: String? = nil) -> String {
        let normalized = AtumCopyTable.normalizeLocale(locale)
        let template = tables[normalized]?[key] ?? tables["en"]?[key] ?? key.rawValue
        guard let botName else { return template }
        return template.replacingOccurrences(of: "{bot}", with: botName)
    }
}
