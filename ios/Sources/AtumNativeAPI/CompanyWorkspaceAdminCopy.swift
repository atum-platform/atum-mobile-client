import Foundation

/// Team Space › Workspace settings words for the company logo and the channel
/// creation policy, locked by the copy owner (Gemini 4 Neon) for en, vi, ja,
/// zh-Hans and zh-Hant. Kept beside the contract so the package tests check
/// every locale; the app reads it with `design.locale`.
public enum CompanyWorkspaceAdminCopy {
    public enum Key: String, CaseIterable, Sendable {
        case logoTitle, logoBody, chooseLogo, replaceLogo, saveLogo, logoSaved
        case logoPrepareFailed, logoUploadFailed
        case policyTitle, policyEveryone, policyAdmins, policyHint, policySaved
        case policyConflict, policyForbidden, policyFailed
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

    /// The segment label for one policy value.
    public static func policy(_ policy: CompanyChannelCreationPolicy, locale: String) -> String {
        switch policy {
        case .members: text(.policyEveryone, locale: locale)
        case .adminsOnly: text(.policyAdmins, locale: locale)
        }
    }

    public static let tables: [Key: [String: String]] = [
        .logoTitle: [
            "en": "Company logo", "vi": "Logo công ty", "ja": "会社ロゴ",
            "zh-Hans": "公司徽标", "zh-Hant": "公司標誌",
        ],
        .logoBody: [
            "en": "Shown in the workspace switcher, channels, and workspace accent.",
            "vi": "Hiển thị trong trình chuyển không gian, kênh và màu nhấn.",
            "ja": "スペース切替、チャンネル、アクセントカラーに使われます。",
            "zh-Hans": "用于空间切换器、频道与工作区强调色。",
            "zh-Hant": "用於空間切換器、頻道與工作區強調色。",
        ],
        .chooseLogo: [
            "en": "Choose logo", "vi": "Chọn logo", "ja": "ロゴを選ぶ",
            "zh-Hans": "选择徽标", "zh-Hant": "選擇標誌",
        ],
        .replaceLogo: [
            "en": "Change logo", "vi": "Đổi logo", "ja": "ロゴを変更",
            "zh-Hans": "更换徽标", "zh-Hant": "更換標誌",
        ],
        .saveLogo: [
            "en": "Save logo", "vi": "Lưu logo", "ja": "ロゴを保存",
            "zh-Hans": "保存徽标", "zh-Hant": "儲存標誌",
        ],
        .logoSaved: [
            "en": "Company logo updated.", "vi": "Đã cập nhật logo công ty.", "ja": "会社ロゴを更新しました。",
            "zh-Hans": "公司徽标已更新。", "zh-Hant": "公司標誌已更新。",
        ],
        .logoPrepareFailed: [
            "en": "Couldn't read that photo. Try a different image.",
            "vi": "Không thể đọc ảnh này. Hãy thử ảnh khác.",
            "ja": "画像を読み込めませんでした。別の画像をお試しください。",
            "zh-Hans": "无法读取此图片，请换一张重试。",
            "zh-Hant": "無法讀取此圖片，請換一張重試。",
        ],
        .logoUploadFailed: [
            "en": "Couldn't upload the logo. Check your connection and try again.",
            "vi": "Không thể tải logo lên. Kiểm tra kết nối rồi thử lại.",
            "ja": "ロゴをアップロードできませんでした。接続を確認してもう一度お試しください。",
            "zh-Hans": "无法上传徽标，请检查网络后重试。",
            "zh-Hant": "無法上傳標誌，請檢查網路後重試。",
        ],
        .policyTitle: [
            "en": "Who can create channels", "vi": "Ai có thể tạo kênh", "ja": "チャンネルを作成できる人",
            "zh-Hans": "谁可以创建频道", "zh-Hant": "誰可以建立頻道",
        ],
        .policyEveryone: [
            "en": "Everyone", "vi": "Mọi người", "ja": "全員",
            "zh-Hans": "所有人", "zh-Hant": "所有人",
        ],
        .policyAdmins: [
            "en": "Owners & admins", "vi": "Chủ sở hữu & quản trị viên", "ja": "オーナーと管理者",
            "zh-Hans": "所有者和管理员", "zh-Hant": "擁有者與管理員",
        ],
        .policyHint: [
            "en": "Applies to new channels only. Existing channels are unchanged.",
            "vi": "Chỉ áp dụng cho kênh mới. Các kênh hiện có không thay đổi.",
            "ja": "新しいチャンネルにのみ適用されます。既存のチャンネルは変わりません。",
            "zh-Hans": "仅适用于新频道，现有频道不受影响。",
            "zh-Hant": "僅適用於新頻道，現有頻道不受影響。",
        ],
        .policySaved: [
            "en": "Channel policy updated.", "vi": "Đã cập nhật quyền tạo kênh.",
            "ja": "チャンネル作成ルールを更新しました。",
            "zh-Hans": "频道创建权限已更新。", "zh-Hant": "頻道建立權限已更新。",
        ],
        .policyConflict: [
            "en": "Settings changed elsewhere. We refreshed them — try again.",
            "vi": "Cài đặt vừa thay đổi ở nơi khác. Đã làm mới — hãy thử lại.",
            "ja": "設定が他で変更されました。最新状態を読み込みましたので、もう一度お試しください。",
            "zh-Hans": "设置已在其他地方更改。已刷新，请重试。",
            "zh-Hant": "設定已在其他位置變更。已重新整理，請再試一次。",
        ],
        .policyForbidden: [
            "en": "Only company owners and admins can change workspace settings.",
            "vi": "Chỉ chủ sở hữu và quản trị viên mới có thể đổi cài đặt không gian.",
            "ja": "ワークスペース設定を変更できるのはオーナーと管理者のみです。",
            "zh-Hans": "仅公司所有者和管理员可更改工作区设置。",
            "zh-Hant": "僅公司擁有者與管理員可變更工作區設定。",
        ],
        .policyFailed: [
            "en": "Couldn't save workspace settings. Check your connection and try again.",
            "vi": "Không thể lưu cài đặt không gian. Kiểm tra kết nối rồi thử lại.",
            "ja": "ワークスペース設定を保存できませんでした。接続を確認してもう一度お試しください。",
            "zh-Hans": "无法保存工作区设置，请检查网络后重试。",
            "zh-Hant": "無法儲存工作區設定，請檢查網路後重試。",
        ],
    ]
}
