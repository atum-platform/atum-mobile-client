import Foundation

/// PENDING-COPY: the phone's proposed words for Drive "Share access"
/// (identity-forward/1), keyed by suffix of `DriveSharePendingCopy.root`.
/// `DriveShareCopy` reads the pinned export first; delete this table once a
/// repin carries the keys. en and vi are product copy; ja, zh and zh-Hant were
/// written here and need copy review. The wording follows the contract's §2:
/// "Share access" with "Stop sharing", "Send a copy", and the line that a saved
/// copy is no longer revocable, said when choosing and again when stopping.
enum DriveSharePendingCopy {
    static let root = "src.matrix.mobile-copy.mobilePhoneCopy.driveShare."

    static let table: [String: [String: String]] = [
        "sendTitle": [
            "en": "Send to a chat",
            "vi": "Gửi vào cuộc trò chuyện",
            "ja": "チャットに送信",
            "zh": "发送到聊天",
            "zh-Hant": "傳送到聊天",
        ],
        "shareAccess": [
            "en": "Share access",
            "vi": "Chia sẻ quyền truy cập",
            "ja": "アクセスを共有",
            "zh": "共享访问权限",
            "zh-Hant": "共享存取權",
        ],
        "shareAccessNote": [
            "en": "They open it from your Drive while you share it. Anything they save stays with them.",
            "vi": "Họ mở tệp từ Drive của bạn khi bạn còn chia sẻ. Bản họ đã lưu sẽ ở lại với họ.",
            "ja": "共有している間、相手はあなたのドライブから開けます。相手が保存したものは相手の手元に残ります。",
            "zh": "在你共享期间，对方从你的云盘打开。对方保存的内容会留在对方那里。",
            "zh-Hant": "在你共享期間，對方從你的雲端硬碟開啟。對方儲存的內容會留在對方那裡。",
        ],
        "shareAccessEncrypted": [
            "en": "Share access works in chats without end-to-end encryption. You can send a copy here.",
            "vi": "Chia sẻ quyền truy cập dùng được trong cuộc trò chuyện không mã hóa đầu cuối. Ở đây bạn có thể gửi một bản sao.",
            "ja": "アクセスの共有はエンドツーエンド暗号化のないチャットで使えます。ここではコピーを送信できます。",
            "zh": "共享访问权限适用于未端到端加密的聊天。你可以在这里发送副本。",
            "zh-Hant": "共享存取權適用於未端對端加密的聊天。你可以在這裡傳送副本。",
        ],
        "sendCopy": [
            "en": "Send a copy",
            "vi": "Gửi bản sao",
            "ja": "コピーを送信",
            "zh": "发送副本",
            "zh-Hant": "傳送副本",
        ],
        "sendCopyNote": [
            "en": "They get their own copy. It can't be taken back.",
            "vi": "Họ nhận một bản sao riêng. Không thể thu hồi.",
            "ja": "相手は自分用のコピーを受け取ります。取り消すことはできません。",
            "zh": "对方会收到自己的副本，无法收回。",
            "zh-Hant": "對方會收到自己的副本，無法收回。",
        ],
        "alreadyShared": [
            "en": "Already shared",
            "vi": "Đã chia sẻ",
            "ja": "共有済み",
            "zh": "已共享",
            "zh-Hant": "已共享",
        ],
        "sending": [
            "en": "Sending…",
            "vi": "Đang gửi…",
            "ja": "送信中…",
            "zh": "正在发送…",
            "zh-Hant": "正在傳送…",
        ],
        "sharedFile": [
            "en": "Shared file",
            "vi": "Tệp được chia sẻ",
            "ja": "共有ファイル",
            "zh": "共享的文件",
            "zh-Hant": "共享的檔案",
        ],
        "sharedWithYou": [
            "en": "Shared with you from Drive",
            "vi": "Được chia sẻ với bạn từ Drive",
            "ja": "ドライブから共有されました",
            "zh": "从云盘与你共享",
            "zh-Hant": "從雲端硬碟與你共享",
        ],
        "sharedByYou": [
            "en": "You shared access",
            "vi": "Bạn đã chia sẻ quyền truy cập",
            "ja": "アクセスを共有しました",
            "zh": "你已共享访问权限",
            "zh-Hant": "你已共享存取權",
        ],
        "pending": [
            "en": "Sharing…",
            "vi": "Đang chia sẻ…",
            "ja": "共有中…",
            "zh": "正在共享…",
            "zh-Hant": "正在共享…",
        ],
        "open": [
            "en": "Open",
            "vi": "Mở",
            "ja": "開く",
            "zh": "打开",
            "zh-Hant": "開啟",
        ],
        "opening": [
            "en": "Opening…",
            "vi": "Đang mở…",
            "ja": "開いています…",
            "zh": "正在打开…",
            "zh-Hant": "正在開啟…",
        ],
        "revoked": [
            "en": "Access was removed",
            "vi": "Quyền truy cập đã bị gỡ",
            "ja": "アクセスは削除されました",
            "zh": "访问权限已被移除",
            "zh-Hant": "存取權已被移除",
        ],
        "unavailable": [
            "en": "This file isn't available",
            "vi": "Tệp này không còn khả dụng",
            "ja": "このファイルは利用できません",
            "zh": "此文件不可用",
            "zh-Hant": "此檔案無法使用",
        ],
        "stopSharing": [
            "en": "Stop sharing",
            "vi": "Ngừng chia sẻ",
            "ja": "共有を停止",
            "zh": "停止共享",
            "zh-Hant": "停止共享",
        ],
        "stopSharingTitle": [
            "en": "Stop sharing this file?",
            "vi": "Ngừng chia sẻ tệp này?",
            "ja": "このファイルの共有を停止しますか？",
            "zh": "停止共享此文件？",
            "zh-Hant": "停止共享此檔案？",
        ],
        "stopSharingBody": [
            "en": "They can't open it again. Anything they already saved stays with them.",
            "vi": "Họ sẽ không mở lại được. Bản họ đã lưu vẫn ở lại với họ.",
            "ja": "相手は再び開けなくなります。すでに保存したものは相手の手元に残ります。",
            "zh": "对方将无法再次打开。对方已保存的内容仍会留在对方那里。",
            "zh-Hant": "對方將無法再次開啟。對方已儲存的內容仍會留在對方那裡。",
        ],
        "keepNote": [
            "en": "Anything you save stays with you.",
            "vi": "Bản bạn lưu sẽ ở lại với bạn.",
            "ja": "保存したものはあなたの手元に残ります。",
            "zh": "你保存的内容会留在你这里。",
            "zh-Hant": "你儲存的內容會留在你這裡。",
        ],
    ]
}
