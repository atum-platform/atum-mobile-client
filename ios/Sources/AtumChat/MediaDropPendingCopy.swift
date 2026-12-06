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

    static let tables: [String: [Key: String]] = [
        "en": [.dropToAttach: "Drop to attach",
               .dropToAttachHint: "Photos and files are added to your message."],
        "vi": [.dropToAttach: "Thả để đính kèm",
               .dropToAttachHint: "Ảnh và tệp sẽ được thêm vào tin nhắn của bạn."],
        "ja": [.dropToAttach: "ドロップして添付",
               .dropToAttachHint: "写真とファイルがメッセージに追加されます。"],
        "zh": [.dropToAttach: "松手即可添加附件",
               .dropToAttachHint: "照片和文件会添加到你的消息中。"],
        "zh-Hant": [.dropToAttach: "放開即可加入附件",
                    .dropToAttachHint: "照片和檔案會加入你的訊息中。"],
    ]

    /// The pending value in `locale` (English for a locale without a table).
    public static func text(_ key: Key, locale: String) -> String {
        tables[PhoneApprovalPendingCopy.normalized(locale)]?[key] ?? tables["en"]?[key] ?? key.rawValue
    }
}
