import Foundation

// REQ-CONTACT-MANAGEMENT-01 Slice 2: the pure, testable half of the Personal
// Contacts UI. Copy, list phases, local search and the editor's form diff
// live here so `swift test` covers them without SwiftUI or the SDK.
//
// AtumChat sits below AtumNativeAPI, so nothing here names a wire type. The
// thin adapter `PersonalContactsEditing` (AtumNativeAPI) feeds this file the
// canonical sanitizer and maps store failures onto `PersonalContactsNotice`.

/// Words for Personal Contacts (Home, Start chat, the contact card and a
/// one-to-one chat's info panel).
///
/// PENDING-COPY: the Neon five-locale lock of 13 Dec 2026
/// (`copy-contacts-v1-20261213.md`), every value verbatim. Each key is the
/// shared export key; the app reads the export first, so the re-pin of
/// `copy-contract.json` replaces a value with no wording change. `%d` is the
/// one argument (`count`), the lock's mobile spelling of `{count}`.
public enum ContactsPendingCopy {
    public enum Key: String, CaseIterable, Sendable {
        // 1. Navigation, entry points and list chrome
        case title
        case searchPlaceholder
        case addAction
        case saveAction
        case savedBadge
        case editAction
        case removeAction
        case messageAction
        case openCardAction
        case cancelAction
        case doneAction
        case retryAction
        case refreshAction
        case count
        case countOne
        // 2. Person card and editor fields
        case privateHint
        case aliasLabel
        case aliasPlaceholder
        case relationshipLabel
        case relationshipPlaceholder
        case relationshipHelper
        case noteLabel
        case notePlaceholder
        case clearFieldAction
        case findPersonTitle
        case findPersonPlaceholder
        case findPersonHint
        case alreadySavedNotice
        // 2.1 Relationship suggestion chips (prefill only, never an enum)
        case relationshipPresetFriend = "relationshipPreset.friend"
        case relationshipPresetFamily = "relationshipPreset.family"
        case relationshipPresetColleague = "relationshipPreset.colleague"
        case relationshipPresetPartner = "relationshipPreset.partner"
        case relationshipPresetClient = "relationshipPreset.client"
        case relationshipPresetAdvisor = "relationshipPreset.advisor"
        // 3. Empty, search, unavailable and stale states
        case emptyTitle
        case emptyBody
        case searchEmptyTitle
        case searchEmptyBody
        case loading
        case staleBanner
        case loadFailedTitle
        case loadFailedBody
        case subjectUnavailableBadge
        case subjectUnavailableDetail
        // 4. Confirmations, validation and errors
        case removeConfirmTitle
        case removeConfirmBody
        case errorAliasTooLong
        case errorRelationshipTooLong
        case errorNoteTooLong
        case errorInvalidCharacters
        case errorNoChanges
        case errorSubjectUnavailable
        case errorLimitReached
        case errorConflictUpdated
        case errorConflictRemoved
        case errorRateLimited
        case errorUnavailable
        case errorReauth
        // 5. Chat info (one-to-one personal chat)
        case chatInfoSectionTitle
        case chatInfoSavePrompt
        case chatInfoEditPrompt

        public var exportKey: String { "src.matrix.contacts.copy.copies." + rawValue }
    }

    public static let locales = ["en", "vi", "ja", "zh", "zh-Hant"]

    /// The value in `locale` (English for a locale without a table).
    public static func text(_ key: Key, locale: String) -> String {
        tables[normalized(locale)]?[key] ?? tables["en"]?[key] ?? key.rawValue
    }

    /// "1 contact" or "{count} contacts" in `locale`.
    public static func countText(_ count: Int, locale: String) -> String {
        if count == 1 { return text(.countOne, locale: locale) }
        return text(.count, locale: locale).replacingOccurrences(of: "%d", with: String(count))
    }

    /// en, vi, ja, zh or zh-Hant from any spelling of the app language.
    public static func normalized(_ locale: String) -> String {
        let code = locale.lowercased().replacingOccurrences(of: "_", with: "-")
        if code.hasPrefix("zh-hant") || code.hasPrefix("zh-tw") || code.hasPrefix("zh-hk")
            || code.hasPrefix("zh-mo") {
            return "zh-Hant"
        }
        return String(code.prefix(2))
    }

