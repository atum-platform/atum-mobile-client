import Foundation

/// REQ-APPLE-INTEGRATIONS-01 Wave 3 (S4u): the iPhone's Apple Calendar,
/// Reminders and Contacts words, Neon's locked C0 copy (2026-12-13) verbatim
/// in five locales, until the Desktop export pins the
/// `shared.matrix-phone-apple-sources-copy.copy.*` keys. Then the pinned
/// value wins (`text(_:locale:exported:)`). Nothing here is hand-edited into
/// `ios/Vendor/AtumDesign`.
///
/// Only `cardDenied` takes an argument (`%1$@`, the localized source title
/// from `row.*.title`); ja, zh and zh-Hant deliberately have no space around
/// it. Phone and email labels come from `CNLabeledValue.localizedString(forLabel:)`
/// and the add-more-contacts control is the system `ContactAccessButton`, so
/// neither has copy here.
public enum AppleSourcesPendingCopy {
    public enum Key: String, CaseIterable, Sendable {
        // Section B: Settings › Connections › Apple on this iPhone.
        case sectionTitle
        case sectionFooter
        case rowCalendarTitle = "row.calendar.title"
        case rowCalendarLine = "row.calendar.line"
        case rowRemindersTitle = "row.reminders.title"
        case rowRemindersLine = "row.reminders.line"
        case rowContactsTitle = "row.contacts.title"
        case rowContactsLine = "row.contacts.line"
        case stateOff = "state.off"
        case stateOn = "state.on"
        case stateNeedsPermission = "state.needsPermission"
        case stateLimited = "state.limited"
        case stateRestricted = "state.restricted"
        case actionOpenSettings = "action.openSettings"
        case a11ySwitchHint = "a11y.switchHint"
        // Section C: Pre-transmission disclosure and consent sheet.
        case consentCalendarTitle = "consent.calendar.title"
        case consentCalendarBody = "consent.calendar.body"
        case consentRemindersTitle = "consent.reminders.title"
        case consentRemindersBody = "consent.reminders.body"
        case consentContactsTitle = "consent.contacts.title"
        case consentContactsBody = "consent.contacts.body"
        case consentRetention = "consent.retention"
        case consentScope = "consent.scope"
        case consentWithdraw = "consent.withdraw"
        case consentAllow = "consent.allow"
        case consentNotNow = "consent.notNow"
        case consentNeedsAIConsent = "consent.needsAIConsent"
        // Section D: In-chat contextual card.
        case cardCalendarTitle = "card.calendar.title"
        case cardCalendarBody = "card.calendar.body"
        case cardRemindersTitle = "card.reminders.title"
        case cardRemindersBody = "card.reminders.body"
        case cardContactsTitle = "card.contacts.title"
        case cardContactsBody = "card.contacts.body"
        case cardAllow = "card.allow"
        case cardNotNow = "card.notNow"
        case cardDenied = "card.denied"
        case cardExpired = "card.expired"
        // Section E: Exact-preview confirm sheet.
        case confirmTitleCreateEvent = "confirm.title.createEvent"
        case confirmTitleCreateReminder = "confirm.title.createReminder"
        case confirmTitleCompleteReminder = "confirm.title.completeReminder"
        case confirmTitleUpdateEvent = "confirm.title.updateEvent"
        case fieldTitle = "field.title"
        case fieldWhen = "field.when"
        case fieldAllDay = "field.allDay"
        case fieldDue = "field.due"
        case fieldRepeat = "field.repeat"
        case fieldLocation = "field.location"
        case fieldNotes = "field.notes"
        case fieldDestination = "field.destination"
        case repeatDaily = "repeat.daily"
        case repeatWeekly = "repeat.weekly"
        case repeatMonthly = "repeat.monthly"
        case repeatYearly = "repeat.yearly"
        case reasonExternalContent = "reason.externalContent"
        case reasonDestinationUnverified = "reason.destinationUnverified"
        case reasonDestinationShared = "reason.destinationShared"
        case confirmSave = "confirm.save"
        case confirmCancel = "confirm.cancel"
        case confirmTimedOut = "confirm.timedOut"
        // Section F: Local contact picker.
        case pickerTitle = "picker.title"
        case pickerBody = "picker.body"
        case pickerChooseNumber = "picker.chooseNumber"
        case pickerChooseEmail = "picker.chooseEmail"
        case pickerNoneOfThese = "picker.noneOfThese"
        case pickerLimitedFooter = "picker.limitedFooter"
        // Section G: On-device confirmations.
        case addedCalendar = "added.calendar"
        case addedReminders = "added.reminders"
        case completedReminder = "completed.reminder"
        // Section H: On-device error and denial lines.
        case errorOsDeniedCalendar = "error.osDenied.calendar"
        case errorOsDeniedReminders = "error.osDenied.reminders"
        case errorOsDeniedContacts = "error.osDenied.contacts"
        case errorRestricted = "error.restricted"
        case errorUnavailable = "error.unavailable"
        case errorNotNowSuppressed = "error.notNowSuppressed"

        public static let namespace = "shared.matrix-phone-apple-sources-copy.copy."
        public var exportKey: String { Self.namespace + rawValue }
    }

    public static let locales = ["en", "vi", "ja", "zh", "zh-Hant"]

    /// The one substitution token (`cardDenied`).
    public static let sourceToken = "%1$@"

