import AtumChat
import AtumDesign
import AtumNativeAPI
import Foundation

/// The model picker's keys in the pinned atum-app catalog.
enum PhonePickerCopyKey: String, CaseIterable {
    case atumProvider = "src.matrix.model-picker-copy.COPY.atumProvider"
    case backToAtum = "src.matrix.model-picker-copy.COPY.backToAtum"
    case changesCloudAssistant = "src.matrix.model-picker-copy.COPY.changesCloudAssistant"
    case changesConversation = "src.matrix.model-picker-copy.COPY.changesConversation"
    case clearSearch = "src.matrix.model-picker-copy.COPY.clearSearch"
    case cloud = "src.matrix.model-picker-copy.COPY.cloud"
    case current = "src.matrix.model-picker-copy.COPY.current"
    case effortProtons = "src.matrix.model-picker-copy.COPY.effortProtons"
    case favorite = "src.matrix.model-picker-copy.COPY.favorite"
    case favoritesEmpty = "src.matrix.model-picker-copy.COPY.favoritesEmpty"
    case keyAccount = "src.matrix.model-picker-copy.COPY.keyAccount"
    case modelList = "src.matrix.model-picker-copy.COPY.modelList"
    case modelsFailed = "src.matrix.model-picker-copy.COPY.modelsFailed"
    case modelsLoading = "src.matrix.model-picker-copy.COPY.modelsLoading"
    case modelsRetry = "src.matrix.model-picker-copy.COPY.modelsRetry"
    case modelsSignedOut = "src.matrix.model-picker-copy.COPY.modelsSignedOut"
    // Plan cues (wave 4 catch-up, desktop `model-picker-copy.ts`): ChatGPT's
    // sign-in note, a signed-out source in the filter, and a Work row's Macs.
    case chatgptSignedOut = "src.matrix.model-picker-copy.COPY.chatgptSignedOut"
    case signInAgain = "src.matrix.model-picker-copy.COPY.signInAgain"
    case modelSources = "src.matrix.model-picker-copy.COPY.modelSources"
    case macsOff = "src.matrix.model-picker-copy.COPY.macsOff"
    case machineOn = "src.matrix.model-picker-copy.COPY.machineOn"
    case machineOff = "src.matrix.model-picker-copy.COPY.machineOff"
    case aMac = "src.matrix.model-picker-copy.COPY.aMac"
    case modelsUnavailable = "src.matrix.model-picker-copy.COPY.modelsUnavailable"
    case noMatches = "src.matrix.model-picker-copy.COPY.noMatches"
    case noModels = "src.matrix.model-picker-copy.COPY.noModels"
    case planAccount = "src.matrix.model-picker-copy.COPY.planAccount"
    case planUnavailableNoMac = "src.matrix.model-picker-copy.COPY.planUnavailable.no_mac"
    case planUnavailableReconnect = "src.matrix.model-picker-copy.COPY.planUnavailable.reconnect"
    case searchPlaceholder = "src.matrix.model-picker-copy.COPY.searchPlaceholder"
    /// W4-X2: a failed destination readback leaves the catalogs read-only.
    case switchProblemUnavailable = "src.matrix.model-picker-copy.COPY.switchProblem.unavailable"
    case thisMac = "src.matrix.model-picker-copy.COPY.thisMac"
    case unfavorite = "src.matrix.model-picker-copy.COPY.unfavorite"
/** Preserve user-visible identity, state and recovery behavior across connection changes. */
    // `desktop-model-picker-t3-layout` adds these to its table; they are not in
    // this pin yet, so `PhoneModelPickerPendingCopy` answers with the desktop's
    // own values until the next `export:mobile` pin carries them.
    case badgeDefault = "src.matrix.model-picker-copy.COPY.badgeDefault"
    case favoritesOnly = "src.matrix.model-picker-copy.COPY.favoritesOnly"
    case filter = "src.matrix.model-picker-copy.COPY.filter"
    case filterWith = "src.matrix.model-picker-copy.COPY.filterWith"

    // Atum's line-up and the connected subscriptions (desktop
    // `matrixShell.modelDefault|modelHard|modelFlagship` and
    // `model-picker-copy.subscriptions`). Not in this pin yet; the pending
    // table carries the desktop's own words until the next export.
    case taglineEveryday = "src.matrix.model-picker-copy.COPY.taglineEveryday"
    case taglineHard = "src.matrix.model-picker-copy.COPY.taglineHard"
    case taglineFlagship = "src.matrix.model-picker-copy.COPY.taglineFlagship"
    case subscriptions = "src.matrix.model-picker-copy.COPY.subscriptions"

