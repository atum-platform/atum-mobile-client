import AtumChat
import Foundation

/// Words the phone owns for the placement sheet's "not set up" and "waiting for
/// the Mac" states, in all five languages the app speaks (en, vi, ja, zh, zh-Hant).
///
/// Most of the sheet's words are still phone-owned fallbacks pending the atum-app
/// export and only carry English and Vietnamese. These do not wait: a Mac that is
/// not set up for the assistant, and a Mac that is not answering, are states the
/// owner has to be able to act on in their own language. The desktop sheet has the
/// same sentences (`apps/desktop/src/matrix/agent-home-copy.ts`); promoting them to
/// the shared export is a follow-up that lets this table be dropped.
public enum AgentHomePlacementCopy {
    public enum Key: String, CaseIterable, Sendable {
        /// Under a Mac the platform does not list as ready: it has no active set-up
        /// for this assistant (or it lapsed), and only that Mac can fix it.
        case openAtumOnMac
        /// The assistant's Mac is not answering. `%1$@` is the Mac's name.
        case waitingForHome
        /// The short form of the same, beside the Mac's row. `%1$@` is the Mac's name.
        case waitingForMac
        /// A move to a Mac was refused because it has no active set-up for the
        /// assistant: the platform says `target_unavailable`, this client says it plainly.
        case macNotSetUp
    }

    public static let locales: [String] = ["en", "ja", "vi", "zh", "zh-Hant"]

    private static let tables: [String: [Key: String]] = AtumCopyTable.load(
        named: "AgentHomePlacementCopy", bundle: AtumCopyTable.nativeAPIBundle
    ).byLocale()

    /// The words for `key` in `locale` (English for a locale it does not know),
    /// with the Mac's `name` where the text has a place for it.
    public static func text(_ key: Key, locale: String, name: String = "") -> String {
        let table = tables[locale] ?? tables.first(where: { $0.key.lowercased() == locale.lowercased() })?.value
            ?? tables["en"]!
        let template = table[key] ?? tables["en"]![key]!
        return template.replacingOccurrences(of: "%1$@", with: name)
    }
}