    static let tables: [String: [Key: String]] = [
        "en": [
            .title: "Contacts",
            .searchPlaceholder: "Search contacts",
            .addAction: "Add contact",
            .saveAction: "Save contact",
            .savedBadge: "Saved",
            .editAction: "Edit",
            .removeAction: "Remove contact",
            .messageAction: "Message",
            .openCardAction: "View contact",
            .cancelAction: "Cancel",
            .doneAction: "Save",
            .retryAction: "Try again",
            .refreshAction: "Refresh",
            .count: "%d contacts",
            .countOne: "1 contact",
            .privateHint: "Only you can see your saved contacts, relationships, and notes.",
            .aliasLabel: "Name",
            .aliasPlaceholder: "How you call this person",
            .relationshipLabel: "Relationship",
            .relationshipPlaceholder: "e.g. Friend, Co-founder, Mom",
            .relationshipHelper: "Who this person is to you, in your own words.",
            .noteLabel: "Private note",
            .notePlaceholder: "Add a note only you can see",
            .clearFieldAction: "Clear",
            .findPersonTitle: "Add contact",
            .findPersonPlaceholder: "Name, @handle, or email",
            .findPersonHint: "Find someone on Atum to save them to your personal contacts.",
            .alreadySavedNotice: "Already in your contacts.",
            .relationshipPresetFriend: "Friend",
            .relationshipPresetFamily: "Family",
            .relationshipPresetColleague: "Colleague",
            .relationshipPresetPartner: "Partner",
            .relationshipPresetClient: "Client",
            .relationshipPresetAdvisor: "Advisor",
            .emptyTitle: "No saved contacts yet",
            .emptyBody: "Save people you talk to with a relationship and private note so you can find them quickly.",
            .searchEmptyTitle: "No matching contacts",
            .searchEmptyBody: "Try another name, @handle, or relationship.",
            .loading: "Loading contacts…",
            .staleBanner: "Showing saved contacts from earlier. Couldn’t refresh right now.",
            .loadFailedTitle: "Couldn’t load contacts",
            .loadFailedBody: "Check your connection and try again.",
            .subjectUnavailableBadge: "Account unavailable",
            .subjectUnavailableDetail: "This account is currently unavailable. You can still edit or remove this contact.",
            .removeConfirmTitle: "Remove this contact?",
            .removeConfirmBody: "Their saved name, relationship, and private note will be removed from your contacts. Your chats will not be affected.",
            .errorAliasTooLong: "Name must be 120 characters or fewer.",
            .errorRelationshipTooLong: "Relationship must be 64 characters or fewer.",
            .errorNoteTooLong: "Note must be 1,000 characters or fewer.",
            .errorInvalidCharacters: "Remove unsupported special or formatting characters and try again.",
            .errorNoChanges: "Make a change before saving.",
            .errorSubjectUnavailable: "This person can’t be added to your contacts right now.",
            .errorLimitReached: "You’ve reached the limit of 500 saved contacts. Remove one to add another.",
            .errorConflictUpdated: "This contact was updated on another device. We loaded the latest version.",
            .errorConflictRemoved: "This contact was removed on another device.",
            .errorRateLimited: "Too many changes right now. Please wait a moment and try again.",
            .errorUnavailable: "Couldn’t reach Contacts right now. Please try again.",
            .errorReauth: "Sign in again to update your contacts.",
            .chatInfoSectionTitle: "Personal contact",
            .chatInfoSavePrompt: "Save to Contacts",
            .chatInfoEditPrompt: "Edit contact details",
        ],
        "vi": [
            .title: "Danh bạ",
            .searchPlaceholder: "Tìm trong danh bạ",
            .addAction: "Thêm liên hệ",
            .saveAction: "Lưu liên hệ",
            .savedBadge: "Đã lưu",
            .editAction: "Chỉnh sửa",
            .removeAction: "Xóa liên hệ",
            .messageAction: "Nhắn tin",
            .openCardAction: "Xem liên hệ",
            .cancelAction: "Hủy",
            .doneAction: "Lưu",
            .retryAction: "Thử lại",
            .refreshAction: "Làm mới",
            .count: "%d liên hệ",
            .countOne: "1 liên hệ",
            .privateHint: "Chỉ mình bạn nhìn thấy danh bạ, mối quan hệ và ghi chú đã lưu.",
            .aliasLabel: "Tên gợi nhớ",
            .aliasPlaceholder: "Cách bạn gọi người này",
            .relationshipLabel: "Mối quan hệ",
            .relationshipPlaceholder: "VD: Bạn thân, Đồng sáng lập, Mẹ",
            .relationshipHelper: "Người này là gì với bạn, theo cách gọi của riêng bạn.",
            .noteLabel: "Ghi chú riêng",
            .notePlaceholder: "Thêm ghi chú chỉ mình bạn thấy",
            .clearFieldAction: "Xóa",
            .findPersonTitle: "Thêm liên hệ",
            .findPersonPlaceholder: "Tên, @handle hoặc email",
            .findPersonHint: "Tìm người trên Atum để lưu vào danh bạ cá nhân của bạn.",
            .alreadySavedNotice: "Người này đã có trong danh bạ của bạn.",
            .relationshipPresetFriend: "Bạn bè",
            .relationshipPresetFamily: "Gia đình",
            .relationshipPresetColleague: "Đồng nghiệp",
            .relationshipPresetPartner: "Đối tác",
            .relationshipPresetClient: "Khách hàng",
            .relationshipPresetAdvisor: "Cố vấn",
            .emptyTitle: "Chưa có liên hệ nào",
            .emptyBody: "Lưu những người bạn hay trò chuyện cùng mối quan hệ và ghi chú riêng để tìm lại nhanh hơn.",
            .searchEmptyTitle: "Không tìm thấy liên hệ phù hợp",
            .searchEmptyBody: "Hãy thử tên, @handle hoặc mối quan hệ khác.",
            .loading: "Đang tải danh bạ…",
            .staleBanner: "Đang hiển thị danh bạ đã tải trước đó. Hiện chưa thể làm mới.",
            .loadFailedTitle: "Không thể tải danh bạ",
            .loadFailedBody: "Hãy kiểm tra kết nối rồi thử lại.",
            .subjectUnavailableBadge: "Tài khoản không khả dụng",
            .subjectUnavailableDetail: "Tài khoản này hiện không khả dụng. Bạn vẫn có thể chỉnh sửa hoặc xóa liên hệ này.",
            .removeConfirmTitle: "Xóa liên hệ này?",
            .removeConfirmBody: "Tên gợi nhớ, mối quan hệ và ghi chú riêng của họ sẽ bị xóa khỏi danh bạ. Các cuộc trò chuyện của bạn sẽ không bị ảnh hưởng.",
            .errorAliasTooLong: "Tên gợi nhớ tối đa 120 ký tự.",
            .errorRelationshipTooLong: "Mối quan hệ tối đa 64 ký tự.",
            .errorNoteTooLong: "Ghi chú tối đa 1.000 ký tự.",
            .errorInvalidCharacters: "Hãy xóa các ký tự đặc biệt hoặc định dạng không được hỗ trợ rồi thử lại.",
            .errorNoChanges: "Hãy thay đổi thông tin trước khi lưu.",
            .errorSubjectUnavailable: "Hiện không thể thêm người này vào danh bạ của bạn.",
            .errorLimitReached: "Bạn đã đạt giới hạn 500 liên hệ đã lưu. Hãy xóa bớt một liên hệ để thêm mới.",
            .errorConflictUpdated: "Liên hệ này vừa được cập nhật trên thiết bị khác. Chúng tôi đã tải bản mới nhất.",
            .errorConflictRemoved: "Liên hệ này đã bị xóa trên thiết bị khác.",
            .errorRateLimited: "Bạn vừa thực hiện quá nhiều thay đổi. Vui lòng đợi một chút rồi thử lại.",
            .errorUnavailable: "Hiện không thể kết nối tới Danh bạ. Vui lòng thử lại.",
            .errorReauth: "Hãy đăng nhập lại để cập nhật danh bạ của bạn.",
            .chatInfoSectionTitle: "Liên hệ cá nhân",
            .chatInfoSavePrompt: "Lưu vào Danh bạ",
            .chatInfoEditPrompt: "Sửa thông tin liên hệ",
        ],
        "ja": [
            .title: "連絡先",
            .searchPlaceholder: "連絡先を検索",
            .addAction: "連絡先を追加",
            .saveAction: "連絡先に保存",
            .savedBadge: "保存済み",
            .editAction: "編集",
            .removeAction: "連絡先を削除",
            .messageAction: "メッセージ",
            .openCardAction: "連絡先を表示",
            .cancelAction: "キャンセル",
            .doneAction: "保存",
            .retryAction: "再試行",
            .refreshAction: "更新",
            .count: "%d件の連絡先",
            .countOne: "1件の連絡先",
            .privateHint: "保存した連絡先、関係性、メモはあなたにのみ表示されます。",
            .aliasLabel: "名前",
            .aliasPlaceholder: "この人の呼び方",
            .relationshipLabel: "関係",
            .relationshipPlaceholder: "例：友人、共同創業者、母",
            .relationshipHelper: "あなたにとってどのような関係か、自由に入力できます。",
            .noteLabel: "プライベートメモ",
            .notePlaceholder: "自分だけが見られるメモを追加",
            .clearFieldAction: "クリア",
            .findPersonTitle: "連絡先を追加",
            .findPersonPlaceholder: "名前、@ハンドル、またはメール",
            .findPersonHint: "Atum上の相手を見つけて個人の連絡先に保存します。",
            .alreadySavedNotice: "すでに連絡先に保存されています。",
            .relationshipPresetFriend: "友人",
            .relationshipPresetFamily: "家族",
            .relationshipPresetColleague: "同僚",
            .relationshipPresetPartner: "パートナー",
            .relationshipPresetClient: "クライアント",
            .relationshipPresetAdvisor: "アドバイザー",
            .emptyTitle: "連絡先はまだありません",
            .emptyBody: "よくやり取りする相手に関係性やメモを添えて保存すると、すぐに見つけられます。",
            .searchEmptyTitle: "一致する連絡先がありません",
            .searchEmptyBody: "別の名前、@ハンドル、または関係性をお試しください。",
            .loading: "連絡先を読み込み中…",
            .staleBanner: "以前読み込んだ連絡先を表示しています。現在更新できません。",
            .loadFailedTitle: "連絡先を読み込めませんでした",
            .loadFailedBody: "接続を確認してもう一度お試しください。",
            .subjectUnavailableBadge: "アカウント利用不可",
            .subjectUnavailableDetail: "このアカウントは現在利用できません。この連絡先の編集や削除は引き続き行えます。",
            .removeConfirmTitle: "この連絡先を削除しますか？",
            .removeConfirmBody: "保存した名前、関係性、プライベートメモが連絡先から削除されます。チャットには影響しません。",
            .errorAliasTooLong: "名前は120文字以内で入力してください。",
            .errorRelationshipTooLong: "関係は64文字以内で入力してください。",
            .errorNoteTooLong: "メモは1,000文字以内で入力してください。",
            .errorInvalidCharacters: "サポートされていない特殊文字や書式文字を削除してやり直してください。",
            .errorNoChanges: "保存する前に内容を変更してください。",
            .errorSubjectUnavailable: "現在この相手を連絡先に追加できません。",
            .errorLimitReached: "保存できる連絡先の上限（500件）に達しました。追加するには1件削除してください。",
            .errorConflictUpdated: "この連絡先は別のデバイスで更新されました。最新の内容を読み込みました。",
            .errorConflictRemoved: "この連絡先は別のデバイスで削除されました。",
            .errorRateLimited: "短時間に操作が多すぎます。少し待ってからもう一度お試しください。",
            .errorUnavailable: "現在連絡先に接続できません。もう一度お試しください。",
            .errorReauth: "連絡先を更新するには再度サインインしてください。",
            .chatInfoSectionTitle: "個人の連絡先",
            .chatInfoSavePrompt: "連絡先に保存",
            .chatInfoEditPrompt: "連絡先を編集",
        ],
        "zh": [
            .title: "联系人",
            .searchPlaceholder: "搜索联系人",
            .addAction: "添加联系人",
            .saveAction: "保存联系人",
            .savedBadge: "已保存",
            .editAction: "编辑",
            .removeAction: "移除联系人",
            .messageAction: "发消息",
            .openCardAction: "查看联系人",
            .cancelAction: "取消",
            .doneAction: "保存",
            .retryAction: "重试",
            .refreshAction: "刷新",
            .count: "%d 位联系人",
            .countOne: "1 位联系人",
            .privateHint: "只有你能看到自己保存的联系人、关系和备注。",
            .aliasLabel: "称呼",
            .aliasPlaceholder: "你怎么称呼对方",
            .relationshipLabel: "关系",
            .relationshipPlaceholder: "例如：朋友、联合创始人、妈妈",
            .relationshipHelper: "用你自己的话说明对方与你的关系。",
            .noteLabel: "私人备注",
            .notePlaceholder: "添加仅自己可见的备注",
            .clearFieldAction: "清除",
            .findPersonTitle: "添加联系人",
            .findPersonPlaceholder: "姓名、@用户名或邮箱",
            .findPersonHint: "在 Atum 上查找对方并保存到个人联系人。",
            .alreadySavedNotice: "已在你的联系人中。",
            .relationshipPresetFriend: "朋友",
            .relationshipPresetFamily: "家人",
            .relationshipPresetColleague: "同事",
            .relationshipPresetPartner: "合作伙伴",
            .relationshipPresetClient: "客户",
            .relationshipPresetAdvisor: "顾问",
            .emptyTitle: "还没有保存的联系人",
            .emptyBody: "保存常联系的人并记录关系和私人备注，方便随时查找。",
            .searchEmptyTitle: "没有匹配的联系人",
            .searchEmptyBody: "试试其他称呼、@用户名或关系。",
            .loading: "正在加载联系人…",
            .staleBanner: "当前显示的是之前加载的联系人，暂时无法刷新。",
            .loadFailedTitle: "无法加载联系人",
            .loadFailedBody: "请检查网络后重试。",
            .subjectUnavailableBadge: "账号不可用",
            .subjectUnavailableDetail: "该账号当前不可用。你仍可以编辑或移除此联系人。",
            .removeConfirmTitle: "移除此联系人？",
            .removeConfirmBody: "已保存的称呼、关系和私人备注将从联系人中移除，不会影响你们的聊天记录。",
            .errorAliasTooLong: "称呼不能超过 120 个字符。",
            .errorRelationshipTooLong: "关系不能超过 64 个字符。",
            .errorNoteTooLong: "备注不能超过 1,000 个字符。",
            .errorInvalidCharacters: "请删除不支持的特殊字符或格式字符后重试。",
            .errorNoChanges: "请先修改内容再保存。",
            .errorSubjectUnavailable: "暂时无法将对方添加到你的联系人。",
            .errorLimitReached: "已达到 500 位联系人的上限，请先移除一位后再添加。",
            .errorConflictUpdated: "该联系人已在其他设备上更新，已为你加载最新版本。",
            .errorConflictRemoved: "该联系人已在其他设备上被移除。",
            .errorRateLimited: "操作过于频繁，请稍后再试。",
            .errorUnavailable: "暂时无法连接联系人服务，请重试。",
            .errorReauth: "请重新登录以更新你的联系人。",
            .chatInfoSectionTitle: "个人联系人",
            .chatInfoSavePrompt: "保存到联系人",
            .chatInfoEditPrompt: "编辑联系人信息",
        ],
        "zh-Hant": [
            .title: "聯絡人",
            .searchPlaceholder: "搜尋聯絡人",
            .addAction: "新增聯絡人",
            .saveAction: "儲存聯絡人",
            .savedBadge: "已儲存",
            .editAction: "編輯",
            .removeAction: "移除聯絡人",
            .messageAction: "傳訊息",
            .openCardAction: "檢視聯絡人",
            .cancelAction: "取消",
            .doneAction: "儲存",
            .retryAction: "重試",
            .refreshAction: "重新整理",
            .count: "%d 位聯絡人",
            .countOne: "1 位聯絡人",
            .privateHint: "只有你能看到自己儲存的聯絡人、關係和備註。",
            .aliasLabel: "稱呼",
            .aliasPlaceholder: "你怎麼稱呼對方",
            .relationshipLabel: "關係",
            .relationshipPlaceholder: "例如：朋友、共同創辦人、媽媽",
            .relationshipHelper: "用你自己的話說明對方與你的關係。",
            .noteLabel: "私人備註",
            .notePlaceholder: "新增僅自己可見的備註",
            .clearFieldAction: "清除",
            .findPersonTitle: "新增聯絡人",
            .findPersonPlaceholder: "姓名、@帳號或電子郵件",
            .findPersonHint: "在 Atum 上尋找對方並儲存到個人聯絡人。",
            .alreadySavedNotice: "已在你的聯絡人中。",
            .relationshipPresetFriend: "朋友",
            .relationshipPresetFamily: "家人",
            .relationshipPresetColleague: "同事",
            .relationshipPresetPartner: "合作夥伴",
            .relationshipPresetClient: "客戶",
            .relationshipPresetAdvisor: "顧問",
            .emptyTitle: "尚未儲存聯絡人",
            .emptyBody: "儲存常聯絡的人並記錄關係與私人備註，方便隨時查找。",
            .searchEmptyTitle: "沒有相符的聯絡人",
            .searchEmptyBody: "試試其他稱呼、@帳號或關係。",
            .loading: "正在載入聯絡人…",
            .staleBanner: "目前顯示的是先前載入的聯絡人，暫時無法重新整理。",
            .loadFailedTitle: "無法載入聯絡人",
            .loadFailedBody: "請檢查網路後再試一次。",
            .subjectUnavailableBadge: "帳號無法使用",
            .subjectUnavailableDetail: "此帳號目前無法使用。你仍可以編輯或移除此聯絡人。",
            .removeConfirmTitle: "移除此聯絡人？",
            .removeConfirmBody: "已儲存的稱呼、關係與私人備註將從聯絡人中移除，不會影響你們的聊天記錄。",
            .errorAliasTooLong: "稱呼不能超過 120 個字元。",
            .errorRelationshipTooLong: "關係不能超過 64 個字元。",
            .errorNoteTooLong: "備註不能超過 1,000 個字元。",
            .errorInvalidCharacters: "請刪除不支援的特殊字元或格式字元後再試一次。",
            .errorNoChanges: "請先修改內容再儲存。",
            .errorSubjectUnavailable: "暫時無法將對方新增到你的聯絡人。",
            .errorLimitReached: "已達到 500 位聯絡人的上限，請先移除一位後再新增。",
            .errorConflictUpdated: "此聯絡人已在其他裝置上更新，已為你載入最新版本。",
            .errorConflictRemoved: "此聯絡人已在其他裝置上被移除。",
            .errorRateLimited: "操作過於頻繁，請稍後再試。",
            .errorUnavailable: "暫時無法連線至聯絡人服務，請重試。",
            .errorReauth: "請重新登入以更新你的聯絡人。",
            .chatInfoSectionTitle: "個人聯絡人",
            .chatInfoSavePrompt: "儲存到聯絡人",
            .chatInfoEditPrompt: "編輯聯絡人資訊",
        ],
    ]
}

