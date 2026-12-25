// Generated once from atum-app apps/desktop/shared/matrix-team-space-copy.ts (company conversations,
// atum-app PR #691, 64bf24d769), verbatim. These keys are not in the vendored export yet; when the
// phone copy is promoted on the export builder, the exported keys replace this table with no wording
// change. Values live in `ConversationPendingCopy.json`; never hand-edit.

import AtumChat

enum ConversationPendingCopy {
    static let tables: [String: [String: String]] = AtumCopyTable.load(
        named: "ConversationPendingCopy", bundle: AtumCopyTable.resourceBundle
    ).byLocale()

    private static let extras = AtumCopyTable.load(
        named: "ConversationPendingCopyExtras", bundle: AtumCopyTable.resourceBundle
    )

    private static func format(_ key: String, value: String, locale: String) -> String {
        let row = extras.entries[key]
        let template = row?[locale] ?? row?["en"] ?? key
        return AtumCopyTable.formatPositional(template, arguments: [.text(value)])
    }

    static func peopleSelected(_ value: Int, locale: String) -> String {
        format("peopleSelected", value: String(value), locale: locale)
    }

    static func conversationGroup(_ value: Int, locale: String) -> String {
        format("conversationGroup", value: String(value), locale: locale)
    }

    static func openConversation(_ value: String, locale: String) -> String {
        format("openConversation", value: value, locale: locale)
    }
}
