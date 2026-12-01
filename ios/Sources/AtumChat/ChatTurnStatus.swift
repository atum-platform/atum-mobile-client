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
}
