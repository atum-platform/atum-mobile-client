import Foundation

/// Plug-and-Play Wave A, A5 `I-a7`/`I-c1`: the app-bot notice lines whose
/// copy now takes the app's display name, as Gemini 4 Neon locked them in
/// five locales (`plug-and-play-copy-lock.md` §2.1, §2.3–§2.7). No app is
/// named and no birth wording is used.
///
/// PENDING-COPY: the vendored export still carries the pre-lock values
/// (`now_group`, `andy_group_declined` and `andy_leaving` take no argument and
/// name Moon or Andy; `needs_intake` asks for birth details;
/// `groups_unavailable` and `direct_only_leaving` are absent). Nothing is
/// hand-edited into `ios/Vendor/AtumDesign`. The export is read first once it
/// carries the lock: the lock's re-export adds `direct_only_leaving` together
/// with every other key here, so its presence (with the key's one-string
/// argument contract) marks the export as current. Until then this table is
/// used.
public enum AppBotNoticePendingCopy {
    public enum Key: String, CaseIterable, Sendable {
        case nowGroup = "now_group"
        case needsIntake = "needs_intake"
        case groupsUnavailable = "groups_unavailable"
        case directOnlyLeaving = "direct_only_leaving"
        case andyGroupDeclined = "andy_group_declined"
        case andyLeaving = "andy_leaving"

        /// The export key the pin carries.
        public var exportKey: String {
            "src.matrix.mobile-copy.mobileChatCopy.appBot.notice." + rawValue
        }

        public init?(_ code: AppBotMessage.Code) {
            switch code {
            case .nowGroup: self = .nowGroup
            case .needsIntake: self = .needsIntake
            case .groupsUnavailable: self = .groupsUnavailable
            case .directOnlyLeaving: self = .directOnlyLeaving
            case .andyGroupDeclined: self = .andyGroupDeclined
            case .andyLeaving: self = .andyLeaving
            default: return nil
            }
        }
    }

    public static let locales = ["en", "vi", "ja", "zh", "zh-Hant"]

    /// The key whose presence marks the vendored export as carrying the lock.
    public static let lockMarkerExportKey = Key.directOnlyLeaving.exportKey