// MARK: - Relationship suggestions

/// The suggestion chips under Relationship. A chip only fills the free-text
/// field with its localized word; the owner may edit it or type anything else.
public enum PersonalContactRelationshipPreset: String, CaseIterable, Sendable {
    case friend, family, colleague, partner, client, advisor

    public var copyKey: ContactsPendingCopy.Key {
        switch self {
        case .friend: .relationshipPresetFriend
        case .family: .relationshipPresetFamily
        case .colleague: .relationshipPresetColleague
        case .partner: .relationshipPresetPartner
        case .client: .relationshipPresetClient
        case .advisor: .relationshipPresetAdvisor
        }
    }
}

// MARK: - List phase

/// The store's state reduced to what the list needs (no wire payload).
public enum PersonalContactsStoreStatus: Equatable, Sendable {
    case idle
    case loading
    case loaded
    /// The feature is off for this account (`404 not_found`): every entry hides.
    case unavailable
    case failed
}

/// Which one thing the Contacts list draws. A failed first read is never the
/// empty book, and the empty book is never "no matches".
public enum PersonalContactsListPhase: Equatable, Sendable {
    /// Contacts is off: the sheet closes and no entry point is drawn.
    case hidden
    case loading
    case failed
    case empty
    case searchEmpty
    case list
}