    static let tables: [String: [Key: String]] = [
        "en": [
            .sectionTitle: "Apple on this iPhone",
            .sectionFooter: "What your assistant reads on this iPhone is sent through OpenRouter to its AI provider and stays in chat history.",
            .rowCalendarTitle: "Calendar",
            .rowCalendarLine: "Check your schedule and add events.",
            .rowRemindersTitle: "Reminders",
            .rowRemindersLine: "Check, add, and complete reminders.",
            .rowContactsTitle: "Contacts",
            .rowContactsLine: "Look up phone numbers and emails.",
            .stateOff: "Off",
            .stateOn: "On",
            .stateNeedsPermission: "Needs permission",
            .stateLimited: "Limited access",
            .stateRestricted: "Restricted",
            .actionOpenSettings: "Open Settings",
            .a11ySwitchHint: "Turns assistant access on or off for this source on this iPhone.",
            .consentCalendarTitle: "Allow Calendar on this iPhone?",
            .consentCalendarBody: "When you ask, Atum reads your calendar events on this iPhone and sends them through OpenRouter to your assistant’s AI provider. Your assistant can also add events you ask for.",
            .consentRemindersTitle: "Allow Reminders on this iPhone?",
            .consentRemindersBody: "When you ask, Atum reads your reminders on this iPhone and sends them through OpenRouter to your assistant’s AI provider. Your assistant can also add or complete reminders you ask for.",
            .consentContactsTitle: "Allow Contacts on this iPhone?",
            .consentContactsBody: "When you ask, Atum searches names, organizations, phone numbers, and emails on this iPhone and sends only the match you need through OpenRouter to your assistant’s AI provider. Contact notes are never read.",
            .consentRetention: "Details your assistant reads stay in your chat history.",
            .consentScope: "Used only while Atum is open on this iPhone when you ask—never in scheduled runs.",
            .consentWithdraw: "Turn this off anytime in Settings › Connections. You can also manage access in iOS Settings.",
            .consentAllow: "Allow",
            .consentNotNow: "Not now",
            .consentNeedsAIConsent: "Allow third-party AI for assistants first so your assistant can answer using data from this iPhone.",
            .cardCalendarTitle: "Allow Calendar on this iPhone?",
            .cardCalendarBody: "Your assistant wants to use Calendar on this iPhone. What it reads goes through OpenRouter to its AI provider and stays in chat history.",
            .cardRemindersTitle: "Allow Reminders on this iPhone?",
            .cardRemindersBody: "Your assistant wants to use Reminders on this iPhone. What it reads goes through OpenRouter to its AI provider and stays in chat history.",
            .cardContactsTitle: "Allow Contacts on this iPhone?",
            .cardContactsBody: "Your assistant wants to look up a contact on this iPhone. Only the match you need goes through OpenRouter to its AI provider and stays in chat history.",
            .cardAllow: "Allow",
            .cardNotNow: "Not now",
            .cardDenied: "%1$@ is turned off for Atum in iOS Settings.",
            .cardExpired: "This request timed out. Ask your assistant again when you’re ready.",
            .confirmTitleCreateEvent: "Add event to Calendar?",
            .confirmTitleCreateReminder: "Add to Reminders?",
            .confirmTitleCompleteReminder: "Mark reminder completed?",
            .confirmTitleUpdateEvent: "Update event in Calendar?",
            .fieldTitle: "Title",
            .fieldWhen: "When",
            .fieldAllDay: "All day",
            .fieldDue: "Due",
            .fieldRepeat: "Repeat",
            .fieldLocation: "Location",
            .fieldNotes: "Notes",
            .fieldDestination: "Save to",
            .repeatDaily: "Every day",
            .repeatWeekly: "Every week",
            .repeatMonthly: "Every month",
            .repeatYearly: "Every year",
            .reasonExternalContent: "Your assistant read content from another source in this conversation. Review the details before saving.",
            .reasonDestinationUnverified: "Atum can’t confirm whether this calendar or list is private. Review the details before saving.",
            .reasonDestinationShared: "This calendar or list is shared with other people. Review the details before saving.",
            .confirmSave: "Save",
            .confirmCancel: "Cancel",
            .confirmTimedOut: "This confirmation timed out. Nothing was saved—ask your assistant again when you’re ready.",
            .pickerTitle: "Choose a contact",
            .pickerBody: "Only the detail you choose is sent to your assistant. Other matches stay on this iPhone.",
            .pickerChooseNumber: "Choose a phone number",
            .pickerChooseEmail: "Choose an email",
            .pickerNoneOfThese: "None of these",
            .pickerLimitedFooter: "Atum can only see the contacts you shared. Add more contacts if the person you want isn’t listed.",
            .addedCalendar: "Added to Calendar",
            .addedReminders: "Added to Reminders",
            .completedReminder: "Marked completed in Reminders",
            .errorOsDeniedCalendar: "Calendar access is turned off for Atum in iOS Settings.",
            .errorOsDeniedReminders: "Reminders access is turned off for Atum in iOS Settings.",
            .errorOsDeniedContacts: "Contacts access is turned off for Atum in iOS Settings.",
            .errorRestricted: "Access is restricted on this iPhone by Screen Time or device management.",
            .errorUnavailable: "Couldn’t reach this source on this iPhone right now. Try again in a moment.",
            .errorNotNowSuppressed: "You chose Not now for this source. You can turn it on anytime in Settings › Connections.",
        ],
        "vi": [
            .sectionTitle: "Apple trên iPhone này",
            .sectionFooter: "Nội dung trợ lý đọc trên iPhone này được gửi qua OpenRouter đến nhà cung cấp AI của trợ lý và lưu trong lịch sử trò chuyện.",
            .rowCalendarTitle: "Lịch",
            .rowCalendarLine: "Xem lịch trình và thêm sự kiện.",
            .rowRemindersTitle: "Lời nhắc",
            .rowRemindersLine: "Xem, thêm và đánh dấu xong lời nhắc.",
            .rowContactsTitle: "Danh bạ",
            .rowContactsLine: "Tìm số điện thoại và email.",
            .stateOff: "Đang tắt",
            .stateOn: "Đang bật",
            .stateNeedsPermission: "Cần cấp quyền",
            .stateLimited: "Quyền truy cập giới hạn",
            .stateRestricted: "Bị hạn chế",
            .actionOpenSettings: "Mở Cài đặt",
            .a11ySwitchHint: "Bật hoặc tắt quyền truy cập của trợ lý cho nguồn này trên iPhone này.",
            .consentCalendarTitle: "Cho phép dùng Lịch trên iPhone này?",
            .consentCalendarBody: "Khi bạn nhờ, Atum đọc các sự kiện lịch trên iPhone này và gửi qua OpenRouter đến nhà cung cấp AI của trợ lý. Trợ lý cũng có thể thêm sự kiện theo yêu cầu của bạn.",
            .consentRemindersTitle: "Cho phép dùng Lời nhắc trên iPhone này?",
            .consentRemindersBody: "Khi bạn nhờ, Atum đọc lời nhắc trên iPhone này và gửi qua OpenRouter đến nhà cung cấp AI của trợ lý. Trợ lý cũng có thể thêm hoặc đánh dấu xong lời nhắc theo yêu cầu của bạn.",
            .consentContactsTitle: "Cho phép dùng Danh bạ trên iPhone này?",
            .consentContactsBody: "Khi bạn nhờ, Atum tìm tên, tổ chức, số điện thoại và email trên iPhone này và chỉ gửi thông tin khớp bạn cần qua OpenRouter đến nhà cung cấp AI của trợ lý. Ghi chú danh bạ không bao giờ được đọc.",
            .consentRetention: "Thông tin trợ lý đọc được sẽ lưu trong lịch sử trò chuyện của bạn.",
            .consentScope: "Chỉ dùng khi bạn mở Atum trên iPhone này và hỏi trợ lý—không bao giờ dùng trong việc định kỳ.",
            .consentWithdraw: "Tắt bất cứ lúc nào trong Cài đặt › Kết nối. Bạn cũng có thể quản lý quyền truy cập trong Cài đặt iOS.",
            .consentAllow: "Cho phép",
            .consentNotNow: "Để sau",
            .consentNeedsAIConsent: "Hãy cho phép AI bên thứ ba cho trợ lý trước để trợ lý có thể trả lời bằng dữ liệu trên iPhone này.",
            .cardCalendarTitle: "Cho phép dùng Lịch trên iPhone này?",
            .cardCalendarBody: "Trợ lý muốn dùng Lịch trên iPhone này. Nội dung đọc được sẽ qua OpenRouter đến nhà cung cấp AI của trợ lý và lưu trong lịch sử trò chuyện.",
            .cardRemindersTitle: "Cho phép dùng Lời nhắc trên iPhone này?",
            .cardRemindersBody: "Trợ lý muốn dùng Lời nhắc trên iPhone này. Nội dung đọc được sẽ qua OpenRouter đến nhà cung cấp AI của trợ lý và lưu trong lịch sử trò chuyện.",
            .cardContactsTitle: "Cho phép dùng Danh bạ trên iPhone này?",
            .cardContactsBody: "Trợ lý muốn tìm liên hệ trên iPhone này. Chỉ thông tin khớp bạn cần mới qua OpenRouter đến nhà cung cấp AI của trợ lý và lưu trong lịch sử trò chuyện.",
            .cardAllow: "Cho phép",
            .cardNotNow: "Để sau",
            .cardDenied: "%1$@ đang tắt với Atum trong Cài đặt iOS.",
            .cardExpired: "Yêu cầu này đã hết thời gian chờ. Hãy hỏi lại trợ lý khi bạn sẵn sàng.",
            .confirmTitleCreateEvent: "Thêm sự kiện vào Lịch?",
            .confirmTitleCreateReminder: "Thêm vào Lời nhắc?",
            .confirmTitleCompleteReminder: "Đánh dấu xong lời nhắc?",
            .confirmTitleUpdateEvent: "Cập nhật sự kiện trong Lịch?",
            .fieldTitle: "Tên",
            .fieldWhen: "Thời gian",
            .fieldAllDay: "Cả ngày",
            .fieldDue: "Hạn",
            .fieldRepeat: "Lặp lại",
            .fieldLocation: "Địa điểm",
            .fieldNotes: "Ghi chú",
            .fieldDestination: "Lưu vào",
            .repeatDaily: "Hằng ngày",
            .repeatWeekly: "Hằng tuần",
            .repeatMonthly: "Hằng tháng",
            .repeatYearly: "Hằng năm",
            .reasonExternalContent: "Trợ lý vừa đọc nội dung từ nguồn bên ngoài trong cuộc trò chuyện này. Hãy xem lại thông tin trước khi lưu.",
            .reasonDestinationUnverified: "Atum chưa xác minh được lịch hoặc danh sách này có riêng tư hay không. Hãy xem lại thông tin trước khi lưu.",
            .reasonDestinationShared: "Lịch hoặc danh sách này đang chia sẻ với người khác. Hãy xem lại thông tin trước khi lưu.",
            .confirmSave: "Lưu",
            .confirmCancel: "Hủy",
            .confirmTimedOut: "Xác nhận này đã hết thời gian chờ. Chưa có gì được lưu—hãy hỏi lại trợ lý khi bạn sẵn sàng.",
            .pickerTitle: "Chọn liên hệ",
            .pickerBody: "Chỉ thông tin bạn chọn mới được gửi cho trợ lý. Các liên hệ khớp khác vẫn ở lại trên iPhone này.",
            .pickerChooseNumber: "Chọn số điện thoại",
            .pickerChooseEmail: "Chọn email",
            .pickerNoneOfThese: "Không phải các mục này",
            .pickerLimitedFooter: "Atum chỉ thấy các liên hệ bạn đã chia sẻ. Hãy thêm liên hệ nếu không thấy người bạn cần.",
            .addedCalendar: "Đã thêm vào Lịch",
            .addedReminders: "Đã thêm vào Lời nhắc",
            .completedReminder: "Đã đánh dấu xong trong Lời nhắc",
            .errorOsDeniedCalendar: "Quyền truy cập Lịch đang tắt với Atum trong Cài đặt iOS.",
            .errorOsDeniedReminders: "Quyền truy cập Lời nhắc đang tắt với Atum trong Cài đặt iOS.",
            .errorOsDeniedContacts: "Quyền truy cập Danh bạ đang tắt với Atum trong Cài đặt iOS.",
            .errorRestricted: "Quyền truy cập bị hạn chế trên iPhone này do Thời gian sử dụng hoặc quản lý thiết bị.",
            .errorUnavailable: "Hiện chưa truy cập được nguồn này trên iPhone này. Hãy thử lại sau giây lát.",
            .errorNotNowSuppressed: "Bạn đã chọn Để sau cho nguồn này. Bạn có thể bật lại bất cứ lúc nào trong Cài đặt › Kết nối.",
        ],
        "ja": [
            .sectionTitle: "この iPhone の Apple",
            .sectionFooter: "この iPhone でアシスタントが読み取った内容は、OpenRouter を通じて AI プロバイダーに送られ、チャット履歴に残ります。",
            .rowCalendarTitle: "カレンダー",
            .rowCalendarLine: "予定の確認と追加。",
            .rowRemindersTitle: "リマインダー",
            .rowRemindersLine: "リマインダーの確認・追加・完了。",
            .rowContactsTitle: "連絡先",
            .rowContactsLine: "電話番号とメールアドレスの検索。",
            .stateOff: "オフ",
            .stateOn: "オン",
            .stateNeedsPermission: "許可が必要",
            .stateLimited: "限定的なアクセス",
            .stateRestricted: "制限されています",
            .actionOpenSettings: "設定を開く",
            .a11ySwitchHint: "この iPhone でのアシスタントのアクセスをオンまたはオフにします。",
            .consentCalendarTitle: "この iPhone のカレンダーを許可しますか？",
            .consentCalendarBody: "頼んだときに、Atum はこの iPhone のカレンダーの予定を読み取り、OpenRouter を通じてアシスタントの AI プロバイダーに送ります。頼んだ予定の追加もできます。",
            .consentRemindersTitle: "この iPhone のリマインダーを許可しますか？",
            .consentRemindersBody: "頼んだときに、Atum はこの iPhone のリマインダーを読み取り、OpenRouter を通じてアシスタントの AI プロバイダーに送ります。頼んだリマインダーの追加や完了もできます。",
            .consentContactsTitle: "この iPhone の連絡先を許可しますか？",
            .consentContactsBody: "頼んだときに、Atum はこの iPhone の名前、組織、電話番号、メールアドレスを検索し、必要な一致結果だけを OpenRouter を通じてアシスタントの AI プロバイダーに送ります。連絡先のメモは読み取りません。",
            .consentRetention: "アシスタントが読み取った内容はチャット履歴に残ります。",
            .consentScope: "この iPhone で Atum を開いて頼んだときだけ使用され、定期タスクでは使われません。",
            .consentWithdraw: "設定 › 接続からいつでもオフにできます。iOS の設定でもアクセスを管理できます。",
            .consentAllow: "許可",
            .consentNotNow: "あとで",
            .consentNeedsAIConsent: "この iPhone のデータを使ってアシスタントが応答できるよう、先にアシスタントの第三者 AI を許可してください。",
            .cardCalendarTitle: "この iPhone のカレンダーを許可しますか？",
            .cardCalendarBody: "アシスタントがこの iPhone のカレンダーを使おうとしています。読み取った内容は OpenRouter を通じて AI プロバイダーに送られ、チャット履歴に残ります。",
            .cardRemindersTitle: "この iPhone のリマインダーを許可しますか？",
            .cardRemindersBody: "アシスタントがこの iPhone のリマインダーを使おうとしています。読み取った内容は OpenRouter を通じて AI プロバイダーに送られ、チャット履歴に残ります。",
            .cardContactsTitle: "この iPhone の連絡先を許可しますか？",
            .cardContactsBody: "アシスタントがこの iPhone の連絡先を検索しようとしています。必要な一致結果だけが OpenRouter を通じて AI プロバイダーに送られ、チャット履歴に残ります。",
            .cardAllow: "許可",
            .cardNotNow: "あとで",
            .cardDenied: "iOS の設定で Atum の%1$@がオフになっています。",
            .cardExpired: "このリクエストはタイムアウトしました。準備ができたらもう一度アシスタントに頼んでください。",
            .confirmTitleCreateEvent: "カレンダーに予定を追加しますか？",
            .confirmTitleCreateReminder: "リマインダーに追加しますか？",
            .confirmTitleCompleteReminder: "リマインダーを完了にしますか？",
            .confirmTitleUpdateEvent: "カレンダーの予定を更新しますか？",
            .fieldTitle: "タイトル",
            .fieldWhen: "日時",
            .fieldAllDay: "終日",
            .fieldDue: "期限",
            .fieldRepeat: "繰り返し",
            .fieldLocation: "場所",
            .fieldNotes: "メモ",
            .fieldDestination: "保存先",
            .repeatDaily: "毎日",
            .repeatWeekly: "毎週",
            .repeatMonthly: "毎月",
            .repeatYearly: "毎年",
            .reasonExternalContent: "この会話でアシスタントが外部の内容を読み取りました。保存前に詳細を確認してください。",
            .reasonDestinationUnverified: "このカレンダーまたはリストが非公開かどうか確認できませんでした。保存前に詳細を確認してください。",
            .reasonDestinationShared: "このカレンダーまたはリストは他の人と共有されています。保存前に詳細を確認してください。",
            .confirmSave: "保存",
            .confirmCancel: "キャンセル",
            .confirmTimedOut: "確認がタイムアウトしました。何も保存されていません—準備ができたらもう一度アシスタントに頼んでください。",
            .pickerTitle: "連絡先を選択",
            .pickerBody: "選んだ情報だけがアシスタントに送られます。他の一致候補はこの iPhone に残ります。",
            .pickerChooseNumber: "電話番号を選択",
            .pickerChooseEmail: "メールアドレスを選択",
            .pickerNoneOfThese: "どれでもない",
            .pickerLimitedFooter: "Atum は共有された連絡先だけを確認できます。探している相手が表示されない場合は、連絡先を追加してください。",
            .addedCalendar: "カレンダーに追加しました",
            .addedReminders: "リマインダーに追加しました",
            .completedReminder: "リマインダーを完了にしました",
            .errorOsDeniedCalendar: "iOS の設定で Atum のカレンダーへのアクセスがオフになっています。",
            .errorOsDeniedReminders: "iOS の設定で Atum のリマインダーへのアクセスがオフになっています。",
            .errorOsDeniedContacts: "iOS の設定で Atum の連絡先へのアクセスがオフになっています。",
            .errorRestricted: "この iPhone ではスクリーンタイムまたはデバイス管理によりアクセスが制限されています。",
            .errorUnavailable: "いまこの iPhone でこのソースにアクセスできませんでした。しばらくしてからもう一度お試しください。",
            .errorNotNowSuppressed: "このソースは「あとで」を選んでいます。設定 › 接続からいつでもオンにできます。",
        ],
        "zh": [
            .sectionTitle: "这台 iPhone 上的 Apple",
            .sectionFooter: "助手在这台 iPhone 上读取的内容会通过 OpenRouter 发送给其 AI 提供商，并保留在聊天记录中。",
            .rowCalendarTitle: "日历",
            .rowCalendarLine: "查看日程并添加事件。",
            .rowRemindersTitle: "提醒事项",
            .rowRemindersLine: "查看、添加和完成提醒事项。",
            .rowContactsTitle: "通讯录",
            .rowContactsLine: "查找电话号码和电子邮件。",
            .stateOff: "已关闭",
            .stateOn: "已开启",
            .stateNeedsPermission: "需要权限",
            .stateLimited: "受限访问",
            .stateRestricted: "已受限制",
            .actionOpenSettings: "打开设置",
            .a11ySwitchHint: "开启或关闭助手在这台 iPhone 上对此来源的访问。",
            .consentCalendarTitle: "允许在这台 iPhone 上使用日历？",
            .consentCalendarBody: "当你提问时，Atum 会读取这台 iPhone 上的日历日程，并通过 OpenRouter 发送给助手的 AI 提供商。助手也可以按你的要求添加日程。",
            .consentRemindersTitle: "允许在这台 iPhone 上使用提醒事项？",
            .consentRemindersBody: "当你提问时，Atum 会读取这台 iPhone 上的提醒事项，并通过 OpenRouter 发送给助手的 AI 提供商。助手也可以按你的要求添加或完成提醒事项。",
            .consentContactsTitle: "允许在这台 iPhone 上使用通讯录？",
            .consentContactsBody: "当你提问时，Atum 会在你这台 iPhone 上搜索姓名、组织、电话号码和电子邮件，并仅将你需要的匹配结果通过 OpenRouter 发送给助手的 AI 提供商。通讯录备注绝不会被读取。",
            .consentRetention: "助手读取的内容会保留在你的聊天记录中。",
            .consentScope: "仅在你打开这台 iPhone 上的 Atum 并提问时使用，绝不用于定时任务。",
            .consentWithdraw: "随时可在“设置 › 连接”中关闭，也可以在 iOS 设置中管理访问权限。",
            .consentAllow: "允许",
            .consentNotNow: "暂不",
            .consentNeedsAIConsent: "请先允许助手使用第三方 AI，这样助手才能结合这台 iPhone 上的数据回答你。",
            .cardCalendarTitle: "允许在这台 iPhone 上使用日历？",
            .cardCalendarBody: "助手想要使用这台 iPhone 上的日历。读取的内容会通过 OpenRouter 发送给其 AI 提供商，并保留在聊天记录中。",
            .cardRemindersTitle: "允许在这台 iPhone 上使用提醒事项？",
            .cardRemindersBody: "助手想要使用这台 iPhone 上的提醒事项。读取的内容会通过 OpenRouter 发送给其 AI 提供商，并保留在聊天记录中。",
            .cardContactsTitle: "允许在这台 iPhone 上使用通讯录？",
            .cardContactsBody: "助手想要在这台 iPhone 上查找联系人。只有你需要的匹配结果会通过 OpenRouter 发送给其 AI 提供商，并保留在聊天记录中。",
            .cardAllow: "允许",
            .cardNotNow: "暂不",
            .cardDenied: "%1$@已在 iOS 设置中对 Atum 关闭。",
            .cardExpired: "此请求已超时。准备好后再向助手提问。",
            .confirmTitleCreateEvent: "添加日程到日历？",
            .confirmTitleCreateReminder: "添加到提醒事项？",
            .confirmTitleCompleteReminder: "将提醒标记为已完成？",
            .confirmTitleUpdateEvent: "更新日历中的日程？",
            .fieldTitle: "标题",
            .fieldWhen: "时间",
            .fieldAllDay: "全天",
            .fieldDue: "到期时间",
            .fieldRepeat: "重复",
            .fieldLocation: "地点",
            .fieldNotes: "备注",
            .fieldDestination: "保存到",
            .repeatDaily: "每天",
            .repeatWeekly: "每周",
            .repeatMonthly: "每月",
            .repeatYearly: "每年",
            .reasonExternalContent: "助手在此对话中读取了来自其他来源的内容。保存前请核对详细信息。",
            .reasonDestinationUnverified: "Atum 无法确认此日历或列表是否为私人专用。保存前请核对详细信息。",
            .reasonDestinationShared: "此日历或列表已与他人共享。保存前请核对详细信息。",
            .confirmSave: "保存",
            .confirmCancel: "取消",
            .confirmTimedOut: "此确认已超时，未保存任何内容。准备好后再向助手提问。",
            .pickerTitle: "选择联系人",
            .pickerBody: "只有你选择的这项信息会发送给助手，其他匹配结果会留在这台 iPhone 上。",
            .pickerChooseNumber: "选择电话号码",
            .pickerChooseEmail: "选择电子邮件",
            .pickerNoneOfThese: "都不是",
            .pickerLimitedFooter: "Atum 只能看到你共享的联系人。如果列表里没有你要找的人，可以添加更多联系人。",
            .addedCalendar: "已添加到日历",
            .addedReminders: "已添加到提醒事项",
            .completedReminder: "已在提醒事项中标记为已完成",
            .errorOsDeniedCalendar: "日历访问权限已在 iOS 设置中对 Atum 关闭。",
            .errorOsDeniedReminders: "提醒事项访问权限已在 iOS 设置中对 Atum 关闭。",
            .errorOsDeniedContacts: "通讯录访问权限已在 iOS 设置中对 Atum 关闭。",
            .errorRestricted: "由于屏幕使用时间或设备管理，这台 iPhone 上的访问已受限制。",
            .errorUnavailable: "暂时无法在这台 iPhone 上访问此来源，请稍后再试。",
            .errorNotNowSuppressed: "你已为此来源选择了“暂不”。随时可在“设置 › 连接”中开启。",
        ],
        "zh-Hant": [
            .sectionTitle: "這台 iPhone 上的 Apple",
            .sectionFooter: "助理在這台 iPhone 上讀取的內容會透過 OpenRouter 傳送給其 AI 供應商，並保留在聊天記錄中。",
            .rowCalendarTitle: "行事曆",
            .rowCalendarLine: "查看行程並新增活動。",
            .rowRemindersTitle: "提醒事項",
            .rowRemindersLine: "查看、新增和完成提醒事項。",
            .rowContactsTitle: "聯絡人",
            .rowContactsLine: "查找電話號碼和電子郵件。",
            .stateOff: "已關閉",
            .stateOn: "已開啟",
            .stateNeedsPermission: "需要權限",
            .stateLimited: "有限存取",
            .stateRestricted: "受到限制",
            .actionOpenSettings: "開啟設定",
            .a11ySwitchHint: "開啟或關閉助理在這台 iPhone 上對此來源的存取。",
            .consentCalendarTitle: "允許在這台 iPhone 上使用行事曆？",
            .consentCalendarBody: "當你提問時，Atum 會讀取這台 iPhone 上的行事曆活動，並透過 OpenRouter 傳送給助理的 AI 供應商。助理也可以按你的要求新增活動。",
            .consentRemindersTitle: "允許在這台 iPhone 上使用提醒事項？",
            .consentRemindersBody: "當你提問時，Atum 會讀取這台 iPhone 上的提醒事項，並透過 OpenRouter 傳送給助理的 AI 供應商。助理也可以按你的要求新增或完成提醒事項。",
            .consentContactsTitle: "允許在這台 iPhone 上使用聯絡人？",
            .consentContactsBody: "當你提問時，Atum 會在你這台 iPhone 上搜尋姓名、組織、電話號碼和電子郵件，並僅將你需要的符合結果透過 OpenRouter 傳送給助理的 AI 供應商。聯絡人備註絕不會被讀取。",
            .consentRetention: "助理讀取的內容會保留在你的聊天記錄中。",
            .consentScope: "僅在你開啟這台 iPhone 上的 Atum 並提問時使用，絕不用於排程任務。",
            .consentWithdraw: "隨時可在「設定 › 連接」中關閉，也可以在 iOS 設定中管理存取權限。",
            .consentAllow: "允許",
            .consentNotNow: "暫不",
            .consentNeedsAIConsent: "請先允許助理使用第三方 AI，這樣助理才能結合這台 iPhone 上的資料回答你。",
            .cardCalendarTitle: "允許在這台 iPhone 上使用行事曆？",
            .cardCalendarBody: "助理想要使用這台 iPhone 上的行事曆。讀取的內容會透過 OpenRouter 傳送給其 AI 供應商，並保留在聊天記錄中。",
            .cardRemindersTitle: "允許在這台 iPhone 上使用提醒事項？",
            .cardRemindersBody: "助理想要使用這台 iPhone 上的提醒事項。讀取的內容會透過 OpenRouter 傳送給其 AI 供應商，並保留在聊天記錄中。",
            .cardContactsTitle: "允許在這台 iPhone 上使用聯絡人？",
            .cardContactsBody: "助理想要在這台 iPhone 上查找聯絡人。只有你需要的符合結果會透過 OpenRouter 傳送給其 AI 供應商，並保留在聊天記錄中。",
            .cardAllow: "允許",
            .cardNotNow: "暫不",
            .cardDenied: "%1$@已在 iOS 設定中對 Atum 關閉。",
            .cardExpired: "此要求已逾時。準備好後再向助理提問。",
            .confirmTitleCreateEvent: "新增活動到行事曆？",
            .confirmTitleCreateReminder: "新增到提醒事項？",
            .confirmTitleCompleteReminder: "將提醒標記為已完成？",
            .confirmTitleUpdateEvent: "更新行事曆中的活動？",
            .fieldTitle: "標題",
            .fieldWhen: "時間",
            .fieldAllDay: "整天",
            .fieldDue: "到期時間",
            .fieldRepeat: "重複",
            .fieldLocation: "地點",
            .fieldNotes: "備註",
            .fieldDestination: "儲存至",
            .repeatDaily: "每天",
            .repeatWeekly: "每週",
            .repeatMonthly: "每月",
            .repeatYearly: "每年",
            .reasonExternalContent: "助理在此對話中讀取了來自其他來源的內容。儲存前請核對詳細資訊。",
            .reasonDestinationUnverified: "Atum 無法確認此行事曆或列表是否為私人專用。儲存前請核對詳細資訊。",
            .reasonDestinationShared: "此行事曆或列表已與他人共享。儲存前請核對詳細資訊。",
            .confirmSave: "儲存",
            .confirmCancel: "取消",
            .confirmTimedOut: "此確認已逾時，未儲存任何內容。準備好後再向助理提問。",
            .pickerTitle: "選擇聯絡人",
            .pickerBody: "只有你選擇的這項資訊會傳送給助理，其他符合結果會留在這台 iPhone 上。",
            .pickerChooseNumber: "選擇電話號碼",
            .pickerChooseEmail: "選擇電子郵件",
            .pickerNoneOfThese: "都不是",
            .pickerLimitedFooter: "Atum 只能看到你分享的聯絡人。如果列表中沒有你要找的人，可以新增更多聯絡人。",
            .addedCalendar: "已新增到行事曆",
            .addedReminders: "已新增到提醒事項",
            .completedReminder: "已在提醒事項中標記為已完成",
            .errorOsDeniedCalendar: "行事曆存取權限已在 iOS 設定中對 Atum 關閉。",
            .errorOsDeniedReminders: "提醒事項存取權限已在 iOS 設定中對 Atum 關閉。",
            .errorOsDeniedContacts: "聯絡人存取權限已在 iOS 設定中對 Atum 關閉。",
            .errorRestricted: "由於螢幕使用時間或裝置管理，這台 iPhone 上的存取已受到限制。",
            .errorUnavailable: "暫時無法在這台 iPhone 上存取此來源，請稍後再試。",
            .errorNotNowSuppressed: "你已為此來源選擇了「暫不」。隨時可在「設定 › 連接」中開啟。",
        ],
    ]

