import Foundation

/// The redesign train T2's net-new words (`RD-1b`, `RD-3`, `RD-4`, `RD-5`),
/// locked by the Neon copy authority on 13 Dec 2026 under
/// `src.matrix.mobile-redesign.copy.copies.*` in all five locales the pin
/// supports. The pinned export does not carry these keys yet: the app asks
/// the export first (`RedesignCopy.text`) and these answer only until the
/// next `export:mobile` pin carries them, with no wording change
/// (PENDING-COPY). Words the export or `CaptureCopy` already has (Settings,
/// Personal, Member, Admin, Record now, Default, …) are reused there and are
/// never duplicated here.
///
/// REQ-SPACE-SWITCHER-ENTITY-UX-01 (14 Dec 2026) adds the entity picker's
/// three Neon-locked keys (`spaceCreateNewTeam`, `spaceRowOpenSettingsLabel`,
/// `spaceCompanyOpenSettingsLabel`) under the same PENDING-COPY rule.
///
/// Placeholders are named (`{count}`, `{sent}`, …) and filled in one pass,
/// so a value that itself contains braces is never re-substituted. Every
/// value is NFC-normalized, as locked.
public enum RedesignPendingCopy {
    public enum Key: String, CaseIterable, Sendable {
        case screenPreferences
        case screenPreferencesNamed
        case voiceMarkMenuTitle
        case voiceMarkChooseDestinationAction
        case voiceMarkHint
        case voiceMarkHintSingle
        case voiceMarkDestinationSelected
        case captureAccessorySendingOne
        case captureAccessorySendingCount
        case captureAccessoryByteProgress
        case captureAccessoryOfflineWaitingOne
        case captureAccessoryOfflineWaitingCount
        case captureAccessoryOfflineWaitingShort
        case captureAccessoryHeldOne
        case captureAccessoryHeldCount
        case captureAccessorySentTo
        case captureAccessoryResultInChat
        case captureAccessoryOpenRecordingsHint
        case captureTrackUpload
        case captureTrackProcessing
        case captureProcessingNotStarted
        case captureProcessingNotReported
        case captureUploadNextTryInSeconds
        case spaceSwitcherTitle
        case spacePersonalSubtitle
        case spacePersonalSubtitleWithWork
        case spaceTeamSpacesHeading
        case spaceRoleEmployee
        case spaceConfirmedCompaniesFootnote
        case spaceSwitchedToCompany
        case spacePersonalChatsHidden
        case spaceBackInPersonal
        case spaceAvatarSwitchLabel
        case spaceAppSettingsRowTitle
        case spaceSettingsRowSubtitle
        case spaceMembershipRevokedNotice
        case spaceMembershipRevokedFallback
        case spaceCreateNewTeam
        case spaceRowOpenSettingsLabel
        case spaceCompanyOpenSettingsLabel
        case captureHardwarePersonalDestination
        case captureHardwarePersonalOnly
        case captureHardwareControlDescription

        public var exportKey: String { "src.matrix.mobile-redesign.copy.copies." + rawValue }

        /// The named placeholders, in the export's positional order
        /// (`%1$…`, `%2$…`).
        public var placeholders: [String] {
            switch self {
            case .screenPreferencesNamed: ["screen"]
            case .voiceMarkDestinationSelected, .captureAccessorySentTo, .captureHardwarePersonalDestination: ["destination"]
            case .captureAccessorySendingCount, .captureAccessoryOfflineWaitingCount, .captureAccessoryHeldCount: ["count"]
            case .captureAccessoryByteProgress: ["sent", "total"]
            case .captureUploadNextTryInSeconds: ["seconds"]
            case .spaceSwitchedToCompany, .spaceMembershipRevokedNotice, .spaceCompanyOpenSettingsLabel: ["company"]
            case .spaceAvatarSwitchLabel: ["name"]
            default: []
            }
        }
    }

    public static let locales = ["en", "vi", "ja", "zh", "zh-Hant"]

    /// FNV-1a 64 of the locked table (key, locale, value in spec order), so a
    /// test proves the table still matches the lock byte for byte.
    static let lockDigest: UInt64 = 0xd0e988bab9c8212b

    /// The value in `locale` (English for a locale without a table), with each
    /// `{name}` replaced by `values[name]` in a single pass.
    public static func text(_ key: Key, locale: String, values: [String: String] = [:]) -> String {
        let template = tables[normalized(locale)]?[key] ?? tables["en"]?[key] ?? key.rawValue
        return interpolate(template, values: values)
    }