    // T3 Code's picker chrome (r17, owner 2026-11-30: the picker follows T3
    // Code). Phone-first: the desktop export needs these keys in the next
    // wave; until then the pending table below carries every shipped locale's
    // words. The reasoning words themselves are T3's English and are not copy
    // (`PhoneModelPickerCatalog.effortLabel`).
    case options = "src.matrix.model-picker-copy.COPY.options"
    case provider = "src.matrix.model-picker-copy.COPY.provider"
    case allProviders = "src.matrix.model-picker-copy.COPY.allProviders"
    case unavailable = "src.matrix.model-picker-copy.COPY.unavailable"
    /// One model whose name is not known yet (the chip, the card's Model row,
    /// an Atum row): desktop #186 `COPY.modelLoading`, not in the export yet.
    case modelLoading = "src.matrix.model-picker-copy.COPY.modelLoading"
    /// A provider header's model count for VoiceOver (T3 `ProviderHeader`
    /// "{provider}, {count} models"); phone-first, pending like the chrome.
    case modelCountOne = "src.matrix.model-picker-copy.COPY.modelCount.one"
    case modelCountOther = "src.matrix.model-picker-copy.COPY.modelCount.other"

    // Relay honesty r2: desktop `relay-copy.ts` (`workRelayCopy`), exported as
    // `mobileScreensCopy.relay`. The note under a plan's greyed rows
    // (`relayNote`) and the composer chip's warning for that plan. The export
    // does not carry `greyed.unavailable` or `chipGreyed.unavailable` yet, so
    // the pending table below holds desktop's own words (English and
    // Vietnamese; the other locales read English, as desktop shows them).
    case relayGreyedConnect = "src.matrix.mobile-copy.mobileScreensCopy.relay.greyed.connect"
    case relayGreyedUnavailable = "src.matrix.mobile-copy.mobileScreensCopy.relay.greyed.unavailable"
    case relayChipGreyedConnect = "src.matrix.mobile-copy.mobileScreensCopy.relay.chipGreyed.connect"
    case relayChipGreyedUnavailable = "src.matrix.mobile-copy.mobileScreensCopy.relay.chipGreyed.unavailable"
    /// Desktop #223 `relay.fallbackWhy.mac_slow`: the Mac was on but did not
    /// answer in time (`RelayTurnLine.reasonPhrase`). Pending like the two above.
    case relayFallbackWhyMacSlow = "src.matrix.mobile-copy.mobileScreensCopy.relay.fallbackWhy.mac_slow"
    /// The chip's warning after a saved cloud plan's fallback answer
    /// (desktop `words.fallbackWhy`, `model-picker-copy.ts`).
    case fallbackWhyOffline = "src.matrix.model-picker-copy.COPY.fallbackWhy.offline"
    case fallbackWhyLimit = "src.matrix.model-picker-copy.COPY.fallbackWhy.limit"
    case fallbackWhySlow = "src.matrix.model-picker-copy.COPY.fallbackWhy.slow"
    case fallbackWhyOther = "src.matrix.model-picker-copy.COPY.fallbackWhy.other"

    // Mac choice (work-route/1.5, design mac-choice-1203 §1.3): the "Runs on"
    // section. Phone-first with the desktop picker's row in the same wave;
    // the pending table carries every shipped locale until the export does.
    case runsOn = "src.matrix.model-picker-copy.COPY.runsOn"
    case runsOnAutomatic = "src.matrix.model-picker-copy.COPY.runsOnAutomatic"
    case runsOnNow = "src.matrix.model-picker-copy.COPY.runsOnNow"
    case runsOnAsleep = "src.matrix.model-picker-copy.COPY.runsOnAsleep"
    case runsOnFallback = "src.matrix.model-picker-copy.COPY.runsOnFallback"
}

enum PhoneModelPickerStateCopyKey: String, CaseIterable {
    case title = "src.matrix.mobile-device-copy.mobileDeviceCopy.modelPickerTitle"
    case saveFailed = "src.matrix.mobile-device-copy.mobileDeviceCopy.modelPickerStatesSaveFailedText"
    /// "Saving your choice…": a Work pick in flight (W4-Y2).
    case saving = "src.matrix.mobile-device-copy.mobileDeviceCopy.modelPickerStatesSavingText"
}

