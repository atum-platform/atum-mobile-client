import Foundation

/// Team Space › Board 1.1 words, locked by the copy owner (Gemini 4 Neon) for
/// en, vi, ja, zh-Hans and zh-Hant. Kept here, beside the contract, so the
/// package tests can check every locale; the app reads it with `design.locale`.
/// The page's own Board · List, Mine and unavailable words stay `TeamSpaceCopy`.
public enum CompanyBoardCopy {
    public enum Key: String, CaseIterable, Sendable {
        case columnSuggested, columnToDo, columnInProgress, columnBlocked, columnDone
        case priorityUrgent, priorityHigh, priorityNormal, priorityLow
        case newCard, cardTitlePlaceholder, descriptionPlaceholder
        case createAction, saveAction, acceptToDo, archiveAction
        case statusLabel, priorityLabel, checklistLabel, dueLabel, ownersLabel, attachmentsLabel
        case emptyBoard, emptyMine, emptyColumn
        case conflictRefreshed, actionFailed, loadingBoard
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

    public static func column(_ column: CompanyBoardColumn, locale: String) -> String {
        switch column {
        case .suggested: text(.columnSuggested, locale: locale)
        case .toDo: text(.columnToDo, locale: locale)
        case .inProgress: text(.columnInProgress, locale: locale)
        case .blocked: text(.columnBlocked, locale: locale)
        case .done: text(.columnDone, locale: locale)
        }
    }

    public static func priority(_ priority: CompanyBoardPriority, locale: String) -> String {
        switch priority {
        case .urgent: text(.priorityUrgent, locale: locale)
        case .high: text(.priorityHigh, locale: locale)
        case .normal: text(.priorityNormal, locale: locale)
        case .low: text(.priorityLow, locale: locale)
        }
    }

    public static let tables: [Key: [String: String]] = [
        .columnSuggested: [
            "en": "Suggested", "vi": "Đề xuất", "ja": "提案", "zh-Hans": "建议", "zh-Hant": "建議",
        ],
        .columnToDo: [
            "en": "To do", "vi": "Cần làm", "ja": "未着手", "zh-Hans": "待办", "zh-Hant": "待辦",
        ],
        .columnInProgress: [
            "en": "In progress", "vi": "Đang làm", "ja": "進行中", "zh-Hans": "进行中", "zh-Hant": "進行中",
        ],
        .columnBlocked: [
            "en": "Blocked", "vi": "Bị chặn", "ja": "ブロック中", "zh-Hans": "已阻塞", "zh-Hant": "已阻塞",
        ],
        .columnDone: [
            "en": "Done", "vi": "Hoàn thành", "ja": "完了", "zh-Hans": "已完成", "zh-Hant": "已完成",
        ],
        .priorityUrgent: [
            "en": "Urgent", "vi": "Khẩn cấp", "ja": "緊急", "zh-Hans": "紧急", "zh-Hant": "緊急",
        ],
        .priorityHigh: [
            "en": "High", "vi": "Cao", "ja": "高", "zh-Hans": "高", "zh-Hant": "高",
        ],
        .priorityNormal: [
            "en": "Normal", "vi": "Bình thường", "ja": "通常", "zh-Hans": "普通", "zh-Hant": "普通",
        ],
        .priorityLow: [
            "en": "Low", "vi": "Thấp", "ja": "低", "zh-Hans": "低", "zh-Hant": "低",
        ],
        .newCard: [
            "en": "New card", "vi": "Thẻ mới", "ja": "新しいカード", "zh-Hans": "新建卡片", "zh-Hant": "新增卡片",
        ],
        .cardTitlePlaceholder: [
            "en": "What needs to get done?", "vi": "Cần làm việc gì?", "ja": "やることを入力",
            "zh-Hans": "需要完成什么？", "zh-Hant": "需要完成什麼？",
        ],
        .descriptionPlaceholder: [
            "en": "Add notes", "vi": "Thêm ghi chú", "ja": "メモを追加", "zh-Hans": "添加说明", "zh-Hant": "新增說明",
        ],
        .createAction: [
            "en": "Create", "vi": "Tạo", "ja": "作成", "zh-Hans": "创建", "zh-Hant": "建立",
        ],
        .saveAction: [
            "en": "Save", "vi": "Lưu", "ja": "保存", "zh-Hans": "保存", "zh-Hant": "儲存",
        ],
        .acceptToDo: [
            "en": "Accept to To do", "vi": "Nhận vào Cần làm", "ja": "未着手に追加",
            "zh-Hans": "移至待办", "zh-Hant": "移至待辦",
        ],
        .archiveAction: [
            "en": "Archive card", "vi": "Lưu trữ thẻ", "ja": "カードをアーカイブ",
            "zh-Hans": "归档卡片", "zh-Hant": "封存卡片",
        ],
        .statusLabel: [
            "en": "Status", "vi": "Trạng thái", "ja": "ステータス", "zh-Hans": "状态", "zh-Hant": "狀態",
        ],
        .priorityLabel: [
            "en": "Priority", "vi": "Mức độ ưu tiên", "ja": "優先度", "zh-Hans": "优先级", "zh-Hant": "優先級",
        ],
        .checklistLabel: [
            "en": "Checklist", "vi": "Danh sách kiểm tra", "ja": "チェックリスト", "zh-Hans": "清单", "zh-Hant": "清單",
        ],
        .dueLabel: [
            "en": "Due", "vi": "Hạn chót", "ja": "期限", "zh-Hans": "截止时间", "zh-Hant": "截止時間",
        ],
        .ownersLabel: [
            "en": "Owners", "vi": "Người phụ trách", "ja": "担当者", "zh-Hans": "负责人", "zh-Hant": "負責人",
        ],
        .attachmentsLabel: [
            "en": "Attachments", "vi": "Tệp đính kèm", "ja": "添付ファイル", "zh-Hans": "附件", "zh-Hant": "附件",
        ],
        .emptyBoard: [
            "en": "No cards yet", "vi": "Chưa có thẻ nào", "ja": "まだカードがありません",
            "zh-Hans": "暂无卡片", "zh-Hant": "尚無卡片",
        ],
        .emptyMine: [
            "en": "No cards assigned to you", "vi": "Chưa có thẻ nào giao cho bạn", "ja": "担当のカードはありません",
            "zh-Hans": "没有分配给你的卡片", "zh-Hant": "沒有指派給你的卡片",
        ],
        .emptyColumn: [
            "en": "Nothing here", "vi": "Trống", "ja": "項目なし", "zh-Hans": "暂无", "zh-Hant": "暫無",
        ],
        .conflictRefreshed: [
            "en": "Updated by someone else. Showing the latest version.",
            "vi": "Thẻ vừa được người khác cập nhật. Đang hiển thị bản mới nhất.",
            "ja": "他のメンバーによって更新されました。最新版を表示しています。",
            "zh-Hans": "他人已更新此卡片，现已显示最新版本。",
            "zh-Hant": "其他人已更新此卡片，現已顯示最新版本。",
        ],
        .actionFailed: [
            "en": "Couldn\u{2019}t save changes.", "vi": "Không lưu được thay đổi.", "ja": "変更を保存できませんでした。",
            "zh-Hans": "无法保存更改。", "zh-Hant": "無法儲存變更。",
        ],
        .loadingBoard: [
            "en": "Loading board\u{2026}", "vi": "Đang tải bảng\u{2026}", "ja": "ボードを読み込み中\u{2026}",
            "zh-Hans": "正在加载看板\u{2026}", "zh-Hant": "正在載入看板\u{2026}",
        ],
    ]
}
