import AtumChat
import Foundation

/// Slice T (`T-M2`) Team Space › Workspace settings words, locked by the copy
/// owner (Gemini 4 Neon) for en, vi, ja, zh-Hans and zh-Hant. Kept here,
/// beside the contract, so the package tests can check every locale; the app
/// reads it with `design.locale`.
public enum CompanyWorkspaceThemeCopy {
    public enum Key: String, CaseIterable, Sendable {
        case title, body
        case stateDerived, stateNeutral, stateOff
        case swatchesLabel, swatchAccessibility
        case applyAction, resetAction, noLogoHint
        case savedNotice, resetSavedNotice, noColorNotice
        case forbiddenNotice, conflictNotice, failedNotice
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

    /// The current state's badge.
    public static func state(_ state: CompanyWorkspaceTheme.State, locale: String) -> String {
        switch state {
        case .derived: text(.stateDerived, locale: locale)
        case .neutral: text(.stateNeutral, locale: locale)
        case .off: text(.stateOff, locale: locale)
        }
    }

    /// The server can keep a nonempty selection neutral (for example at avatar revision zero).
    public static func savedNotice(for state: CompanyWorkspaceTheme.State) -> Key {
        switch state {
        case .derived: .savedNotice
        case .neutral: .noColorNotice
        case .off: .resetSavedNotice
        }
    }

    /// One swatch's VoiceOver label; `index` is 1-based.
    public static func swatchAccessibility(index: Int, total: Int, locale: String) -> String {
        text(.swatchAccessibility, locale: locale)
            .replacingOccurrences(of: "{index}", with: String(index))
            .replacingOccurrences(of: "{total}", with: String(total))
    }

    public static let tables: [Key: [String: String]] = AtumCopyTable.load(
        named: "CompanyWorkspaceThemeCopy", bundle: AtumCopyTable.nativeAPIBundle
    ).byKey()
}
