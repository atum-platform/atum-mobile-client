import AtumChat
import Foundation

/// REL-DEL: the deletion wording the owner delegated on 1 Dec 2026 ("go with
/// your recommendations on all"). The design export carries seven deletion
/// keys marked as awaiting legal review (atum-desktop
/// `apps/desktop/src/matrix/mobile-copy.ts`, the note above
/// `deletionTimeline`). Four were checked against what the server does
/// (atum-platform `spec/account-deletion/v1` §4–§5 and the D1 profile) and
/// are approved as exported. Three understate what deletion does, so the
/// phone words them here until the next `export:mobile` carries this text
/// (docs/plans/rel-del-copy.md has the keys and all five locales).
///
/// Unlike other pending copy, these **override** the export: the exported
/// value is the pre-approval draft. Remove an entry once the pin carries
/// the same words. Nothing here is hand-edited into `ios/Vendor/AtumDesign`.
public enum AccountDeletionPendingCopy {
    public enum Key: String, CaseIterable, Sendable {
        case help
        case confirmBody
        case deletedDetail

        /// The export key this text replaces.
        public var exportKey: String {
            switch self {
            case .help: "src.matrix.mobile-copy.mobilePhoneCopy.deletionHelp"
            case .confirmBody: "src.matrix.mobile-copy.mobilePhoneCopy.deletionConfirmBody"
            case .deletedDetail: "src.matrix.mobile-device-copy.mobileDeviceCopy.deletionRows0Detail"
            }
        }
    }

    /// The four legal-review keys approved as exported (no override).
    public static let approvedAsExported = [
        "src.matrix.mobile-device-copy.mobileDeviceCopy.deletionRows1Detail",
        "src.matrix.mobile-device-copy.mobileDeviceCopy.deletionRows2Detail",
        "src.matrix.mobile-copy.mobilePhoneCopy.deletionRefundEligible",
        "src.matrix.mobile-copy.mobilePhoneCopy.deletionRefundAction",
    ]

    public static let locales = ["en", "ja", "vi", "zh", "zh-Hant"]

    private static let tables: [String: [Key: String]] = AtumCopyTable.load(
        named: "AccountDeletionPendingCopy", bundle: AtumCopyTable.nativeAPIBundle
    ).byLocale()

    /// The approved text in `locale` (English for a locale without a table).
    public static func text(_ key: Key, locale: String) -> String {
        tables[locale]?[key] ?? tables["en"]?[key] ?? key.rawValue
    }

    /// The override for an export key, if this file owns it.
    public static func override(exportKey: String, locale: String) -> String? {
        Key.allCases.first { $0.exportKey == exportKey }.map { text($0, locale: locale) }
    }
}