/// Every picker word the phone shows. A key the pin carries resolves from the
/// pin; a key it does not carry yet resolves from `PhoneModelPickerPendingCopy`.
/// `LiveDesign.text` stops the app on an unknown key, so the pin is asked first.
@MainActor
struct PhoneModelPickerCopy {
    let design: LiveDesign

    func text(_ key: PhonePickerCopyKey, _ arguments: [AtumCopy.Argument] = []) -> String {
        if design.copy.contains(key.rawValue) {
            return design.text(key.rawValue, arguments: arguments)
        }
        return PhoneModelPickerPendingCopy.text(key, arguments: arguments, locale: design.locale)
    }

    func state(_ key: PhoneModelPickerStateCopyKey) -> String { design.text(key.rawValue) }

    /// "{count} models", in the locale's number format (T3's plural copy).
    func modelCount(_ count: Int) -> String {
        let number = count.formatted(.number.locale(Locale(identifier: design.locale)))
        return text(count == 1 ? .modelCountOne : .modelCountOther, [.text(number)])
    }

    /// The bar check's Save and Done: the pinned desktop export's common words.
    var save: String { design.text("desktop.common.save") }
    var done: String { design.text("desktop.common.done") }

    /// The desktop chip's availability warning, with its provider's service name.
    func planWarning(_ reason: PhoneModelPickerProjection.ChipFace.PlanUnavailable) -> String {
        switch reason {
        case .noMac: text(.planUnavailableNoMac, [.text("ChatGPT")])
        case .reconnect: text(.planUnavailableReconnect, [.text("OpenCode Go")])
        }
    }

    /// Desktop `relayNote` (`model-picker.tsx` :1084): the one line under a
    /// plan's greyed rows, `relay.greyed[greyed]`.
    func relayNote(_ greyed: PhoneModelPickerProjection.WorkRelayGreyed) -> String {
        switch greyed {
        case .connect: text(.relayGreyedConnect)
        case .unavailable: text(.relayGreyedUnavailable)
        }
    }

    /// The composer chip's warning (desktop `chipWarning`, `model-picker.tsx`
    /// :2736), in desktop's words. Never a cost or the model a fallback named.
    func chipWarning(_ warning: PhoneModelPickerProjection.ChipWarning) -> String {
        switch warning {
        case let .relayGreyed(.connect, plan):
            return text(.relayChipGreyedConnect, [.text(plan.productName)])
        case let .relayGreyed(.unavailable, plan):
            return text(.relayChipGreyedUnavailable, [.text(plan.productName)])
        case let .relayFallback(reason, plan, model):
            guard let phrase = RelayTurnLine.phrase(.fallback(reason), plan: plan.productName, model: model)
            else { return "" }
            return phrase.resolve { key, arguments in
                let values = arguments.map { argument -> AtumCopy.Argument in
                    switch argument {
                    case let .text(value): .text(value)
                    case let .number(value): .number(value)
                    case .phrase: .text("")
                    }
                }
                if !design.copy.contains(key), let pending = PhonePickerCopyKey(rawValue: key) {
                    return PhoneModelPickerPendingCopy.text(pending, arguments: values, locale: design.locale)
                }
                return design.text(key, arguments: values)
            }
        case let .planUnavailable(reason):
            return planWarning(reason)
        case let .fellBack(why, provider):
            let key: PhonePickerCopyKey = switch why {
            case .offline: .fallbackWhyOffline
            case .limit: .fallbackWhyLimit
            case .slow: .fallbackWhySlow
            case .other: .fallbackWhyOther
            }
            return text(key, [.text(provider)])
        }
    }

    /// Desktop's words for a subscription model the cloud cannot run now.
    func unavailable(_ reason: PhoneModelPickerProjection.Row.Unavailable) -> String {
        switch reason {
        case .loading:
            text(.modelsLoading)
        case .failed:
            text(.modelsFailed)
        case .notReady:
            text(.modelsUnavailable)
        case .signedOut:
            text(.modelsSignedOut)
        }
    }

    /// A settled read line's words (desktop #126 `relayReadReason`): loading,
    /// a connection's failed catalog, the unreachable registry, or the
    /// destination readback that leaves every catalog read-only.
    func status(_ status: PhoneModelPickerStatus) -> String {
        switch (status.source, status.phase) {
        case (_, .loading): text(.modelsLoading)
        case (.destination, .failed): text(.switchProblemUnavailable)
        case (.accountConnections, .failed): text(.modelsUnavailable)
        case (.chatGPT, .failed), (.openCodeGo, .failed): text(.modelsFailed)
        }
    }