public enum PersonalContactsListProjection {
    public static func phase(status: PersonalContactsStoreStatus, contactCount: Int,
                             matchCount: Int, query: String) -> PersonalContactsListPhase {
        switch status {
        case .unavailable: return .hidden
        case .idle, .loading: return contactCount > 0 ? listPhase(matchCount: matchCount, query: query) : .loading
        case .failed: return contactCount > 0 ? listPhase(matchCount: matchCount, query: query) : .failed
        case .loaded:
            guard contactCount > 0 else { return .empty }
            return listPhase(matchCount: matchCount, query: query)
        }
    }

    /// The stale line shows over a book that is drawn (never over the failed
    /// or loading state, which say so themselves).
    public static func showsStaleBanner(phase: PersonalContactsListPhase, isStale: Bool) -> Bool {
        guard isStale else { return false }
        switch phase {
        case .list, .empty, .searchEmpty: return true
        case .hidden, .loading, .failed: return false
        }
    }

    /// Entry points (Home, Start chat, Chat info) appear only once the
    /// Contacts service itself has answered this account with something
    /// other than "off" (`PersonalContactsStore.hasConfirmedAvailability`).
    /// An offline first launch therefore stays hidden (fail closed); once
    /// confirmed, a later offline or `503` read keeps them, and the list says
    /// it could not refresh. "Off" (`404`) always hides them.
    public static func entryVisible(status: PersonalContactsStoreStatus, availabilityConfirmed: Bool) -> Bool {
        status != .unavailable && availabilityConfirmed
    }

