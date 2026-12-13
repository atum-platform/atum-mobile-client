import Foundation

/// REQ-AGENT-INCOGNITO-01 (`atum.chat-memory/1`) C2b: "Pause memory for this
/// chat", Neon's locked five-locale copy (`copy-chat-memory-v1-20261213.md`,
/// 2026-12-13) verbatim: 115 keys, 575 strings, NFC. Desktop C1 exports the
/// same keys under `src.matrix.chat-memory-copy.copies.*`; once
/// `ios/Vendor/AtumDesign` carries a key, the pinned value wins
/// (`text(_:locale:exported:)`). Nothing here is hand-edited into the vendor
/// bundle.
///
/// Only `stateOffResumedSubtitle` takes an argument: `%1$@`, the localized
/// resume time. `format(_:arguments:)` fills positional `%N$@` / `%N$lld`
/// tokens in one pass, so an argument is never re-read as a token.
public enum ChatMemoryPendingCopy {
    public enum Key: String, CaseIterable, Sendable {
        // Section 1: entry point, menu actions, toggle and accessibility labels.
        case featureTitle
        case featureFullTitle
        case menuPauseAction
        case menuResumeAction
        case menuViewStatusAction
        case detailsSectionTitle
        case detailsToggleTitle
        case detailsToggleSubtitleOff
        case detailsToggleSubtitleOn
        case detailsLearnMoreAction
        case toggleAccessibilityLabel
        case toggleAccessibilityHintOff
        case toggleAccessibilityHintOn
        case badgeAccessibilityLabel
        // Section 2: active badge and all seven display states.
        case badgeActive
        case badgeTurningOn
        case badgeTurningOff
        case badgeStatusUnknown
        case badgeNotEnforced
        case stateUnknownTitle
        case stateUnknownSubtitle
        case stateOffTitle
        case stateOffSubtitle
        case stateOffResumedSubtitle
        case stateTurningOnTitle
        case stateTurningOnSubtitle
        case stateOnTitle
        case stateOnSubtitle
        case stateTurningOffTitle
        case stateTurningOffSubtitle
        case stateRefusedTitle
        case stateRefusedSubtitle
        case stateIneligibleTitle
        case stateIneligibleSubtitle
        // Section 3: knowledge-base status line.
        case kbStatusReconciling
        case kbStatusReconcilingDetail
        case kbStatusPurged
        case kbStatusPurgedDetail
        case kbStatusReconcilingAccessibility
        case kbStatusPurgedAccessibility
        // Section 4: turn-on, turn-off and how-it-works sheets.
        case turnOnTitle
        case turnOnSubtitle
        case turnOnBulletNotSaved
        case turnOnBulletExistingKnowledge
        case turnOnBulletKnowledgeBaseRemoved
        case turnOnBulletChatsAndThreads
        case turnOnBulletFilesAndTasks
        case turnOnBulletWaitForConfirmation
        case turnOnConfirmAction
        case turnOnConfirmingAction
        case turnOnCancelAction
        case turnOffTitle
        case turnOffWarning
        case turnOffBulletStartsAgain
        case turnOffBulletThreads
        case turnOffConfirmAction
        case turnOffConfirmingAction
        case turnOffCancelAction
        case infoTitle
        case infoSectionWhenOnHeading
        case infoBulletNoNewMemory
        case infoBulletStillKnows
        case infoBulletKbRemoved
        case infoSectionWhatStaysHeading
        case infoBulletTranscriptStays
        case infoBulletEarlierMemoriesStay
        case infoBulletFilesTasksSaved
        case infoSectionTimingHeading
        case infoBulletWholeChatThreads
        case infoBulletWaitOn
        case infoBulletResumeBoundary
        case infoCloseAction
        // Section 5: composer hold and send-authority guard (§9.2).
        case composerHoldTurningOn
        case composerHoldTurningOff
        case composerCheckingStatus
        case sendHeldDraftKeptNote
        case sendHeldChangedPausedAgainTitle
        case sendHeldChangedPausedAgainBody
        case sendHeldNoLongerPausedTitle
        case sendHeldNoLongerPausedBody
        case sendHeldResumingTitle
        case sendHeldResumingBody
        case sendHeldCapabilityLostTitle
        case sendHeldCapabilityLostBody
        case sendHeldUnknownTitle
        case sendHeldUnknownBody
        case sendHeldIneligibleTitle
        case sendHeldIneligibleBody
        case sendHeldActionConfirmSendPaused
        case sendHeldActionSendUnpaused
        case sendHeldActionPauseAgain
        case sendHeldActionRetryCheck
        case sendHeldActionCancel
        case sendStaleResendNotice
        // Section 6: ineligible reasons, errors and confirmations.
        case ineligibleNoVerifiedBinding
        case ineligibleCompanyCosRoom
        case ineligibleCompanyRoom
        case ineligibleNotPersonalAssistantRoom
        case ineligibleRoomTombstoned
        case ineligibleControlsRoom
        case ineligibleNotJoined
        case ineligibleFallback
        case errorInvalid
        case errorUnauthorized
        case errorNotOwnerRoom
        case errorGenerationConflict
        case errorEnforcementUnavailable
        case errorIneligible
        case errorUnavailable
        case errorNetworkUnknown
        case errorSignInAgainAction
        case errorRefreshStatusAction
        case toastPausedConfirmed
        case toastResumedConfirmed
        case toastStillApplying

        public static let namespace = "src.matrix.chat-memory-copy.copies."
        public var exportKey: String { Self.namespace + rawValue }

        /// The positional arguments the key takes, in order.
        public var argumentKinds: [ArgumentKind] {
            self == .stateOffResumedSubtitle ? [.text] : []
        }
    }

