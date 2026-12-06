import Foundation

/// Words for the one-tap Work consent card, the fallback line's Allow and the
/// Settings › Connections master switch (`REQ-WORK-CONSENT-UX-01` Slice 3B,
/// blueprint §2.3 Flow 2 and Flow 3).
///
/// PENDING-COPY: none of these keys is in the pinned design export yet. Each
/// key is the proposed export key; the app reads the export first, so the
/// next re-pin replaces a value with no wording change. Sources:
/// - en: the blueprint's copy, verbatim.
/// - vi, ja, zh and zh-Hant: written on the phone with the export's own terms
///   ("Gói AI", "việc định kỳ", "定期タスク", "定时任务", "排程任務"), pending
///   desktop's translation. Where the English "Allow once" means "one tap and
///   it is done", the translations say "Allow" so it never reads as a one-off.
/// Not now and Try again stay the export's (`mobilePhoneCopy.notNow`,
/// `connections.progress.tryAgain`). `%1$@` is the plan's product name.
public enum WorkConsentPendingCopy {
    public enum Key: String, CaseIterable, Sendable {
        /// scope `all`.
        case titleAll
        /// scope `scheduled`.
        case titleScheduled
        /// scope `plan_paused`: "Use {Plan} with your assistants again?"
        case titlePlanPaused
        /// trigger `routine`.
        case bodyRoutine
        /// trigger `chat`.
        case bodyChat
        case allowAndContinue
        /// VoiceOver's value while the write is in flight.
        case allowing
        case allowed
        case allowFailed
        /// The fallback line's inline action.
        case allowOnce
        /// The fallback line's brief confirmation.
        case allowedShort
        case settingsTitle
        case settingsSubtitle
        case settingsReadFailed
        /// A plan the owner paused while the master switch is on.
        case resume

        public static let namespace = "src.matrix.work-consent-copy.COPY."
        public var exportKey: String { Self.namespace + rawValue }

        /// Keys that name the plan.
        public var takesPlan: Bool {
            self == .titlePlanPaused || self == .bodyRoutine || self == .bodyChat
        }
    }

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

    /// The card's question for a prompt's scope.
    public static func titleKey(_ prompt: WorkConsentPrompt) -> Key {
        switch prompt.scope {
        case .all: .titleAll
        case .scheduled: .titleScheduled
        case .planPaused: .titlePlanPaused
        }
    }

    /// The card's line for what tried to use the plan.
    public static func bodyKey(_ prompt: WorkConsentPrompt) -> Key {
        switch prompt.trigger {
        case .routine: .bodyRoutine
        case .chat: .bodyChat
        }
    }