    /// Section A: the three iOS permission purpose strings
    /// (`src.matrix.mobile-copy.mobilePhoneCopy.{calendarsFullAccessUsage,
    /// remindersFullAccessUsage, contactsUsage}`), projected into
    /// `ios/App/InfoPlist.xcstrings` by `scripts/generate-info-plist-localization.py`
    /// and mirrored here so a test can hold the two tables together.
    public static let purposeStrings: [String: [String: String]] = [
        "NSCalendarsFullAccessUsageDescription": [
            "en": "Atum lets your assistant check your calendar and add events only when you ask from this iPhone.",
            "vi": "Atum cho phép trợ lý xem lịch và thêm sự kiện chỉ khi bạn nhờ từ iPhone này.",
            "ja": "この iPhone から頼んだときだけ、Atum のアシスタントがカレンダーを確認し、予定を追加できるようにします。",
            "zh": "仅当你在这台 iPhone 上提问时，Atum 才允许助手查看你的日历并添加日程。",
            "zh-Hant": "僅當你在這台 iPhone 上提問時，Atum 才允許助理查看你的行事曆並新增活動。",
        ],
        "NSRemindersFullAccessUsageDescription": [
            "en": "Atum lets your assistant check, add, and complete reminders only when you ask from this iPhone.",
            "vi": "Atum cho phép trợ lý xem, thêm và đánh dấu xong lời nhắc chỉ khi bạn nhờ từ iPhone này.",
            "ja": "この iPhone から頼んだときだけ、Atum のアシスタントがリマインダーを確認・追加・完了できるようにします。",
            "zh": "仅当你在这台 iPhone 上提问时，Atum 才允许助手查看、添加和完成提醒事项。",
            "zh-Hant": "僅當你在這台 iPhone 上提問時，Atum 才允許助理查看、新增和完成提醒事項。",
        ],
        "NSContactsUsageDescription": [
            "en": "Atum lets your assistant look up a person’s phone number or email in your contacts only when you ask from this iPhone.",
            "vi": "Atum cho phép trợ lý tìm số điện thoại hoặc email của một người trong Danh bạ chỉ khi bạn nhờ từ iPhone này.",
            "ja": "この iPhone から頼んだときだけ、Atum のアシスタントが連絡先から相手の電話番号やメールアドレスを探せるようにします。",
            "zh": "仅当你在这台 iPhone 上提问时，Atum 才允许助手在通讯录中查找对方的电话号码或电子邮件。",
            "zh-Hant": "僅當你在這台 iPhone 上提問時，Atum 才允許助理在聯絡人中查找對方的電話號碼或電子郵件。",
        ],
    ]