    /// `%N$@` takes text, `%N$lld` a number (AtumCopy's `.text` / `.number`).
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
            .featureTitle: "Pause memory",
            .featureFullTitle: "Pause memory for this chat",
            .menuPauseAction: "Pause memory",
            .menuResumeAction: "Resume memory",
            .menuViewStatusAction: "Memory status",
            .detailsSectionTitle: "Memory",
            .detailsToggleTitle: "Pause memory for this chat",
            .detailsToggleSubtitleOff: "Messages here can be saved to your assistant’s memory and knowledge base.",
            .detailsToggleSubtitleOn: "Nothing from this chat is saved to memory or your knowledge base while paused.",
            .detailsLearnMoreAction: "How this works",
            .toggleAccessibilityLabel: "Pause memory for this chat",
            .toggleAccessibilityHintOff: "Stops saving new messages from this chat to your assistant’s memory and knowledge base.",
            .toggleAccessibilityHintOn: "Resumes saving new messages from this chat to your assistant’s memory and knowledge base.",
            .badgeAccessibilityLabel: "Memory paused for this chat. Open details.",
            .badgeActive: "Memory paused",
            .badgeTurningOn: "Pausing memory…",
            .badgeTurningOff: "Resuming memory…",
            .badgeStatusUnknown: "Memory status unknown",
            .badgeNotEnforced: "Memory pause unavailable",
            .stateUnknownTitle: "Status unknown",
            .stateUnknownSubtitle: "Couldn’t verify whether memory is paused for this chat. Check your connection and try again.",
            .stateOffTitle: "Memory on",
            .stateOffSubtitle: "Your assistant can save information from this chat to its memory and your knowledge base.",
            .stateOffResumedSubtitle: "Memory resumed. Messages sent after %1$@ can be saved; earlier messages stay out of memory.",
            .stateTurningOnTitle: "Pausing memory…",
            .stateTurningOnSubtitle: "Waiting for confirmation before pausing takes effect. Wait for confirmation before sending anything sensitive.",
            .stateOnTitle: "Memory paused",
            .stateOnSubtitle: "Nothing from this chat is saved to your assistant’s memory or knowledge base, and other chats can’t look it up. Your assistant still knows what it already knew.",
            .stateTurningOffTitle: "Resuming memory…",
            .stateTurningOffSubtitle: "Memory pause is no longer active. New messages may be saved as soon as resuming begins.",
            .stateRefusedTitle: "Memory pause couldn’t be confirmed",
            .stateRefusedSubtitle: "This assistant can’t keep memory paused right now. New messages may be saved until this is restored.",
            .stateIneligibleTitle: "Not available for this chat",
            .stateIneligibleSubtitle: "Pausing memory is only available in your personal assistant chats.",
            .kbStatusReconciling: "Removing this chat’s copy from your knowledge base…",
            .kbStatusReconcilingDetail: "This chat’s copy is being removed from your knowledge base.",
            .kbStatusPurged: "Removed from your knowledge base",
            .kbStatusPurgedDetail: "This chat’s copy has been removed from your knowledge base. Things your assistant already saved before you paused stay until you remove them.",
            .kbStatusReconcilingAccessibility: "Knowledge base status: removing this chat’s copy.",
            .kbStatusPurgedAccessibility: "Knowledge base status: removed from your knowledge base.",
            .turnOnTitle: "Pause memory for this chat?",
            .turnOnSubtitle: "What to know before pausing:",
            .turnOnBulletNotSaved: "Nothing from this chat is saved to your assistant’s memory or knowledge base while paused, and other chats can’t look this chat up.",
            .turnOnBulletExistingKnowledge: "Your assistant still knows what it already knew. Things it already saved before now stay until you remove them.",
            .turnOnBulletKnowledgeBaseRemoved: "Turning this on removes this chat’s copy from your knowledge base.",
            .turnOnBulletChatsAndThreads: "This conversation stays in Chats until you delete it. Pausing applies to the whole chat, including its threads.",
            .turnOnBulletFilesAndTasks: "Files and tasks you ask for are still saved.",
            .turnOnBulletWaitForConfirmation: "Turning this on can take a moment. Wait for confirmation before sending anything sensitive.",
            .turnOnConfirmAction: "Pause memory",
            .turnOnConfirmingAction: "Pausing…",
            .turnOnCancelAction: "Cancel",
            .turnOffTitle: "Resume memory for this chat?",
            .turnOffWarning: "As soon as you start turning this off, new messages may be saved.",
            .turnOffBulletStartsAgain: "After you turn this off, saving starts again for new messages. Everything earlier in this chat stays out of memory for good.",
            .turnOffBulletThreads: "This applies to the whole chat, including its threads.",
            .turnOffConfirmAction: "Resume memory",
            .turnOffConfirmingAction: "Resuming…",
            .turnOffCancelAction: "Keep paused",
            .infoTitle: "How pausing memory works",
            .infoSectionWhenOnHeading: "While memory is paused",
            .infoBulletNoNewMemory: "Nothing from this chat is saved to your assistant’s memory or knowledge base, and other chats can’t look it up.",
            .infoBulletStillKnows: "Your assistant still knows what it already knew.",
            .infoBulletKbRemoved: "Turning it on removes this chat’s copy from your knowledge base.",
            .infoSectionWhatStaysHeading: "What stays saved",
            .infoBulletTranscriptStays: "The conversation itself stays in Chats until you delete it.",
            .infoBulletEarlierMemoriesStay: "Things your assistant already saved before this was turned on stay until you remove them.",
            .infoBulletFilesTasksSaved: "Files and tasks you ask for are still saved.",
            .infoSectionTimingHeading: "Scope and timing",
            .infoBulletWholeChatThreads: "It applies to the whole chat, including its threads.",
            .infoBulletWaitOn: "Turning it on can take a moment. Wait for confirmation before sending anything sensitive.",
            .infoBulletResumeBoundary: "As soon as you start turning it off, new messages may be saved. After it turns off, saving starts again while everything earlier in this chat stays out.",
            .infoCloseAction: "Done",
            .composerHoldTurningOn: "Pausing memory for this chat… Sending is held until confirmed.",
            .composerHoldTurningOff: "Resuming memory for this chat… Sending is held until this finishes.",
            .composerCheckingStatus: "Checking memory status before sending…",
            .sendHeldDraftKeptNote: "Your message wasn’t sent and is still in the composer.",
            .sendHeldChangedPausedAgainTitle: "Memory status changed on another device",
            .sendHeldChangedPausedAgainBody: "Memory for this chat was changed elsewhere and is now paused again. Confirm you still want to send this message.",
            .sendHeldNoLongerPausedTitle: "Memory is no longer paused",
            .sendHeldNoLongerPausedBody: "Memory for this chat was resumed on another device, so your message wasn’t sent. Pause memory again before sending anything sensitive, or choose to send with memory on.",
            .sendHeldResumingTitle: "Memory is turning back on",
            .sendHeldResumingBody: "Turning off memory pause has started for this chat, so new messages may be saved. Your message wasn’t sent.",
            .sendHeldCapabilityLostTitle: "Memory pause can’t be confirmed right now",
            .sendHeldCapabilityLostBody: "This assistant can’t verify memory pause right now, so your message wasn’t sent. Try again shortly, or send with memory on.",
            .sendHeldUnknownTitle: "Couldn’t verify memory status",
            .sendHeldUnknownBody: "Couldn’t check whether memory is paused for this chat, so your message hasn’t been sent yet. Check your connection and retry the check.",
            .sendHeldIneligibleTitle: "Memory pause isn’t available here",
            .sendHeldIneligibleBody: "Pausing memory isn’t available for this chat, so your message wasn’t sent. You can still send it with memory on.",
            .sendHeldActionConfirmSendPaused: "Send with memory paused",
            .sendHeldActionSendUnpaused: "Send with memory on",
            .sendHeldActionPauseAgain: "Pause memory again",
            .sendHeldActionRetryCheck: "Retry check",
            .sendHeldActionCancel: "Cancel",
            .sendStaleResendNotice: "Memory status changed while your message was waiting. Review it and send again.",
            .ineligibleNoVerifiedBinding: "This chat isn’t linked to a personal assistant that supports pausing memory.",
            .ineligibleCompanyCosRoom: "Pausing memory isn’t available in company assistant chats.",
            .ineligibleCompanyRoom: "Pausing memory isn’t available in Team Space or company chats.",
            .ineligibleNotPersonalAssistantRoom: "Pausing memory is only available in your personal assistant chats, not in person, group, or app chats.",
            .ineligibleRoomTombstoned: "This chat is no longer active, so its memory setting can’t be changed.",
            .ineligibleControlsRoom: "Pausing memory isn’t available in this system chat.",
            .ineligibleNotJoined: "You’re no longer a member of this chat.",
            .ineligibleFallback: "Pausing memory isn’t available for this chat.",
            .errorInvalid: "Couldn’t update the memory setting for this chat. Try again.",
            .errorUnauthorized: "Your session expired. Sign in again to manage memory for this chat.",
            .errorNotOwnerRoom: "Only the owner of this assistant chat can change its memory setting.",
            .errorGenerationConflict: "Memory status for this chat changed on another device. Showing the latest status.",
            .errorEnforcementUnavailable: "This assistant can’t pause memory right now. Try again after it finishes updating.",
            .errorIneligible: "Pausing memory isn’t available for this chat.",
            .errorUnavailable: "Couldn’t verify memory status right now. Try again in a moment.",
            .errorNetworkUnknown: "Couldn’t verify whether the change went through. Check your connection and refresh status.",
            .errorSignInAgainAction: "Sign in again",
            .errorRefreshStatusAction: "Refresh status",
            .toastPausedConfirmed: "Memory paused for this chat.",
            .toastResumedConfirmed: "Memory resumed for this chat. Earlier messages stay out of memory.",
            .toastStillApplying: "Still pausing memory for this chat. Wait for confirmation before sending anything sensitive.",
        ],
        "vi": [
            .featureTitle: "Tạm dừng ghi nhớ",
            .featureFullTitle: "Tạm dừng ghi nhớ cho cuộc trò chuyện này",
            .menuPauseAction: "Tạm dừng ghi nhớ",
            .menuResumeAction: "Tiếp tục ghi nhớ",
            .menuViewStatusAction: "Trạng thái ghi nhớ",
            .detailsSectionTitle: "Bộ nhớ",
            .detailsToggleTitle: "Tạm dừng ghi nhớ cho cuộc trò chuyện này",
            .detailsToggleSubtitleOff: "Tin nhắn ở đây có thể được lưu vào bộ nhớ và kho kiến thức của trợ lý.",
            .detailsToggleSubtitleOn: "Khi đang tạm dừng, không có nội dung nào từ cuộc trò chuyện này được lưu vào bộ nhớ hay kho kiến thức.",
            .detailsLearnMoreAction: "Cách hoạt động",
            .toggleAccessibilityLabel: "Tạm dừng ghi nhớ cho cuộc trò chuyện này",
            .toggleAccessibilityHintOff: "Dừng lưu tin nhắn mới từ cuộc trò chuyện này vào bộ nhớ và kho kiến thức của trợ lý.",
            .toggleAccessibilityHintOn: "Tiếp tục lưu tin nhắn mới từ cuộc trò chuyện này vào bộ nhớ và kho kiến thức của trợ lý.",
            .badgeAccessibilityLabel: "Đã tạm dừng ghi nhớ cho cuộc trò chuyện này. Mở chi tiết.",
            .badgeActive: "Đã tạm dừng ghi nhớ",
            .badgeTurningOn: "Đang tạm dừng ghi nhớ…",
            .badgeTurningOff: "Đang tiếp tục ghi nhớ…",
            .badgeStatusUnknown: "Chưa rõ trạng thái ghi nhớ",
            .badgeNotEnforced: "Không thể tạm dừng ghi nhớ",
            .stateUnknownTitle: "Chưa rõ trạng thái",
            .stateUnknownSubtitle: "Chưa xác minh được liệu cuộc trò chuyện này có đang tạm dừng ghi nhớ hay không. Kiểm tra kết nối rồi thử lại.",
            .stateOffTitle: "Đang bật ghi nhớ",
            .stateOffSubtitle: "Trợ lý có thể lưu thông tin từ cuộc trò chuyện này vào bộ nhớ và kho kiến thức của bạn.",
            .stateOffResumedSubtitle: "Đã tiếp tục ghi nhớ. Tin nhắn gửi sau %1$@ có thể được lưu; các tin nhắn trước đó vẫn không được lưu vào bộ nhớ.",
            .stateTurningOnTitle: "Đang tạm dừng ghi nhớ…",
            .stateTurningOnSubtitle: "Đang chờ xác nhận trước khi việc tạm dừng có hiệu lực. Hãy đợi xác nhận trước khi gửi thông tin nhạy cảm.",
            .stateOnTitle: "Đã tạm dừng ghi nhớ",
            .stateOnSubtitle: "Không có nội dung nào từ cuộc trò chuyện này được lưu vào bộ nhớ hay kho kiến thức của trợ lý, và các cuộc trò chuyện khác không thể tra cứu cuộc trò chuyện này. Trợ lý vẫn biết những gì đã biết trước đó.",
            .stateTurningOffTitle: "Đang tiếp tục ghi nhớ…",
            .stateTurningOffSubtitle: "Việc tạm dừng ghi nhớ không còn hiệu lực. Tin nhắn mới có thể được lưu ngay khi quá trình tiếp tục bắt đầu.",
            .stateRefusedTitle: "Chưa thể xác nhận tạm dừng ghi nhớ",
            .stateRefusedSubtitle: "Trợ lý này hiện chưa thể duy trì việc tạm dừng ghi nhớ. Tin nhắn mới có thể được lưu cho đến khi tính năng này hoạt động lại.",
            .stateIneligibleTitle: "Không khả dụng cho cuộc trò chuyện này",
            .stateIneligibleSubtitle: "Tạm dừng ghi nhớ chỉ khả dụng trong các cuộc trò chuyện với trợ lý cá nhân của bạn.",
            .kbStatusReconciling: "Đang gỡ bản sao của cuộc trò chuyện này khỏi kho kiến thức…",
            .kbStatusReconcilingDetail: "Bản sao của cuộc trò chuyện này đang được gỡ khỏi kho kiến thức của bạn.",
            .kbStatusPurged: "Đã gỡ khỏi kho kiến thức",
            .kbStatusPurgedDetail: "Bản sao của cuộc trò chuyện này đã được gỡ khỏi kho kiến thức của bạn. Những gì trợ lý đã lưu trước khi bạn tạm dừng vẫn được giữ lại cho đến khi bạn tự gỡ.",
            .kbStatusReconcilingAccessibility: "Trạng thái kho kiến thức: đang gỡ bản sao của cuộc trò chuyện này.",
            .kbStatusPurgedAccessibility: "Trạng thái kho kiến thức: đã gỡ khỏi kho kiến thức của bạn.",
            .turnOnTitle: "Tạm dừng ghi nhớ cho cuộc trò chuyện này?",
            .turnOnSubtitle: "Những điều cần biết trước khi tạm dừng:",
            .turnOnBulletNotSaved: "Khi đang tạm dừng, không có nội dung nào từ cuộc trò chuyện này được lưu vào bộ nhớ hay kho kiến thức của trợ lý, và các cuộc trò chuyện khác không thể tra cứu cuộc trò chuyện này.",
            .turnOnBulletExistingKnowledge: "Trợ lý vẫn biết những gì đã biết trước đó. Những gì trợ lý đã lưu trước lúc này vẫn được giữ lại cho đến khi bạn gỡ đi.",
            .turnOnBulletKnowledgeBaseRemoved: "Khi bật, bản sao của cuộc trò chuyện này sẽ được gỡ khỏi kho kiến thức của bạn.",
            .turnOnBulletChatsAndThreads: "Cuộc trò chuyện này vẫn ở lại trong mục Trò chuyện cho đến khi bạn xóa. Việc tạm dừng áp dụng cho toàn bộ cuộc trò chuyện, bao gồm cả các chuỗi thảo luận.",
            .turnOnBulletFilesAndTasks: "Các tệp và tác vụ bạn yêu cầu vẫn được lưu.",
            .turnOnBulletWaitForConfirmation: "Việc bật có thể mất một lúc. Hãy đợi xác nhận trước khi gửi thông tin nhạy cảm.",
            .turnOnConfirmAction: "Tạm dừng ghi nhớ",
            .turnOnConfirmingAction: "Đang tạm dừng…",
            .turnOnCancelAction: "Hủy",
            .turnOffTitle: "Tiếp tục ghi nhớ cho cuộc trò chuyện này?",
            .turnOffWarning: "Ngay khi bạn bắt đầu tắt chế độ tạm dừng, tin nhắn mới có thể được lưu.",
            .turnOffBulletStartsAgain: "Sau khi tắt, việc lưu sẽ bắt đầu lại cho tin nhắn mới. Mọi nội dung trước đó trong cuộc trò chuyện này vẫn luôn nằm ngoài bộ nhớ.",
            .turnOffBulletThreads: "Thay đổi này áp dụng cho toàn bộ cuộc trò chuyện, bao gồm cả các chuỗi thảo luận.",
            .turnOffConfirmAction: "Tiếp tục ghi nhớ",
            .turnOffConfirmingAction: "Đang tiếp tục…",
            .turnOffCancelAction: "Giữ tạm dừng",
            .infoTitle: "Cách hoạt động của tạm dừng ghi nhớ",
            .infoSectionWhenOnHeading: "Khi đang tạm dừng ghi nhớ",
            .infoBulletNoNewMemory: "Không có nội dung nào từ cuộc trò chuyện này được lưu vào bộ nhớ hay kho kiến thức của trợ lý, và các cuộc trò chuyện khác không thể tra cứu cuộc trò chuyện này.",
            .infoBulletStillKnows: "Trợ lý vẫn biết những gì đã biết trước đó.",
            .infoBulletKbRemoved: "Khi bật, bản sao của cuộc trò chuyện này sẽ được gỡ khỏi kho kiến thức của bạn.",
            .infoSectionWhatStaysHeading: "Những gì vẫn được giữ lại",
            .infoBulletTranscriptStays: "Bản thân cuộc trò chuyện vẫn ở lại trong mục Trò chuyện cho đến khi bạn xóa.",
            .infoBulletEarlierMemoriesStay: "Những gì trợ lý đã lưu trước khi bật tạm dừng vẫn được giữ lại cho đến khi bạn gỡ đi.",
            .infoBulletFilesTasksSaved: "Các tệp và tác vụ bạn yêu cầu vẫn được lưu.",
            .infoSectionTimingHeading: "Phạm vi và thời điểm",
            .infoBulletWholeChatThreads: "Tính năng này áp dụng cho toàn bộ cuộc trò chuyện, bao gồm cả các chuỗi thảo luận.",
            .infoBulletWaitOn: "Việc bật có thể mất một lúc. Hãy đợi xác nhận trước khi gửi thông tin nhạy cảm.",
            .infoBulletResumeBoundary: "Ngay khi bạn bắt đầu tắt, tin nhắn mới có thể được lưu. Sau khi tắt xong, việc lưu bắt đầu lại còn mọi nội dung trước đó trong cuộc trò chuyện này vẫn nằm ngoài bộ nhớ.",
            .infoCloseAction: "Xong",
            .composerHoldTurningOn: "Đang tạm dừng ghi nhớ cho cuộc trò chuyện này… Tin nhắn sẽ tạm giữ cho đến khi được xác nhận.",
            .composerHoldTurningOff: "Đang tiếp tục ghi nhớ cho cuộc trò chuyện này… Tin nhắn sẽ tạm giữ cho đến khi hoàn tất.",
            .composerCheckingStatus: "Đang kiểm tra trạng thái ghi nhớ trước khi gửi…",
            .sendHeldDraftKeptNote: "Tin nhắn của bạn chưa được gửi và vẫn còn trong ô soạn thảo.",
            .sendHeldChangedPausedAgainTitle: "Trạng thái ghi nhớ đã thay đổi trên thiết bị khác",
            .sendHeldChangedPausedAgainBody: "Chế độ ghi nhớ của cuộc trò chuyện này đã thay đổi ở thiết bị khác và hiện đang tạm dừng trở lại. Hãy xác nhận bạn vẫn muốn gửi tin nhắn này.",
            .sendHeldNoLongerPausedTitle: "Chế độ tạm dừng ghi nhớ đã tắt",
            .sendHeldNoLongerPausedBody: "Chế độ ghi nhớ của cuộc trò chuyện này đã được bật lại trên thiết bị khác nên tin nhắn của bạn chưa được gửi. Hãy tạm dừng ghi nhớ lại trước khi gửi thông tin nhạy cảm, hoặc chọn gửi khi đang bật ghi nhớ.",
            .sendHeldResumingTitle: "Đang bật lại chế độ ghi nhớ",
            .sendHeldResumingBody: "Quá trình tắt tạm dừng ghi nhớ đã bắt đầu cho cuộc trò chuyện này nên tin nhắn mới có thể được lưu. Tin nhắn của bạn chưa được gửi.",
            .sendHeldCapabilityLostTitle: "Hiện chưa thể xác nhận tạm dừng ghi nhớ",
            .sendHeldCapabilityLostBody: "Trợ lý này hiện chưa thể xác minh việc tạm dừng ghi nhớ nên tin nhắn của bạn chưa được gửi. Hãy thử lại sau ít phút hoặc gửi khi đang bật ghi nhớ.",
            .sendHeldUnknownTitle: "Chưa xác minh được trạng thái ghi nhớ",
            .sendHeldUnknownBody: "Chưa kiểm tra được liệu cuộc trò chuyện này có đang tạm dừng ghi nhớ hay không nên tin nhắn của bạn chưa được gửi. Kiểm tra kết nối rồi thử kiểm tra lại.",
            .sendHeldIneligibleTitle: "Không thể tạm dừng ghi nhớ tại đây",
            .sendHeldIneligibleBody: "Tạm dừng ghi nhớ không khả dụng cho cuộc trò chuyện này nên tin nhắn của bạn chưa được gửi. Bạn vẫn có thể gửi khi đang bật ghi nhớ.",
            .sendHeldActionConfirmSendPaused: "Gửi khi đang tạm dừng ghi nhớ",
            .sendHeldActionSendUnpaused: "Gửi khi đang bật ghi nhớ",
            .sendHeldActionPauseAgain: "Tạm dừng ghi nhớ lại",
            .sendHeldActionRetryCheck: "Kiểm tra lại",
            .sendHeldActionCancel: "Hủy",
            .sendStaleResendNotice: "Trạng thái ghi nhớ đã thay đổi trong lúc tin nhắn của bạn đang chờ. Hãy kiểm tra lại rồi gửi lại.",
            .ineligibleNoVerifiedBinding: "Cuộc trò chuyện này chưa liên kết với trợ lý cá nhân có hỗ trợ tạm dừng ghi nhớ.",
            .ineligibleCompanyCosRoom: "Tạm dừng ghi nhớ không khả dụng trong cuộc trò chuyện với trợ lý của công ty.",
            .ineligibleCompanyRoom: "Tạm dừng ghi nhớ không khả dụng trong Không gian nhóm hoặc cuộc trò chuyện của công ty.",
            .ineligibleNotPersonalAssistantRoom: "Tạm dừng ghi nhớ chỉ khả dụng trong cuộc trò chuyện với trợ lý cá nhân, không áp dụng cho trò chuyện với người khác, nhóm hoặc ứng dụng.",
            .ineligibleRoomTombstoned: "Cuộc trò chuyện này không còn hoạt động nên không thể thay đổi cài đặt ghi nhớ.",
            .ineligibleControlsRoom: "Tạm dừng ghi nhớ không khả dụng trong cuộc trò chuyện hệ thống này.",
            .ineligibleNotJoined: "Bạn không còn là thành viên của cuộc trò chuyện này.",
            .ineligibleFallback: "Tạm dừng ghi nhớ không khả dụng cho cuộc trò chuyện này.",
            .errorInvalid: "Chưa cập nhật được cài đặt ghi nhớ cho cuộc trò chuyện này. Hãy thử lại.",
            .errorUnauthorized: "Phiên đăng nhập đã hết hạn. Đăng nhập lại để quản lý bộ nhớ cho cuộc trò chuyện này.",
            .errorNotOwnerRoom: "Chỉ chủ sở hữu của cuộc trò chuyện trợ lý này mới có thể thay đổi cài đặt ghi nhớ.",
            .errorGenerationConflict: "Trạng thái ghi nhớ của cuộc trò chuyện này vừa thay đổi trên thiết bị khác. Đang hiển thị trạng thái mới nhất.",
            .errorEnforcementUnavailable: "Trợ lý này hiện chưa thể tạm dừng ghi nhớ. Hãy thử lại sau khi trợ lý cập nhật xong.",
            .errorIneligible: "Tạm dừng ghi nhớ không khả dụng cho cuộc trò chuyện này.",
            .errorUnavailable: "Hiện chưa xác minh được trạng thái ghi nhớ. Hãy thử lại sau giây lát.",
            .errorNetworkUnknown: "Chưa xác minh được liệu thay đổi đã được áp dụng hay chưa. Kiểm tra kết nối và làm mới trạng thái.",
            .errorSignInAgainAction: "Đăng nhập lại",
            .errorRefreshStatusAction: "Làm mới trạng thái",
            .toastPausedConfirmed: "Đã tạm dừng ghi nhớ cho cuộc trò chuyện này.",
            .toastResumedConfirmed: "Đã tiếp tục ghi nhớ cho cuộc trò chuyện này. Các tin nhắn trước đó vẫn không được lưu vào bộ nhớ.",
            .toastStillApplying: "Vẫn đang tạm dừng ghi nhớ cho cuộc trò chuyện này. Hãy đợi xác nhận trước khi gửi thông tin nhạy cảm.",
        ],
        "ja": [
            .featureTitle: "記憶を一時停止",
            .featureFullTitle: "このチャットの記憶を一時停止",
            .menuPauseAction: "記憶を一時停止",
            .menuResumeAction: "記憶を再開",
            .menuViewStatusAction: "記憶の状態",
            .detailsSectionTitle: "記憶",
            .detailsToggleTitle: "このチャットの記憶を一時停止",
            .detailsToggleSubtitleOff: "このチャットのメッセージは、アシスタントの記憶やナレッジベースに保存される場合があります。",
            .detailsToggleSubtitleOn: "一時停止中は、このチャットの内容は記憶にもナレッジベースにも保存されません。",
            .detailsLearnMoreAction: "仕組みを見る",
            .toggleAccessibilityLabel: "このチャットの記憶を一時停止",
            .toggleAccessibilityHintOff: "このチャットの新しいメッセージをアシスタントの記憶やナレッジベースに保存しないようにします。",
            .toggleAccessibilityHintOn: "このチャットの新しいメッセージをアシスタントの記憶やナレッジベースに保存するのを再開します。",
            .badgeAccessibilityLabel: "このチャットの記憶は一時停止中です。詳細を開きます。",
            .badgeActive: "記憶を一時停止中",
            .badgeTurningOn: "一時停止を設定中…",
            .badgeTurningOff: "記憶を再開中…",
            .badgeStatusUnknown: "記憶の状態が不明",
            .badgeNotEnforced: "記憶の一時停止は利用不可",
            .stateUnknownTitle: "状態を確認できません",
            .stateUnknownSubtitle: "このチャットで記憶が一時停止されているか確認できませんでした。接続を確認してもう一度お試しください。",
            .stateOffTitle: "記憶オン",
            .stateOffSubtitle: "アシスタントはこのチャットの情報を記憶やナレッジベースに保存できます。",
            .stateOffResumedSubtitle: "記憶を再開しました。%1$@ より後に送られたメッセージは保存される場合があります。それ以前のメッセージは記憶に入りません。",
            .stateTurningOnTitle: "記憶を一時停止しています…",
            .stateTurningOnSubtitle: "一時停止が有効になるまで確認を待っています。機微な内容を送る前に確認完了をお待ちください。",
            .stateOnTitle: "記憶を一時停止中",
            .stateOnSubtitle: "このチャットの内容はアシスタントの記憶やナレッジベースに保存されず、他のチャットから参照されることもありません。アシスタントがすでに知っている内容はそのまま使えます。",
            .stateTurningOffTitle: "記憶を再開しています…",
            .stateTurningOffSubtitle: "記憶の一時停止はすでに終了しています。再開を始めた時点から、新しいメッセージが保存される場合があります。",
            .stateRefusedTitle: "記憶の一時停止を確認できませんでした",
            .stateRefusedSubtitle: "このアシスタントでは現在、記憶の一時停止を維持できません。復旧するまで新しいメッセージが保存される場合があります。",
            .stateIneligibleTitle: "このチャットでは利用できません",
            .stateIneligibleSubtitle: "記憶の一時停止は、個人アシスタントとのチャットでのみ利用できます。",
            .kbStatusReconciling: "このチャットのコピーをナレッジベースから削除中…",
            .kbStatusReconcilingDetail: "このチャットのコピーはナレッジベースから削除されています。",
            .kbStatusPurged: "ナレッジベースから削除済み",
            .kbStatusPurgedDetail: "このチャットのコピーはナレッジベースから削除されました。一時停止する前にアシスタントが保存した内容は、あなたが削除するまで残ります。",
            .kbStatusReconcilingAccessibility: "ナレッジベースの状態：このチャットのコピーを削除中。",
            .kbStatusPurgedAccessibility: "ナレッジベースの状態：ナレッジベースから削除済み。",
            .turnOnTitle: "このチャットの記憶を一時停止しますか？",
            .turnOnSubtitle: "一時停止する前にご確認ください：",
            .turnOnBulletNotSaved: "一時停止中は、このチャットの内容はアシスタントの記憶やナレッジベースに保存されず、他のチャットから参照されることもありません。",
            .turnOnBulletExistingKnowledge: "アシスタントはすでに知っている内容をそのまま使えます。これまでに保存された内容は、あなたが削除するまで残ります。",
            .turnOnBulletKnowledgeBaseRemoved: "オンにすると、このチャットのコピーがナレッジベースから削除されます。",
            .turnOnBulletChatsAndThreads: "この会話自体は削除するまでチャットに残ります。一時停止はスレッドを含め、チャット全体に適用されます。",
            .turnOnBulletFilesAndTasks: "あなたが依頼したファイルやタスクは引き続き保存されます。",
            .turnOnBulletWaitForConfirmation: "オンになるまで少し時間がかかる場合があります。機微な内容を送る前に確認完了をお待ちください。",
            .turnOnConfirmAction: "記憶を一時停止",
            .turnOnConfirmingAction: "一時停止中…",
            .turnOnCancelAction: "キャンセル",
            .turnOffTitle: "このチャットの記憶を再開しますか？",
            .turnOffWarning: "一時停止の解除を始めた時点から、新しいメッセージが保存される場合があります。",
            .turnOffBulletStartsAgain: "オフにすると、新しいメッセージの保存が再開されます。それ以前のやり取りは今後も記憶に入りません。",
            .turnOffBulletThreads: "これはスレッドを含め、チャット全体に適用されます。",
            .turnOffConfirmAction: "記憶を再開",
            .turnOffConfirmingAction: "再開中…",
            .turnOffCancelAction: "一時停止を続ける",
            .infoTitle: "記憶の一時停止の仕組み",
            .infoSectionWhenOnHeading: "記憶を一時停止している間",
            .infoBulletNoNewMemory: "このチャットの内容はアシスタントの記憶やナレッジベースに保存されず、他のチャットから参照されることもありません。",
            .infoBulletStillKnows: "アシスタントはすでに知っている内容をそのまま使えます。",
            .infoBulletKbRemoved: "オンにすると、このチャットのコピーがナレッジベースから削除されます。",
            .infoSectionWhatStaysHeading: "そのまま残るもの",
            .infoBulletTranscriptStays: "会話自体は削除するまでチャットに残ります。",
            .infoBulletEarlierMemoriesStay: "一時停止をオンにする前にアシスタントが保存した内容は、あなたが削除するまで残ります。",
            .infoBulletFilesTasksSaved: "あなたが依頼したファイルやタスクは引き続き保存されます。",
            .infoSectionTimingHeading: "適用範囲とタイミング",
            .infoBulletWholeChatThreads: "スレッドを含め、チャット全体に適用されます。",
            .infoBulletWaitOn: "オンになるまで少し時間がかかる場合があります。機微な内容を送る前に確認完了をお待ちください。",
            .infoBulletResumeBoundary: "オフにし始めた時点から、新しいメッセージが保存される場合があります。オフになったあとは保存が再開されますが、それ以前のやり取りは記憶に入りません。",
            .infoCloseAction: "完了",
            .composerHoldTurningOn: "このチャットの記憶を一時停止しています… 確認が完了するまで送信を保留しています。",
            .composerHoldTurningOff: "このチャットの記憶を再開しています… 完了するまで送信を保留しています。",
            .composerCheckingStatus: "送信前に記憶の状態を確認しています…",
            .sendHeldDraftKeptNote: "メッセージはまだ送信されておらず、入力欄に残っています。",
            .sendHeldChangedPausedAgainTitle: "別のデバイスで記憶の状態が変更されました",
            .sendHeldChangedPausedAgainBody: "このチャットの記憶設定は別の場所で変更され、現在は再び一時停止されています。このメッセージを送信してよいか確認してください。",
            .sendHeldNoLongerPausedTitle: "記憶の一時停止が解除されています",
            .sendHeldNoLongerPausedBody: "別のデバイスでこのチャットの記憶が再開されたため、メッセージは送信されませんでした。機微な内容を送る場合はもう一度一時停止するか、記憶オンのまま送信してください。",
            .sendHeldResumingTitle: "記憶を再開しています",
            .sendHeldResumingBody: "このチャットで記憶の再開が始まっているため、新しいメッセージが保存される場合があります。メッセージは送信されませんでした。",
            .sendHeldCapabilityLostTitle: "現在、記憶の一時停止を確認できません",
            .sendHeldCapabilityLostBody: "このアシスタントで現在、記憶の一時停止を確認できないため、メッセージは送信されませんでした。しばらくしてから再確認するか、記憶オンのまま送信してください。",
            .sendHeldUnknownTitle: "記憶の状態を確認できませんでした",
            .sendHeldUnknownBody: "このチャットで記憶が一時停止中か確認できなかったため、メッセージはまだ送信されていません。接続を確認してもう一度お試しください。",
            .sendHeldIneligibleTitle: "このチャットでは記憶を一時停止できません",
            .sendHeldIneligibleBody: "このチャットでは記憶の一時停止を利用できないため、メッセージは送信されませんでした。記憶オンのまま送信することもできます。",
            .sendHeldActionConfirmSendPaused: "記憶を一時停止したまま送信",
            .sendHeldActionSendUnpaused: "記憶オンで送信",
            .sendHeldActionPauseAgain: "もう一度記憶を一時停止",
            .sendHeldActionRetryCheck: "もう一度確認",
            .sendHeldActionCancel: "キャンセル",
            .sendStaleResendNotice: "メッセージの待機中に記憶の状態が変わりました。内容を確認してもう一度送信してください。",
            .ineligibleNoVerifiedBinding: "このチャットは、記憶の一時停止に対応した個人アシスタントに紐づけられていません。",
            .ineligibleCompanyCosRoom: "会社用アシスタントとのチャットでは記憶を一時停止できません。",
            .ineligibleCompanyRoom: "チームスペースや会社のチャットでは記憶を一時停止できません。",
            .ineligibleNotPersonalAssistantRoom: "記憶の一時停止は個人アシスタントとのチャットでのみ利用でき、人・グループ・アプリのチャットでは利用できません。",
            .ineligibleRoomTombstoned: "このチャットは終了しているため、記憶の設定を変更できません。",
            .ineligibleControlsRoom: "このシステムチャットでは記憶を一時停止できません。",
            .ineligibleNotJoined: "このチャットのメンバーではなくなっています。",
            .ineligibleFallback: "このチャットでは記憶を一時停止できません。",
            .errorInvalid: "このチャットの記憶設定を更新できませんでした。もう一度お試しください。",
            .errorUnauthorized: "セッションの有効期限が切れました。このチャットの記憶を管理するには、もう一度サインインしてください。",
            .errorNotOwnerRoom: "このアシスタントチャットの記憶設定を変更できるのは所有者のみです。",
            .errorGenerationConflict: "別のデバイスでこのチャットの記憶状態が変更されました。最新の状態を表示しています。",
            .errorEnforcementUnavailable: "このアシスタントでは現在、記憶を一時停止できません。アップデート完了後にもう一度お試しください。",
            .errorIneligible: "このチャットでは記憶を一時停止できません。",
            .errorUnavailable: "現在、記憶の状態を確認できませんでした。しばらくしてからもう一度お試しください。",
            .errorNetworkUnknown: "変更が反映されたか確認できませんでした。接続を確認して状態を更新してください。",
            .errorSignInAgainAction: "もう一度サインイン",
            .errorRefreshStatusAction: "状態を更新",
            .toastPausedConfirmed: "このチャットの記憶を一時停止しました。",
            .toastResumedConfirmed: "このチャットの記憶を再開しました。それ以前のメッセージは記憶に入りません。",
            .toastStillApplying: "このチャットの記憶を一時停止しています。機微な内容を送る前に確認完了をお待ちください。",
        ],
        "zh": [
            .featureTitle: "暂停记忆",
            .featureFullTitle: "为此对话暂停记忆",
            .menuPauseAction: "暂停记忆",
            .menuResumeAction: "恢复记忆",
            .menuViewStatusAction: "记忆状态",
            .detailsSectionTitle: "记忆",
            .detailsToggleTitle: "为此对话暂停记忆",
            .detailsToggleSubtitleOff: "此对话中的消息可能会保存到助手的记忆和知识库中。",
            .detailsToggleSubtitleOn: "暂停期间，此对话中的任何内容都不会保存到记忆或知识库中。",
            .detailsLearnMoreAction: "了解工作原理",
            .toggleAccessibilityLabel: "为此对话暂停记忆",
            .toggleAccessibilityHintOff: "停止将此对话中的新消息保存到助手的记忆和知识库。",
            .toggleAccessibilityHintOn: "恢复将此对话中的新消息保存到助手的记忆和知识库。",
            .badgeAccessibilityLabel: "已为此对话暂停记忆。打开详情。",
            .badgeActive: "记忆已暂停",
            .badgeTurningOn: "正在暂停记忆…",
            .badgeTurningOff: "正在恢复记忆…",
            .badgeStatusUnknown: "记忆状态未知",
            .badgeNotEnforced: "暂停记忆不可用",
            .stateUnknownTitle: "状态未知",
            .stateUnknownSubtitle: "无法确认此对话的记忆是否已暂停。请检查网络连接后重试。",
            .stateOffTitle: "记忆已开启",
            .stateOffSubtitle: "助手可以将此对话中的信息保存到其记忆和你的知识库中。",
            .stateOffResumedSubtitle: "记忆已恢复。%1$@ 之后发送的消息可能会被保存，此前的消息仍不会进入记忆。",
            .stateTurningOnTitle: "正在暂停记忆…",
            .stateTurningOnSubtitle: "正在等待确认以使暂停生效。发送敏感内容前，请先等待确认完成。",
            .stateOnTitle: "记忆已暂停",
            .stateOnSubtitle: "此对话中的任何内容都不会保存到助手的记忆或知识库中，其他对话也无法查阅此对话。助手仍记得之前已掌握的内容。",
            .stateTurningOffTitle: "正在恢复记忆…",
            .stateTurningOffSubtitle: "记忆暂停已不再生效。一旦开始恢复，新消息就可能会被保存。",
            .stateRefusedTitle: "无法确认记忆暂停",
            .stateRefusedSubtitle: "此助手目前无法维持记忆暂停。在恢复之前，新消息可能会被保存。",
            .stateIneligibleTitle: "此对话不支持此功能",
            .stateIneligibleSubtitle: "暂停记忆仅适用于你的个人助手对话。",
            .kbStatusReconciling: "正在从知识库中移除此对话的副本…",
            .kbStatusReconcilingDetail: "此对话的副本正在从你的知识库中移除。",
            .kbStatusPurged: "已从知识库中移除",
            .kbStatusPurgedDetail: "此对话的副本已从你的知识库中移除。暂停前助手已保存的内容会一直保留，直到你手动删除。",
            .kbStatusReconcilingAccessibility: "知识库状态：正在移除此对话的副本。",
            .kbStatusPurgedAccessibility: "知识库状态：已从知识库中移除。",
            .turnOnTitle: "为此对话暂停记忆？",
            .turnOnSubtitle: "暂停前须知：",
            .turnOnBulletNotSaved: "暂停期间，此对话中的任何内容都不会保存到助手的记忆或知识库，其他对话也无法查阅此对话。",
            .turnOnBulletExistingKnowledge: "助手仍记得之前已掌握的内容。此前已保存的内容会继续保留，直到你将其移除。",
            .turnOnBulletKnowledgeBaseRemoved: "开启后，此对话的副本将从你的知识库中移除。",
            .turnOnBulletChatsAndThreads: "此对话本身会保留在“对话”中，直到你将其删除。暂停适用于整个对话，包括其中的讨论串。",
            .turnOnBulletFilesAndTasks: "你要求创建的文件和任务仍会被保存。",
            .turnOnBulletWaitForConfirmation: "开启可能需要片刻。发送敏感内容前，请先等待确认完成。",
            .turnOnConfirmAction: "暂停记忆",
            .turnOnConfirmingAction: "正在暂停…",
            .turnOnCancelAction: "取消",
            .turnOffTitle: "恢复此对话的记忆？",
            .turnOffWarning: "一旦开始关闭暂停，新消息就可能会被保存。",
            .turnOffBulletStartsAgain: "关闭后，新消息将重新开始保存。此对话中此前的所有内容将永久排除在记忆之外。",
            .turnOffBulletThreads: "此设置适用于整个对话，包括其中的讨论串。",
            .turnOffConfirmAction: "恢复记忆",
            .turnOffConfirmingAction: "正在恢复…",
            .turnOffCancelAction: "保持暂停",
            .infoTitle: "暂停记忆的工作原理",
            .infoSectionWhenOnHeading: "暂停记忆期间",
            .infoBulletNoNewMemory: "此对话中的任何内容都不会保存到助手的记忆或知识库中，其他对话也无法查阅此对话。",
            .infoBulletStillKnows: "助手仍记得之前已掌握的内容。",
            .infoBulletKbRemoved: "开启后，此对话的副本将从你的知识库中移除。",
            .infoSectionWhatStaysHeading: "仍会保留的内容",
            .infoBulletTranscriptStays: "对话本身会保留在“对话”中，直到你将其删除。",
            .infoBulletEarlierMemoriesStay: "开启暂停前助手已保存的内容会一直保留，直到你将其移除。",
            .infoBulletFilesTasksSaved: "你要求创建的文件和任务仍会被保存。",
            .infoSectionTimingHeading: "适用范围与生效时机",
            .infoBulletWholeChatThreads: "适用于整个对话，包括其中的讨论串。",
            .infoBulletWaitOn: "开启可能需要片刻。发送敏感内容前，请先等待确认完成。",
            .infoBulletResumeBoundary: "一旦开始关闭，新消息就可能会被保存。关闭后保存会重新开始，但此对话中此前的所有内容仍不会进入记忆。",
            .infoCloseAction: "完成",
            .composerHoldTurningOn: "正在为此对话暂停记忆… 确认完成前已暂停发送。",
            .composerHoldTurningOff: "正在恢复此对话的记忆… 完成前已暂停发送。",
            .composerCheckingStatus: "正在发送前确认记忆状态…",
            .sendHeldDraftKeptNote: "你的消息尚未发送，仍保留在输入框中。",
            .sendHeldChangedPausedAgainTitle: "记忆状态已在其他设备上更改",
            .sendHeldChangedPausedAgainBody: "此对话的记忆设置已在其他地方更改，目前再次处于暂停状态。请确认是否仍要发送此消息。",
            .sendHeldNoLongerPausedTitle: "记忆已不再处于暂停状态",
            .sendHeldNoLongerPausedBody: "此对话的记忆已在其他设备上恢复，因此你的消息尚未发送。如需发送敏感内容，请重新暂停记忆，或选择在开启记忆的情况下发送。",
            .sendHeldResumingTitle: "记忆正在恢复开启",
            .sendHeldResumingBody: "此对话已开始关闭记忆暂停，新消息可能会被保存。你的消息尚未发送。",
            .sendHeldCapabilityLostTitle: "当前无法确认记忆暂停",
            .sendHeldCapabilityLostBody: "此助手目前无法确认记忆暂停，因此你的消息尚未发送。请稍后重试确认，或在开启记忆的情况下发送。",
            .sendHeldUnknownTitle: "无法确认记忆状态",
            .sendHeldUnknownBody: "无法检查此对话是否处于记忆暂停状态，因此你的消息尚未发送。请检查网络连接并重试检查。",
            .sendHeldIneligibleTitle: "此对话无法暂停记忆",
            .sendHeldIneligibleBody: "此对话不支持暂停记忆，因此你的消息尚未发送。你仍可在开启记忆的情况下发送。",
            .sendHeldActionConfirmSendPaused: "在暂停记忆下发送",
            .sendHeldActionSendUnpaused: "开启记忆并发送",
            .sendHeldActionPauseAgain: "重新暂停记忆",
            .sendHeldActionRetryCheck: "重试检查",
            .sendHeldActionCancel: "取消",
            .sendStaleResendNotice: "消息等待期间记忆状态发生了变化。请确认后重新发送。",
            .ineligibleNoVerifiedBinding: "此对话未关联支持暂停记忆的个人助手。",
            .ineligibleCompanyCosRoom: "暂停记忆不适用于公司助手对话。",
            .ineligibleCompanyRoom: "暂停记忆不适用于团队空间或公司对话。",
            .ineligibleNotPersonalAssistantRoom: "暂停记忆仅适用于你的个人助手对话，不适用于联系人、群组或应用对话。",
            .ineligibleRoomTombstoned: "此对话已停用，因此无法更改其记忆设置。",
            .ineligibleControlsRoom: "暂停记忆不适用于此系统对话。",
            .ineligibleNotJoined: "你已不再是此对话的成员。",
            .ineligibleFallback: "此对话无法暂停记忆。",
            .errorInvalid: "无法更新此对话的记忆设置。请重试。",
            .errorUnauthorized: "登录已过期。请重新登录以管理此对话的记忆设置。",
            .errorNotOwnerRoom: "只有此助手对话的所有者才能更改其记忆设置。",
            .errorGenerationConflict: "此对话的记忆状态已在其他设备上更改。当前显示最新状态。",
            .errorEnforcementUnavailable: "此助手目前无法暂停记忆。请待其更新完成后重试。",
            .errorIneligible: "此对话不支持暂停记忆。",
            .errorUnavailable: "暂时无法确认记忆状态。请稍后再试。",
            .errorNetworkUnknown: "无法确认更改是否已生效。请检查网络连接并刷新状态。",
            .errorSignInAgainAction: "重新登录",
            .errorRefreshStatusAction: "刷新状态",
            .toastPausedConfirmed: "已为此对话暂停记忆。",
            .toastResumedConfirmed: "已恢复此对话的记忆。此前的消息仍不会进入记忆。",
            .toastStillApplying: "仍在为此对话暂停记忆。发送敏感内容前，请先等待确认完成。",
        ],
        "zh-Hant": [
            .featureTitle: "暫停記憶",
            .featureFullTitle: "為此對話暫停記憶",
            .menuPauseAction: "暫停記憶",
            .menuResumeAction: "恢復記憶",
            .menuViewStatusAction: "記憶狀態",
            .detailsSectionTitle: "記憶",
            .detailsToggleTitle: "為此對話暫停記憶",
            .detailsToggleSubtitleOff: "此對話中的訊息可能會儲存到助理的記憶與知識庫中。",
            .detailsToggleSubtitleOn: "暫停期間，此對話中的任何內容都不會儲存到記憶或知識庫中。",
            .detailsLearnMoreAction: "了解運作方式",
            .toggleAccessibilityLabel: "為此對話暫停記憶",
            .toggleAccessibilityHintOff: "停止將此對話中的新訊息儲存到助理的記憶與知識庫。",
            .toggleAccessibilityHintOn: "恢復將此對話中的新訊息儲存到助理的記憶與知識庫。",
            .badgeAccessibilityLabel: "已為此對話暫停記憶。開啟詳細資訊。",
            .badgeActive: "記憶已暫停",
            .badgeTurningOn: "正在暫停記憶…",
            .badgeTurningOff: "正在恢復記憶…",
            .badgeStatusUnknown: "記憶狀態未知",
            .badgeNotEnforced: "暫停記憶無法使用",
            .stateUnknownTitle: "狀態未知",
            .stateUnknownSubtitle: "無法確認此對話的記憶是否已暫停。請檢查網路連線後再試一次。",
            .stateOffTitle: "記憶已開啟",
            .stateOffSubtitle: "助理可以將此對話中的資訊儲存到其記憶與你的知識庫中。",
            .stateOffResumedSubtitle: "記憶已恢復。%1$@ 之後傳送的訊息可能會被儲存，此前的訊息仍不會進入記憶。",
            .stateTurningOnTitle: "正在暫停記憶…",
            .stateTurningOnSubtitle: "正在等待確認以使暫停生效。傳送敏感內容前，請先等待確認完成。",
            .stateOnTitle: "記憶已暫停",
            .stateOnSubtitle: "此對話中的任何內容都不會儲存到助理的記憶或知識庫中，其他對話也無法查閱此對話。助理仍記得先前已掌握的內容。",
            .stateTurningOffTitle: "正在恢復記憶…",
            .stateTurningOffSubtitle: "記憶暫停已不再生效。一旦開始恢復，新訊息就可能會被儲存。",
            .stateRefusedTitle: "無法確認記憶暫停",
            .stateRefusedSubtitle: "此助理目前無法維持記憶暫停。在恢復之前，新訊息可能會被儲存。",
            .stateIneligibleTitle: "此對話不支援此功能",
            .stateIneligibleSubtitle: "暫停記憶僅適用於你的個人助理對話。",
            .kbStatusReconciling: "正在從知識庫中移除此對話的副本…",
            .kbStatusReconcilingDetail: "此對話的副本正在從你的知識庫中移除。",
            .kbStatusPurged: "已從知識庫中移除",
            .kbStatusPurgedDetail: "此對話的副本已從你的知識庫中移除。暫停前助理已儲存的內容會一直保留，直到你手動刪除。",
            .kbStatusReconcilingAccessibility: "知識庫狀態：正在移除此對話的副本。",
            .kbStatusPurgedAccessibility: "知識庫狀態：已從知識庫中移除。",
            .turnOnTitle: "為此對話暫停記憶？",
            .turnOnSubtitle: "暫停前須知：",
            .turnOnBulletNotSaved: "暫停期間，此對話中的任何內容都不會儲存到助理的記憶或知識庫，其他對話也無法查閱此對話。",
            .turnOnBulletExistingKnowledge: "助理仍記得先前已掌握的內容。此前已儲存的內容會繼續保留，直到你將其移除。",
            .turnOnBulletKnowledgeBaseRemoved: "開啟後，此對話的副本將從你的知識庫中移除。",
            .turnOnBulletChatsAndThreads: "此對話本身會保留在「對話」中，直到你將其刪除。暫停適用於整個對話，包括其中的討論串。",
            .turnOnBulletFilesAndTasks: "你要求建立的檔案與任務仍會被儲存。",
            .turnOnBulletWaitForConfirmation: "開啟可能需要片刻。傳送敏感內容前，請先等待確認完成。",
            .turnOnConfirmAction: "暫停記憶",
            .turnOnConfirmingAction: "正在暫停…",
            .turnOnCancelAction: "取消",
            .turnOffTitle: "恢復此對話的記憶？",
            .turnOffWarning: "一旦開始關閉暫停，新訊息就可能會被儲存。",
            .turnOffBulletStartsAgain: "關閉後，新訊息將重新開始儲存。此對話中此前的所有內容將永久排除在記憶之外。",
            .turnOffBulletThreads: "此設定適用於整個對話，包括其中的討論串。",
            .turnOffConfirmAction: "恢復記憶",
            .turnOffConfirmingAction: "正在恢復…",
            .turnOffCancelAction: "保持暫停",
            .infoTitle: "暫停記憶的運作方式",
            .infoSectionWhenOnHeading: "暫停記憶期間",
            .infoBulletNoNewMemory: "此對話中的任何內容都不會儲存到助理的記憶或知識庫中，其他對話也無法查閱此對話。",
            .infoBulletStillKnows: "助理仍記得先前已掌握的內容。",
            .infoBulletKbRemoved: "開啟後，此對話的副本將從你的知識庫中移除。",
            .infoSectionWhatStaysHeading: "仍會保留的內容",
            .infoBulletTranscriptStays: "對話本身會保留在「對話」中，直到你將其刪除。",
            .infoBulletEarlierMemoriesStay: "開啟暫停前助理已儲存的內容會一直保留，直到你將其移除。",
            .infoBulletFilesTasksSaved: "你要求建立的檔案與任務仍會被儲存。",
            .infoSectionTimingHeading: "適用範圍與生效時機",
            .infoBulletWholeChatThreads: "適用於整個對話，包括其中的討論串。",
            .infoBulletWaitOn: "開啟可能需要片刻。傳送敏感內容前，請先等待確認完成。",
            .infoBulletResumeBoundary: "一旦開始關閉，新訊息就可能會被儲存。關閉後儲存會重新開始，但此對話中此前的所有內容仍不會進入記憶。",
            .infoCloseAction: "完成",
            .composerHoldTurningOn: "正在為此對話暫停記憶… 確認完成前已暫緩傳送。",
            .composerHoldTurningOff: "正在恢復此對話的記憶… 完成前已暫緩傳送。",
            .composerCheckingStatus: "正在傳送前確認記憶狀態…",
            .sendHeldDraftKeptNote: "你的訊息尚未傳送，仍保留在輸入框中。",
            .sendHeldChangedPausedAgainTitle: "記憶狀態已在其他裝置上變更",
            .sendHeldChangedPausedAgainBody: "此對話的記憶設定已在其他地方變更，目前再次處於暫停狀態。請確認是否仍要傳送此訊息。",
            .sendHeldNoLongerPausedTitle: "記憶已不再處於暫停狀態",
            .sendHeldNoLongerPausedBody: "此對話的記憶已在其他裝置上恢復，因此你的訊息尚未傳送。如需傳送敏感內容，請重新暫停記憶，或選擇在開啟記憶的情況下傳送。",
            .sendHeldResumingTitle: "記憶正在恢復開啟",
            .sendHeldResumingBody: "此對話已開始關閉記憶暫停，新訊息可能會被儲存。你的訊息尚未傳送。",
            .sendHeldCapabilityLostTitle: "目前無法確認記憶暫停",
            .sendHeldCapabilityLostBody: "此助理目前無法確認記憶暫停，因此你的訊息尚未傳送。請稍後重試確認，或在開啟記憶的情況下傳送。",
            .sendHeldUnknownTitle: "無法確認記憶狀態",
            .sendHeldUnknownBody: "無法檢查此對話是否處於記憶暫停狀態，因此你的訊息尚未傳送。請檢查網路連線並重試檢查。",
            .sendHeldIneligibleTitle: "此對話無法暫停記憶",
            .sendHeldIneligibleBody: "此對話不支援暫停記憶，因此你的訊息尚未傳送。你仍可在開啟記憶的情況下傳送。",
            .sendHeldActionConfirmSendPaused: "在暫停記憶下傳送",
            .sendHeldActionSendUnpaused: "開啟記憶並傳送",
            .sendHeldActionPauseAgain: "重新暫停記憶",
            .sendHeldActionRetryCheck: "重試檢查",
            .sendHeldActionCancel: "取消",
            .sendStaleResendNotice: "訊息等待期間記憶狀態發生了變化。請確認後重新傳送。",
            .ineligibleNoVerifiedBinding: "此對話未關聯支援暫停記憶的個人助理。",
            .ineligibleCompanyCosRoom: "暫停記憶不適用於公司助理對話。",
            .ineligibleCompanyRoom: "暫停記憶不適用於團隊空間或公司對話。",
            .ineligibleNotPersonalAssistantRoom: "暫停記憶僅適用於你的個人助理對話，不適用於聯絡人、群組或應用程式對話。",
            .ineligibleRoomTombstoned: "此對話已停用，因此無法變更其記憶設定。",
            .ineligibleControlsRoom: "暫停記憶不適用於此系統對話。",
            .ineligibleNotJoined: "你已不再是此對話的成員。",
            .ineligibleFallback: "此對話無法暫停記憶。",
            .errorInvalid: "無法更新此對話的記憶設定。請再試一次。",
            .errorUnauthorized: "登入已過期。請重新登入以管理此對話的記憶設定。",
            .errorNotOwnerRoom: "只有此助理對話的擁有者才能變更其記憶設定。",
            .errorGenerationConflict: "此對話的記憶狀態已在其他裝置上變更。目前顯示最新狀態。",
            .errorEnforcementUnavailable: "此助理目前無法暫停記憶。請待其更新完成後再試一次。",
            .errorIneligible: "此對話不支援暫停記憶。",
            .errorUnavailable: "暫時無法確認記憶狀態。請稍後再試一次。",
            .errorNetworkUnknown: "無法確認變更是否已生效。請檢查網路連線並重新整理狀態。",
            .errorSignInAgainAction: "重新登入",
            .errorRefreshStatusAction: "重新整理狀態",
            .toastPausedConfirmed: "已為此對話暫停記憶。",
            .toastResumedConfirmed: "已恢復此對話的記憶。此前的訊息仍不會進入記憶。",
            .toastStillApplying: "仍在為此對話暫停記憶。傳送敏感內容前，請先等待確認完成。",
        ],
    ]

    /// The pending value in `locale` (any spelling; English for a locale
    /// without a table). Arguments stay as tokens; see `format`.
    public static func template(_ key: Key, locale: String) -> String {
        tables[normalized(locale)]?[key] ?? tables["en"]?[key] ?? key.rawValue
    }

    /// The pending value with its arguments filled.
    public static func text(_ key: Key, locale: String, arguments: [Argument] = []) -> String {
        format(template(key, locale: locale), arguments: arguments)
    }

    /// The export's value when it carries the key (`exported` is asked only
    /// for the export key and should check `AtumCopy.contains`), else the
    /// pending one.
    public static func text(_ key: Key, locale: String, arguments: [Argument] = [],
                            exported: (_ exportKey: String, _ arguments: [Argument]) -> String?) -> String {
        if let value = exported(key.exportKey, arguments), !value.isEmpty { return value }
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

    /// One pass over `template`: `%N$@` takes argument N as text, `%N$lld`
    /// as a number, `%%` is a percent sign. A token without its argument, or
    /// of the wrong kind, is left as written, so a bad call is visible rather
    /// than silently empty. Filled values are never scanned again.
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

    /// §12 forbidden words per locale, from the lock's audit row (§7.4).
    /// English and Vietnamese match whole words; Japanese and Chinese match
    /// anywhere. "please" is house style for English, not §12.
    public static let forbiddenTerms: [String: [String]] = [
        "en": ["incognito", "private", "secret", "hidden", "off the record", "leaves no trace",
               "disappears", "not stored", "encrypted"],
        "vi": ["ẩn danh", "riêng tư", "bí mật", "ẩn", "dấu vết", "biến mất", "mã hóa"],
        "ja": ["シークレット", "プライベート", "秘密", "非公開", "非表示", "オフレコ", "痕跡", "消える", "暗号化"],
        "zh": ["无痕", "隐身", "隐私", "私密", "秘密", "保密", "隐藏", "痕迹", "消失", "加密"],
        "zh-Hant": ["無痕", "隱身", "隱私", "私密", "秘密", "保密", "隱藏", "痕跡", "消失", "加密"],
    ]

    /// The forbidden terms `text` contains for `locale`.
    public static func forbiddenTerms(in text: String, locale: String) -> [String] {
        let table = normalized(locale)
        let wholeWords = table == "en" || table == "vi"
        let folded = text.lowercased()
        return (forbiddenTerms[table] ?? []).filter { term in
            guard wholeWords else { return folded.contains(term) }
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
