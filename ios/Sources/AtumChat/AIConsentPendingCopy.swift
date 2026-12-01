import Foundation

/// REL-B4/B2 finalize (owner, 1 Dec 2026: "go with your recommendations on
/// all"): the consent and usage-data words, tightened so they say who
/// processes what and that declining keeps chats with people working. The
/// pinned export's `mobilePhoneCopy.aiConsentTitle`/`aiConsentHelp` predate
/// the group and team-room gate and name no processor, so these phone words
/// answer until the next export pins these keys. Allow and Not now stay the
/// export's (`mobilePhoneCopy.allow`, `notNow`). Nothing here is hand-edited
/// into `ios/Vendor/AtumDesign`.
///
/// Processors, as the app actually routes them: assistant turns go through
/// Atum's AI gateway to OpenRouter, which passes them to the provider of the
/// model the assistant uses; usage events go to PostHog.
public enum AIConsentPendingCopy {
    public enum Key: String, CaseIterable, Sendable {
        /// The question: the sheet after sign-in and the in-chat card.
        case title
        /// The sheet's body: what is sent, to whom, and where it applies.
        case body
        /// The sheet's second line: declining keeps people chats; where to change it.
        case declineNote
        /// The in-chat card's line, in any chat an assistant reads.
        case chatBody
        /// Settings › Privacy: the switch's statement-style label.
        case settingsTitle
        /// Settings › Privacy: the switch's help.
        case settingsHelp
        /// The usage-data switch's help on the welcome screen and in Settings.
        case usageDataHelp

        public static let namespace = "shared.matrix-phone-ai-consent-copy.copy."
        public var exportKey: String { Self.namespace + rawValue }
    }

    public static let locales = ["en", "ja", "vi", "zh", "zh-Hant"]

