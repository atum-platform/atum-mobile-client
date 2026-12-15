import Foundation

/// `REQ-TEAMSPACE-SLACK-UX-NAMED-BOT-01` Wave M2a locked five-locale copy table
/// (`copy-teamspace-named-bot-20261210.md`, slots `C-01`–`C-14e` plus owner editor
/// validation and conflict notes).
///
/// - English (`en`) and Vietnamese (`vi`) strings adopt the locked copy doc verbatim.
/// - Japanese (`ja`), Simplified Chinese (`zh`), and Traditional Chinese (`zh-Hant`)
///   provide native translations using positional `%N$@` / `%N$lld` iOS placeholders,
///   Unicode NFC-normalized.
/// - Once `ios/Vendor/AtumDesign` carries an exported key, the pinned export wins
///   (`text(_:locale:arguments:exported:)`).
/// - Hard ban: NEVER renders `"Chief of Staff"`, `"CoS"`, `"Private Chief of Staff"`,
///   or `"Private"` in any upgraded Team Space surface.
public enum CompanyBotProfilePendingCopy {
    public enum Key: String, CaseIterable, Sendable {
        // C-01 / C-01b: Computed default bot name & fallback
        case defaultBotName
        case defaultBotNameFallback
        // C-02: Workspace creation step 2
        case createStepTitle
        case createStepHelper
        // C-03 / C-04: Composer placeholder & mention action
        case composerPlaceholder
        case askBotAction
        // C-05 / C-06 / C-07: Bot DM intro card
        case introRoleLine
        case introPrompt
        case introOpenBoardAction
        case introVisibilityLine
        // C-08: Existing-owner naming nudge card
        case namingNudgeTitle
        case namingNudgeBody
        case namingNudgeAction
        // C-09: Bot DM row state lines
        case stateSettingUp
        case statePaused
        case stateUnfunded
        case stateAttention
        case stateNotProvisioned
        // C-11: Leave-company notice (upgraded clients)
        case leaveCompanyNotice
        // C-12: Workspace theme settings
        case themeSectionTitle
        case themeFromLogoOption
        case themeResetAction
        case themeNeutralFallbackNote
        // C-13: `#general` welcome body (future companies)
        case generalWelcomeBody
        // C-14a: Portrait picker labels
        case portraitPickerLabel
        case portraitUploadAction
        case portraitRemoveAction
        // C-14b: Editor read-only model line
        case editorModelLabel
        case editorModelManagedByAtum
        // C-14c / C-14d / C-14e: Handle unavailability, 30-day cooldown, generic push
        case handleUnavailableDuringCreate
        case handleRenameCooldownSingular
        case handleRenameCooldownPlural
        case legacyWelcomePushFallback
        // Owner editor status, validation & CAS conflict notes
        case conflictRevisionReloaded
        case handleSuffixRequired
        case handlePendingNote
        case handleAvailable
        case handleUnavailable
        case handleReserved
        case handleInvalid

        public static let namespace = "src.matrix.company-bot-profile-copy.copies."
        public var exportKey: String { Self.namespace + rawValue }

        /// Positional argument kinds in order (`%1$@`, `%2$@`, `%2$lld`).
        public var argumentKinds: [ArgumentKind] {
            switch self {
            case .defaultBotName, .createStepHelper, .composerPlaceholder, .askBotAction,
                 .introRoleLine, .introPrompt, .introVisibilityLine,
                 .stateSettingUp, .statePaused, .stateUnfunded, .stateAttention, .stateNotProvisioned,
                 .handleUnavailableDuringCreate, .handleRenameCooldownSingular,
                 .legacyWelcomePushFallback,
                 .handlePendingNote, .handleAvailable, .handleUnavailable, .handleReserved:
                return [.text]
            case .leaveCompanyNotice, .generalWelcomeBody:
                return [.text, .text]
            case .handleRenameCooldownPlural:
                return [.text, .number]
            case .defaultBotNameFallback, .createStepTitle, .introOpenBoardAction,
                 .namingNudgeTitle, .namingNudgeBody, .namingNudgeAction,
                 .themeSectionTitle, .themeFromLogoOption, .themeResetAction, .themeNeutralFallbackNote,
                 .portraitPickerLabel, .portraitUploadAction, .portraitRemoveAction,
                 .editorModelLabel, .editorModelManagedByAtum,
                 .conflictRevisionReloaded, .handleSuffixRequired, .handleInvalid:
                return []
            }
        }
    }

