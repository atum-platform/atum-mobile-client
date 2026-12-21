import Foundation

/// Desktop shell words for deleting (retiring) an assistant and for a name
/// the platform refuses, with the exact values of desktop's `t.matrixShell`
/// tables (`apps/desktop/src/i18n/{en,vi,ja,zh,zh-hant}.ts`) in every locale
/// the pin supports. The pinned export does not carry `desktop.matrixShell.*`
/// yet; the app asks the pin first (`AssistantRetireCopy`), and these answer
/// only until the next `export:mobile` pin carries the keys, with no wording
/// change (PENDING-COPY, docs/ports/w3-assistants.md).
public enum AssistantShellPendingCopy {
    public enum Key: String, CaseIterable, Sendable {
        /// "Delete {name} permanently?"
        case agentRetireTitle
        /// What deleting does, with the name twice.
        case agentRetireBody
        case agentRetireConfirm
        case agentRetireFailed
        case agentCancel
        /// The platform refused a new assistant's name for a reason the
        /// card's own problem lines do not cover.
        case agentNameRefused

        public var exportKey: String { "desktop.matrixShell." + rawValue }
    }

    public static let locales = ["en", "ja", "vi", "zh", "zh-Hant"]

    private static let tables: [String: [Key: String]] = AtumCopyTable.load(
        named: "AssistantShellPendingCopy", bundle: AtumCopyTable.resourceBundle
    ).byLocale()

    /// The pending value in `locale` (English for a locale without a table),
    /// with `name` in place of every `%1$@`.
    public static func text(_ key: Key, locale: String, name: String? = nil) -> String {
        let template = tables[locale]?[key] ?? tables["en"]?[key] ?? key.rawValue
        guard let name else { return template }
        return template.replacingOccurrences(of: "%1$@", with: name)
    }
}

/// Whether the phone offers "Delete {name}…" for an assistant: desktop draws
/// it only for a non-primary assistant (`assistant-card.tsx:445-461`), and
/// only where the host can reach the platform's retire route. The primary is
/// never retired; the platform refuses it too.
public enum AssistantRetirePolicy {
    public static func offersDelete(isPrimary: Bool, canRetire: Bool) -> Bool {
        !isPrimary && canRetire
    }
}
