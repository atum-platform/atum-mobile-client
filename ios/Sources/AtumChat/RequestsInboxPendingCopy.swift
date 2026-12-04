import Foundation

/// Words for Home's Requests inbox and the safe invite preview (Messaging
/// slice 2).
///
/// PENDING-COPY: none of these keys is in the pinned design export yet. Each
/// key is the proposed export key; the app reads the export first, so the
/// next re-pin replaces a value with no wording change. Strings the export
/// already carries (Accept, Decline, Retry, Done, "Assistant", Block's body)
/// are read from the export directly and are not repeated here.
/// en: written for this slice; vi, ja, zh and zh-Hant: phone-proposed,
/// pending desktop's translation. `%1$@` is the one argument.
public enum RequestsInboxPendingCopy {
    public enum Key: String, CaseIterable, Sendable {
        /// The banner above Chats; the count is drawn beside it.
        case requests = "requests"
        case requestsExpand = "requestsExpand"
        case requestsCollapse = "requestsCollapse"
        /// "{inviter} wants to chat with you" (a direct invitation).
        case invitedDirect = "invitedDirect"
        /// "{inviter} invited you to join" (a group; its title is shown above).
        case invitedGroup = "invitedGroup"
        /// No readable inviter.
        case invitedUnknown = "invitedUnknown"
        /// The warm note under a friend's assistant.
        case assistantAttribution = "assistantAttribution"
        case declineAndBlock = "declineAndBlock"
        case loadFailed = "loadFailed"
        case noLongerInvited = "noLongerInvited"
        case actionFailed = "actionFailed"

        public var exportKey: String { "src.matrix.mobile-copy.mobileChatCopy.home.requests." + rawValue }
    }

    public static let locales = ["en", "vi", "ja", "zh", "zh-Hant"]

    /// The value in `locale` (English for a locale without a table), with
    /// `argument` in place of `%1$@`.
    public static func text(_ key: Key, locale: String, argument: String? = nil) -> String {
        let template = tables[normalized(locale)]?[key] ?? tables["en"]?[key] ?? key.rawValue
        guard let argument else { return template }
        return template.replacingOccurrences(of: "%1$@", with: argument)
    }

    /// en, vi, ja, zh or zh-Hant from any spelling of the app language.
    public static func normalized(_ locale: String) -> String {
        let code = locale.lowercased().replacingOccurrences(of: "_", with: "-")
        if code.hasPrefix("zh-hant") || code.hasPrefix("zh-tw") || code.hasPrefix("zh-hk") { return "zh-Hant" }
        return String(code.prefix(2))
    }

    static let tables: [String: [Key: String]] = [
        "en": [
            .requests: "Requests",
            .requestsExpand: "Show requests",
            .requestsCollapse: "Hide requests",
            .invitedDirect: "%1$@ wants to chat with you",
            .invitedGroup: "%1$@ invited you to join",
            .invitedUnknown: "You have an invitation",
            .assistantAttribution: "This is an assistant. It may be reaching out for someone you know.",
            .declineAndBlock: "Decline and block",
            .loadFailed: "Couldn’t load this invitation.",
            .noLongerInvited: "This invitation is no longer available.",
            .actionFailed: "That didn’t work. Check your connection and try again.",
        ],
        "vi": [
            .requests: "Yêu cầu",
            .requestsExpand: "Hiện yêu cầu",
            .requestsCollapse: "Ẩn yêu cầu",
            .invitedDirect: "%1$@ muốn trò chuyện với bạn",
            .invitedGroup: "%1$@ đã mời bạn tham gia",
            .invitedUnknown: "Bạn có một lời mời",
            .assistantAttribution: "Đây là một trợ lý. Có thể trợ lý đang liên hệ thay cho người bạn quen.",
            .declineAndBlock: "Từ chối và chặn",
            .loadFailed: "Không tải được lời mời này.",
            .noLongerInvited: "Lời mời này không còn nữa.",
            .actionFailed: "Chưa thực hiện được. Hãy kiểm tra kết nối rồi thử lại.",
        ],
        "ja": [
            .requests: "リクエスト",
            .requestsExpand: "リクエストを表示",
            .requestsCollapse: "リクエストを隠す",
            .invitedDirect: "%1$@ さんがチャットを希望しています",
            .invitedGroup: "%1$@ さんから招待が届きました",
            .invitedUnknown: "招待が届いています",
            .assistantAttribution: "これはアシスタントです。あなたの知り合いの代わりに連絡している可能性があります。",
            .declineAndBlock: "辞退してブロック",
            .loadFailed: "この招待を読み込めませんでした。",
            .noLongerInvited: "この招待は無効になりました。",
            .actionFailed: "完了できませんでした。接続を確認してもう一度お試しください。",
        ],
        "zh": [
            .requests: "请求",
            .requestsExpand: "显示请求",
            .requestsCollapse: "隐藏请求",
            .invitedDirect: "%1$@ 想和你聊天",
            .invitedGroup: "%1$@ 邀请你加入",
            .invitedUnknown: "你收到一个邀请",
            .assistantAttribution: "这是一位助手，可能代表你认识的人与你联系。",
            .declineAndBlock: "拒绝并屏蔽",
            .loadFailed: "无法加载此邀请。",
            .noLongerInvited: "此邀请已失效。",
            .actionFailed: "操作未完成。请检查网络连接后重试。",
        ],
        "zh-Hant": [
            .requests: "請求",
            .requestsExpand: "顯示請求",
            .requestsCollapse: "隱藏請求",
            .invitedDirect: "%1$@ 想和你聊天",
            .invitedGroup: "%1$@ 邀請你加入",
            .invitedUnknown: "你收到一個邀請",
            .assistantAttribution: "這是一位助理，可能代表你認識的人與你聯絡。",
            .declineAndBlock: "拒絕並封鎖",
            .loadFailed: "無法載入此邀請。",
            .noLongerInvited: "此邀請已失效。",
            .actionFailed: "操作未完成。請檢查網路連線後再試一次。",
        ],
    ]
}