    /// `%N$@` takes text, `%N$lld` takes a 64-bit integer.
    public enum ArgumentKind: Equatable, Sendable {
        case text
        case number
    }

    public enum Argument: Equatable, Sendable {
        case text(String)
        case number(Int64)
    }

    public static let locales = ["en", "vi", "ja", "zh", "zh-Hant"]

    static let tables: [String: [Key: String]] = [
        "en": [
            .defaultBotName: "%1$@ Assistant",
            .defaultBotNameFallback: "Assistant",
            .createStepTitle: "Name your company bot",
            .createStepHelper: "Everyone in %1$@ will see this name and portrait. You can change it anytime in settings.",
            .composerPlaceholder: "Message %1$@",
            .askBotAction: "Ask %1$@",
            .introRoleLine: "%1$@'s assistant",
            .introPrompt: "Ask %1$@ about work, tasks, or anything on your company board.",
            .introOpenBoardAction: "Open company board",
            .introVisibilityLine: "Only you can see this chat. Your workspace owner sets %1$@'s name and instructions.",
            .namingNudgeTitle: "Give your company bot a name",
            .namingNudgeBody: "Pick a name, @handle, and portrait so your team recognizes it across channels.",
            .namingNudgeAction: "Customize bot",
            .stateSettingUp: "%1$@ is setting up…",
            .statePaused: "%1$@ is paused",
            .stateUnfunded: "%1$@ needs workspace funds to reply",
            .stateAttention: "%1$@ needs attention",
            .stateNotProvisioned: "%1$@ isn't set up yet",
            .leaveCompanyNotice: "You'll lose access to %1$@'s channels, board, and chats with %2$@.",
            .themeSectionTitle: "Workspace color",
            .themeFromLogoOption: "From your logo",
            .themeResetAction: "Reset to Atum default",
            .themeNeutralFallbackNote: "Upload a colorful logo to generate a workspace accent.",
            .generalWelcomeBody: "Hi, I'm %1$@. Tell me what %2$@ does and how I can help your team.",
            .portraitPickerLabel: "Choose a portrait",
            .portraitUploadAction: "Choose a photo",
            .portraitRemoveAction: "Remove photo",
            .editorModelLabel: "Model",
            .editorModelManagedByAtum: "Managed by Atum",
            .handleUnavailableDuringCreate: "Your workspace is ready, but @%1$@ wasn't available. You can pick another handle in bot settings.",
            .handleRenameCooldownSingular: "You can change %1$@'s handle again in 1 day.",
            .handleRenameCooldownPlural: "You can change %1$@'s handle again in %2$lld days.",
            .legacyWelcomePushFallback: "%1$@ sent you a message",
            .conflictRevisionReloaded: "Another change was saved first. Showing the latest profile while keeping your draft.",
            .handleSuffixRequired: "Bot handles must end with _bot.",
            .handlePendingNote: "Handle reserved until %1$@ finishes setting up.",
            .handleAvailable: "@%1$@ is available.",
            .handleUnavailable: "@%1$@ isn't available.",
            .handleReserved: "@%1$@ is reserved.",
            .handleInvalid: "Use letters, numbers, and underscores, ending in _bot.",
        ],
        "vi": [
            .defaultBotName: "Trợ lý %1$@",
            .defaultBotNameFallback: "Trợ lý",
            .createStepTitle: "Đặt tên cho bot công ty",
            .createStepHelper: "Mọi người trong %1$@ sẽ thấy tên và ảnh đại diện này. Bạn có thể đổi bất cứ lúc nào trong cài đặt.",
            .composerPlaceholder: "Nhắn cho %1$@",
            .askBotAction: "Hỏi %1$@",
            .introRoleLine: "Trợ lý của %1$@",
            .introPrompt: "Hỏi %1$@ về công việc, đầu việc, hoặc mọi thứ trên bảng công ty.",
            .introOpenBoardAction: "Mở bảng công ty",
            .introVisibilityLine: "Chỉ mình bạn thấy cuộc trò chuyện này. Chủ không gian làm việc quản lý tên và hướng dẫn của %1$@.",
            .namingNudgeTitle: "Đặt tên cho bot công ty của bạn",
            .namingNudgeBody: "Chọn tên, @handle và ảnh đại diện để cả nhóm dễ nhận ra trong các kênh.",
            .namingNudgeAction: "Tùy chỉnh bot",
            .stateSettingUp: "Đang thiết lập %1$@…",
            .statePaused: "%1$@ đang tạm dừng",
            .stateUnfunded: "%1$@ cần số dư không gian làm việc để trả lời",
            .stateAttention: "%1$@ cần được kiểm tra",
            .stateNotProvisioned: "%1$@ chưa được thiết lập",
            .leaveCompanyNotice: "Bạn sẽ mất quyền truy cập các kênh, bảng công ty và đoạn chat với %2$@ của %1$@.",
            .themeSectionTitle: "Màu không gian làm việc",
            .themeFromLogoOption: "Theo logo công ty",
            .themeResetAction: "Đặt lại mặc định Atum",
            .themeNeutralFallbackNote: "Tải lên logo có màu sắc để tạo màu nhấn cho không gian làm việc.",
            .generalWelcomeBody: "Chào bạn, mình là %1$@. Hãy chia sẻ về %2$@ và cách mình có thể hỗ trợ nhóm.",
            .portraitPickerLabel: "Chọn ảnh đại diện",
            .portraitUploadAction: "Chọn ảnh",
            .portraitRemoveAction: "Xóa ảnh",
            .editorModelLabel: "Mô hình",
            .editorModelManagedByAtum: "Do Atum quản lý",
            .handleUnavailableDuringCreate: "Không gian làm việc đã sẵn sàng, nhưng @%1$@ không khả dụng. Bạn có thể chọn handle khác trong cài đặt bot.",
            .handleRenameCooldownSingular: "Bạn có thể đổi handle của %1$@ sau 1 ngày nữa.",
            .handleRenameCooldownPlural: "Bạn có thể đổi handle của %1$@ sau %2$lld ngày nữa.",
            .legacyWelcomePushFallback: "%1$@ đã gửi cho bạn một tin nhắn",
            .conflictRevisionReloaded: "Một thay đổi khác đã được lưu trước. Đang hiển thị hồ sơ mới nhất và vẫn giữ bản nháp của bạn.",
            .handleSuffixRequired: "Handle của bot phải kết thúc bằng _bot.",
            .handlePendingNote: "Handle đã được giữ cho đến khi %1$@ hoàn tất thiết lập.",
            .handleAvailable: "@%1$@ khả dụng.",
            .handleUnavailable: "@%1$@ không khả dụng.",
            .handleReserved: "@%1$@ đã được giữ trước.",
            .handleInvalid: "Dùng chữ cái, số và dấu gạch dưới, kết thúc bằng _bot.",
        ],
        "ja": [
            .defaultBotName: "%1$@ アシスタント",
            .defaultBotNameFallback: "アシスタント",
            .createStepTitle: "会社ボットに名前を付ける",
            .createStepHelper: "%1$@ の全員にこの名前とポートレートが表示されます。設定からいつでも変更できます。",
            .composerPlaceholder: "%1$@ にメッセージ",
            .askBotAction: "%1$@ に聞く",
            .introRoleLine: "%1$@ のアシスタント",
            .introPrompt: "仕事やタスク、会社ボードの内容について %1$@ に聞いてみましょう。",
            .introOpenBoardAction: "会社ボードを開く",
            .introVisibilityLine: "このチャットが見えるのはあなただけです。%1$@ の名前と指示はワークスペースのオーナーが管理します。",
            .namingNudgeTitle: "会社ボットに名前を付けましょう",
            .namingNudgeBody: "チームが各チャンネルで見分けやすいように、名前、@handle、ポートレートを設定してください。",
            .namingNudgeAction: "ボットをカスタマイズ",
            .stateSettingUp: "%1$@ をセットアップ中…",
            .statePaused: "%1$@ は一時停止中です",
            .stateUnfunded: "%1$@ が返信するにはワークスペース残高が必要です",
            .stateAttention: "%1$@ の確認が必要です",
            .stateNotProvisioned: "%1$@ はまだセットアップされていません",
            .leaveCompanyNotice: "%1$@ のチャンネル、会社ボード、%2$@ とのチャットにアクセスできなくなります。",
            .themeSectionTitle: "ワークスペースのカラー",
            .themeFromLogoOption: "ロゴから作成",
            .themeResetAction: "Atum のデフォルトに戻す",
            .themeNeutralFallbackNote: "カラーロゴをアップロードすると、ワークスペースのアクセントカラーが生成されます。",
            .generalWelcomeBody: "こんにちは、%1$@ です。%2$@ の業務とチームへのサポート方法を教えてください。",
            .portraitPickerLabel: "ポートレートを選ぶ",
            .portraitUploadAction: "写真を選ぶ",
            .portraitRemoveAction: "写真を削除",
            .editorModelLabel: "モデル",
            .editorModelManagedByAtum: "Atum が管理",
            .handleUnavailableDuringCreate: "ワークスペースの準備は完了しましたが、@%1$@ は使用できませんでした。ボット設定から別のハンドルを選べます。",
            .handleRenameCooldownSingular: "%1$@ のハンドルはあと 1 日で再び変更できます。",
            .handleRenameCooldownPlural: "%1$@ のハンドルはあと %2$lld 日で再び変更できます。",
            .legacyWelcomePushFallback: "%1$@ からメッセージが届きました",
            .conflictRevisionReloaded: "別の変更が先に保存されました。下書きを残したまま最新のプロフィールを表示しています。",
            .handleSuffixRequired: "ボットのハンドルは _bot で終わる必要があります。",
            .handlePendingNote: "%1$@ のセットアップが完了するまでハンドルを予約しています。",
            .handleAvailable: "@%1$@ は使用できます。",
            .handleUnavailable: "@%1$@ は使用できません。",
            .handleReserved: "@%1$@ は予約されています。",
            .handleInvalid: "英字、数字、アンダースコアを使い、_bot で終わるようにしてください。",
        ],
        "zh": [
            .defaultBotName: "%1$@ 助手",
            .defaultBotNameFallback: "助手",
            .createStepTitle: "为公司机器人命名",
            .createStepHelper: "%1$@ 中的所有人都会看到这个名称和头像。你可以随时在设置中更改。",
            .composerPlaceholder: "给 %1$@ 发消息",
            .askBotAction: "向 %1$@ 提问",
            .introRoleLine: "%1$@ 的助手",
            .introPrompt: "向 %1$@ 询问工作、任务或公司看板上的任何内容。",
            .introOpenBoardAction: "打开公司看板",
            .introVisibilityLine: "只有你能看到此对话。工作区所有者负责设置 %1$@ 的名称和说明。",
            .namingNudgeTitle: "为你的公司机器人起个名字",
            .namingNudgeBody: "选择名称、@handle 和头像，方便团队在各频道中识别。",
            .namingNudgeAction: "自定义机器人",
            .stateSettingUp: "正在设置 %1$@…",
            .statePaused: "%1$@ 已暂停",
            .stateUnfunded: "%1$@ 需要工作区余额才能回复",
            .stateAttention: "%1$@ 需要处理",
            .stateNotProvisioned: "%1$@ 尚未设置",
            .leaveCompanyNotice: "你将失去对 %1$@ 的频道、公司看板以及与 %2$@ 的对话的访问权限。",
            .themeSectionTitle: "工作区配色",
            .themeFromLogoOption: "取自公司徽标",
            .themeResetAction: "重置为 Atum 默认",
            .themeNeutralFallbackNote: "上传彩色徽标即可生成工作区强调色。",
            .generalWelcomeBody: "你好，我是 %1$@。请告诉我 %2$@ 的业务，以及我如何帮助你的团队。",
            .portraitPickerLabel: "选择头像",
            .portraitUploadAction: "选择照片",
            .portraitRemoveAction: "移除照片",
            .editorModelLabel: "模型",
            .editorModelManagedByAtum: "由 Atum 管理",
            .handleUnavailableDuringCreate: "你的工作区已准备就绪，但 @%1$@ 不可用。你可以在机器人设置中选择其他 handle。",
            .handleRenameCooldownSingular: "你可以在 1 天后再次更改 %1$@ 的 handle。",
            .handleRenameCooldownPlural: "你可以在 %2$lld 天后再次更改 %1$@ 的 handle。",
            .legacyWelcomePushFallback: "%1$@ 给你发了一条消息",
            .conflictRevisionReloaded: "另一项更改已先保存。正在显示最新资料，同时保留你的草稿。",
            .handleSuffixRequired: "机器人 handle 必须以 _bot 结尾。",
            .handlePendingNote: "该 handle 已保留，将在 %1$@ 设置完成后生效。",
            .handleAvailable: "@%1$@ 可用。",
            .handleUnavailable: "@%1$@ 不可用。",
            .handleReserved: "@%1$@ 已被保留。",
            .handleInvalid: "请使用字母、数字和下划线，并以 _bot 结尾。",
        ],
        "zh-Hant": [
            .defaultBotName: "%1$@ 助理",
            .defaultBotNameFallback: "助理",
            .createStepTitle: "為公司機器人命名",
            .createStepHelper: "%1$@ 中的所有人都會看到這個名稱和頭像。你可以隨時在設定中變更。",
            .composerPlaceholder: "傳訊息給 %1$@",
            .askBotAction: "詢問 %1$@",
            .introRoleLine: "%1$@ 的助理",
            .introPrompt: "向 %1$@ 詢問工作、任務或公司看板上的任何內容。",
            .introOpenBoardAction: "開啟公司看板",
            .introVisibilityLine: "只有你能看到此對話。工作區擁有者負責設定 %1$@ 的名稱和說明。",
            .namingNudgeTitle: "為你的公司機器人取個名字",
            .namingNudgeBody: "選擇名稱、@handle 和頭像，方便團隊在各頻道中辨識。",
            .namingNudgeAction: "自訂機器人",
            .stateSettingUp: "正在設定 %1$@…",
            .statePaused: "%1$@ 已暫停",
            .stateUnfunded: "%1$@ 需要工作區餘額才能回覆",
            .stateAttention: "%1$@ 需要處理",
            .stateNotProvisioned: "%1$@ 尚未設定",
            .leaveCompanyNotice: "你將失去對 %1$@ 的頻道、公司看板以及與 %2$@ 的對話的存取權限。",
            .themeSectionTitle: "工作區配色",
            .themeFromLogoOption: "取自公司標誌",
            .themeResetAction: "重設為 Atum 預設",
            .themeNeutralFallbackNote: "上傳彩色標誌即可產生工作區強調色。",
            .generalWelcomeBody: "你好，我是 %1$@。請告訴我 %2$@ 的業務，以及我如何協助你的團隊。",
            .portraitPickerLabel: "選擇頭像",
            .portraitUploadAction: "選擇照片",
            .portraitRemoveAction: "移除照片",
            .editorModelLabel: "模型",
            .editorModelManagedByAtum: "由 Atum 管理",
            .handleUnavailableDuringCreate: "你的工作區已準備就緒，但 @%1$@ 無法使用。你可以在機器人設定中選擇其他 handle。",
            .handleRenameCooldownSingular: "你可以在 1 天後再次變更 %1$@ 的 handle。",
            .handleRenameCooldownPlural: "你可以在 %2$lld 天後再次變更 %1$@ 的 handle。",
            .legacyWelcomePushFallback: "%1$@ 傳了一則訊息給你",
            .conflictRevisionReloaded: "另一項變更已先儲存。正在顯示最新資料，同時保留你的草稿。",
            .handleSuffixRequired: "機器人 handle 必須以 _bot 結尾。",
            .handlePendingNote: "該 handle 已保留，將在 %1$@ 設定完成後生效。",
            .handleAvailable: "@%1$@ 可使用。",
            .handleUnavailable: "@%1$@ 無法使用。",
            .handleReserved: "@%1$@ 已被保留。",
            .handleInvalid: "請使用字母、數字和底線，並以 _bot 結尾。",
        ],
    ]