    /// Atum's own one-line description under a line-up model's name.
    func tagline(_ tagline: ManagedModelLineup.Tagline) -> String {
        switch tagline {
        case .everyday: text(.taglineEveryday)
        case .hard: text(.taglineHard)
        case .flagship: text(.taglineFlagship) + " · " + design.text("desktop.surfaces.comingSoon")
        }
    }

    /// T3 Code's word for a reasoning level ("Low", "Medium", "High", "Extra
    /// High", "Max", …), English in every locale as T3 shows it (r17). The
    /// pin's `COPY.efforts.*` ("Quick / Balanced / Thorough") is no longer drawn.
    func effortName(_ level: ManagedModelEffort) -> String {
        PhoneModelPickerCatalog.effortLabel(level)
    }
}

/// The keys this pin does not carry yet, with the exact values of the desktop
/// tables (`apps/desktop/src/matrix/model-picker-copy.ts` and the line-up
/// taglines beside it at release/0.20.21), so the pin replaces them with no
/// wording change. `filterWith` keeps the export's `%1$@` placeholder. Listed
/// in the session log; nothing here is hand-edited into `ios/Vendor/AtumDesign`.
enum PhoneModelPickerPendingCopy {
    static let keys: [PhonePickerCopyKey] = [
        .badgeDefault, .favoritesOnly, .filter, .filterWith,
        .taglineEveryday, .taglineHard, .taglineFlagship, .subscriptions,
        .options, .provider, .allProviders, .unavailable, .modelLoading,
        .modelCountOne, .modelCountOther,
        .relayGreyedUnavailable, .relayChipGreyedUnavailable, .relayFallbackWhyMacSlow,
        .runsOn, .runsOnAutomatic, .runsOnNow, .runsOnAsleep, .runsOnFallback,
    ]

