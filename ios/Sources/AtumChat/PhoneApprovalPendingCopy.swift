import Foundation

/// Words for Settings › Approve on this iPhone (phone approvals slice 2b,
/// `phone-approvals-ux.md` revision 2, §2.6, §2.9, §3.3, §3.6, §3.7).
///
/// PENDING-COPY: none of these keys is in the pinned design export yet
/// (listed in docs/ports/phone-approvals-2b.md). Each key is the proposed
/// export key; the app reads the export first, so the next re-pin replaces a
/// value with no wording change. Sources:
/// - en and vi: the UX document's tables, verbatim.
/// - `desktop.cloud.enrollFailure.offline`: desktop's own five-locale string
///   (atum-desktop `apps/desktop/src/i18n/*.ts`), verbatim.
/// - ja, zh and zh-Hant of the NEW keys, and the three keys marked
///   "phone-proposed": written on the phone, pending desktop's translation.
/// `%1$@` is the one argument.
public enum PhoneApprovalPendingCopy {
    public enum Key: String, CaseIterable, Sendable {
        case settingsTitle = "approvalSettingsTitle"
        case settingsHelp = "approvalSettingsHelp"
        /// "On · since {date}".
        case settingsOn = "approvalSettingsOn"
        case settingsRemove = "approvalSettingsRemove"
        case settingsRemoveTitle = "approvalSettingsRemoveTitle"
        case settingsRemoveConfirm = "approvalSettingsRemoveConfirm"
        case settingsPreferFaceID = "approvalSettingsPreferFaceID"
        case settingsSettingUp = "approvalSettingsSettingUp"
        case enrollCancelled = "approvalEnrollCancelled"
        case enrollNoPrompt = "approvalEnrollNoPrompt"
        case enrollOffline = "enrollFailure.offline"
        case enrollRefused = "approvalEnrollRefused"
        case enrollGeneric = "approvalEnrollGeneric"
        case setUpFaceID = "approvalSetUpFaceID"
        /// Phone-proposed: the iPhone SE wording of `approvalSetUpFaceID`.
        case setUpTouchID = "approvalSetUpTouchID"
        /// Phone-proposed: no biometric enrolled, passcode set.
        case setUpPasscode = "approvalSetUpPasscode"
        case noPasscode = "approvalNoPasscode"
        case noPasscodeHelp = "approvalNoPasscodeHelp"
        case keyMissing = "approvalKeyMissing"
        case keyMissingHelp = "approvalKeyMissingHelp"
        case setUpAgain = "approvalSetUpAgain"
        /// Phone-proposed key name for UX §3.7's enrolment `localizedReason`.
        case enrollReason = "approvalEnrollReason"

        public var exportKey: String {
            self == .enrollOffline ? "desktop.cloud." + rawValue
                : "src.matrix.mobile-device-copy.mobileDeviceCopy." + rawValue
        }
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

    /// `NSFaceIDUsageDescription` (UX §3.7), projected into
    /// `ios/App/InfoPlist.xcstrings` by `scripts/generate-info-plist-localization.py`.
    public static let faceIDUsage: [String: String] = [
        "en": "Atum uses Face ID so only you can approve what your assistants ask to do.",
        "vi": "Atum dùng Face ID để chỉ bạn mới có thể cho phép những việc trợ lý xin làm.",
        "ja": "アシスタントが求める操作をあなただけが許可できるよう、Atum は Face ID を使用します。",
        "zh": "Atum 使用面容 ID，确保只有你能批准助手请求执行的操作。",
        "zh-Hant": "Atum 使用 Face ID，確保只有你能核准助理請求執行的操作。",
    ]

    static let tables: [String: [Key: String]] = AtumCopyTable.load(
        named: "PhoneApprovalPendingCopy", bundle: AtumCopyTable.resourceBundle
    ).byLocale()
}
