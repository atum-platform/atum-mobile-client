import Foundation

/// P-4b Team Space › Marketplace words, locked by the copy owner (Gemini 4 Neon,
/// 2026-12-18) for en, vi, ja, zh-Hans and zh-Hant. Kept here, beside the
/// contract, so the package tests can check every locale; the app reads it with
/// `design.locale`. The page tab's own title stays `TeamSpaceCopy.page(.marketplace)`.
public enum CompanyMarketplaceCopy {
    public enum Key: String, CaseIterable, Sendable {
        case sectionTeamAgents, sectionCatalog
        case badgeOwned, badgeVisiting, badgeAvailable
        case agentReady, agentPreparing, agentPaused, agentEnding
        case kindAgent, kindSkill, kindPet
        case tryAsking, copyPrompt, copiedPrompt
        case loadError, loading
    }

    public static let locales = ["en", "vi", "ja", "zh-Hans", "zh-Hant"]

    /// The table's locale for the app's (`zh` is the export's Simplified Chinese).
    public static func tableLocale(_ locale: String) -> String {
        let value = locale.lowercased()
        if value.hasPrefix("zh-hant") || value.hasPrefix("zh-tw") || value.hasPrefix("zh-hk") { return "zh-Hant" }
        if value.hasPrefix("zh") { return "zh-Hans" }
        if value.hasPrefix("vi") { return "vi" }
        if value.hasPrefix("ja") { return "ja" }
        return "en"
    }

    public static func text(_ key: Key, locale: String) -> String {
        let row = tables[key]
        return row?[tableLocale(locale)] ?? row?["en"] ?? key.rawValue
    }

    public static func agentState(_ state: CompanyStoreAgent.State, locale: String) -> String {
        switch state {
        case .ready: text(.agentReady, locale: locale)
        case .preparing: text(.agentPreparing, locale: locale)
        case .paused: text(.agentPaused, locale: locale)
        case .ending: text(.agentEnding, locale: locale)
        }
    }

    public static func kind(_ kind: StoreCatalogItem.Kind, locale: String) -> String {
        switch kind {
        case .agent: text(.kindAgent, locale: locale)
        case .skill: text(.kindSkill, locale: locale)
        case .pet: text(.kindPet, locale: locale)
        }
    }

    public static func ownership(_ state: StoreOwnership.State, locale: String) -> String {
        switch state {
        case .owned: text(.badgeOwned, locale: locale)
        case .visiting: text(.badgeVisiting, locale: locale)
        case .available: text(.badgeAvailable, locale: locale)
        }
    }

    public static let tables: [Key: [String: String]] = [
        .sectionTeamAgents: [
            "en": "On your team", "vi": "Trong nhóm của bạn", "ja": "チームのメンバー",
            "zh-Hans": "团队中的 AI", "zh-Hant": "團隊中的 AI",
        ],
        .sectionCatalog: [
            "en": "Available for your team", "vi": "Dành cho nhóm của bạn", "ja": "チーム向けカタログ",
            "zh-Hans": "团队目录", "zh-Hant": "團隊目錄",
        ],
        .badgeOwned: [
            "en": "On your team", "vi": "Đã có trong nhóm", "ja": "導入済み",
            "zh-Hans": "已在团队中", "zh-Hant": "已在團隊中",
        ],
        .badgeVisiting: [
            "en": "Visiting", "vi": "Đang trải nghiệm", "ja": "お試し中",
            "zh-Hans": "体验中", "zh-Hant": "體驗中",
        ],
        .badgeAvailable: [
            "en": "Available", "vi": "Sẵn sàng", "ja": "利用可能",
            "zh-Hans": "可用", "zh-Hant": "可用",
        ],
        .agentReady: [
            "en": "Ready", "vi": "Sẵn sàng", "ja": "準備完了",
            "zh-Hans": "已就绪", "zh-Hant": "已就緒",
        ],
        .agentPreparing: [
            "en": "Setting up", "vi": "Đang thiết lập", "ja": "準備中",
            "zh-Hans": "正在设置", "zh-Hant": "正在設定",
        ],
        .agentPaused: [
            "en": "Paused", "vi": "Đang tạm dừng", "ja": "一時停止中",
            "zh-Hans": "已暂停", "zh-Hant": "已暫停",
        ],
        .agentEnding: [
            "en": "Ending soon", "vi": "Sắp kết thúc", "ja": "まもなく終了",
            "zh-Hans": "即将结束", "zh-Hant": "即將結束",
        ],
        .kindAgent: [
            "en": "Agent", "vi": "Trợ lý AI", "ja": "エージェント",
            "zh-Hans": "智能体", "zh-Hant": "智能體",
        ],
        .kindSkill: [
            "en": "Skill", "vi": "Kỹ năng", "ja": "スキル",
            "zh-Hans": "技能", "zh-Hant": "技能",
        ],
        .kindPet: [
            "en": "Companion", "vi": "Bạn đồng hành", "ja": "コンパニオン",
            "zh-Hans": "伙伴", "zh-Hant": "夥伴",
        ],
        .tryAsking: [
            "en": "Try asking", "vi": "Thử hỏi", "ja": "試してみる",
            "zh-Hans": "试着问", "zh-Hant": "試著問",
        ],
        .copyPrompt: [
            "en": "Copy prompt", "vi": "Sao chép gợi ý", "ja": "プロンプトをコピー",
            "zh-Hans": "复制提示词", "zh-Hant": "複製提示詞",
        ],
        .copiedPrompt: [
            "en": "Copied", "vi": "Đã sao chép", "ja": "コピーしました",
            "zh-Hans": "已复制", "zh-Hant": "已複製",
        ],
        .loadError: [
            "en": "Couldn’t load Marketplace.", "vi": "Không tải được Marketplace.",
            "ja": "マーケットプレイスを読み込めませんでした。",
            "zh-Hans": "无法加载市场。", "zh-Hant": "無法載入市集。",
        ],
        .loading: [
            "en": "Loading Marketplace…", "vi": "Đang tải Marketplace…",
            "ja": "マーケットプレイスを読み込み中…",
            "zh-Hans": "正在加载市场…", "zh-Hant": "正在載入市集…",
        ],
    ]
}