    private static func listPhase(matchCount: Int, query: String) -> PersonalContactsListPhase {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && matchCount == 0 ? .searchEmpty : .list
    }
}

// MARK: - Local search

/// One saved contact as the list sees it. `id` is the contact's `contactId`;
/// `subject` is the permanent Matrix user ID. Names and handles are display
/// decoration only, never keys.
public struct PersonalContactsListEntry: Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let subject: String
    public let alias: String?
    public let relationship: String?
    public let note: String?
    public let displayName: String?
    public let handle: String?
    public let isSubjectUnavailable: Bool
    /// The app's word for someone with no readable name.
    public let unnamed: String

    public init(id: String, subject: String, alias: String?, relationship: String?, note: String?,
                displayName: String?, handle: String?, isSubjectUnavailable: Bool, unnamed: String = "") {
        self.id = id
        self.subject = subject
        self.alias = alias
        self.relationship = relationship
        self.note = note
        self.displayName = displayName
        self.handle = handle
        self.isSubjectUnavailable = isSubjectUnavailable
        self.unnamed = unnamed
    }

    /// The row's name: your own name for them, else their profile name, else
    /// their @handle, else a readable localpart or the unnamed word (never
    /// a Matrix ID, `MatrixPersonName`).
    public var primaryName: String {
        if let alias = nonEmpty(alias) { return alias }
        if let displayName = nonEmpty(displayName) { return displayName }
        if let handle = nonEmpty(handle) { return "@" + handle }
        return MatrixPersonName.shown(nil, userID: subject, unnamed: unnamed)
    }

    /// The profile name under your own alias, when it adds something.
    public var secondaryName: String? {
        guard nonEmpty(alias) != nil, let displayName = nonEmpty(displayName),
              displayName != primaryName else { return nil }
        return displayName
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}