    static let tables: [String: [Key: String]] = [
        "en": [
            .title: "Allow third-party AI for assistants?",
            .body: "To answer and carry out your tasks, Atum sends the messages and files you send to an assistant to the AI provider of the model it uses, through OpenRouter. This includes group and team chats an assistant is in.",
            .declineNote: "If you choose Not now, chats with people keep working. You can change this anytime in Settings › Privacy & security.",
            .chatBody: "An assistant reads this chat. To send messages here, allow Atum to pass them to the assistant’s AI provider through OpenRouter.",
            .settingsTitle: "Third-party AI for assistants",
            .settingsHelp: "On: messages and files you send to assistants go to the AI provider of their model, through OpenRouter. Off: chats an assistant reads are paused; chats with people keep working.",
            .usageDataHelp: "Sends anonymous app usage to PostHog to help improve Atum. It is not linked to your account. You can change this anytime in Settings › Privacy & security.",
        ],
        "vi": [
            .title: "Cho phép AI bên thứ ba cho trợ lý?",
            .body: "Để trả lời và thực hiện tác vụ, Atum gửi tin nhắn và tệp bạn gửi cho trợ lý đến nhà cung cấp AI của mô hình trợ lý dùng, qua OpenRouter. Điều này gồm cả cuộc trò chuyện nhóm và nhóm làm việc có trợ lý.",
            .declineNote: "Nếu chọn Để sau, trò chuyện với mọi người vẫn hoạt động bình thường. Bạn có thể đổi lựa chọn này bất cứ lúc nào trong Cài đặt › Riêng tư & bảo mật.",
            .chatBody: "Trợ lý đọc cuộc trò chuyện này. Để gửi tin nhắn ở đây, hãy cho phép Atum chuyển chúng đến nhà cung cấp AI của trợ lý qua OpenRouter.",
            .settingsTitle: "AI bên thứ ba cho trợ lý",
            .settingsHelp: "Bật: tin nhắn và tệp bạn gửi cho trợ lý được chuyển đến nhà cung cấp AI của mô hình, qua OpenRouter. Tắt: các cuộc trò chuyện có trợ lý tạm dừng; trò chuyện với mọi người vẫn hoạt động.",
            .usageDataHelp: "Gửi dữ liệu sử dụng ẩn danh đến PostHog để giúp cải thiện Atum. Dữ liệu không gắn với tài khoản của bạn. Bạn có thể đổi bất cứ lúc nào trong Cài đặt › Riêng tư & bảo mật.",
        ],
        "ja": [
            .title: "アシスタントに第三者の AI を使うことを許可しますか？",
            .body: "回答やタスクの実行のため、Atum はアシスタントに送ったメッセージとファイルを、OpenRouter を通じてそのアシスタントが使うモデルの AI プロバイダーに送ります。アシスタントが参加しているグループやチームのチャットも対象です。",
            .declineNote: "「あとで」を選んでも、人とのチャットはそのまま使えます。設定 › プライバシーと安全でいつでも変更できます。",
            .chatBody: "このチャットはアシスタントが読んでいます。ここでメッセージを送るには、Atum が OpenRouter を通じてアシスタントの AI プロバイダーに送ることを許可してください。",
            .settingsTitle: "アシスタントの第三者 AI",
            .settingsHelp: "オン：アシスタントに送ったメッセージとファイルは、OpenRouter を通じてモデルの AI プロバイダーに送られます。オフ：アシスタントが読むチャットは一時停止し、人とのチャットはそのまま使えます。",
            .usageDataHelp: "匿名のアプリ利用データを PostHog に送信し、Atum の改善に役立てます。アカウントには紐付けられません。設定 › プライバシーと安全でいつでも変更できます。",
        ],
        "zh": [
            .title: "允许助手使用第三方 AI？",
            .body: "为了回答和执行你的任务，Atum 会通过 OpenRouter 将你发给助手的消息和文件发送给该助手所用模型的 AI 提供商。这也包括有助手参与的群聊和团队聊天。",
            .declineNote: "选择“暂不”后，与他人的聊天照常可用。你可以随时在“设置 › 隐私与安全”中更改。",
            .chatBody: "助手会读取这个聊天。要在这里发送消息，请允许 Atum 通过 OpenRouter 将消息发送给助手的 AI 提供商。",
            .settingsTitle: "助手的第三方 AI",
            .settingsHelp: "开启：你发给助手的消息和文件会通过 OpenRouter 发送给其模型的 AI 提供商。关闭：助手参与的聊天会暂停，与他人的聊天照常可用。",
            .usageDataHelp: "向 PostHog 发送匿名的应用使用数据，帮助改进 Atum。这些数据不会关联到你的账户。你可以随时在“设置 › 隐私与安全”中更改。",
        ],
        "zh-Hant": [
            .title: "允許助理使用第三方 AI？",
            .body: "為了回答和執行你的任務，Atum 會透過 OpenRouter 將你傳給助理的訊息和檔案傳送給該助理所用模型的 AI 供應商。這也包括有助理參與的群組和團隊聊天。",
            .declineNote: "選擇「暫不」後，與他人的聊天照常可用。你可以隨時在「設定 › 隱私與安全」中更改。",
            .chatBody: "助理會讀取這個聊天。要在這裡傳送訊息，請允許 Atum 透過 OpenRouter 將訊息傳送給助理的 AI 供應商。",
            .settingsTitle: "助理的第三方 AI",
            .settingsHelp: "開啟：你傳給助理的訊息和檔案會透過 OpenRouter 傳送給其模型的 AI 供應商。關閉：助理參與的聊天會暫停，與他人的聊天照常可用。",
            .usageDataHelp: "向 PostHog 傳送匿名的應用程式使用資料，協助改進 Atum。這些資料不會連結到你的帳戶。你可以隨時在「設定 › 隱私與安全」中更改。",
        ],
    ]

    /// The pending value in `locale` (English for a locale without a table).
    public static func text(_ key: Key, locale: String) -> String {
        tables[locale]?[key] ?? tables["en"]?[key] ?? key.rawValue
    }
}
