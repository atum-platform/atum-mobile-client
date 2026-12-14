import Foundation

/// `REQ-A-TALKS-TO-B-BOT-INITIATOR-01`: Locked five-locale copy table for
/// starting a direct chat with a contact’s assistant from Personal Contacts.
///
/// Sits in `AtumChat` with zero SwiftUI, UIKit, or wire imports. Every string
/// is strictly Unicode NFC-normalized across `en`, `vi`, `ja`, `zh`, and
/// `zh-Hant`, uses positional printf tokens (`%1$@`), and carries zero
/// technical jargon or banned App Review vocabulary.
///
/// Once `ios/Vendor/AtumDesign` exports these keys under
/// `src.matrix.contact-assistant-initiator-copy.copies.*`, the pinned export
/// wins via `text(_:locale:arguments:exported:)`.
public enum ContactAssistantInitiatorCopy {
    public typealias Argument = ContactsDiscoveryReachPendingCopy.Argument
    public typealias ArgumentKind = ContactsDiscoveryReachPendingCopy.ArgumentKind

    public enum Key: String, CaseIterable, Sendable {
        case messageAssistantAction
        case messageContactAssistantAccessibility
        case messageContactAssistantSubtitle
        case openingAssistantChat
        case preparingAssistantChat
        case errorNotAllowed
        case errorNoAssistantAvailable
        case errorRateLimited
        case errorUnavailable
        case errorSignInRequired

        public static let namespace = "src.matrix.contact-assistant-initiator-copy.copies."
        public var exportKey: String { Self.namespace + rawValue }

        /// Positional arguments taken by the key in 1-based order.
        public var argumentKinds: [ArgumentKind] {
            switch self {
            case .messageContactAssistantAccessibility, .messageContactAssistantSubtitle:
                return [.text]
            case .messageAssistantAction,
                 .openingAssistantChat,
                 .preparingAssistantChat,
                 .errorNotAllowed,
                 .errorNoAssistantAvailable,
                 .errorRateLimited,
                 .errorUnavailable,
                 .errorSignInRequired:
                return []
            }
        }
    }

    public static let locales = ContactsDiscoveryReachPendingCopy.locales

    static let tables: [String: [Key: String]] = [
        "en": [
            .messageAssistantAction: "Message assistant",
            .messageContactAssistantAccessibility: "Message %1$@’s assistant",
            .messageContactAssistantSubtitle: "Start a chat with %1$@’s assistant",
            .openingAssistantChat: "Opening assistant chat…",
            .preparingAssistantChat: "Getting this assistant chat ready…",
            .errorNotAllowed: "This contact’s assistant isn’t open to messages right now.",
            .errorNoAssistantAvailable: "This contact doesn’t have an assistant available to message.",
            .errorRateLimited: "Too many requests right now. Try again in a little while.",
            .errorUnavailable: "Couldn’t open this assistant chat right now. Try again.",
            .errorSignInRequired: "Sign in again to open this assistant chat.",
        ],
        "vi": [
            .messageAssistantAction: "Nhắn tin cho trợ lý",
            .messageContactAssistantAccessibility: "Nhắn tin cho trợ lý của %1$@",
            .messageContactAssistantSubtitle: "Bắt đầu trò chuyện với trợ lý của %1$@",
            .openingAssistantChat: "Đang mở cuộc trò chuyện với trợ lý…",
            .preparingAssistantChat: "Đang chuẩn bị cuộc trò chuyện với trợ lý…",
            .errorNotAllowed: "Trợ lý của liên hệ này hiện chưa mở nhận tin nhắn.",
            .errorNoAssistantAvailable: "Liên hệ này chưa có trợ lý khả dụng để nhắn tin.",
            .errorRateLimited: "Bạn đang gửi quá nhiều yêu cầu. Hãy thử lại sau một lúc.",
            .errorUnavailable: "Hiện không thể mở cuộc trò chuyện với trợ lý này. Hãy thử lại.",
            .errorSignInRequired: "Đăng nhập lại để mở cuộc trò chuyện với trợ lý này.",
        ],
        "ja": [
            .messageAssistantAction: "アシスタントにメッセージ",
            .messageContactAssistantAccessibility: "%1$@のアシスタントにメッセージ",
            .messageContactAssistantSubtitle: "%1$@のアシスタントとチャットを開始",
            .openingAssistantChat: "アシスタントチャットを開いています…",
            .preparingAssistantChat: "アシスタントチャットを準備しています…",
            .errorNotAllowed: "この連絡先のアシスタントは現在メッセージを受け付けていません。",
            .errorNoAssistantAvailable: "この連絡先にはメッセージを送信できるアシスタントがいません。",
            .errorRateLimited: "リクエストが多すぎます。しばらくしてからもう一度お試しください。",
            .errorUnavailable: "現在このアシスタントチャットを開けません。もう一度お試しください。",
            .errorSignInRequired: "このアシスタントチャットを開くには、もう一度サインインしてください。",
        ],
        "zh": [
            .messageAssistantAction: "给助手发消息",
            .messageContactAssistantAccessibility: "给%1$@的助手发消息",
            .messageContactAssistantSubtitle: "与%1$@的助手开始对话",
            .openingAssistantChat: "正在打开助手对话…",
            .preparingAssistantChat: "正在准备助手对话…",
            .errorNotAllowed: "该联系人的助手目前暂不接受消息。",
            .errorNoAssistantAvailable: "该联系人暂无可发消息的助手。",
            .errorRateLimited: "当前请求过多，请稍后再试。",
            .errorUnavailable: "暂时无法打开此助手对话，请重试。",
            .errorSignInRequired: "请重新登录以打开此助手对话。",
        ],
        "zh-Hant": [
            .messageAssistantAction: "傳訊息給助理",
            .messageContactAssistantAccessibility: "傳訊息給%1$@的助理",
            .messageContactAssistantSubtitle: "與%1$@的助理開始對話",
            .openingAssistantChat: "正在開啟助理對話…",
            .preparingAssistantChat: "正在準備助理對話…",
            .errorNotAllowed: "這位聯絡人的助理目前暫不接受訊息。",
            .errorNoAssistantAvailable: "這位聯絡人目前沒有可傳訊息的助理。",
            .errorRateLimited: "目前請求過多，請稍後再試。",
            .errorUnavailable: "暫時無法開啟此助理對話，請重試。",
            .errorSignInRequired: "請重新登入以開啟此助理對話。",
        ],
    ]

    public static func template(_ key: Key, locale: String) -> String {
        let code = normalized(locale)
        return tables[code]?[key] ?? tables["en"]![key]!
    }

    public static func text(_ key: Key, locale: String, arguments: [Argument] = []) -> String {
        format(template(key, locale: locale), arguments: arguments)
    }

    /// Pinned-export-wins lookup: when `exported` returns a non-empty value for
    /// `key.exportKey`, it is returned; otherwise the locked table is used.
    public static func text(_ key: Key, locale: String, arguments: [Argument] = [],
                            exported: (_ exportKey: String, _ arguments: [Argument]) -> String?) -> String {
        if let value = exported(key.exportKey, arguments), !value.isEmpty { return value }
        return text(key, locale: locale, arguments: arguments)
    }

    public static func normalized(_ locale: String) -> String {
        ContactsDiscoveryReachPendingCopy.normalized(locale)
    }

    public static func format(_ template: String, arguments: [Argument]) -> String {
        ContactsDiscoveryReachPendingCopy.format(template, arguments: arguments)
    }
}