public enum PersonalContactsFilter {
    /// Case- and diacritic-insensitive matching on your alias, relationship,
    /// private note, their profile name and their verified @handle. A leading
    /// "@" on the query matches handles only by their text.
    public static func filter(_ entries: [PersonalContactsListEntry], query: String,
                              locale: Locale = .current) -> [PersonalContactsListEntry] {
        let needle = fold(query, locale: locale)
        guard !needle.isEmpty else { return entries }
        return entries.filter { matches($0, needle: needle, locale: locale) }
    }

    public static func matches(_ entry: PersonalContactsListEntry, query: String,
                               locale: Locale = .current) -> Bool {
        let needle = fold(query, locale: locale)
        return needle.isEmpty || matches(entry, needle: needle, locale: locale)
    }

    /// Alphabetical by the row's name in `locale`, then by `contactId` so two
    /// people with the same name never swap places between renders.
    public static func sorted(_ entries: [PersonalContactsListEntry],
                              locale: Locale = .current) -> [PersonalContactsListEntry] {
        entries.sorted { left, right in
            let order = left.primaryName.compare(right.primaryName,
                                                 options: [.caseInsensitive, .diacriticInsensitive],
                                                 range: nil, locale: locale)
            if order != .orderedSame { return order == .orderedAscending }
            return left.id < right.id
        }
    }