    static let tables: [String: [Key: String]] = [
        "en": [
            .titleAll: "Allow your AI plans?",
            .titleScheduled: "Allow scheduled routines to use your AI plans?",
            .titlePlanPaused: "Use %1$@ with your assistants again?",
            .bodyRoutine: "A scheduled routine tried to use %1$@ on your Mac. Allow once so your assistants and routines work automatically across all your Macs.",
            .bodyChat: "Your assistant fell back from %1$@ because Mac plan access isn’t enabled yet. Allow once and it will work automatically.",
            .allowAndContinue: "Allow & Continue",
            .allowing: "Allowing…",
            .allowed: "Allowed — your assistants can use your AI plans now",
            .allowFailed: "Couldn’t reach Atum — try again",
            .allowOnce: "Allow once",
            .allowedShort: "Allowed",
            .settingsTitle: "Let assistants use your connected AI plans",
            .settingsSubtitle: "Works across all your Macs and scheduled routines.",
            .settingsReadFailed: "Couldn’t check AI plan settings",
            .resume: "Resume",
        ],
        "vi": [
            .titleAll: "Cho phép dùng các gói AI của bạn?",
            .titleScheduled: "Cho phép việc định kỳ dùng các gói AI của bạn?",
            .titlePlanPaused: "Dùng lại %1$@ cho các trợ lý của bạn?",
            .bodyRoutine: "Một việc định kỳ vừa thử dùng %1$@ trên máy Mac của bạn. Cho phép một lần để trợ lý và việc định kỳ tự động hoạt động trên mọi máy Mac của bạn.",
            .bodyChat: "Trợ lý của bạn đã trả lời bằng mô hình khác thay cho %1$@ vì quyền dùng gói trên Mac chưa được bật. Cho phép một lần và mọi thứ sẽ tự động hoạt động.",
            .allowAndContinue: "Cho phép và tiếp tục",
            .allowing: "Đang cho phép…",
            .allowed: "Đã cho phép — trợ lý của bạn có thể dùng các gói AI ngay bây giờ",
            .allowFailed: "Chưa kết nối được tới Atum — hãy thử lại",
            .allowOnce: "Cho phép",
            .allowedShort: "Đã cho phép",
            .settingsTitle: "Cho phép trợ lý dùng các gói AI đã kết nối",
            .settingsSubtitle: "Áp dụng trên mọi máy Mac và các việc định kỳ của bạn.",
            .settingsReadFailed: "Chưa kiểm tra được cài đặt gói AI",
            .resume: "Dùng lại",
        ],
        "ja": [
            .titleAll: "AI プランの利用を許可しますか？",
            .titleScheduled: "定期タスクに AI プランの利用を許可しますか？",
            .titlePlanPaused: "アシスタントで %1$@ をまた使いますか？",
            .bodyRoutine: "定期タスクが Mac で %1$@ を使おうとしました。一度許可すれば、すべての Mac でアシスタントと定期タスクが自動的に動きます。",
            .bodyChat: "Mac のプラン利用がまだ有効になっていないため、アシスタントは %1$@ の代わりに別のモデルで答えました。一度許可すれば、自動的に動きます。",
            .allowAndContinue: "許可して続ける",
            .allowing: "許可しています…",
            .allowed: "許可しました — アシスタントが AI プランを使えるようになりました",
            .allowFailed: "Atum に接続できませんでした — もう一度お試しください",
            .allowOnce: "許可",
            .allowedShort: "許可しました",
            .settingsTitle: "接続済みの AI プランをアシスタントに使わせる",
            .settingsSubtitle: "すべての Mac と定期タスクで有効です。",
            .settingsReadFailed: "AI プランの設定を確認できませんでした",
            .resume: "再開",
        ],
        "zh": [
            .titleAll: "允许使用你的 AI 套餐？",
            .titleScheduled: "允许定时任务使用你的 AI 套餐？",
            .titlePlanPaused: "让助手重新使用 %1$@？",
            .bodyRoutine: "一个定时任务尝试在你的 Mac 上使用 %1$@。允许一次后，你的助手和定时任务会在你所有的 Mac 上自动运行。",
            .bodyChat: "由于尚未开启 Mac 套餐访问，你的助手没有使用 %1$@，改用了其他模型。允许一次后即可自动运行。",
            .allowAndContinue: "允许并继续",
            .allowing: "正在允许…",
            .allowed: "已允许 — 你的助手现在可以使用你的 AI 套餐",
            .allowFailed: "无法连接 Atum — 请重试",
            .allowOnce: "允许",
            .allowedShort: "已允许",
            .settingsTitle: "让助手使用你已连接的 AI 套餐",
            .settingsSubtitle: "适用于你所有的 Mac 和定时任务。",
            .settingsReadFailed: "无法检查 AI 套餐设置",
            .resume: "恢复",
        ],
        "zh-Hant": [
            .titleAll: "允許使用你的 AI 方案？",
            .titleScheduled: "允許排程任務使用你的 AI 方案？",
            .titlePlanPaused: "讓助理重新使用 %1$@？",
            .bodyRoutine: "一個排程任務嘗試在你的 Mac 上使用 %1$@。允許一次後，你的助理和排程任務會在你所有的 Mac 上自動運作。",
            .bodyChat: "由於尚未開啟 Mac 方案存取，你的助理沒有使用 %1$@，改用了其他模型。允許一次後即可自動運作。",
            .allowAndContinue: "允許並繼續",
            .allowing: "正在允許…",
            .allowed: "已允許 — 你的助理現在可以使用你的 AI 方案",
            .allowFailed: "無法連線到 Atum — 請重試",
            .allowOnce: "允許",
            .allowedShort: "已允許",
            .settingsTitle: "讓助理使用你已連接的 AI 方案",
            .settingsSubtitle: "適用於你所有的 Mac 和排程任務。",
            .settingsReadFailed: "無法檢查 AI 方案設定",
            .resume: "恢復",
        ],
    ]
}

/// One Allow write's progress, shared by the card and the fallback line's
/// Allow: a tap starts a write only from idle or after a failure, so a double
/// tap or a tap during the confirmation never sends a second write; a failure
/// stays actionable and is never shown as success.
public enum WorkConsentAllowPhase: Equatable, Sendable {
    case idle, saving, allowed, failed

    /// How long the confirmation stays before the card leaves (blueprint: 1.6 s).
    public static let confirmationBeat: Duration = .milliseconds(1_600)

    public var acceptsTap: Bool { self == .idle || self == .failed }

    /// Starts a write; false when one is in flight or already confirmed.
    public mutating func begin() -> Bool {
        guard acceptsTap else { return false }
        self = .saving
        return true
    }

    /// The server's answer to the write in flight; ignored otherwise.
    public mutating func finish(allowed: Bool) {
        guard self == .saving else { return }
        self = allowed ? .allowed : .failed
    }
}
