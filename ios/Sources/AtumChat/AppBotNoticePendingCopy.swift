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
    static let tables: [String: [Key: String]] = AtumCopyTable.load(
        named: "AppBotNoticePendingCopy", bundle: AtumCopyTable.resourceBundle
    ).byLocale()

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