    static func fold(_ text: String, locale: Locale) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale)
    }

    private static func matches(_ entry: PersonalContactsListEntry, needle: String, locale: Locale) -> Bool {
        let fields = [entry.alias, entry.relationship, entry.note, entry.displayName]
        if fields.contains(where: { field in
            guard let field else { return false }
            return fold(field, locale: locale).contains(needle)
        }) { return true }
        guard let handle = entry.handle, !handle.isEmpty else { return false }
        let stripped = needle.hasPrefix("@") ? String(needle.dropFirst()) : needle
        return !stripped.isEmpty && fold(handle, locale: locale).contains(stripped)
    }
}

// MARK: - Editor

public enum PersonalContactsEditorField: String, CaseIterable, Sendable {
    case alias, relationship, note
}

/// The three text boxes as typed (never sanitized in place: the person sees
/// what they wrote until the save succeeds).
public struct PersonalContactsEditorFields: Equatable, Sendable {
    public var alias: String
    public var relationship: String
    public var note: String

    public init(alias: String = "", relationship: String = "", note: String = "") {
        self.alias = alias
        self.relationship = relationship
        self.note = note
    }

    /// The form filled from a saved contact's values.
    public init(savedAlias: String?, savedRelationship: String?, savedNote: String?) {
        self.init(alias: savedAlias ?? "", relationship: savedRelationship ?? "", note: savedNote ?? "")
    }

    public subscript(field: PersonalContactsEditorField) -> String {
        get {
            switch field {
            case .alias: alias
            case .relationship: relationship
            case .note: note
            }
        }
        set {
            switch field {
            case .alias: alias = newValue
            case .relationship: relationship = newValue
            case .note: note = newValue
            }
        }
    }
}

/// A saved contact's current values, the editor's baseline.
public struct PersonalContactsEditorBaseline: Equatable, Sendable {
    public let alias: String?
    public let relationship: String?
    public let note: String?

    public init(alias: String?, relationship: String?, note: String?) {
        self.alias = alias
        self.relationship = relationship
        self.note = note
    }

    public subscript(field: PersonalContactsEditorField) -> String? {
        switch field {
        case .alias: alias
        case .relationship: relationship
        case .note: note
        }
    }
}

/// What one box does to a saved value: left alone, replaced, or cleared.
public enum PersonalContactsFieldEdit: Equatable, Sendable {
    case unchanged
    case set(String)
    case clear
}

/// The canonical sanitizer's answer for one box (`PersonalContactText` on the
/// wire side). `value(nil)` means the box is blank: no value / clear.
public enum PersonalContactsSanitized: Equatable, Sendable {
    case value(String?)
    case tooLong
    case invalidCharacters
}

