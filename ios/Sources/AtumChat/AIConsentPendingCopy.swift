import Foundation

/// REL-B4/B2 finalize (owner, 1 Dec 2026: "go with your recommendations on
/// all"): the consent and usage-data words, tightened so they say who
/// processes what and that declining keeps chats with people working. The
/// pinned export's `mobilePhoneCopy.aiConsentTitle`/`aiConsentHelp` predate
/// the group and team-room gate and name no processor, so these phone words
/// answer until the next export pins these keys. Allow and Not now stay the
/// export's (`mobilePhoneCopy.allow`, `notNow`). Nothing here is hand-edited
/// into `ios/Vendor/AtumDesign`.
///
/// Processors, as the app actually routes them: assistant turns go through
/// Atum's AI gateway to OpenRouter, which passes them to the provider of the
/// model the assistant uses; usage events go to PostHog.
public enum AIConsentPendingCopy {
    public enum Key: String, CaseIterable, Sendable {
        /// The question: the sheet after sign-in and the in-chat card.
        case title
        /// The sheet's body: what is sent, to whom, and where it applies.
        case body
        /// The sheet's second line: declining keeps people chats; where to change it.
        case declineNote
        /// The in-chat card's line, in any chat an assistant reads.
        case chatBody
        /// Settings › Privacy: the switch's statement-style label.
        case settingsTitle
        /// Settings › Privacy: the switch's help.
        case settingsHelp
        /// The usage-data switch's help on the welcome screen and in Settings.
        case usageDataHelp

        public static let namespace = "shared.matrix-phone-ai-consent-copy.copy."
        public var exportKey: String { Self.namespace + rawValue }
    }

    public static let locales = ["en", "ja", "vi", "zh", "zh-Hant"]

    static let tables: [String: [Key: String]] = AtumCopyTable.load(
        named: "AIConsentPendingCopy", bundle: AtumCopyTable.resourceBundle
    ).byLocale()

    /// The pending value in `locale` (English for a locale without a table).
    public static func text(_ key: Key, locale: String) -> String {
        tables[locale]?[key] ?? tables["en"]?[key] ?? key.rawValue
    }
}
