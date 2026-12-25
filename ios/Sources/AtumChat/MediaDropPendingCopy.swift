import Foundation

/// The chat's drop-target words (REQ-2026-12-06-04 Slice 2): the calm
/// overlay that shows while photos or files are dragged over a chat that
/// can take them.
///
/// PENDING-COPY: the pinned design export does not carry these keys yet.
/// Desktop has no drop overlay copy of its own to export (its drop is a
/// silent highlight), so they are owed to the next `export:mobile` under
/// `mobileChatCopy`. The app asks the pin first; these answer until it
/// carries the keys. The vi, ja, zh and zh-Hant words were written for the
/// phone with the export's own terms ("đính kèm", "添付", "附件") and need
/// copy review. Nothing here is hand-edited into `ios/Vendor/AtumDesign`.
public enum MediaDropPendingCopy {
    public enum Key: String, CaseIterable, Sendable {
        /// The overlay's title.
        case dropToAttach
        /// The overlay's one quiet line under it.
        case dropToAttachHint

        /// The export key the pin will carry.
        public var exportKey: String {
            "src.matrix.mobile-copy.mobileChatCopy." + rawValue
        }
    }

    public static let locales = ["en", "vi", "ja", "zh", "zh-Hant"]

    static let tables: [String: [Key: String]] = AtumCopyTable.load(
        named: "MediaDropPendingCopy", bundle: AtumCopyTable.resourceBundle
    ).byLocale()

    /// The pending value in `locale` (English for a locale without a table).
    public static func text(_ key: Key, locale: String) -> String {
        tables[PhoneApprovalPendingCopy.normalized(locale)]?[key] ?? tables["en"]?[key] ?? key.rawValue
    }
}

/// REQ-BOT-API-PHOTOS-ONLY-01: why an app chat's `+` greys out Files (a Bot
/// API app reads text and photos) or both Photos and Files (a legacy-turn
/// app reads text only). The words are Neon-locked in five locales and are
/// not in the vendored export yet, so they resolve here first; nothing is
/// hand-edited into `ios/Vendor/AtumDesign`.
public enum AppChatMediaPendingCopy {
    public enum Key: String, CaseIterable, Sendable {
        /// A Bot API app chat: Files greyed out, Photos open.
        case readsTextAndPhotos
        /// A legacy-turn (or unresolved) app chat: Photos and Files greyed out.
        case readsTextOnly

        /// The export key the pin will carry.
        public var exportKey: String {
            "src.matrix.mobile-copy.mobileChatCopy.appMedia." + rawValue
        }
    }

    public static let locales = ["en", "vi", "ja", "zh", "zh-Hant"]

    static let tables: [String: [Key: String]] = AtumCopyTable.load(
        named: "AppChatMediaPendingCopy", bundle: AtumCopyTable.resourceBundle
    ).byLocale()

    /// The pending value in `locale` (English for a locale without a table).
    public static func text(_ key: Key, locale: String) -> String {
        tables[PhoneApprovalPendingCopy.normalized(locale)]?[key] ?? tables["en"]?[key] ?? key.rawValue
    }
}
