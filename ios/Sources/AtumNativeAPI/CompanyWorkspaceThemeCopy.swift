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

    public static let tables: [Key: [String: String]] = [
        .title: [
            "en": "Workspace accent", "vi": "Màu nhấn không gian làm việc", "ja": "ワークスペースのアクセント",
            "zh-Hans": "工作区强调色", "zh-Hant": "工作區強調色",
        ],
        .body: [
            "en": "Tint this Team Space with a color from your company logo.",
            "vi": "Tô điểm Không gian nhóm này bằng một màu lấy từ logo công ty.",
            "ja": "会社のロゴの色でこのチームスペースを彩ります。",
            "zh-Hans": "使用公司徽标中的颜色为该团队空间增添主题色。",
            "zh-Hant": "使用公司標誌中的色彩為此團隊空間增添主題色。",
        ],
        .stateDerived: [
            "en": "Matched to company logo", "vi": "Đang khớp với logo công ty", "ja": "会社のロゴに合わせています",
            "zh-Hans": "已匹配公司徽标", "zh-Hant": "已符合公司標誌",
        ],
        .stateNeutral: [
            "en": "Neutral", "vi": "Trung tính", "ja": "ニュートラル",
            "zh-Hans": "中性", "zh-Hant": "中性",
        ],
        .stateOff: [
            "en": "Default neutral", "vi": "Trung tính mặc định", "ja": "デフォルト（ニュートラル）",
            "zh-Hans": "默认中性", "zh-Hant": "預設中性",
        ],
        .swatchesLabel: [
            "en": "Colors from logo", "vi": "Màu từ logo", "ja": "ロゴからの色",
            "zh-Hans": "来自徽标的颜色", "zh-Hant": "來自標誌的色彩",
        ],
        .swatchAccessibility: [
            "en": "Logo color {index} of {total}", "vi": "Màu logo {index} trên {total}",
            "ja": "ロゴの色 {index} / {total}",
            "zh-Hans": "徽标颜色 {index} / {total}", "zh-Hant": "標誌色彩 {index} / {total}",
        ],
        .applyAction: [
            "en": "Match company logo", "vi": "Khớp logo công ty", "ja": "会社ロゴに合わせる",
            "zh-Hans": "匹配公司徽标", "zh-Hant": "符合公司標誌",
        ],
        .resetAction: [
            "en": "Reset to neutral", "vi": "Đặt lại trung tính", "ja": "ニュートラルに戻す",
            "zh-Hans": "重置为中性", "zh-Hant": "重設為中性",
        ],
        .noLogoHint: [
            "en": "Add a company logo to derive a workspace accent.",
            "vi": "Thêm logo công ty để tạo màu nhấn cho không gian làm việc.",
            "ja": "ワークスペースのアクセントを作るには会社のロゴを追加してください。",
            "zh-Hans": "添加公司徽标后即可生成工作区强调色。",
            "zh-Hant": "新增公司標誌後即可產生工作區強調色。",
        ],
        .savedNotice: [
            "en": "Workspace accent updated.",
            "vi": "Đã cập nhật màu nhấn không gian làm việc.",
            "ja": "ワークスペースのアクセントを更新しました。",
            "zh-Hans": "工作区强调色已更新。",
            "zh-Hant": "工作區強調色已更新。",
        ],
        .resetSavedNotice: [
            "en": "Workspace accent reset to neutral.",
            "vi": "Đã đặt lại màu nhấn về trung tính.",
            "ja": "ワークスペースのアクセントをニュートラルに戻しました。",
            "zh-Hans": "工作区强调色已重置为中性。",
            "zh-Hant": "工作區強調色已重設為中性。",
        ],
        .noColorNotice: [
            "en": "This logo has no distinct color, so the workspace stays neutral.",
            "vi": "Logo này không có màu nổi bật nên không gian làm việc giữ màu trung tính.",
            "ja": "ロゴに目立つ色がないため、ワークスペースはニュートラルのままになります。",
            "zh-Hans": "此徽标没有明显色彩，工作区保持中性。",
            "zh-Hant": "此標誌沒有明顯色彩，工作區維持中性。",
        ],
        .forbiddenNotice: [
            "en": "Only company owners and admins can change the workspace accent.",
            "vi": "Chỉ chủ sở hữu và quản trị viên công ty mới có thể đổi màu nhấn.",
            "ja": "ワークスペースのアクセントを変更できるのはオーナーと管理者のみです。",
            "zh-Hans": "仅公司所有者和管理员可更改工作区强调色。",
            "zh-Hant": "僅公司擁有者與管理員可變更工作區強調色。",
        ],
        .conflictNotice: [
            "en": "The logo or theme changed elsewhere. We refreshed it — try again.",
            "vi": "Logo hoặc giao diện vừa thay đổi ở nơi khác. Đã làm mới — hãy thử lại.",
            "ja": "ロゴまたはテーマが他で更新されました。最新状態を読み込みましたので、もう一度お試しください。",
            "zh-Hans": "徽标或主题已在其他地方更改。已刷新，请重试。",
            "zh-Hant": "標誌或主題已在其他位置變更。已重新整理，請再試一次。",
        ],
        .failedNotice: [
            "en": "Couldn't update the workspace accent. Check your connection and try again.",
            "vi": "Không thể cập nhật màu nhấn. Kiểm tra kết nối rồi thử lại.",
            "ja": "ワークスペースのアクセントを更新できませんでした。接続を確認してもう一度お試しください。",
            "zh-Hans": "无法更新工作区强调色。请检查网络后重试。",
            "zh-Hant": "無法更新工作區強調色。請檢查網路後再試一次。",
        ],
    ]
}