public typealias PersonalContactsSanitizer = (String, PersonalContactsEditorField) -> PersonalContactsSanitized

/// One line the card shows: a validation stop under a field, or the answer
/// to a save, update or remove.
public enum PersonalContactsNotice: Error, Equatable, Sendable {
    case aliasTooLong
    case relationshipTooLong
    case noteTooLong
    case invalidCharacters(PersonalContactsEditorField)
    case noChanges
    case alreadySaved
    case subjectUnavailable
    case limitReached
    case conflictUpdated
    case conflictRemoved
    case rateLimited
    case reauth
    case unavailable

    public var copyKey: ContactsPendingCopy.Key {
        switch self {
        case .aliasTooLong: .errorAliasTooLong
        case .relationshipTooLong: .errorRelationshipTooLong
        case .noteTooLong: .errorNoteTooLong
        case .invalidCharacters: .errorInvalidCharacters
        case .noChanges: .errorNoChanges
        case .alreadySaved: .alreadySavedNotice
        case .subjectUnavailable: .errorSubjectUnavailable
        case .limitReached: .errorLimitReached
        case .conflictUpdated: .errorConflictUpdated
        case .conflictRemoved: .errorConflictRemoved
        case .rateLimited: .errorRateLimited
        case .reauth: .errorReauth
        case .unavailable: .errorUnavailable
        }
    }

    /// The field the line belongs under, or nil for the card's banner.
    public var field: PersonalContactsEditorField? {
        switch self {
        case .aliasTooLong: .alias
        case .relationshipTooLong: .relationship
        case .noteTooLong: .note
        case let .invalidCharacters(field): field
        default: nil
        }
    }

    /// An informational line (not drawn in the danger colour).
    public var isInformational: Bool {
        switch self {
        case .alreadySaved, .conflictUpdated: true
        default: false
        }
    }

    static func tooLong(_ field: PersonalContactsEditorField) -> PersonalContactsNotice {
        switch field {
        case .alias: .aliasTooLong
        case .relationship: .relationshipTooLong
        case .note: .noteTooLong
        }
    }
}

/// What Save sends: a new contact's values, or a tri-state patch.
public enum PersonalContactsEditorPlan: Equatable, Sendable {
    case create(alias: String?, relationship: String?, note: String?)
    case update(alias: PersonalContactsFieldEdit, relationship: PersonalContactsFieldEdit,
                note: PersonalContactsFieldEdit)
}

public enum PersonalContactsEditor {
    /// Turns the typed boxes into a create (no baseline) or a patch against
    /// the saved contact. The first failing box, in form order, stops it.
    /// Saving a new contact with every box blank is allowed (the person
    /// alone is worth saving); an update with nothing changed is not.
    public static func plan(_ fields: PersonalContactsEditorFields,
                            baseline: PersonalContactsEditorBaseline?,
                            sanitize: PersonalContactsSanitizer) -> Result<PersonalContactsEditorPlan, PersonalContactsNotice> {
        var values = [PersonalContactsEditorField: String?]()
        for field in PersonalContactsEditorField.allCases {
            switch sanitize(fields[field], field) {
            case let .value(value): values[field] = value
            case .tooLong: return .failure(.tooLong(field))
            case .invalidCharacters: return .failure(.invalidCharacters(field))
            }
        }
        let alias = values[.alias] ?? nil
        let relationship = values[.relationship] ?? nil
        let note = values[.note] ?? nil
        guard let baseline else {
            return .success(.create(alias: alias, relationship: relationship, note: note))
        }
        let edits = (edit(alias, baseline.alias), edit(relationship, baseline.relationship), edit(note, baseline.note))
        guard edits.0 != .unchanged || edits.1 != .unchanged || edits.2 != .unchanged else {
            return .failure(.noChanges)
        }
        return .success(.update(alias: edits.0, relationship: edits.1, note: edits.2))
    }

    /// Whether the boxes differ from the saved values as typed (for enabling
    /// Save). Whitespace-only edits still enable it; `plan` then says
    /// "Make a change before saving." when they sanitize to the same value.
    public static func isDirty(_ fields: PersonalContactsEditorFields,
                               baseline: PersonalContactsEditorBaseline?) -> Bool {
        guard let baseline else { return true }
        return PersonalContactsEditorField.allCases.contains { fields[$0] != (baseline[$0] ?? "") }
    }

    static func edit(_ value: String?, _ saved: String?) -> PersonalContactsFieldEdit {
        if value == saved { return .unchanged }
        guard let value else { return .clear }
        return .set(value)
    }
}
