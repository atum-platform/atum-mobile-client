/// Cloud outcome notices (`io.atum.result.status`). Working and waiting
/// progress remain separate phases on `ChatProgress`.
public enum ChatTurnStatus: String, CaseIterable, Hashable, Sendable {
    case stopped, failed, deadline
    case couldntConfirm = "couldnt_confirm"
    case unfunded
    case trialExpired = "trial_expired"
    case queueFull = "queue_full"
    case memoryNotSaved = "memory_not_saved"
    case couldntVerifyMac = "couldnt_verify_mac"
    case resumingOnDevice = "resuming_on_device"
    case attachmentUnsupported = "attachment_unsupported"
    case threadUnsupported = "thread_unsupported"
    case savedToDrive = "saved_to_drive"
    case savedAsCopy = "saved_as_copy"
    case saveUnconfirmed = "save_unconfirmed"
    case replyUnreadable = "reply_unreadable"
    case turnLimit = "turn_limit"
    case reminderMissed = "reminder_missed"
    case stuck
    case accessFinal = "access_final"
    case dailyCap = "daily_cap"
    case dailyCapWarning = "daily_cap_warning"

    /// Desktop's closed status codes: these end the named question
    /// without an answer. Other codes can accompany work or a real answer.
    public var closesTurn: Bool {
        switch self {
        case .stopped, .failed, .deadline, .couldntConfirm, .unfunded, .trialExpired, .queueFull,
             .couldntVerifyMac, .attachmentUnsupported, .threadUnsupported, .replyUnreadable, .dailyCap:
            return true
        default:
            return false
        }
    }

    /// As on desktop, other notices keep the publisher's details (device
    /// name, attachment kind, etc.). A failed turn uses neutral app copy.
    public var noticeCopyKey: String? {
        self == .failed ? "shared.matrix-agent-status-copy.matrixAgentStatusCopy.failed" : nil
    }

    static let statusPrefix = "shared.matrix-agent-status-copy.matrixAgentStatusCopy."
    public static let accessRemedyKey = statusPrefix + "accessRemedy"

    /// Desktop `matrixAgentStatusText(code, locale)` with no details, as
    /// export keys: the sentence, then the one access remedy where desktop
    /// appends it. `attachment_unsupported` without details reads desktop's
    /// default (`attachmentUnreadable`); `resuming_on_device` names desktop's
    /// default device ("Mac").
    public var statusCopyKeys: [String] {
        let sentence: String = switch self {
        case .stopped: "stopped"
        case .failed: "failed"
        case .deadline: "deadline"
        case .couldntConfirm: "couldntConfirm"
        case .unfunded: "unfunded"
        case .trialExpired: "trialExpired"
        case .queueFull: "queueFull"
        case .memoryNotSaved: "memoryNotSaved"
        case .couldntVerifyMac: "couldntVerifyMac"
        case .resumingOnDevice: "resumingOnDevice"
        case .attachmentUnsupported: "attachmentUnreadable"
        case .threadUnsupported: "threadUnsupported"
        case .savedToDrive: "savedToDrive"
        case .savedAsCopy: "savedAsCopy"
        case .saveUnconfirmed: "saveUnconfirmed"
        case .replyUnreadable: "replyUnreadable"
        case .turnLimit: "turnLimit"
        case .reminderMissed: "reminderMissed"
        case .stuck: "stuck"
        case .accessFinal: "accessFinal"
        case .dailyCap: "dailyCap"
        case .dailyCapWarning: "dailyCapWarning"
        }
        switch self {
        case .unfunded, .trialExpired, .accessFinal:
            return [Self.statusPrefix + sentence, Self.accessRemedyKey]
        default:
            return [Self.statusPrefix + sentence]
        }
    }

    /// The device argument desktop passes when the code names none.
    static let defaultDevice = "Mac"

    /// The line a coded notice shows, as desktop's chat draws it
    /// (`app.tsx`): `failed` reads Atum's neutral words; every other code
    /// keeps the publisher's body, which can carry details the code does
    /// not (device names, attachment kind). Only a coded notice that arrives
    /// with no words at all reads the code's exported sentence. Nil means
    /// the body (or the existing app-bot line) stands.
    /// `exported(key, argument)` returns nil when the pin lacks the key.
    public static func noticeLine(status: ChatTurnStatus?, body: String,
                                  exported: (String, String?) -> String?) -> String? {
        guard let status else { return nil }
        if let key = status.noticeCopyKey, let text = exported(key, nil) { return text }
        guard body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        var parts: [String] = []
        for key in status.statusCopyKeys {
            let argument = status == .resumingOnDevice && key != accessRemedyKey ? defaultDevice : nil
            guard let text = exported(key, argument) else { return nil }
            parts.append(text)
        }
        return parts.joined(separator: " ")
    }
}
