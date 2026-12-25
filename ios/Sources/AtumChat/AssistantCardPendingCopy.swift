import Foundation

/// The routine words the pinned design export does not carry yet, with the
/// exact values of desktop's `assistantCardCopies` tables
/// (`apps/desktop/src/matrix/assistant-card/copy.ts` at atum-app
/// `050ede8edf5`), in every locale the pin supports. The app asks the pin
/// first (`AssistantCardCopy`); these answer only until the next
/// `export:mobile` pin carries the keys, with no wording change. Nothing here
/// is hand-edited into `ios/Vendor/AtumDesign`.
public enum AssistantRoutinePendingCopy {
    public enum Key: String, CaseIterable, Sendable {
        case routineLoading
        case routineLoadFailed
        case routineLegacyMoving
        case routinePreparing
        case routineReadOnly

        /// The export key the pin will carry.
        public var exportKey: String {
            "src.matrix.assistant-card.copy.assistantCardCopies." + rawValue
        }
    }

    public static let locales = ["en", "ja", "vi", "zh", "zh-Hant"]

    private static let table = AtumCopyTable.load(
        named: "AssistantRoutinePendingCopy", bundle: AtumCopyTable.resourceBundle
    )

    private static let tables: [String: [Key: String]] = table.byLocale()

    /// The pending value in `locale` (English for a locale without a table),
    /// with `name` in place of `%1$@`.
    public static func text(_ key: Key, locale: String, name: String? = nil) -> String {
        let template = tables[locale]?[key] ?? tables["en"]?[key] ?? key.rawValue
        guard let name else { return template }
        return template.replacingOccurrences(of: "%1$@", with: name)
    }

    /// Desktop's `routineCount`: the value beside "Routines" on the card.
    /// Zero reads as words ("None yet", "Chưa có"), never "0".
    public static func count(_ count: Int, locale: String) -> String {
        let value = max(0, count)
        let key = value == 0 ? "routineCountZero" : (value == 1 ? "routineCountOne" : "routineCountOther")
        let row = table.entries[key]
        let template = row?[locale] ?? row?["en"] ?? key
        return template.replacingOccurrences(of: "{0}", with: String(value))
    }
}

/// A skill's name as people read it, desktop's `skillLabel`
/// (`apps/desktop/src/matrix/assistant-card/skills-popover.tsx`):
/// "google-calendar" → "Google calendar".
public enum AssistantSkillLabel {
    public static func label(_ name: String) -> String {
        let spaced = name.replacingOccurrences(of: "[-_]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        guard let first = spaced.first else { return name }
        return first.uppercased() + spaced.dropFirst()
    }
}
