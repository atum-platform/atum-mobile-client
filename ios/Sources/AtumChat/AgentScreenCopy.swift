import Foundation

/// The agent's Screen words in the pinned design export (desktop wave 4m,
/// `apps/desktop/shared/matrix-agent-screen-copy.ts`, pinned at desktop
/// `a0e27fd7`). Every key resolves in all five export locales.
public enum AgentScreenCopyKey: String, CaseIterable, Sendable {
    case tab
    case agentUsing
    case youControl
    case handingBack
    case elsewhere
    case takeOver
    case handBack
    case handBackContinue
    case handBackForce
    case handBackForceHint
    case reconnect
    case watchLine
    case controlLine
    case connecting
    case idle
    case streamLost
    case controlMoved
    case unavailable
    case ownerOnly
    case continueMessage

    public static let namespace = "shared.matrix-agent-screen-copy.copy."

    public var exportKey: String { Self.namespace + rawValue }

    /// The four lines that name the agent take its display name, never translated.
    public var takesName: Bool {
        switch self {
        case .agentUsing, .watchLine, .controlLine, .idle: true
        default: false
        }
    }

    /// Reused, already pinned: Watch on the working line, and the way back.
    public static let watch = "shared.matrix-agent-desk-copy.matrixAgentDeskCopy.watch"
    public static let backToChat = "src.matrix.workbench-copy.copy.backToChat"
    public static let backToChatLabel = "src.matrix.workbench-copy.copy.backToChatLabel"
}

/// Phone-only Screen words the export does not carry. Desktop needs neither:
/// it has a hardware keyboard, and its rooms all take the continuation. The
/// app asks the pin first; these answer until the next export pins the keys.
/// Nothing here is hand-edited into `ios/Vendor/AtumDesign`.
public enum AgentScreenPhonePendingCopy {
    public enum Key: String, CaseIterable, Sendable {
        /// The control-mode button that raises the iPhone keyboard.
        case keyboard
        /// In control in a legacy encrypted chat with an ask open: this phone
        /// can only hand back, so say how the agent continues. Takes the name.
        case continueInChat

        public static let namespace = "shared.matrix-phone-agent-screen-copy.copy."
        public var exportKey: String { Self.namespace + rawValue }
        public var takesName: Bool { self == .continueInChat }
    }

    public static let locales = ["en", "ja", "vi", "zh", "zh-Hant"]

    private static let tables: [String: [Key: String]] = [
        "en": [
            .keyboard: "Keyboard",
            .continueInChat: "Hand back, then reply in the chat so %1$@ carries on.",
        ],
        "vi": [
            .keyboard: "Bàn phím",
            .continueInChat: "Trả lại, rồi nhắn trong cuộc trò chuyện để %1$@ làm tiếp.",
        ],
        "ja": [
            .keyboard: "キーボード",
            .continueInChat: "戻したあと、チャットで返信すると%1$@が続けます。",
        ],
        "zh": [
            .keyboard: "键盘",
            .continueInChat: "交还后，在聊天中回复，%1$@就会继续。",
        ],
        "zh-Hant": [
            .keyboard: "鍵盤",
            .continueInChat: "交還後，在聊天中回覆，%1$@就會繼續。",
        ],
    ]

    /// The pending value in `locale` (English for a locale without a table),
    /// with `name` in place of `%1$@`.
    public static func text(_ key: Key, locale: String, name: String? = nil) -> String {
        let template = tables[locale]?[key] ?? tables["en"]?[key] ?? key.rawValue
        guard let name else { return template }
        return template.replacingOccurrences(of: "%1$@", with: name)
    }
}
