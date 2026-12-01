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

    private static let tables: [String: [Key: String]] = [
        "en": [
            .help: "Your account and personal content will be deleted. Some records are kept, as listed below.",
            .confirmBody: "This can’t be undone. You’ll be signed out on all your devices and won’t be able to sign in to this account again. Everything under “To be deleted” will be deleted, and what’s listed under “Retained” is kept as described.",
            .deletedDetail: "Your account, profile and sign-in links; your chats and encrypted key backup on our servers; your Atum Drive files; your assistants with their synced memory and knowledge; your skills, pets and app links; your cloud workspace; your devices and notifications; and usage data linked to you.",
        ],
        "vi": [
            .help: "Tài khoản và nội dung cá nhân của bạn sẽ bị xóa. Một số hồ sơ được giữ lại như liệt kê bên dưới.",
            .confirmBody: "Bạn không thể hoàn tác. Bạn sẽ bị đăng xuất trên mọi thiết bị và không thể đăng nhập lại vào tài khoản này. Mọi mục trong “Nội dung sẽ xóa” sẽ bị xóa, còn các mục trong “Nội dung được giữ” được giữ lại như đã nêu.",
            .deletedDetail: "Tài khoản, hồ sơ và liên kết đăng nhập; cuộc trò chuyện và bản sao lưu khóa mã hóa trên máy chủ; tệp trong Atum Drive; trợ lý cùng bộ nhớ đã đồng bộ và kiến thức của chúng; kỹ năng, thú cưng và liên kết ứng dụng; không gian đám mây; thiết bị và thông báo; và dữ liệu sử dụng gắn với bạn.",
        ],
        "ja": [
            .help: "アカウントと個人コンテンツは削除されます。一部の記録は、下記のとおり保持されます。",
            .confirmBody: "この操作は取り消せません。すべてのデバイスでサインアウトされ、このアカウントには二度とサインインできなくなります。「削除される項目」の内容は削除され、「保持される項目」の内容は記載のとおり保持されます。",
            .deletedDetail: "アカウント、プロフィール、サインイン連携。サーバー上のチャットと暗号化された鍵のバックアップ。Atum Driveのファイル。アシスタントと、同期されたメモリーやナレッジ。スキル、ペット、アプリ連携。クラウドワークスペース。デバイスと通知。あなたに紐づく利用データ。",
        ],
        "zh": [
            .help: "你的账号和个人内容将被删除。部分记录会按下方所列保留。",
            .confirmBody: "此操作无法撤销。你将在所有设备上被退出登录，并且无法再登录此账号。“将删除的内容”中列出的内容将被删除，“保留的内容”中列出的内容会按说明保留。",
            .deletedDetail: "帐户、个人资料和登录关联；服务器上的聊天记录和加密密钥备份；Atum Drive 文件；你的助理及其同步的记忆和知识；技能、宠物和应用关联；云端工作区；设备和通知；以及与你关联的使用数据。",
        ],
        "zh-Hant": [
            .help: "你的帳號和個人內容將被刪除。部分記錄會按下方所列保留。",
            .confirmBody: "此操作無法復原。你將在所有裝置上被登出，並且無法再登入此帳號。「將刪除的內容」中列出的內容將被刪除，「保留的內容」中列出的內容會按說明保留。",
            .deletedDetail: "帳戶、個人資料和登入連結；伺服器上的聊天記錄和加密金鑰備份；Atum Drive 檔案；你的助理及其同步的記憶和知識；技能、寵物和應用程式連結；雲端工作區；裝置和通知；以及與你相關的使用資料。",
        ],
    ]

    /// The approved text in `locale` (English for a locale without a table).
    public static func text(_ key: Key, locale: String) -> String {
        tables[locale]?[key] ?? tables["en"]?[key] ?? key.rawValue
    }

    /// The override for an export key, if this file owns it.
    public static func override(exportKey: String, locale: String) -> String? {
        Key.allCases.first { $0.exportKey == exportKey }.map { text($0, locale: locale) }
    }
}
