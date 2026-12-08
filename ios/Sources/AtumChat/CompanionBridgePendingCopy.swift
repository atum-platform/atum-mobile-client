import Foundation

/// Words for the iPhone's Mac companion bridges (`REQ-NF4B-COMPANION-BRIDGES-01`,
/// Decision B4): the model picker card and connect sheet, the routines card,
/// the Mac-action card in chat and the calm post-first-win card.
///
/// PENDING-COPY: none of these keys is in the pinned design export yet. Each
/// key is the proposed export key; the app reads the export first
/// (`CompanionBridgeText`), so the next re-pin replaces a value with no
/// wording change. Sources (copy locked by Neon, 2026-12-08,
/// `copy-nf4b-mobile-companion-bridges-20261208.md` §3):
/// - en and vi: locked, verbatim.
/// - ja, zh and zh-Hant: Neon's provisional translations, verbatim, pending
///   desktop's translation.
/// Not now and Copied stay the export's (`mobilePhoneCopy.notNow`,
/// `desktop.common.copied`). `%1$@` is the plan's product name.
public enum CompanionBridgePendingCopy {
    public enum Key: String, CaseIterable, Sendable {
        case sendMacLink
        case copyLink
        case copiedToast
        case shareSubject
        case shareMessage
        case a11ySendMacLinkLabel
        case a11ySendMacLinkHint
        case a11yCopyLinkLabel
        case modelPickerTitle
        case modelPickerBody
        /// The connect sheet's line: "Connect {Plan} in Atum on your Mac…".
        case modelPickerPlanBody
        case routinesTitle
        case routinesBody
        case workActionTitle
        case workActionBody
        case firstWinTitle
        case firstWinBody

        public static let namespace = "src.matrix.mobile-copy.mobilePhoneCopy.companionBridge."
        public var exportKey: String { Self.namespace + rawValue }

        /// Keys that name the plan.
        public var takesPlan: Bool { self == .modelPickerPlanBody }
    }

    /// Where the Mac app is downloaded; never localized.
    public static let downloadURL = URL(string: "https://atumplatform.com/download")!

    public static let locales = ["en", "vi", "ja", "zh", "zh-Hant"]

    /// The value in `locale` (English for a locale without a table), with
    /// `plan` in place of `%1$@`.
    public static func text(_ key: Key, locale: String, plan: String? = nil) -> String {
        let template = tables[PhoneApprovalPendingCopy.normalized(locale)]?[key] ?? tables["en"]?[key] ?? key.rawValue
        return fill(template, plan: plan)
    }

    /// `%1$@` replaced by `plan`, for a pinned export value too.
    public static func fill(_ template: String, plan: String?) -> String {
        guard let plan else { return template }
        return template.replacingOccurrences(of: "%1$@", with: plan)
    }