    /// The pending value in `locale` (any spelling; English for a locale
    /// without a table).
    public static func text(_ key: Key, locale: String) -> String {
        tables[PhoneApprovalPendingCopy.normalized(locale)]?[key] ?? tables["en"]?[key] ?? key.rawValue
    }

    /// The export's value when it carries the key, else the pending one.
    public static func text(_ key: Key, locale: String, exported: (String) -> String?) -> String {
        if let value = exported(key.exportKey), !value.isEmpty { return value }
        return text(key, locale: locale)
    }

    /// `cardDenied` with the localized source title. `exported` gets the
    /// export key and the title as its one argument (the export's
    /// `{source}`); its value wins when there is one, else the pending
    /// template is filled.
    public static func denied(source: String, locale: String,
                              exported: (_ exportKey: String, _ words: [String]) -> String?) -> String {
        if let value = exported(Key.cardDenied.exportKey, [source]), !value.isEmpty { return value }
        return fill(text(.cardDenied, locale: locale), source: source)
    }

    /// Fills `%1$@` with the localized source title; nothing else changes.
    public static func fill(_ template: String, source: String?) -> String {
        guard let source else { return template }
        return template.replacingOccurrences(of: sourceToken, with: source)
    }

    // MARK: Per-source keys

    public static func rowTitle(_ source: AppleSource) -> Key {
        switch source {
        case .calendar: .rowCalendarTitle
        case .reminders: .rowRemindersTitle
        case .contacts: .rowContactsTitle
        }
    }

