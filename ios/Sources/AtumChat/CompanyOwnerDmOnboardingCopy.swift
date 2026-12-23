import Foundation

/// Localized copy for `REQ-TEAMSPACE-SIMPLE-BASE-01` Slices S4 (owner-DM
/// onboarding preparing/retry destination) and S5 (named Company Bot DM row
/// status, retiring legacy "Private Chief of Staff" / "Setting up…" copy).
public enum CompanyOwnerDmOnboardingCopy {
    public enum Key: String, CaseIterable, Sendable {
        case preparingTitle
        case preparingBody
        case preparingSendGated
        case retryTitle
        case retryBody
        case retryAction
        case unfundedHint
        case botStatusPaused
        case botStatusNotAvailable
    }

    public static let locales: [String] = ["en", "vi", "ja", "zh", "zh-Hant"]

    private static let tables: [String: [Key: String]] = [
        "en": [
            .preparingTitle: "Setting up {bot}",
            .preparingBody: "Opening your private chat as soon as it’s ready. You can send messages once setup finishes.",
            .preparingSendGated: "Messaging unlocks when chat is ready",
            .retryTitle: "Couldn’t open {bot}",
            .retryBody: "Your company is ready, but setting up your chat didn’t finish. Try again to continue.",
            .retryAction: "Retry setup",
            .unfundedHint: "Company balance is empty. Connect a Base Mac or add balance later for full replies.",
            .botStatusPaused: "Paused",
            .botStatusNotAvailable: "Not available yet",
        ],
        "vi": [
            .preparingTitle: "Đang chuẩn bị {bot}",
            .preparingBody: "Cuộc trò chuyện riêng sẽ tự động mở khi sẵn sàng. Bạn có thể gửi tin nhắn ngay sau khi hoàn tất.",
            .preparingSendGated: "Nhắn tin sẽ mở khóa khi cuộc trò chuyện sẵn sàng",
            .retryTitle: "Chưa thể mở {bot}",
            .retryBody: "Công ty của bạn đã sẵn sàng, nhưng việc thiết lập cuộc trò chuyện chưa hoàn tất. Hãy thử lại để tiếp tục.",
            .retryAction: "Thử thiết lập lại",
            .unfundedHint: "Số dư công ty hiện bằng 0. Bạn có thể kết nối Base Mac hoặc nạp thêm sau để nhận đầy đủ phản hồi.",
            .botStatusPaused: "Đã tạm dừng",
            .botStatusNotAvailable: "Chưa sẵn sàng",
        ],
        "ja": [
            .preparingTitle: "{bot}を準備中",
            .preparingBody: "準備ができ次第、プライベートチャットを開きます。完了後にメッセージを送信できます。",
            .preparingSendGated: "チャットの準備が完了すると送信できます",
            .retryTitle: "{bot}を開けませんでした",
            .retryBody: "会社の作成は完了しましたが、チャットの準備が完了しませんでした。再試行してください。",
            .retryAction: "設定を再試行",
            .unfundedHint: "会社の残高がありません。Base Mac を接続するか、後で残高を追加すると返信を利用できます。",
            .botStatusPaused: "一時停止中",
            .botStatusNotAvailable: "まだ利用できません",
        ],
        "zh": [
            .preparingTitle: "正在准备 {bot}",
            .preparingBody: "准备就绪后将自动打开你的私聊。设置完成后即可发送消息。",
            .preparingSendGated: "聊天就绪后即可发送消息",
            .retryTitle: "暂时无法打开 {bot}",
            .retryBody: "公司已创建完成，但聊天设置尚未完成。请重试以继续。",
            .retryAction: "重试设置",
            .unfundedHint: "公司余额为空。你可以连接 Base Mac 或稍后补充余额以获得完整回复。",
            .botStatusPaused: "已暂停",
            .botStatusNotAvailable: "暂不可用",
        ],
        "zh-Hant": [
            .preparingTitle: "正在準備 {bot}",
            .preparingBody: "準備就緒後將自動開啟你的私聊。設定完成後即可傳送訊息。",
            .preparingSendGated: "聊天就緒後即可傳送訊息",
            .retryTitle: "暫時無法開啟 {bot}",
            .retryBody: "公司已建立完成，但聊天設定尚未完成。請重試以繼續。",
            .retryAction: "重試設定",
            .unfundedHint: "公司餘額為空。你可以連接 Base Mac 或稍後補充餘額以獲得完整回覆。",
            .botStatusPaused: "已暫停",
            .botStatusNotAvailable: "暫不可用",
        ],
    ]

    public static func text(_ key: Key, locale: String, botName: String? = nil) -> String {
        let normalized = AtumCopyTable.normalizeLocale(locale)
        let template = tables[normalized]?[key] ?? tables["en"]?[key] ?? key.rawValue
        guard let botName else { return template }
        return template.replacingOccurrences(of: "{bot}", with: botName)
    }
}