    private static let tables: [String: [PhonePickerCopyKey: String]] = [
        "en": [
            .badgeDefault: "Default",
            .favoritesOnly: "Favorites only",
            .filter: "Filter",
            .filterWith: "Filter: %1$@",
            .taglineEveryday: "Good for everyday tasks",
            .taglineHard: "Good for hard tasks",
            .taglineFlagship: "The most powerful model",
            .subscriptions: "Subscriptions",
            .options: "Options",
            .provider: "Provider",
            .allProviders: "All providers",
            .unavailable: "Unavailable",
            .modelLoading: "Loading model…",
            .modelCountOne: "%1$@ model",
            .modelCountOther: "%1$@ models",
            .relayGreyedUnavailable: "Plan unavailable. Connect this Mac to Atum Work.",
            .relayChipGreyedUnavailable: "%1$@ unavailable",
            .relayFallbackWhyMacSlow: "your Mac didn’t answer in time",
            .runsOn: "Runs on",
            .runsOnAutomatic: "Automatic",
            .runsOnNow: "Now: %1$@",
            .runsOnAsleep: "Asleep",
            .runsOnFallback: "If the Mac you choose is asleep, the agent answers from the cloud and tells you.",
        ],
        "vi": [
            .badgeDefault: "Mặc định",
            .favoritesOnly: "Chỉ yêu thích",
            .filter: "Lọc",
            .filterWith: "Lọc: %1$@",
            .taglineEveryday: "Phù hợp tác vụ hàng ngày",
            .taglineHard: "Phù hợp với tác vụ khó khăn",
            .taglineFlagship: "Mô hình quyền năng nhất",
            .subscriptions: "Gói đăng ký",
            .options: "Tùy chọn",
            .provider: "Nhà cung cấp",
            .allProviders: "Mọi nhà cung cấp",
            .unavailable: "Không khả dụng",
            .modelLoading: "Đang tải mô hình…",
            .modelCountOne: "%1$@ mô hình",
            .modelCountOther: "%1$@ mô hình",
            .relayGreyedUnavailable: "Gói chưa khả dụng. Hãy kết nối máy Mac này với Atum Work.",
            .relayChipGreyedUnavailable: "%1$@ chưa khả dụng",
            .relayFallbackWhyMacSlow: "máy Mac của bạn chưa trả lời kịp",
            .runsOn: "Chạy trên",
            .runsOnAutomatic: "Tự động",
            .runsOnNow: "Hiện tại: %1$@",
            .runsOnAsleep: "Đang ngủ",
            .runsOnFallback: "Nếu máy Mac bạn chọn đang ngủ, trợ lý sẽ trả lời từ đám mây và cho bạn biết.",
        ],
        "ja": [
            .badgeDefault: "デフォルト",
            .favoritesOnly: "お気に入りのみ",
            .filter: "フィルター",
            .filterWith: "フィルター: %1$@",
            .taglineEveryday: "日常のタスクに適しています",
            .taglineHard: "難しいタスクに適しています",
            .taglineFlagship: "最も強力なモデル",
            .subscriptions: "サブスクリプション",
            .options: "オプション",
            .provider: "プロバイダー",
            .allProviders: "すべてのプロバイダー",
            .unavailable: "利用不可",
            .modelLoading: "モデルを読み込んでいます…",
            .modelCountOne: "%1$@ 個のモデル",
            .modelCountOther: "%1$@ 個のモデル",
            .relayGreyedUnavailable: "Plan unavailable. Connect this Mac to Atum Work.",
            .relayChipGreyedUnavailable: "%1$@ unavailable",
            .relayFallbackWhyMacSlow: "your Mac didn’t answer in time",
            .runsOn: "実行場所",
            .runsOnAutomatic: "自動",
            .runsOnNow: "現在: %1$@",
            .runsOnAsleep: "スリープ中",
            .runsOnFallback: "選んだ Mac がスリープ中のときは、アシスタントがクラウドから回答してお知らせします。",
        ],
        "zh": [
            .badgeDefault: "默认",
            .favoritesOnly: "仅看收藏",
            .filter: "筛选",
            .filterWith: "筛选：%1$@",
            .taglineEveryday: "适合日常任务",
            .taglineHard: "适合困难任务",
            .taglineFlagship: "最强大的模型",
            .subscriptions: "订阅",
            .options: "选项",
            .provider: "提供方",
            .allProviders: "所有提供方",
            .unavailable: "不可用",
            .modelLoading: "正在加载模型…",
            .modelCountOne: "%1$@ 个模型",
            .modelCountOther: "%1$@ 个模型",
            .relayGreyedUnavailable: "Plan unavailable. Connect this Mac to Atum Work.",
            .relayChipGreyedUnavailable: "%1$@ unavailable",
            .relayFallbackWhyMacSlow: "your Mac didn’t answer in time",
            .runsOn: "运行于",
            .runsOnAutomatic: "自动",
            .runsOnNow: "当前：%1$@",
            .runsOnAsleep: "已休眠",
            .runsOnFallback: "如果你选择的 Mac 已休眠，助手会从云端回答并告诉你。",
        ],
        "zh-Hant": [
            .badgeDefault: "預設",
            .favoritesOnly: "僅看收藏",
            .filter: "篩選",
            .filterWith: "篩選：%1$@",
            .taglineEveryday: "適合日常任務",
            .taglineHard: "適合困難任務",
            .taglineFlagship: "最強大的模型",
            .subscriptions: "訂閱",
            .options: "選項",
            .provider: "提供者",
            .allProviders: "所有提供者",
            .unavailable: "無法使用",
            .modelLoading: "正在載入模型…",
            .modelCountOne: "%1$@ 個模型",
            .modelCountOther: "%1$@ 個模型",
            .relayGreyedUnavailable: "Plan unavailable. Connect this Mac to Atum Work.",
            .relayChipGreyedUnavailable: "%1$@ unavailable",
            .relayFallbackWhyMacSlow: "your Mac didn’t answer in time",
            .runsOn: "執行於",
            .runsOnAutomatic: "自動",
            .runsOnNow: "目前：%1$@",
            .runsOnAsleep: "已休眠",
            .runsOnFallback: "如果你選擇的 Mac 已休眠，助理會從雲端回答並告訴你。",
        ],
    ]

    static var locales: [String] { tables.keys.sorted() }

    /// The pending value for `key` in `locale` (English for a locale without a
    /// table), with the first text argument in place of `%1$@`.
    static func text(_ key: PhonePickerCopyKey, arguments: [AtumCopy.Argument] = [],
                     locale: String) -> String {
        let template = tables[locale]?[key] ?? tables["en"]?[key] ?? key.rawValue
        guard case let .text(value)? = arguments.first else { return template }
        return template.replacingOccurrences(of: "%1$@", with: value)
    }
}
