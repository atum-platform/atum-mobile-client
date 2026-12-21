import AtumChat
import Foundation

/// P-4b Team Space › Marketplace words, locked by the copy owner (Gemini 4 Neon,
/// 2026-12-18) for en, vi, ja, zh-Hans and zh-Hant. Kept here, beside the
/// contract, so the package tests can check every locale; the app reads it with
/// `design.locale`. The page tab's own title stays `TeamSpaceCopy.page(.marketplace)`.
public enum CompanyMarketplaceCopy {
    public enum Key: String, CaseIterable, Sendable {
        case sectionTeamAgents, sectionCatalog
        case badgeOwned, badgeVisiting, badgeAvailable
        case agentReady, agentPreparing, agentPaused, agentEnding
        case kindAgent, kindSkill, kindPet
        case tryAsking, copyPrompt, copiedPrompt
        case loadError, loading
    }

    public static let locales = ["en", "vi", "ja", "zh-Hans", "zh-Hant"]

    /// The table's locale for the app's (`zh` is the export's Simplified Chinese).
    public static func tableLocale(_ locale: String) -> String {
        let value = locale.lowercased()
        if value.hasPrefix("zh-hant") || value.hasPrefix("zh-tw") || value.hasPrefix("zh-hk") { return "zh-Hant" }
        if value.hasPrefix("zh") { return "zh-Hans" }
        if value.hasPrefix("vi") { return "vi" }
        if value.hasPrefix("ja") { return "ja" }
        return "en"
    }

    public static func text(_ key: Key, locale: String) -> String {
        let row = tables[key]
        return row?[tableLocale(locale)] ?? row?["en"] ?? key.rawValue
    }

    public static func agentState(_ state: CompanyStoreAgent.State, locale: String) -> String {
        switch state {
        case .ready: text(.agentReady, locale: locale)
        case .preparing: text(.agentPreparing, locale: locale)
        case .paused: text(.agentPaused, locale: locale)
        case .ending: text(.agentEnding, locale: locale)
        }
    }

    public static func kind(_ kind: StoreCatalogItem.Kind, locale: String) -> String {
        switch kind {
        case .agent: text(.kindAgent, locale: locale)
        case .skill: text(.kindSkill, locale: locale)
        case .pet: text(.kindPet, locale: locale)
        }
    }

    public static func ownership(_ state: StoreOwnership.State, locale: String) -> String {
        switch state {
        case .owned: text(.badgeOwned, locale: locale)
        case .visiting: text(.badgeVisiting, locale: locale)
        case .available: text(.badgeAvailable, locale: locale)
        }
    }

    public static let tables: [Key: [String: String]] = AtumCopyTable.load(
        named: "CompanyMarketplaceCopy", bundle: AtumCopyTable.nativeAPIBundle
    ).byKey()
}