    static let tables: [String: [Key: String]] = [
        "en": [
            .sendMacLink: "Send Mac link",
            .copyLink: "Copy link",
            .copiedToast: "Mac link copied",
            .shareSubject: "Get Atum for Mac",
            .shareMessage: "Install Atum on your Mac and sign in with the same account to link it with your iPhone.",
            .a11ySendMacLinkLabel: "Send Atum for Mac link",
            .a11ySendMacLinkHint: "Opens the share sheet to send the download link to your Mac.",
            .a11yCopyLinkLabel: "Copy Atum for Mac link",
            .modelPickerTitle: "Use your own AI plans with a Mac",
            .modelPickerBody: "Atum works on your iPhone right away. Install Atum on your Mac to connect Claude, ChatGPT, Antigravity, or OpenCode with your own subscriptions.",
            .modelPickerPlanBody: "Connect %1$@ in Atum on your Mac, signed in to the same account. Once linked, its models appear here automatically.",
            .routinesTitle: "Link a Mac to run routines on a schedule",
            .routinesBody: "Scheduled routines run using a personal AI plan linked through your Mac. Send yourself the Mac app link to connect a plan and turn routines on.",
            .workActionTitle: "This needs Atum on your Mac",
            .workActionBody: "Atom can work with files and apps on your Mac once it’s linked. Install Atum on your Mac and sign in to this account to continue.",
            .firstWinTitle: "Use Atum on your Mac too",
            .firstWinBody: "Link your Mac to use your own AI plans, run scheduled routines, and let Atom help with files and apps on your computer.",
        ],
        "vi": [
            .sendMacLink: "Gửi liên kết tải Mac",
            .copyLink: "Sao chép liên kết",
            .copiedToast: "Đã sao chép liên kết tải Mac",
            .shareSubject: "Tải Atum cho máy Mac",
            .shareMessage: "Cài Atum trên máy Mac rồi đăng nhập cùng tài khoản để kết nối với iPhone của bạn.",
            .a11ySendMacLinkLabel: "Gửi liên kết tải Atum cho máy Mac",
            .a11ySendMacLinkHint: "Mở bảng chia sẻ để gửi liên kết tải sang máy Mac của bạn.",
            .a11yCopyLinkLabel: "Sao chép liên kết tải Atum cho máy Mac",
            .modelPickerTitle: "Dùng gói AI của bạn qua máy Mac",
            .modelPickerBody: "Bạn có thể dùng Atum ngay trên iPhone. Cài Atum trên máy Mac để kết nối các gói Claude, ChatGPT, Antigravity hoặc OpenCode của riêng bạn.",
            .modelPickerPlanBody: "Kết nối %1$@ trong Atum trên máy Mac bằng cùng tài khoản. Khi đã liên kết, các mô hình sẽ tự động hiện ngay tại đây.",
            .routinesTitle: "Liên kết máy Mac để chạy việc định kỳ theo lịch",
            .routinesBody: "Việc định kỳ chạy theo lịch cần một gói AI cá nhân đã kết nối qua máy Mac. Gửi liên kết tải cho Mac để kết nối gói của bạn và bật lịch chạy tự động.",
            .workActionTitle: "Việc này cần Atum trên máy Mac",
            .workActionBody: "Atom có thể làm việc với tệp và ứng dụng trên máy Mac sau khi kết nối. Cài Atum trên máy Mac rồi đăng nhập tài khoản này để tiếp tục.",
            .firstWinTitle: "Dùng thêm Atum trên máy Mac",
            .firstWinBody: "Kết nối máy Mac để dùng gói AI của riêng bạn, chạy việc định kỳ và để Atom hỗ trợ với tệp và ứng dụng trên máy tính.",
        ],
        "ja": [
            .sendMacLink: "Mac 用リンクを送る",
            .copyLink: "リンクをコピー",
            .copiedToast: "Mac 用リンクをコピーしました",
            .shareSubject: "Mac 版 Atum を入手",
            .shareMessage: "Mac に Atum をインストールし、同じアカウントでサインインすると iPhone と連携できます。",
            .a11ySendMacLinkLabel: "Mac 版 Atum のリンクを送る",
            .a11ySendMacLinkHint: "共有シートを開いてダウンロードリンクを Mac に送ります。",
            .a11yCopyLinkLabel: "Mac 版 Atum のリンクをコピー",
            .modelPickerTitle: "Mac で自分の AI プランを使う",
            .modelPickerBody: "Atum は iPhone ですぐに使えます。Mac に Atum をインストールすると、Claude、ChatGPT、Antigravity、OpenCode の自分のサブスクリプションを接続できます。",
            .modelPickerPlanBody: "同じアカウントでサインインした Mac の Atum で %1$@ を接続してください。連携されると、モデルがここに自動で表示されます。",
            .routinesTitle: "Mac を連携して定期タスクを実行",
            .routinesBody: "定期タスクは Mac に連携された個人の AI プランで実行されます。Mac 用リンクを自分に送ってプランを接続し、定期タスクをオンにしてください。",
            .workActionTitle: "この操作には Mac 版 Atum が必要です",
            .workActionBody: "Mac を連携すると、Atom が Mac 上のファイルやアプリを扱えるようになります。Mac に Atum をインストールし、このアカウントでサインインして続けてください。",
            .firstWinTitle: "Mac でも Atum を使う",
            .firstWinBody: "Mac を連携すると、自分の AI プランを使ったり、定期タスクを実行したり、パソコン上のファイルやアプリを Atom に任せたりできます。",
        ],
        "zh": [
            .sendMacLink: "发送 Mac 版链接",
            .copyLink: "复制链接",
            .copiedToast: "已复制 Mac 版链接",
            .shareSubject: "获取 Mac 版 Atum",
            .shareMessage: "在 Mac 上安装 Atum 并登录同一账号，即可与你的 iPhone 关联。",
            .a11ySendMacLinkLabel: "发送 Mac 版 Atum 链接",
            .a11ySendMacLinkHint: "打开共享表单，将下载链接发送到你的 Mac。",
            .a11yCopyLinkLabel: "复制 Mac 版 Atum 链接",
            .modelPickerTitle: "通过 Mac 使用你自己的 AI 套餐",
            .modelPickerBody: "你可以在 iPhone 上立即使用 Atum。在 Mac 上安装 Atum 后，即可连接你自己的 Claude、ChatGPT、Antigravity 或 OpenCode 订阅。",
            .modelPickerPlanBody: "请在使用同一账号登录的 Mac 版 Atum 中连接 %1$@。关联后，相应模型会自动显示在这里。",
            .routinesTitle: "关联 Mac 以按计划运行定时任务",
            .routinesBody: "定时任务需要使用通过 Mac 关联的个人 AI 套餐运行。把 Mac 版链接发给自己，连接套餐后即可开启定时任务。",
            .workActionTitle: "此操作需要 Mac 版 Atum",
            .workActionBody: "关联 Mac 后，Atom 即可协助处理 Mac 上的文件和应用。在 Mac 上安装 Atum 并登录此账号以继续。",
            .firstWinTitle: "也在 Mac 上使用 Atum",
            .firstWinBody: "关联你的 Mac 后，你可以使用自己的 AI 套餐、运行定时任务，并让 Atom 协助处理电脑上的文件和应用。",
        ],
        "zh-Hant": [
            .sendMacLink: "傳送 Mac 版連結",
            .copyLink: "複製連結",
            .copiedToast: "已複製 Mac 版連結",
            .shareSubject: "取得 Mac 版 Atum",
            .shareMessage: "在 Mac 上安裝 Atum 並登入相同帳號，即可與你的 iPhone 連結。",
            .a11ySendMacLinkLabel: "傳送 Mac 版 Atum 連結",
            .a11ySendMacLinkHint: "開啟分享選單，將下載連結傳送到你的 Mac。",
            .a11yCopyLinkLabel: "複製 Mac 版 Atum 連結",
            .modelPickerTitle: "透過 Mac 使用你自己的 AI 方案",
            .modelPickerBody: "你可以在 iPhone 上立即使用 Atum。在 Mac 上安裝 Atum 後，即可連接你自己的 Claude、ChatGPT、Antigravity 或 OpenCode 訂閱。",
            .modelPickerPlanBody: "請在使用相同帳號登入的 Mac 版 Atum 中連接 %1$@。連結後，對應模型會自動顯示在這裡。",
            .routinesTitle: "連結 Mac 以按排程執行排程任務",
            .routinesBody: "排程任務需要使用透過 Mac 連結的個人 AI 方案執行。將 Mac 版連結傳給自己，連接方案後即可開啟排程任務。",
            .workActionTitle: "此操作需要 Mac 版 Atum",
            .workActionBody: "連結 Mac 後，Atom 即可協助處理 Mac 上的檔案與應用程式。在 Mac 上安裝 Atum 並登入此帳號以繼續。",
            .firstWinTitle: "也在 Mac 上使用 Atum",
            .firstWinBody: "連結你的 Mac 後，你可以使用自己的 AI 方案、執行排程任務，並讓 Atom 協助處理電腦上的檔案與應用程式。",
        ],
    ]
}