    /// en, vi, ja, zh or zh-Hant from any spelling of the app language.
    public static func normalized(_ locale: String) -> String {
        let code = locale.lowercased().replacingOccurrences(of: "_", with: "-")
        if code.hasPrefix("zh-hant") || code.hasPrefix("zh-tw") || code.hasPrefix("zh-hk") { return "zh-Hant" }
        return String(code.prefix(2))
    }

    /// Single-pass `{name}` substitution: the template is read once, left to
    /// right; a value is copied as is and never scanned again. An unknown or
    /// unclosed `{…}` is kept verbatim.
    public static func interpolate(_ template: String, values: [String: String]) -> String {
        guard !values.isEmpty, template.contains("{") else { return template }
        var result = ""
        var index = template.startIndex
        while index < template.endIndex {
            let character = template[index]
            if character == "{", let close = template[index...].firstIndex(of: "}") {
                let name = String(template[template.index(after: index)..<close])
                if let value = values[name] {
                    result += value
                    index = template.index(after: close)
                    continue
                }
            }
            result.append(character)
            index = template.index(after: index)
        }
        return result
    }

    static let tables: [String: [Key: String]] = [
        "en": [
            .screenPreferences: "Preferences",
            .screenPreferencesNamed: "{screen} preferences",
            .voiceMarkMenuTitle: "Send recording to",
            .voiceMarkChooseDestinationAction: "Choose destination",
            .voiceMarkHint: "Starts a recording. Hold to choose where it goes.",
            .voiceMarkHintSingle: "Starts a recording.",
            .voiceMarkDestinationSelected: "Destination: {destination}",
            .captureAccessorySendingOne: "Sending 1 recording…",
            .captureAccessorySendingCount: "Sending {count} recordings…",
            .captureAccessoryByteProgress: "{sent} of {total}",
            .captureAccessoryOfflineWaitingOne: "Offline · 1 recording waiting",
            .captureAccessoryOfflineWaitingCount: "Offline · {count} recordings waiting",
            .captureAccessoryOfflineWaitingShort: "Offline · will send when online",
            .captureAccessoryHeldOne: "1 recording needs action",
            .captureAccessoryHeldCount: "{count} recordings need action",
            .captureAccessorySentTo: "Sent to {destination}",
            .captureAccessoryResultInChat: "Result in chat",
            .captureAccessoryOpenRecordingsHint: "Opens Recordings.",
            .captureTrackUpload: "Upload",
            .captureTrackProcessing: "Processing",
            .captureProcessingNotStarted: "Not started",
            .captureProcessingNotReported: "Not reported here",
            .captureUploadNextTryInSeconds: "Next try in {seconds} s",
            .spaceSwitcherTitle: "Switch space",
            .spacePersonalSubtitle: "Your chats, assistants, and Drive",
            .spacePersonalSubtitleWithWork: "Your chats, assistants, Work, and Drive",
            .spaceTeamSpacesHeading: "Team Spaces",
            .spaceRoleEmployee: "Employee",
            .spaceConfirmedCompaniesFootnote: "Only companies where your membership is confirmed appear here. Your personal chats stay private in Personal.",
            .spaceSwitchedToCompany: "Switched to {company}",
            .spacePersonalChatsHidden: "Personal chats hidden",
            .spaceBackInPersonal: "Back in Personal",
            .spaceAvatarSwitchLabel: "{name}, switch space",
            .spaceAppSettingsRowTitle: "Atum Settings",
            .spaceSettingsRowSubtitle: "Account, notifications, and app",
            .spaceMembershipRevokedNotice: "Returned to Personal. You no longer have access to {company}.",
            .spaceMembershipRevokedFallback: "Returned to Personal. That Team Space is no longer available.",
            .spaceCreateNewTeam: "Create new team",
            .spaceRowOpenSettingsLabel: "Account settings",
            .spaceCompanyOpenSettingsLabel: "{company} settings",
            .captureHardwarePersonalDestination: "Personal · {destination}",
            .captureHardwarePersonalOnly: "Personal · Voice capture",
            .captureHardwareControlDescription: "Records to your Personal space",
        ],
        "vi": [
            .screenPreferences: "Tùy chọn",
            .screenPreferencesNamed: "Tùy chọn {screen}",
            .voiceMarkMenuTitle: "Gửi bản ghi tới",
            .voiceMarkChooseDestinationAction: "Chọn nơi nhận",
            .voiceMarkHint: "Bắt đầu ghi âm. Nhấn giữ để chọn nơi nhận.",
            .voiceMarkHintSingle: "Bắt đầu ghi âm.",
            .voiceMarkDestinationSelected: "Nơi nhận: {destination}",
            .captureAccessorySendingOne: "Đang gửi 1 bản ghi…",
            .captureAccessorySendingCount: "Đang gửi {count} bản ghi…",
            .captureAccessoryByteProgress: "{sent} / {total}",
            .captureAccessoryOfflineWaitingOne: "Ngoại tuyến · 1 bản ghi đang chờ",
            .captureAccessoryOfflineWaitingCount: "Ngoại tuyến · {count} bản ghi đang chờ",
            .captureAccessoryOfflineWaitingShort: "Ngoại tuyến · sẽ gửi khi có mạng",
            .captureAccessoryHeldOne: "1 bản ghi cần xử lý",
            .captureAccessoryHeldCount: "{count} bản ghi cần xử lý",
            .captureAccessorySentTo: "Đã gửi tới {destination}",
            .captureAccessoryResultInChat: "Kết quả trong cuộc trò chuyện",
            .captureAccessoryOpenRecordingsHint: "Mở danh sách Bản ghi.",
            .captureTrackUpload: "Tải lên",
            .captureTrackProcessing: "Xử lý",
            .captureProcessingNotStarted: "Chưa bắt đầu",
            .captureProcessingNotReported: "Không hiển thị ở đây",
            .captureUploadNextTryInSeconds: "Thử lại sau {seconds} giây",
            .spaceSwitcherTitle: "Chuyển không gian",
            .spacePersonalSubtitle: "Trò chuyện, trợ lý và Drive của bạn",
            .spacePersonalSubtitleWithWork: "Trò chuyện, trợ lý, Work và Drive của bạn",
            .spaceTeamSpacesHeading: "Không gian nhóm",
            .spaceRoleEmployee: "Nhân viên",
            .spaceConfirmedCompaniesFootnote: "Chỉ các công ty đã xác nhận tư cách thành viên của bạn mới xuất hiện ở đây. Trò chuyện cá nhân luôn tách biệt trong Cá nhân.",
            .spaceSwitchedToCompany: "Đã chuyển sang {company}",
            .spacePersonalChatsHidden: "Đã ẩn trò chuyện cá nhân",
            .spaceBackInPersonal: "Đã quay lại Cá nhân",
            .spaceAvatarSwitchLabel: "{name}, chuyển không gian",
            .spaceAppSettingsRowTitle: "Cài đặt Atum",
            .spaceSettingsRowSubtitle: "Tài khoản, thông báo và ứng dụng",
            .spaceMembershipRevokedNotice: "Đã quay lại Cá nhân. Bạn không còn quyền truy cập {company}.",
            .spaceMembershipRevokedFallback: "Đã quay lại Cá nhân. Không gian nhóm đó không còn khả dụng.",
            .spaceCreateNewTeam: "Tạo nhóm mới",
            .spaceRowOpenSettingsLabel: "Cài đặt tài khoản",
            .spaceCompanyOpenSettingsLabel: "Cài đặt {company}",
            .captureHardwarePersonalDestination: "Cá nhân · {destination}",
            .captureHardwarePersonalOnly: "Cá nhân · Ghi âm nhanh",
            .captureHardwareControlDescription: "Ghi âm vào không gian Cá nhân",
        ],
        "ja": [
            .screenPreferences: "環境設定",
            .screenPreferencesNamed: "{screen}の環境設定",
            .voiceMarkMenuTitle: "録音の送信先",
            .voiceMarkChooseDestinationAction: "送信先を選択",
            .voiceMarkHint: "録音を開始します。長押しで送信先を選べます。",
            .voiceMarkHintSingle: "録音を開始します。",
            .voiceMarkDestinationSelected: "送信先：{destination}",
            .captureAccessorySendingOne: "1件の録音を送信中…",
            .captureAccessorySendingCount: "{count}件の録音を送信中…",
            .captureAccessoryByteProgress: "{sent} / {total}",
            .captureAccessoryOfflineWaitingOne: "オフライン · 1件の録音が送信待ち",
            .captureAccessoryOfflineWaitingCount: "オフライン · {count}件の録音が送信待ち",
            .captureAccessoryOfflineWaitingShort: "オフライン · 接続時に送信します",
            .captureAccessoryHeldOne: "対応が必要な録音 1件",
            .captureAccessoryHeldCount: "対応が必要な録音 {count}件",
            .captureAccessorySentTo: "{destination}に送信しました",
            .captureAccessoryResultInChat: "結果はチャットに表示",
            .captureAccessoryOpenRecordingsHint: "録音一覧を開きます。",
            .captureTrackUpload: "アップロード",
            .captureTrackProcessing: "処理",
            .captureProcessingNotStarted: "未開始",
            .captureProcessingNotReported: "ここには表示されません",
            .captureUploadNextTryInSeconds: "{seconds}秒後に再試行",
            .spaceSwitcherTitle: "スペースを切り替え",
            .spacePersonalSubtitle: "チャット、アシスタント、Drive",
            .spacePersonalSubtitleWithWork: "チャット、アシスタント、Work、Drive",
            .spaceTeamSpacesHeading: "チームスペース",
            .spaceRoleEmployee: "社員",
            .spaceConfirmedCompaniesFootnote: "メンバーとして承認済みの会社のみ表示されます。個人のチャットは「個人」に非公開で保たれます。",
            .spaceSwitchedToCompany: "{company}に切り替えました",
            .spacePersonalChatsHidden: "個人チャットは非表示です",
            .spaceBackInPersonal: "個人スペースに戻りました",
            .spaceAvatarSwitchLabel: "{name}、スペースを切り替え",
            .spaceAppSettingsRowTitle: "Atumの設定",
            .spaceSettingsRowSubtitle: "アカウント、通知、アプリ",
            .spaceMembershipRevokedNotice: "個人スペースに戻りました。{company}へのアクセス権がなくなりました。",
            .spaceMembershipRevokedFallback: "個人スペースに戻りました。そのチームスペースは利用できなくなりました。",
            .spaceCreateNewTeam: "新しいチームを作成",
            .spaceRowOpenSettingsLabel: "アカウント設定",
            .spaceCompanyOpenSettingsLabel: "{company}の設定",
            .captureHardwarePersonalDestination: "個人 · {destination}",
            .captureHardwarePersonalOnly: "個人 · クイック録音",
            .captureHardwareControlDescription: "個人スペースに録音します",
        ],
        "zh": [
            .screenPreferences: "偏好设置",
            .screenPreferencesNamed: "{screen}偏好设置",
            .voiceMarkMenuTitle: "录音发送至",
            .voiceMarkChooseDestinationAction: "选择发送目标",
            .voiceMarkHint: "开始录音。长按可选择发送目标。",
            .voiceMarkHintSingle: "开始录音。",
            .voiceMarkDestinationSelected: "发送目标：{destination}",
            .captureAccessorySendingOne: "正在发送 1 条录音…",
            .captureAccessorySendingCount: "正在发送 {count} 条录音…",
            .captureAccessoryByteProgress: "{sent} / {total}",
            .captureAccessoryOfflineWaitingOne: "已离线 · 1 条录音等待发送",
            .captureAccessoryOfflineWaitingCount: "已离线 · {count} 条录音等待发送",
            .captureAccessoryOfflineWaitingShort: "已离线 · 联网后自动发送",
            .captureAccessoryHeldOne: "1 条录音需要处理",
            .captureAccessoryHeldCount: "{count} 条录音需要处理",
            .captureAccessorySentTo: "已发送至 {destination}",
            .captureAccessoryResultInChat: "结果在聊天中",
            .captureAccessoryOpenRecordingsHint: "打开录音列表。",
            .captureTrackUpload: "上传",
            .captureTrackProcessing: "处理",
            .captureProcessingNotStarted: "尚未开始",
            .captureProcessingNotReported: "此处不显示",
            .captureUploadNextTryInSeconds: "{seconds} 秒后重试",
            .spaceSwitcherTitle: "切换空间",
            .spacePersonalSubtitle: "你的对话、助手与 Drive",
            .spacePersonalSubtitleWithWork: "你的对话、助手、Work 与 Drive",
            .spaceTeamSpacesHeading: "团队空间",
            .spaceRoleEmployee: "员工",
            .spaceConfirmedCompaniesFootnote: "此处仅显示已确认成员身份的公司。你的个人对话始终独立保存在“个人”空间中。",
            .spaceSwitchedToCompany: "已切换至 {company}",
            .spacePersonalChatsHidden: "已隐藏个人对话",
            .spaceBackInPersonal: "已回到个人空间",
            .spaceAvatarSwitchLabel: "{name}，切换空间",
            .spaceAppSettingsRowTitle: "Atum 设置",
            .spaceSettingsRowSubtitle: "账号、通知与应用",
            .spaceMembershipRevokedNotice: "已回到个人空间。你已不再拥有 {company} 的访问权限。",
            .spaceMembershipRevokedFallback: "已回到个人空间。该团队空间已不可用。",
            .spaceCreateNewTeam: "创建新团队",
            .spaceRowOpenSettingsLabel: "账号设置",
            .spaceCompanyOpenSettingsLabel: "{company} 设置",
            .captureHardwarePersonalDestination: "个人 · {destination}",
            .captureHardwarePersonalOnly: "个人 · 快速录音",
            .captureHardwareControlDescription: "录音保存至你的个人空间",
        ],
        "zh-Hant": [
            .screenPreferences: "偏好設定",
            .screenPreferencesNamed: "{screen}偏好設定",
            .voiceMarkMenuTitle: "錄音傳送至",
            .voiceMarkChooseDestinationAction: "選擇傳送目標",
            .voiceMarkHint: "開始錄音。長按可選擇傳送目標。",
            .voiceMarkHintSingle: "開始錄音。",
            .voiceMarkDestinationSelected: "傳送目標：{destination}",
            .captureAccessorySendingOne: "正在傳送 1 則錄音…",
            .captureAccessorySendingCount: "正在傳送 {count} 則錄音…",
            .captureAccessoryByteProgress: "{sent} / {total}",
            .captureAccessoryOfflineWaitingOne: "已離線 · 1 則錄音等待傳送",
            .captureAccessoryOfflineWaitingCount: "已離線 · {count} 則錄音等待傳送",
            .captureAccessoryOfflineWaitingShort: "已離線 · 連線後自動傳送",
            .captureAccessoryHeldOne: "1 則錄音需要處理",
            .captureAccessoryHeldCount: "{count} 則錄音需要處理",
            .captureAccessorySentTo: "已傳送至 {destination}",
            .captureAccessoryResultInChat: "結果在聊天中",
            .captureAccessoryOpenRecordingsHint: "開啟錄音清單。",
            .captureTrackUpload: "上傳",
            .captureTrackProcessing: "處理",
            .captureProcessingNotStarted: "尚未開始",
            .captureProcessingNotReported: "此處不顯示",
            .captureUploadNextTryInSeconds: "{seconds} 秒後重試",
            .spaceSwitcherTitle: "切換空間",
            .spacePersonalSubtitle: "你的對話、助理與 Drive",
            .spacePersonalSubtitleWithWork: "你的對話、助理、Work 與 Drive",
            .spaceTeamSpacesHeading: "團隊空間",
            .spaceRoleEmployee: "員工",
            .spaceConfirmedCompaniesFootnote: "此處僅顯示已確認成員身分的公司。你的個人對話始終獨立保存在「個人」空間中。",
            .spaceSwitchedToCompany: "已切換至 {company}",
            .spacePersonalChatsHidden: "已隱藏個人對話",
            .spaceBackInPersonal: "已回到個人空間",
            .spaceAvatarSwitchLabel: "{name}，切換空間",
            .spaceAppSettingsRowTitle: "Atum 設定",
            .spaceSettingsRowSubtitle: "帳號、通知與應用程式",
            .spaceMembershipRevokedNotice: "已回到個人空間。你已不再擁有 {company} 的存取權限。",
            .spaceMembershipRevokedFallback: "已回到個人空間。該團隊空間已無法使用。",
            .spaceCreateNewTeam: "建立新團隊",
            .spaceRowOpenSettingsLabel: "帳號設定",
            .spaceCompanyOpenSettingsLabel: "{company} 設定",
            .captureHardwarePersonalDestination: "個人 · {destination}",
            .captureHardwarePersonalOnly: "個人 · 快速錄音",
            .captureHardwareControlDescription: "錄音儲存至你的個人空間",
        ],
    ]
}