    /// `%1$@` is the app's display name, as in the export.
    static let tables: [String: [Key: String]] = [
        "vi": [
            .nowGroup: "Đây giờ là nhóm. %1$@ chỉ trả lời khi được nhắc hoặc khi bạn trả lời tin của %1$@, và không dùng thông tin cá nhân hay ký ức của ai ở đây.",
            .needsIntake: "%1$@ cần thêm vài thông tin của bạn trước khi trả lời.",
            .groupsUnavailable: "%1$@ chỉ trò chuyện riêng. Hãy mở chat riêng với %1$@.",
            .directOnlyLeaving: "%1$@ chỉ trò chuyện riêng nên sẽ rời cuộc trò chuyện này. Bạn có thể nhắn riêng cho %1$@ bất cứ lúc nào.",
            .andyGroupDeclined: "%1$@ chỉ trò chuyện riêng nên chưa thể vào nhóm. Bạn cứ nhắn cho %1$@ ở đây nhé.",
            .andyLeaving: "%1$@ chỉ trò chuyện riêng nên sẽ rời cuộc trò chuyện này. Bạn có thể nhắn riêng cho %1$@ bất cứ lúc nào.",
        ],
        "en": [
            .nowGroup: "This is now a group. %1$@ answers only when mentioned or replied to, and uses no one’s personal details or memory here.",
            .needsIntake: "%1$@ needs a few details from you before answering.",
            .groupsUnavailable: "%1$@ only chats one-on-one. Open a private chat with %1$@.",
            .directOnlyLeaving: "%1$@ only chats one-on-one, so %1$@ is leaving this chat. You can message %1$@ privately anytime.",
            .andyGroupDeclined: "%1$@ only chats one-on-one for now. You can message %1$@ here.",
            .andyLeaving: "%1$@ only chats one-on-one, so %1$@ is leaving this chat. You can message %1$@ privately anytime.",
        ],
        "ja": [
            .nowGroup: "このチャットはグループになりました。%1$@ はメンションまたは %1$@ への返信にだけ答え、ここでは誰の個人情報や記憶も使いません。",
            .needsIntake: "%1$@ が回答するには、いくつか情報の入力が必要です。",
            .groupsUnavailable: "%1$@ は1対1のチャットのみ対応しています。プライベートチャットを開いてください。",
            .directOnlyLeaving: "%1$@ は1対1のチャットのみ対応しているため、このチャットを退出します。いつでも %1$@ に個別でメッセージできます。",
            .andyGroupDeclined: "%1$@ は1対1のチャットのみ対応しています。ここで %1$@ にメッセージできます。",
            .andyLeaving: "%1$@ は1対1のチャットのみ対応しているため、このチャットを退出します。いつでも %1$@ に個別でメッセージできます。",
        ],
        "zh": [
            .nowGroup: "这里现在是群组。%1$@ 只会在被提及或收到回复时回答，并且不会使用任何人的个人资料或记忆。",
            .needsIntake: "%1$@ 需要你先提供一些信息才能回答。",
            .groupsUnavailable: "%1$@ 仅支持一对一聊天。请打开私聊。",
            .directOnlyLeaving: "%1$@ 仅支持一对一聊天，因此将离开这个聊天。你可以随时私信 %1$@。",
            .andyGroupDeclined: "%1$@ 目前仅支持一对一聊天。你可以在这里私信 %1$@。",
            .andyLeaving: "%1$@ 仅支持一对一聊天，因此将离开这个聊天。你可以随时私信 %1$@。",
        ],
        "zh-Hant": [
            .nowGroup: "這裡現在是群組。%1$@ 只會在被提及或收到回覆時回答，並且不會使用任何人的個人資料或記憶。",
            .needsIntake: "%1$@ 需要你先提供一些資料才能回答。",
            .groupsUnavailable: "%1$@ 只支援一對一聊天。請開啟私人聊天。",
            .directOnlyLeaving: "%1$@ 只支援一對一聊天，因此將離開這個聊天。你可以隨時私訊 %1$@。",
            .andyGroupDeclined: "%1$@ 目前只支援一對一聊天。你可以在這裡私訊 %1$@。",
            .andyLeaving: "%1$@ 只支援一對一聊天，因此將離開這個聊天。你可以隨時私訊 %1$@。",
        ],
    ]

    /// The locked template in `locale` (any spelling; English for a locale
    /// without a table).
    public static func template(_ key: Key, locale: String) -> String {
        tables[PhoneApprovalPendingCopy.normalized(locale)]?[key] ?? tables["en"]?[key] ?? key.rawValue
    }

    /// The locked line with the app's name filled in one pass (a `%` in the
    /// name is never read as a token), NFC-normalized.
    public static func text(_ key: Key, locale: String, app: String?) -> String {
        let name = displayName(app, locale: locale)
        return ChatMemoryPendingCopy.format(template(key, locale: locale), arguments: [.text(name)])
            .precomposedStringWithCanonicalMapping
    }

    /// Same botFallbackName as Desktop. AtumChat has no design dependency,
    /// so the export test checks these against the pinned catalog.
    public static func displayName(_ app: String?, locale: String) -> String {
        if let name = app?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name.precomposedStringWithCanonicalMapping
        }
        switch PhoneApprovalPendingCopy.normalized(locale) {
        case "vi": return "Ứng dụng này"
        case "ja": return "このアプリ"
        case "zh": return "此应用"
        case "zh-Hant": return "此應用程式"
        default: return "This app"
        }
    }

    /// Whether the vendored export may be read for `key`: it carries the lock
    /// (`lockMarkerExportKey`) and `key` takes exactly one string argument.
    public static func exportIsCurrent(_ key: Key, contains: (String) -> Bool,
                                       parameterKinds: (String) -> [String]?) -> Bool {
        contains(lockMarkerExportKey) && parameterKinds(lockMarkerExportKey) == ["string"]
            && contains(key.exportKey)
            && parameterKinds(key.exportKey) == ["string"]
    }
}