    public static func raw(_ key: Key, locale: String) -> String {
        let code = normalized(locale)
        return (tables[code]?[key] ?? tables["en"]![key]!).precomposedStringWithCanonicalMapping
    }

    public static func text(_ key: Key, locale: String, arguments: [Argument] = []) -> String {
        format(raw(key, locale: locale), arguments: arguments)
    }

    /// Pinned-export-wins lookup: callers pass a closure backed by `AtumCopy`
    /// that returns non-empty only when the vendor bundle exports `key.exportKey`.
    public static func text(_ key: Key, locale: String, arguments: [Argument] = [],
                            exported: (_ exportKey: String, _ arguments: [Argument]) -> String?) -> String {
        if let value = exported(key.exportKey, arguments), !value.isEmpty {
            return value.precomposedStringWithCanonicalMapping
        }
        return text(key, locale: locale, arguments: arguments)
    }

    /// Locale spellings onto the five tables (`zh_TW`, `zh-Hant-HK` → `zh-Hant`;
    /// `zh-Hans`, `zh-CN` → `zh`; `vi-VN` → `vi`).
    public static func normalized(_ locale: String) -> String {
        let code = locale.lowercased().replacingOccurrences(of: "_", with: "-")
        if code.hasPrefix("zh-hant") || code.hasPrefix("zh-tw") || code.hasPrefix("zh-hk") || code.hasPrefix("zh-mo") {
            return "zh-Hant"
        }
        return String(code.prefix(2))
    }

