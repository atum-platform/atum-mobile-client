// Generated once from atum-app apps/desktop/shared/matrix-team-space-copy.ts (company conversations,
// atum-app PR #691, 64bf24d769), verbatim. These keys are not in the vendored export yet; when the
// phone copy is promoted on the export builder, the exported keys replace this table with no wording
// change. Values live in `ConversationPendingCopy.json`; never hand-edit.

import AtumChat

enum ConversationPendingCopy {
    static let tables: [String: [String: String]] = AtumCopyTable.load(
        named: "ConversationPendingCopy", bundle: AtumCopyTable.resourceBundle
    ).byLocale()

    static func peopleSelected(_ value: Int, locale: String) -> String {
        switch locale {
        case "vi": return "Đã chọn: \(value)"
        case "ja": return "選択中: \(value)"
        case "zh": return "已选择：\(value)"
        case "zh-Hant": return "已選擇：\(value)"
        default: return "Selected: \(value)"
        }
    }

    static func conversationGroup(_ value: Int, locale: String) -> String {
        switch locale {
        case "vi": return "Nhóm \(value) người"
        case "ja": return "\(value)人のグループ"
        case "zh": return "\(value) 人群聊"
        case "zh-Hant": return "\(value) 人群組"
        default: return "Group of \(value)"
        }
    }

    static func openConversation(_ value: String, locale: String) -> String {
        switch locale {
        case "vi": return "Mở cuộc trò chuyện với \(value)"
        case "ja": return "\(value)との会話を開く"
        case "zh": return "打开与 \(value) 的对话"
        case "zh-Hant": return "開啟與 \(value) 的對話"
        default: return "Open conversation with \(value)"
        }
    }
}
