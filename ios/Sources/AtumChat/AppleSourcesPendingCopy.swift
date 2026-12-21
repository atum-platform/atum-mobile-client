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

    static let tables: [String: [Key: String]] = AtumCopyTable.load(
        named: "AppleSourcesPendingCopy", bundle: AtumCopyTable.resourceBundle
    ).byLocale(including: [
        .consentWithdraw: [
            "en": "Turn this off anytime in Settings › Connections. You can also manage access in iOS Settings.",
            "vi": "Tắt bất cứ lúc nào trong Cài đặt › Kết nối. Bạn cũng có thể quản lý quyền truy cập trong Cài đặt iOS.",
            "ja": "設定 › 接続からいつでもオフにできます。iOS の設定でもアクセスを管理できます。",
            "zh": "随时可在“设置 › 连接”中关闭，也可以在 iOS 设置中管理访问权限。",
            "zh-Hant": "隨時可在「設定 › 連接」中關閉，也可以在 iOS 設定中管理存取權限。",
        ],
    ])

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