    /// Single-pass positional formatter: `%N$@` fills text, `%N$lld` fills Int64,
    /// `%%` emits `%`. Substituted values are never re-scanned as format tokens.
    public static func format(_ template: String, arguments: [Argument]) -> String {
        guard template.contains("%") else { return template }
        let scalars = Array(template.unicodeScalars)
        var output = String.UnicodeScalarView()
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            guard scalar == "%", index + 1 < scalars.count else {
                output.append(scalar)
                index += 1
                continue
            }
            if scalars[index + 1] == "%" {
                output.append("%")
                index += 2
                continue
            }
            var cursor = index + 1
            var position = 0
            while cursor < scalars.count, ("0"..."9").contains(scalars[cursor]), position < 1_000 {
                position = position * 10 + Int(scalars[cursor].value - 0x30)
                cursor += 1
            }
            guard cursor > index + 1, position >= 1, cursor < scalars.count, scalars[cursor] == "$" else {
                output.append(scalar)
                index += 1
                continue
            }
            cursor += 1
            let rest = scalars[cursor...]
            let argument = arguments.indices.contains(position - 1) ? arguments[position - 1] : nil
            if rest.starts(with: "@".unicodeScalars), case let .text(value)? = argument {
                output.append(contentsOf: value.unicodeScalars)
                index = cursor + 1
            } else if rest.starts(with: "lld".unicodeScalars), case let .number(value)? = argument {
                output.append(contentsOf: String(value).unicodeScalars)
                index = cursor + 3
            } else {
                output.append(scalar)
                index += 1
            }
        }
        return String(output)
    }

    /// Hard-banned legacy terms per `copy-teamspace-named-bot-20261210.md` and Plan §0 D2.
    public static let forbiddenTerms: [String: [String]] = [
        "en": ["chief of staff", "cos", "private chief of staff", "private"],
        "vi": ["chief of staff", "cos", "private chief of staff", "private", "trợ lý điều hành"],
        "ja": ["chief of staff", "cos", "private", "プライベート", "チーフオブスタッフ", "幕僚長"],
        "zh": ["chief of staff", "cos", "private", "幕僚长", "参谋长", "私人"],
        "zh-Hant": ["chief of staff", "cos", "private", "幕僚長", "參謀長", "私人"],
    ]

    /// Returns any hard-banned legacy terms present in `text` for `locale`.
    public static func forbiddenTerms(in text: String, locale: String) -> [String] {
        let table = normalized(locale)
        let folded = text.lowercased()
        return (forbiddenTerms[table] ?? []).filter { term in
            let isLatinWord = term.unicodeScalars.allSatisfy { $0.value < 0x0250 }
            guard isLatinWord else { return folded.contains(term) }
            var searchRange = folded.startIndex..<folded.endIndex
            while let found = folded.range(of: term, range: searchRange) {
                let before = found.lowerBound == folded.startIndex ? nil : folded[folded.index(before: found.lowerBound)]
                let after = found.upperBound == folded.endIndex ? nil : folded[found.upperBound]
                if !(before?.isLetter ?? false) && !(after?.isLetter ?? false) { return true }
                searchRange = found.upperBound..<folded.endIndex
            }
            return false
        }
    }
}