    public static func rowLine(_ source: AppleSource) -> Key {
        switch source {
        case .calendar: .rowCalendarLine
        case .reminders: .rowRemindersLine
        case .contacts: .rowContactsLine
        }
    }

    public static func consentTitle(_ source: AppleSource) -> Key {
        switch source {
        case .calendar: .consentCalendarTitle
        case .reminders: .consentRemindersTitle
        case .contacts: .consentContactsTitle
        }
    }

    public static func consentBody(_ source: AppleSource) -> Key {
        switch source {
        case .calendar: .consentCalendarBody
        case .reminders: .consentRemindersBody
        case .contacts: .consentContactsBody
        }
    }

    public static func cardTitle(_ source: AppleSource) -> Key {
        switch source {
        case .calendar: .cardCalendarTitle
        case .reminders: .cardRemindersTitle
        case .contacts: .cardContactsTitle
        }
    }

    public static func cardBody(_ source: AppleSource) -> Key {
        switch source {
        case .calendar: .cardCalendarBody
        case .reminders: .cardRemindersBody
        case .contacts: .cardContactsBody
        }
    }

    public static func osDenied(_ source: AppleSource) -> Key {
        switch source {
        case .calendar: .errorOsDeniedCalendar
        case .reminders: .errorOsDeniedReminders
        case .contacts: .errorOsDeniedContacts
        }
    }

    /// The Settings row's state word.
    public static func state(_ state: AppleSourceUIState) -> Key {
        switch state {
        case .off: .stateOff
        case .on: .stateOn
        case .needsPermission: .stateNeedsPermission
        case .limited: .stateLimited
        case .restricted: .stateRestricted
        }
    }

    public static func repeatRule(_ rule: AppleReminderRepeat) -> Key {
        switch rule {
        case .daily: .repeatDaily
        case .weekly: .repeatWeekly
        case .monthly: .repeatMonthly
        case .yearly: .repeatYearly
        }
    }

    /// The confirm sheet's calm reason line. The engine folds "shared" and
    /// "cannot be shown to be personal" into one reason (G4: iOS has no
    /// sharing indicator), so `reasonDestinationShared` is locked but not
    /// reached on iPhone today. A turn that is not live never reaches the
    /// sheet and `mutation` is Wave 2+: no line for either.
    public static func reason(_ reason: AppleWriteDecision.Reason) -> Key? {
        switch reason {
        case .externalContentRead: .reasonExternalContent
        case .destinationUnverifiedOrShared: .reasonDestinationUnverified
        case .notLiveOwnerTurn, .mutationRequiresConfirm: nil
        }
    }
}
