import Foundation

/// Locked 5-locale pending copy for RD-7 Mobile Work v1 (`Work 0.1.42`).
///
/// Source: `copy-ios-redesign-rd7-work-20261213.md` (174 net-new keys × 5 locales = 870 NFC strings).
/// Export key prefix: `src.matrix.mobile-work.copy.copies.*`.
/// Positional placeholders use `%1$@`, `%1$lld`, `%2$lld`, `%3$lld` for 1:1 iOS export parity.
public enum WorkPendingCopy {
    public enum Key: String, CaseIterable, Sendable {
        case headerSubtitlePersonal
        /// Placeholders: {host} (%1$@)
        case headerSubtitleHost
        case searchPrompt
        case searchAccessibilityHint
        case filterAccessibilityHint
        case filterByMac
        case filterByStatus
        case allMacs
        case hostsSectionTitle
        case hostOnline
        case hostAsleep
        /// Placeholders: {time} (%1$@)
        case hostLastSeen
        case tabBadgeApprovalsOne
        /// Placeholders: {count} (%1$lld)
        case tabBadgeApprovalsCount
        case groupNeedsYou
        case statusActive
        case statusWaitingApproval
        case statusWaitingQuestion
        case statusQueued
        case statusIdle
        case statusCancelled
        case statusUnknown
        case pendingCountOne
        /// Placeholders: {count} (%1$lld)
        case pendingCountMany
        /// Placeholders: {time} (%1$@)
        case updatedRelative
        case stepsOne
        /// Placeholders: {count} (%1$lld)
        case stepsCount
        case diffFilesOne
        /// Placeholders: {count} (%1$lld)
        case diffFilesCount
        /// Placeholders: {files} (%1$@), {additions} (%2$lld), {deletions} (%3$lld)
        case diffSummary
        case executionBadgeMac
        /// Placeholders: {host} (%1$@)
        case executionBadgeOnMac
        case untitledThread
        case untitledProject
        case emptyNoMacTitle
        case emptyNoMacBody
        /// Placeholders: {host} (%1$@)
        case emptyMacOfflineTitle
        case emptyMacOfflineBody
        /// Placeholders: {host} (%1$@)
        case emptyMacAsleepTitle
        case emptyMacAsleepBody
        case emptyNoProjectsTitle
        case emptyNoProjectsBody
        case emptyNoTasksTitle
        case emptyNoTasksBody
        case emptyFilteredTitle
        case emptyFilteredBody
        case clearFiltersAction
        case listGroupPartialNotice
        case listRefreshingNotice
        /// Placeholders: {time} (%1$@)
        case detailLastUpdated
        case detailLiveStatus
        case detailRefreshing
        case detailReconnectingNotice
        case detailOfflineNotice
        /// Placeholders: {host} (%1$@)
        case detailMacDisconnectedNotice
        case detailReplacedNotice
        case detailWithdrawnTitle
        case detailWithdrawnBody
        case detailReadOnlyBanner
        case detailPartialHistoryNotice
        case detailTruncatedNotice
        case detailRedactedNotice
        case detailOlderHistoryButton
        case workItemCommand
        case workItemCommandRunning
        case workItemFileChange
        case workItemFileChangeRunning
        case workItemFileRead
        case workItemFileReadRunning
        case workItemSearch
        case workItemSearchRunning
        case workItemTool
        case workItemToolRunning
        case workItemPlan
        case workItemPlanRunning
        case workItemSubagent
        case workItemSubagentRunning
        case workItemOther
        case workItemOtherRunning
        case roleOwner
        case roleAssistant
        case actionStartTask
        case actionStartingTask
        case actionStopTask
        case actionStoppingTask
        case stopConfirmTitle
        case stopConfirmBody
        case replyPlaceholder
        case replySendAccessibilityLabel
        case replySending
        case replyStartedNotice
        case replyQueuedNotice
        case replyFailedNotice
        case replyTooLongNotice
        case replyNotGrantedNotice
        case replyConflictNotice
        case approvalCardTitle
        case approvalCommandLabel
        case approvalArgumentsLabel
        case approvalWorkingFolderLabel
        case approvalTimeoutLabel
        /// Placeholders: {seconds} (%1$lld)
        case approvalTimeoutValue
        case approvalBackgroundLabel
        case approvalBackgroundYes
        case approvalAgentReasonLabel
        case approvalAllowOnceAction
        case approvalDenyAction
        case approvalAllowConfirmTitle
        case approvalAllowConfirmBody
        case approvalPresencePromptReason
        case approvalDenyConfirmTitle
        case approvalDenyConfirmBody
        case approvalDenyOnlyNotice
        case approvalNotGrantedNotice
        case approvalPromptCancelledNotice
        case approvalEvidenceChangedNotice
        case approvalChallengeExpiredNotice
        case approvalRecordedAllowPending
        case approvalRecordedDenyPending
        case approvalDeliveredAllow
        case approvalDeliveredDeny
        case approvalDeliveryFailed
        case approvalDeliveryUnknown
        case requestResolvedThisPhone
        case requestResolvedElsewhere
        case approvalResolvedOtherDecision
        case approvalExpiredNotice
        case approvalCancelledNotice
        case actionOutcomeUnknownTitle
        case actionOutcomeUnknownBody
        case actionRejectedTitle
        case actionRejectedBody
        case questionCardTitle
        case questionSingleSelectHint
        case questionMultiSelectHint
        case questionCustomAnswerPlaceholder
        case questionSubmitAction
        case questionReviewOnMacBadge
        case questionReviewOnMacBody
        case questionRecordedPending
        case questionDelivered
        case questionDeliveryFailed
        case questionInvalidAnswerNotice
        case hostNeedsSetupBadge
        /// Placeholders: {host} (%1$@)
        case pairingSheetTitle
        case pairingCodeHeading
        case pairingCodeHint
        /// Placeholders: {code} (%1$@)
        case pairingCodeAccessibilityLabel
        case pairingWaitingNotice
        case hostWorkNotEnabledBadge
        /// Placeholders: {host} (%1$@)
        case hostWorkNotEnabledTitle
        case hostWorkNotEnabledBody
        case hostUpdateRequiredBadge
        /// Placeholders: {host} (%1$@)
        case hostUpdateRequiredTitle
        case hostUpdateRequiredBody
        case errorAppUpdateRequiredTitle
        case errorAppUpdateRequiredBody
        case hostRestrictedBadge
        /// Placeholders: {host} (%1$@)
        case hostRestrictedTitle
        case hostRestrictedBody
        case errorAccessRemovedTitle
        case errorAccessRemovedBody
        case hostRemovedNotice
        /// Placeholders: {host} (%1$@)
        case errorMacUnreachableTitle
        case errorMacUnreachableBody
        case errorVisibilityUnavailableTitle
        case errorVisibilityUnavailableBody
        case errorPhoneOfflineTitle
        case errorPhoneOfflineBody
        case errorFeatureUnavailableTitle
        case errorFeatureUnavailableBody
        case errorSessionExpiredBody
        case errorGenericTitle
        case errorGenericBody

        public var exportKey: String {
            "src.matrix.mobile-work.copy.copies." + rawValue
        }

        /// Ordered positional placeholder specifiers expected in every locale for this key.
        public var placeholders: [String] {
            switch self {
            case .headerSubtitleHost: return ["%1$@"]
            case .hostLastSeen: return ["%1$@"]
            case .tabBadgeApprovalsCount: return ["%1$lld"]
            case .pendingCountMany: return ["%1$lld"]
            case .updatedRelative: return ["%1$@"]
            case .stepsCount: return ["%1$lld"]
            case .diffFilesCount: return ["%1$lld"]
            case .diffSummary: return ["%1$@", "%2$lld", "%3$lld"]
            case .executionBadgeOnMac: return ["%1$@"]
            case .emptyMacOfflineTitle: return ["%1$@"]
            case .emptyMacAsleepTitle: return ["%1$@"]
            case .detailLastUpdated: return ["%1$@"]
            case .detailMacDisconnectedNotice: return ["%1$@"]
            case .approvalTimeoutValue: return ["%1$lld"]
            case .pairingSheetTitle: return ["%1$@"]
            case .pairingCodeAccessibilityLabel: return ["%1$@"]
            case .hostWorkNotEnabledTitle: return ["%1$@"]
            case .hostUpdateRequiredTitle: return ["%1$@"]
            case .hostRestrictedTitle: return ["%1$@"]
            case .errorMacUnreachableTitle: return ["%1$@"]
            default: return []
            }
        }
    }

    public static let locales = ["en", "vi", "ja", "zh", "zh-Hant"]

    /// Normalizes any spelling of the app language to `en`, `vi`, `ja`, `zh`, or `zh-Hant`.
    public static func normalized(_ locale: String) -> String {
        let code = locale.lowercased().replacingOccurrences(of: "_", with: "-")
        if code.hasPrefix("zh-hant") || code.hasPrefix("zh-tw") || code.hasPrefix("zh-hk") { return "zh-Hant" }
        return String(code.prefix(2))
    }

    /// Returns the raw localized template for `key` (falling back to English).
    public static func template(_ key: Key, locale: String) -> String {
        tables[normalized(locale)]?[key] ?? tables["en"]?[key] ?? key.rawValue
    }

    /// Returns the localized string for a non-parameterized key.
    public static func text(_ key: Key, locale: String) -> String {
        template(key, locale: locale)
    }

    /// Substitutes a single positional string argument (`%1$@`).
    public static func text(_ key: Key, locale: String, string argument: String) -> String {
        template(key, locale: locale).replacingOccurrences(of: "%1$@", with: argument)
    }

    /// Substitutes a single positional integer argument (`%1$lld`).
    public static func text(_ key: Key, locale: String, count: Int) -> String {
        template(key, locale: locale).replacingOccurrences(of: "%1$lld", with: String(count))
    }

    // MARK: - Typed Accessors for All 20 Parameterized Keys

    public static func headerSubtitleHost(host: String, locale: String) -> String {
        text(.headerSubtitleHost, locale: locale, string: host)
    }
    public static func hostLastSeen(time: String, locale: String) -> String {
        text(.hostLastSeen, locale: locale, string: time)
    }
    public static func tabBadgeApprovalsCount(count: Int, locale: String) -> String {
        text(.tabBadgeApprovalsCount, locale: locale, count: count)
    }
    public static func pendingCountMany(count: Int, locale: String) -> String {
        text(.pendingCountMany, locale: locale, count: count)
    }
    public static func updatedRelative(time: String, locale: String) -> String {
        text(.updatedRelative, locale: locale, string: time)
    }
    public static func stepsCount(count: Int, locale: String) -> String {
        text(.stepsCount, locale: locale, count: count)
    }
    public static func diffFilesCount(count: Int, locale: String) -> String {
        text(.diffFilesCount, locale: locale, count: count)
    }
    public static func diffSummary(files: String, additions: Int, deletions: Int, locale: String) -> String {
        template(.diffSummary, locale: locale)
            .replacingOccurrences(of: "%1$@", with: files)
            .replacingOccurrences(of: "%2$lld", with: String(additions))
            .replacingOccurrences(of: "%3$lld", with: String(deletions))
    }
    public static func executionBadgeOnMac(host: String, locale: String) -> String {
        text(.executionBadgeOnMac, locale: locale, string: host)
    }
    public static func emptyMacOfflineTitle(host: String, locale: String) -> String {
        text(.emptyMacOfflineTitle, locale: locale, string: host)
    }
    public static func emptyMacAsleepTitle(host: String, locale: String) -> String {
        text(.emptyMacAsleepTitle, locale: locale, string: host)
    }
    public static func detailLastUpdated(time: String, locale: String) -> String {
        text(.detailLastUpdated, locale: locale, string: time)
    }
    public static func detailMacDisconnectedNotice(host: String, locale: String) -> String {
        text(.detailMacDisconnectedNotice, locale: locale, string: host)
    }
    public static func approvalTimeoutValue(seconds: Int, locale: String) -> String {
        text(.approvalTimeoutValue, locale: locale, count: seconds)
    }
    public static func pairingSheetTitle(host: String, locale: String) -> String {
        text(.pairingSheetTitle, locale: locale, string: host)
    }
    public static func pairingCodeAccessibilityLabel(code: String, locale: String) -> String {
        text(.pairingCodeAccessibilityLabel, locale: locale, string: code)
    }
    public static func hostWorkNotEnabledTitle(host: String, locale: String) -> String {
        text(.hostWorkNotEnabledTitle, locale: locale, string: host)
    }
    public static func hostUpdateRequiredTitle(host: String, locale: String) -> String {
        text(.hostUpdateRequiredTitle, locale: locale, string: host)
    }
    public static func hostRestrictedTitle(host: String, locale: String) -> String {
        text(.hostRestrictedTitle, locale: locale, string: host)
    }
    public static func errorMacUnreachableTitle(host: String, locale: String) -> String {
        text(.errorMacUnreachableTitle, locale: locale, string: host)
    }

    static let tables: [String: [Key: String]] = [
        "en": [
            .headerSubtitlePersonal: "Personal Macs",
            .headerSubtitleHost: "On %1$@",
            .searchPrompt: "Search Work",
            .searchAccessibilityHint: "Searches your Work threads and projects.",
            .filterAccessibilityHint: "Filters threads by Mac or status.",
            .filterByMac: "Mac",
            .filterByStatus: "Status",
            .allMacs: "All Macs",
            .hostsSectionTitle: "Your Macs",
            .hostOnline: "Online",
            .hostAsleep: "Asleep",
            .hostLastSeen: "Last seen %1$@",
            .tabBadgeApprovalsOne: "1 approval waiting",
            .tabBadgeApprovalsCount: "%1$lld approvals waiting",
            .groupNeedsYou: "Needs you",
            .statusActive: "Active",
            .statusWaitingApproval: "Waiting for approval",
            .statusWaitingQuestion: "Waiting for answer",
            .statusQueued: "Queued",
            .statusIdle: "Idle",
            .statusCancelled: "Cancelled",
            .statusUnknown: "Status unknown",
            .pendingCountOne: "1 item needs you",
            .pendingCountMany: "%1$lld items need you",
            .updatedRelative: "Updated %1$@",
            .stepsOne: "1 step",
            .stepsCount: "%1$lld steps",
            .diffFilesOne: "1 file",
            .diffFilesCount: "%1$lld files",
            .diffSummary: "%1$@ · +%2$lld −%3$lld",
            .executionBadgeMac: "Mac",
            .executionBadgeOnMac: "Mac · %1$@",
            .untitledThread: "Untitled thread",
            .untitledProject: "Personal project",
            .emptyNoMacTitle: "No Mac connected",
            .emptyNoMacBody: "Install Atum on your Mac and sign in with the same account to follow and approve your personal Work threads from iPhone.",
            .emptyMacOfflineTitle: "%1$@ is offline",
            .emptyMacOfflineBody: "Threads stay private on your Mac and aren’t stored on iPhone while it’s offline.",
            .emptyMacAsleepTitle: "%1$@ is asleep",
            .emptyMacAsleepBody: "Wake your Mac with Atum open to view and answer its Work threads.",
            .emptyNoProjectsTitle: "No projects shared with iPhone",
            .emptyNoProjectsBody: "Open Work settings in Atum on your Mac and choose which personal projects can appear on this iPhone.",
            .emptyNoTasksTitle: "No Work threads yet",
            .emptyNoTasksBody: "Threads from your shared personal projects on Mac will appear here.",
            .emptyFilteredTitle: "No matching threads",
            .emptyFilteredBody: "Try a different search or clear your filters.",
            .clearFiltersAction: "Clear filters",
            .listGroupPartialNotice: "Couldn’t load every section. Pull to refresh to try again.",
            .listRefreshingNotice: "Updating list from your Mac…",
            .detailLastUpdated: "Last updated %1$@",
            .detailLiveStatus: "Live",
            .detailRefreshing: "Updating thread…",
            .detailReconnectingNotice: "Reconnecting… updates may be behind.",
            .detailOfflineNotice: "You’re offline. Thread content is hidden until you reconnect.",
            .detailMacDisconnectedNotice: "Lost connection to %1$@. Thread content was cleared for privacy.",
            .detailReplacedNotice: "Some activity was skipped. Reloading the latest view from your Mac.",
            .detailWithdrawnTitle: "Thread no longer available",
            .detailWithdrawnBody: "This thread was hidden, moved, or turned off for iPhone on your Mac.",
            .detailReadOnlyBanner: "View-only on this iPhone. Turn on reply or approval access on your Mac to respond here.",
            .detailPartialHistoryNotice: "Some earlier messages or details aren’t shown on iPhone.",
            .detailTruncatedNotice: "Showing the most recent activity. Open this thread on your Mac for the full view.",
            .detailRedactedNotice: "Some details are hidden on iPhone. Open this thread on your Mac to inspect them.",
            .detailOlderHistoryButton: "Load earlier activity",
            .workItemCommand: "Ran a command",
            .workItemCommandRunning: "Running a command",
            .workItemFileChange: "Edited files",
            .workItemFileChangeRunning: "Editing files",
            .workItemFileRead: "Read files",
            .workItemFileReadRunning: "Reading files",
            .workItemSearch: "Searched the project",
            .workItemSearchRunning: "Searching the project",
            .workItemTool: "Used a tool",
            .workItemToolRunning: "Using a tool",
            .workItemPlan: "Updated the plan",
            .workItemPlanRunning: "Planning",
            .workItemSubagent: "Delegated a subtask",
            .workItemSubagentRunning: "Running a subtask",
            .workItemOther: "Completed a step",
            .workItemOtherRunning: "Working",
            .roleOwner: "You",
            .roleAssistant: "Assistant",
            .actionStartTask: "Start task",
            .actionStartingTask: "Starting…",
            .actionStopTask: "Stop task",
            .actionStoppingTask: "Stopping…",
            .stopConfirmTitle: "Stop this task?",
            .stopConfirmBody: "The assistant will stop its current work on your Mac. You can send a follow-up message later.",
            .replyPlaceholder: "Reply to this thread",
            .replySendAccessibilityLabel: "Send reply",
            .replySending: "Sending…",
            .replyStartedNotice: "Reply sent · assistant started.",
            .replyQueuedNotice: "Reply queued for the next turn.",
            .replyFailedNotice: "Couldn’t send your reply. Your text is still in the box.",
            .replyTooLongNotice: "This reply is too long. Shorten it to send; your text is kept.",
            .replyNotGrantedNotice: "Replies aren’t turned on for this iPhone. Turn them on in Atum on your Mac.",
            .replyConflictNotice: "A different reply was already sent for this message. Check the thread before trying again.",
            .approvalCardTitle: "Approval needed",
            .approvalCommandLabel: "Command",
            .approvalArgumentsLabel: "Arguments",
            .approvalWorkingFolderLabel: "Working folder",
            .approvalTimeoutLabel: "Timeout",
            .approvalTimeoutValue: "%1$lld s",
            .approvalBackgroundLabel: "Runs in background",
            .approvalBackgroundYes: "Yes",
            .approvalAgentReasonLabel: "Agent’s reason",
            .approvalAllowOnceAction: "Allow once",
            .approvalDenyAction: "Deny",
            .approvalAllowConfirmTitle: "Allow this command once?",
            .approvalAllowConfirmBody: "Confirm with Face ID or passcode to allow this exact command once on your Mac.",
            .approvalPresencePromptReason: "Confirm with Face ID or passcode to allow this command once",
            .approvalDenyConfirmTitle: "Deny this request?",
            .approvalDenyConfirmBody: "Your Mac will be told not to run this action.",
            .approvalDenyOnlyNotice: "This request can’t be allowed from iPhone. You can deny it here or review it on your Mac.",
            .approvalNotGrantedNotice: "Approvals aren’t turned on for this iPhone. Review on your Mac or turn on approvals there.",
            .approvalPromptCancelledNotice: "Confirmation was cancelled, so this request was denied.",
            .approvalEvidenceChangedNotice: "This request changed before you confirmed. Review the updated details and try again.",
            .approvalChallengeExpiredNotice: "That confirmation timed out. Review the request and try again.",
            .approvalRecordedAllowPending: "Allowed once · waiting for Mac confirmation",
            .approvalRecordedDenyPending: "Denied · waiting for Mac confirmation",
            .approvalDeliveredAllow: "Allowed once · sent to your Mac",
            .approvalDeliveredDeny: "Denied · sent to your Mac",
            .approvalDeliveryFailed: "Decision recorded, but it couldn’t be delivered to the assistant. Check your Mac.",
            .approvalDeliveryUnknown: "Decision recorded · delivery status unknown. Check your Mac.",
            .requestResolvedThisPhone: "Resolved on this iPhone",
            .requestResolvedElsewhere: "Resolved elsewhere",
            .approvalResolvedOtherDecision: "Approved elsewhere",
            .approvalExpiredNotice: "This approval request expired.",
            .approvalCancelledNotice: "This approval request was cancelled.",
            .actionOutcomeUnknownTitle: "Outcome couldn’t be confirmed",
            .actionOutcomeUnknownBody: "Your earlier action was received, but its final status is no longer available here. Check this thread on your Mac before trying again.",
            .actionRejectedTitle: "Action wasn’t accepted",
            .actionRejectedBody: "Your Mac didn’t accept that action. Refresh this thread to see its current status before trying again.",
            .questionCardTitle: "Question from assistant",
            .questionSingleSelectHint: "Choose one",
            .questionMultiSelectHint: "Choose one or more",
            .questionCustomAnswerPlaceholder: "Write your own answer…",
            .questionSubmitAction: "Send answer",
            .questionReviewOnMacBadge: "Review on Mac",
            .questionReviewOnMacBody: "This question needs to be answered in Atum on your Mac.",
            .questionRecordedPending: "Answer recorded · waiting for Mac confirmation",
            .questionDelivered: "Answer sent to your Mac",
            .questionDeliveryFailed: "Answer recorded, but it couldn’t be delivered to the assistant. Check your Mac.",
            .questionInvalidAnswerNotice: "Check your selection and try sending your answer again.",
            .hostNeedsSetupBadge: "Set up on Mac",
            .pairingSheetTitle: "Connect to %1$@",
            .pairingCodeHeading: "Compare this code on your Mac",
            .pairingCodeHint: "Open Atum on your Mac, go to Work settings, select this iPhone, and confirm the six-digit code matches.",
            .pairingCodeAccessibilityLabel: "Pairing code %1$@",
            .pairingWaitingNotice: "Waiting for you to confirm on your Mac…",
            .hostWorkNotEnabledBadge: "Work not set up",
            .hostWorkNotEnabledTitle: "Work isn’t turned on on %1$@",
            .hostWorkNotEnabledBody: "Open Atum on this Mac and turn on Work to view its personal threads on your iPhone.",
            .hostUpdateRequiredBadge: "Update needed",
            .hostUpdateRequiredTitle: "Update Atum on %1$@",
            .hostUpdateRequiredBody: "This Mac needs a newer version of Atum before you can view or approve Work threads from iPhone.",
            .errorAppUpdateRequiredTitle: "Update Atum on this iPhone",
            .errorAppUpdateRequiredBody: "A newer version of Atum is needed to connect to Work on your Mac.",
            .hostRestrictedBadge: "Restricted",
            .hostRestrictedTitle: "Unavailable on %1$@",
            .hostRestrictedBody: "This Mac is managed by an organization, so its Work threads can’t be accessed from Personal mode on iPhone.",
            .errorAccessRemovedTitle: "Access turned off",
            .errorAccessRemovedBody: "This iPhone no longer has access to Work on this Mac. You can pair it again in Atum on your Mac.",
            .hostRemovedNotice: "This Mac was removed from your account.",
            .errorMacUnreachableTitle: "Couldn’t reach %1$@",
            .errorMacUnreachableBody: "Make sure your Mac is awake, connected to the internet, and running Atum.",
            .errorVisibilityUnavailableTitle: "Work is temporarily hidden",
            .errorVisibilityUnavailableBody: "Atum on your Mac couldn’t verify your thread visibility settings right now. Open Atum on your Mac or try again shortly.",
            .errorPhoneOfflineTitle: "You’re offline",
            .errorPhoneOfflineBody: "Check your internet connection to view your Mac’s Work threads.",
            .errorFeatureUnavailableTitle: "Work isn’t available for this account",
            .errorFeatureUnavailableBody: "Work on iPhone isn’t turned on for this account right now.",
            .errorSessionExpiredBody: "Your session expired. Sign in again to reconnect to Work on your Mac.",
            .errorGenericTitle: "Something went wrong",
            .errorGenericBody: "Couldn’t load Work right now. Try again in a moment.",
        ],
        "vi": [
            .headerSubtitlePersonal: "Máy Mac cá nhân",
            .headerSubtitleHost: "Trên %1$@",
            .searchPrompt: "Tìm trong Work",
            .searchAccessibilityHint: "Tìm kiếm các luồng Work và dự án của bạn.",
            .filterAccessibilityHint: "Lọc các luồng theo máy Mac hoặc trạng thái.",
            .filterByMac: "Máy Mac",
            .filterByStatus: "Trạng thái",
            .allMacs: "Mọi máy Mac",
            .hostsSectionTitle: "Máy Mac của bạn",
            .hostOnline: "Trực tuyến",
            .hostAsleep: "Đang ngủ",
            .hostLastSeen: "Hoạt động lần cuối %1$@",
            .tabBadgeApprovalsOne: "1 yêu cầu đang chờ duyệt",
            .tabBadgeApprovalsCount: "%1$lld yêu cầu đang chờ duyệt",
            .groupNeedsYou: "Cần bạn xử lý",
            .statusActive: "Đang hoạt động",
            .statusWaitingApproval: "Đang chờ bạn duyệt",
            .statusWaitingQuestion: "Đang chờ bạn trả lời",
            .statusQueued: "Đang xếp hàng",
            .statusIdle: "Đang nghỉ",
            .statusCancelled: "Đã hủy",
            .statusUnknown: "Không rõ trạng thái",
            .pendingCountOne: "1 mục cần bạn xử lý",
            .pendingCountMany: "%1$lld mục cần bạn xử lý",
            .updatedRelative: "Cập nhật %1$@",
            .stepsOne: "1 bước",
            .stepsCount: "%1$lld bước",
            .diffFilesOne: "1 tệp",
            .diffFilesCount: "%1$lld tệp",
            .diffSummary: "%1$@ · +%2$lld −%3$lld",
            .executionBadgeMac: "Mac",
            .executionBadgeOnMac: "Mac · %1$@",
            .untitledThread: "Luồng chưa đặt tên",
            .untitledProject: "Dự án cá nhân",
            .emptyNoMacTitle: "Chưa kết nối máy Mac",
            .emptyNoMacBody: "Cài Atum trên máy Mac và đăng nhập cùng tài khoản để theo dõi và phê duyệt các luồng Work cá nhân từ iPhone.",
            .emptyMacOfflineTitle: "%1$@ đang ngoại tuyến",
            .emptyMacOfflineBody: "Các luồng luôn nằm riêng tư trên máy Mac và không lưu trên iPhone khi máy đang ngoại tuyến.",
            .emptyMacAsleepTitle: "%1$@ đang ngủ",
            .emptyMacAsleepBody: "Đánh thức máy Mac đang mở Atum để xem và trả lời các luồng Work.",
            .emptyNoProjectsTitle: "Chưa bật dự án nào cho iPhone",
            .emptyNoProjectsBody: "Mở cài đặt Work trong Atum trên máy Mac và chọn những dự án cá nhân được phép hiện trên iPhone này.",
            .emptyNoTasksTitle: "Chưa có luồng Work nào",
            .emptyNoTasksBody: "Các luồng từ những dự án cá nhân đã bật trên máy Mac sẽ hiện ở đây.",
            .emptyFilteredTitle: "Không có luồng phù hợp",
            .emptyFilteredBody: "Hãy thử từ khóa khác hoặc xóa bộ lọc hiện tại.",
            .clearFiltersAction: "Xóa bộ lọc",
            .listGroupPartialNotice: "Chưa tải được toàn bộ mục. Kéo xuống để làm mới và thử lại.",
            .listRefreshingNotice: "Đang cập nhật danh sách từ máy Mac…",
            .detailLastUpdated: "Cập nhật lúc %1$@",
            .detailLiveStatus: "Trực tiếp",
            .detailRefreshing: "Đang cập nhật luồng…",
            .detailReconnectingNotice: "Đang kết nối lại… nội dung có thể chưa mới nhất.",
            .detailOfflineNotice: "Bạn đang ngoại tuyến. Nội dung luồng tạm ẩn cho đến khi có mạng lại.",
            .detailMacDisconnectedNotice: "Mất kết nối tới %1$@. Nội dung luồng đã được xóa khỏi màn hình để giữ riêng tư.",
            .detailReplacedNotice: "Một số cập nhật đã bị bỏ qua. Đang tải lại trạng thái mới nhất từ máy Mac.",
            .detailWithdrawnTitle: "Luồng này không còn khả dụng",
            .detailWithdrawnBody: "Luồng này đã bị ẩn, di chuyển hoặc tắt chia sẻ với iPhone trên máy Mac.",
            .detailReadOnlyBanner: "Chỉ xem trên iPhone này. Bật quyền trả lời hoặc phê duyệt trên máy Mac để phản hồi tại đây.",
            .detailPartialHistoryNotice: "Một số tin nhắn hoặc chi tiết trước đó không hiển thị trên iPhone.",
            .detailTruncatedNotice: "Đang hiển thị hoạt động gần nhất. Mở luồng này trên máy Mac để xem đầy đủ.",
            .detailRedactedNotice: "Một số chi tiết được ẩn trên iPhone. Mở luồng này trên máy Mac để kiểm tra chi tiết.",
            .detailOlderHistoryButton: "Tải hoạt động trước đó",
            .workItemCommand: "Đã chạy một lệnh",
            .workItemCommandRunning: "Đang chạy một lệnh",
            .workItemFileChange: "Đã chỉnh sửa tệp",
            .workItemFileChangeRunning: "Đang chỉnh sửa tệp",
            .workItemFileRead: "Đã đọc tệp",
            .workItemFileReadRunning: "Đang đọc tệp",
            .workItemSearch: "Đã tìm trong dự án",
            .workItemSearchRunning: "Đang tìm trong dự án",
            .workItemTool: "Đã dùng một công cụ",
            .workItemToolRunning: "Đang dùng một công cụ",
            .workItemPlan: "Đã cập nhật kế hoạch",
            .workItemPlanRunning: "Đang lập kế hoạch",
            .workItemSubagent: "Đã giao một tác vụ phụ",
            .workItemSubagentRunning: "Đang chạy một tác vụ phụ",
            .workItemOther: "Đã hoàn thành một bước",
            .workItemOtherRunning: "Đang xử lý",
            .roleOwner: "Bạn",
            .roleAssistant: "Trợ lý",
            .actionStartTask: "Bắt đầu tác vụ",
            .actionStartingTask: "Đang bắt đầu…",
            .actionStopTask: "Dừng tác vụ",
            .actionStoppingTask: "Đang dừng…",
            .stopConfirmTitle: "Dừng tác vụ này?",
            .stopConfirmBody: "Trợ lý sẽ dừng phần việc đang chạy trên máy Mac. Bạn vẫn có thể gửi hướng dẫn tiếp theo sau đó.",
            .replyPlaceholder: "Trả lời luồng này",
            .replySendAccessibilityLabel: "Gửi câu trả lời",
            .replySending: "Đang gửi…",
            .replyStartedNotice: "Đã gửi · trợ lý đã bắt đầu xử lý.",
            .replyQueuedNotice: "Đã xếp hàng câu trả lời cho lượt tiếp theo.",
            .replyFailedNotice: "Chưa gửi được câu trả lời. Nội dung bạn viết vẫn còn nguyên trong ô nhập.",
            .replyTooLongNotice: "Câu trả lời này quá dài. Hãy rút ngắn để gửi; nội dung của bạn vẫn được giữ lại.",
            .replyNotGrantedNotice: "Quyền trả lời chưa được bật cho iPhone này. Hãy bật trong Atum trên máy Mac.",
            .replyConflictNotice: "Một câu trả lời khác đã được gửi cho tin nhắn này. Hãy xem lại luồng trước khi thử lại.",
            .approvalCardTitle: "Cần bạn phê duyệt",
            .approvalCommandLabel: "Lệnh",
            .approvalArgumentsLabel: "Tham số",
            .approvalWorkingFolderLabel: "Thư mục làm việc",
            .approvalTimeoutLabel: "Thời gian chờ",
            .approvalTimeoutValue: "%1$lld giây",
            .approvalBackgroundLabel: "Chạy ngầm",
            .approvalBackgroundYes: "Có",
            .approvalAgentReasonLabel: "Lý do trợ lý nêu",
            .approvalAllowOnceAction: "Cho phép một lần",
            .approvalDenyAction: "Từ chối",
            .approvalAllowConfirmTitle: "Cho phép chạy lệnh này một lần?",
            .approvalAllowConfirmBody: "Xác nhận bằng Face ID hoặc mật mã để cho phép chạy đúng lệnh này một lần trên máy Mac.",
            .approvalPresencePromptReason: "Xác nhận bằng Face ID hoặc mật mã để cho phép lệnh này một lần",
            .approvalDenyConfirmTitle: "Từ chối yêu cầu này?",
            .approvalDenyConfirmBody: "Máy Mac của bạn sẽ được báo không thực hiện thao tác này.",
            .approvalDenyOnlyNotice: "Yêu cầu này không thể cho phép từ iPhone. Bạn có thể từ chối tại đây hoặc xem trên máy Mac.",
            .approvalNotGrantedNotice: "Quyền phê duyệt chưa được bật cho iPhone này. Hãy xem trên máy Mac hoặc bật quyền tại đó.",
            .approvalPromptCancelledNotice: "Bạn đã hủy xác nhận nên yêu cầu này đã bị từ chối.",
            .approvalEvidenceChangedNotice: "Yêu cầu này đã thay đổi trước khi bạn xác nhận. Hãy xem chi tiết mới rồi thử lại.",
            .approvalChallengeExpiredNotice: "Lượt xác nhận đã hết thời gian. Hãy xem lại yêu cầu rồi thử lại.",
            .approvalRecordedAllowPending: "Đã cho phép một lần · đang chờ máy Mac xác nhận",
            .approvalRecordedDenyPending: "Đã từ chối · đang chờ máy Mac xác nhận",
            .approvalDeliveredAllow: "Đã cho phép một lần · đã chuyển tới máy Mac",
            .approvalDeliveredDeny: "Đã từ chối · đã chuyển tới máy Mac",
            .approvalDeliveryFailed: "Đã ghi nhận quyết định, nhưng chưa chuyển được tới trợ lý. Hãy kiểm tra trên máy Mac.",
            .approvalDeliveryUnknown: "Đã ghi nhận quyết định · chưa rõ trạng thái chuyển tới trợ lý. Hãy kiểm tra trên máy Mac.",
            .requestResolvedThisPhone: "Đã xử lý trên iPhone này",
            .requestResolvedElsewhere: "Đã được xử lý ở nơi khác",
            .approvalResolvedOtherDecision: "Đã được phê duyệt ở nơi khác",
            .approvalExpiredNotice: "Yêu cầu phê duyệt này đã hết hạn.",
            .approvalCancelledNotice: "Yêu cầu phê duyệt này đã bị hủy.",
            .actionOutcomeUnknownTitle: "Chưa xác nhận được kết quả",
            .actionOutcomeUnknownBody: "Thao tác trước đó đã được tiếp nhận, nhưng kết quả cuối cùng không còn hiển thị tại đây. Hãy kiểm tra luồng này trên máy Mac trước khi thử lại.",
            .actionRejectedTitle: "Thao tác chưa được chấp nhận",
            .actionRejectedBody: "Máy Mac không chấp nhận thao tác đó. Hãy làm mới luồng để xem trạng thái hiện tại trước khi thử lại.",
            .questionCardTitle: "Câu hỏi từ trợ lý",
            .questionSingleSelectHint: "Chọn một mục",
            .questionMultiSelectHint: "Chọn một hoặc nhiều mục",
            .questionCustomAnswerPlaceholder: "Nhập câu trả lời của bạn…",
            .questionSubmitAction: "Gửi câu trả lời",
            .questionReviewOnMacBadge: "Xem trên Mac",
            .questionReviewOnMacBody: "Câu hỏi này cần được trả lời trong Atum trên máy Mac.",
            .questionRecordedPending: "Đã ghi nhận câu trả lời · đang chờ máy Mac xác nhận",
            .questionDelivered: "Đã chuyển câu trả lời tới máy Mac",
            .questionDeliveryFailed: "Đã ghi nhận câu trả lời, nhưng chưa chuyển được tới trợ lý. Hãy kiểm tra trên máy Mac.",
            .questionInvalidAnswerNotice: "Hãy kiểm tra lại lựa chọn rồi thử gửi câu trả lời lần nữa.",
            .hostNeedsSetupBadge: "Thiết lập trên Mac",
            .pairingSheetTitle: "Kết nối với %1$@",
            .pairingCodeHeading: "Đối chiếu mã này trên máy Mac",
            .pairingCodeHint: "Mở Atum trên máy Mac, vào cài đặt Work, chọn iPhone này và xác nhận mã sáu chữ số trùng khớp.",
            .pairingCodeAccessibilityLabel: "Mã ghép nối %1$@",
            .pairingWaitingNotice: "Đang chờ bạn xác nhận trên máy Mac…",
            .hostWorkNotEnabledBadge: "Chưa bật Work",
            .hostWorkNotEnabledTitle: "Work chưa được bật trên %1$@",
            .hostWorkNotEnabledBody: "Mở Atum trên máy Mac này và bật Work để xem các luồng cá nhân trên iPhone.",
            .hostUpdateRequiredBadge: "Cần cập nhật",
            .hostUpdateRequiredTitle: "Cập nhật Atum trên %1$@",
            .hostUpdateRequiredBody: "Máy Mac này cần phiên bản Atum mới hơn để bạn có thể xem hoặc phê duyệt luồng Work từ iPhone.",
            .errorAppUpdateRequiredTitle: "Cập nhật Atum trên iPhone này",
            .errorAppUpdateRequiredBody: "Cần phiên bản Atum mới hơn để kết nối tới Work trên máy Mac của bạn.",
            .hostRestrictedBadge: "Bị giới hạn",
            .hostRestrictedTitle: "Không khả dụng trên %1$@",
            .hostRestrictedBody: "Máy Mac này do tổ chức quản lý nên không thể truy cập các luồng Work của máy từ chế độ Cá nhân trên iPhone.",
            .errorAccessRemovedTitle: "Quyền truy cập đã tắt",
            .errorAccessRemovedBody: "iPhone này không còn quyền truy cập Work trên máy Mac này. Bạn có thể ghép nối lại trong Atum trên máy Mac.",
            .hostRemovedNotice: "Máy Mac này đã được gỡ khỏi tài khoản của bạn.",
            .errorMacUnreachableTitle: "Không kết nối được tới %1$@",
            .errorMacUnreachableBody: "Đảm bảo máy Mac đang thức, có kết nối mạng và đang mở Atum.",
            .errorVisibilityUnavailableTitle: "Work đang tạm ẩn",
            .errorVisibilityUnavailableBody: "Atum trên máy Mac hiện chưa xác minh được cài đặt hiển thị luồng của bạn. Hãy mở Atum trên máy Mac hoặc thử lại sau ít phút.",
            .errorPhoneOfflineTitle: "Bạn đang ngoại tuyến",
            .errorPhoneOfflineBody: "Kiểm tra kết nối mạng để xem các luồng Work trên máy Mac của bạn.",
            .errorFeatureUnavailableTitle: "Work chưa khả dụng cho tài khoản này",
            .errorFeatureUnavailableBody: "Work trên iPhone hiện chưa được bật cho tài khoản này.",
            .errorSessionExpiredBody: "Phiên đăng nhập đã hết hạn. Đăng nhập lại để kết nối lại với Work trên máy Mac.",
            .errorGenericTitle: "Đã xảy ra lỗi",
            .errorGenericBody: "Hiện chưa tải được Work. Hãy thử lại sau giây lát.",
        ],
        "ja": [
            .headerSubtitlePersonal: "個人の Mac",
            .headerSubtitleHost: "%1$@",
            .searchPrompt: "Work を検索",
            .searchAccessibilityHint: "Work のスレッドやプロジェクトを検索します。",
            .filterAccessibilityHint: "Mac や状態でスレッドを絞り込みます。",
            .filterByMac: "Mac",
            .filterByStatus: "状態",
            .allMacs: "すべての Mac",
            .hostsSectionTitle: "あなたの Mac",
            .hostOnline: "オンライン",
            .hostAsleep: "スリープ中",
            .hostLastSeen: "最終接続：%1$@",
            .tabBadgeApprovalsOne: "承認待ち 1 件",
            .tabBadgeApprovalsCount: "承認待ち %1$lld 件",
            .groupNeedsYou: "要対応",
            .statusActive: "進行中",
            .statusWaitingApproval: "承認待ち",
            .statusWaitingQuestion: "回答待ち",
            .statusQueued: "待機中",
            .statusIdle: "待機中",
            .statusCancelled: "キャンセル済み",
            .statusUnknown: "状態不明",
            .pendingCountOne: "対応待ち 1 件",
            .pendingCountMany: "対応待ち %1$lld 件",
            .updatedRelative: "%1$@に更新",
            .stepsOne: "1 手順",
            .stepsCount: "%1$lld 手順",
            .diffFilesOne: "1 ファイル",
            .diffFilesCount: "%1$lld ファイル",
            .diffSummary: "%1$@ · +%2$lld −%3$lld",
            .executionBadgeMac: "Mac",
            .executionBadgeOnMac: "Mac · %1$@",
            .untitledThread: "無題のスレッド",
            .untitledProject: "個人プロジェクト",
            .emptyNoMacTitle: "Mac が接続されていません",
            .emptyNoMacBody: "Mac に Atum をインストールして同じアカウントでサインインすると、個人の Work スレッドを iPhone から確認・承認できます。",
            .emptyMacOfflineTitle: "%1$@ はオフラインです",
            .emptyMacOfflineBody: "スレッドは Mac 上に非公開で保たれ、オフラインの間は iPhone には保存されません。",
            .emptyMacAsleepTitle: "%1$@ はスリープ中です",
            .emptyMacAsleepBody: "Atum を開いた状態で Mac のスリープを解除すると、Work スレッドを表示・応答できます。",
            .emptyNoProjectsTitle: "iPhone に共有されたプロジェクトがありません",
            .emptyNoProjectsBody: "Mac の Atum で Work 設定を開き、この iPhone に表示する個人プロジェクトを選んでください。",
            .emptyNoTasksTitle: "Work スレッドはまだありません",
            .emptyNoTasksBody: "Mac で共有をオンにした個人プロジェクトのスレッドがここに表示されます。",
            .emptyFilteredTitle: "一致するスレッドがありません",
            .emptyFilteredBody: "別のキーワードで検索するか、フィルターを解除してください。",
            .clearFiltersAction: "フィルターをクリア",
            .listGroupPartialNotice: "一部のセクションを読み込めませんでした。下に引いて更新してください。",
            .listRefreshingNotice: "Mac から一覧を更新中…",
            .detailLastUpdated: "最終更新：%1$@",
            .detailLiveStatus: "ライブ",
            .detailRefreshing: "スレッドを更新中…",
            .detailReconnectingNotice: "再接続中… 表示が遅れている場合があります。",
            .detailOfflineNotice: "オフラインです。再接続するまでスレッドの内容は非表示になります。",
            .detailMacDisconnectedNotice: "%1$@ との接続が切れました。プライバシー保護のため、スレッドの内容を消去しました。",
            .detailReplacedNotice: "一部の更新がスキップされました。Mac から最新の状態を再読み込みしています。",
            .detailWithdrawnTitle: "このスレッドは表示できません",
            .detailWithdrawnBody: "このスレッドは Mac 上で非表示・移動されたか、iPhone への共有がオフになりました。",
            .detailReadOnlyBanner: "この iPhone では閲覧のみ可能です。応答するには Mac 側で返信または承認のアクセスをオンにしてください。",
            .detailPartialHistoryNotice: "以前のメッセージや詳細の一部は iPhone では表示されません。",
            .detailTruncatedNotice: "最新のアクティビティを表示しています。全体を見るには Mac でこのスレッドを開いてください。",
            .detailRedactedNotice: "一部の詳細は iPhone では非表示になっています。確認するには Mac でこのスレッドを開いてください。",
            .detailOlderHistoryButton: "以前のアクティビティを読み込む",
            .workItemCommand: "コマンドを実行しました",
            .workItemCommandRunning: "コマンドを実行中",
            .workItemFileChange: "ファイルを編集しました",
            .workItemFileChangeRunning: "ファイルを編集中",
            .workItemFileRead: "ファイルを読み込みました",
            .workItemFileReadRunning: "ファイルを読み込み中",
            .workItemSearch: "プロジェクト内を検索しました",
            .workItemSearchRunning: "プロジェクト内を検索中",
            .workItemTool: "ツールを使用しました",
            .workItemToolRunning: "ツールを使用中",
            .workItemPlan: "計画を更新しました",
            .workItemPlanRunning: "計画中",
            .workItemSubagent: "サブタスクを委任しました",
            .workItemSubagentRunning: "サブタスクを実行中",
            .workItemOther: "手順を完了しました",
            .workItemOtherRunning: "作業中",
            .roleOwner: "あなた",
            .roleAssistant: "アシスタント",
            .actionStartTask: "タスクを開始",
            .actionStartingTask: "開始中…",
            .actionStopTask: "タスクを停止",
            .actionStoppingTask: "停止中…",
            .stopConfirmTitle: "このタスクを停止しますか？",
            .stopConfirmBody: "アシスタントは Mac で進行中の作業を停止します。あとから続けてメッセージを送れます。",
            .replyPlaceholder: "このスレッドに返信",
            .replySendAccessibilityLabel: "返信を送信",
            .replySending: "送信中…",
            .replyStartedNotice: "返信を送信しました · アシスタントが開始しました。",
            .replyQueuedNotice: "返信は次のターンまで待機します。",
            .replyFailedNotice: "返信を送信できませんでした。入力内容はそのまま残っています。",
            .replyTooLongNotice: "返信が長すぎます。短くして送信してください。入力内容は保持されます。",
            .replyNotGrantedNotice: "この iPhone では返信がオンになっていません。Mac の Atum でオンにしてください。",
            .replyConflictNotice: "このメッセージには別の返信がすでに送信されています。スレッドを確認してからもう一度お試しください。",
            .approvalCardTitle: "承認が必要です",
            .approvalCommandLabel: "コマンド",
            .approvalArgumentsLabel: "引数",
            .approvalWorkingFolderLabel: "作業フォルダ",
            .approvalTimeoutLabel: "タイムアウト",
            .approvalTimeoutValue: "%1$lld 秒",
            .approvalBackgroundLabel: "バックグラウンド実行",
            .approvalBackgroundYes: "はい",
            .approvalAgentReasonLabel: "アシスタントの説明",
            .approvalAllowOnceAction: "今回のみ許可",
            .approvalDenyAction: "拒否",
            .approvalAllowConfirmTitle: "このコマンドを今回のみ許可しますか？",
            .approvalAllowConfirmBody: "Face ID またはパスコードで確認すると、このコマンドを Mac 上で一度だけ許可します。",
            .approvalPresencePromptReason: "Face ID またはパスコードで確認して、このコマンドを今回のみ許可",
            .approvalDenyConfirmTitle: "このリクエストを拒否しますか？",
            .approvalDenyConfirmBody: "この操作を実行しないよう Mac に伝えます。",
            .approvalDenyOnlyNotice: "このリクエストは iPhone からは許可できません。ここで拒否するか、Mac で確認してください。",
            .approvalNotGrantedNotice: "この iPhone では承認がオンになっていません。Mac で確認するか、Mac 側で承認をオンにしてください。",
            .approvalPromptCancelledNotice: "確認がキャンセルされたため、このリクエストは拒否されました。",
            .approvalEvidenceChangedNotice: "確認する前にリクエスト内容が変わりました。最新の内容を確認してからもう一度お試しください。",
            .approvalChallengeExpiredNotice: "確認がタイムアウトしました。内容を見直してからもう一度お試しください。",
            .approvalRecordedAllowPending: "今回のみ許可を記録 · Mac の確認待ち",
            .approvalRecordedDenyPending: "拒否を記録 · Mac の確認待ち",
            .approvalDeliveredAllow: "今回のみ許可 · Mac に送信済み",
            .approvalDeliveredDeny: "拒否 · Mac に送信済み",
            .approvalDeliveryFailed: "判断は記録されましたが、アシスタントへ届けられませんでした。Mac を確認してください。",
            .approvalDeliveryUnknown: "判断は記録されました · 配信状況は不明です。Mac を確認してください。",
            .requestResolvedThisPhone: "この iPhone で対応済み",
            .requestResolvedElsewhere: "別の場所で対応済み",
            .approvalResolvedOtherDecision: "別の場所で承認済み",
            .approvalExpiredNotice: "この承認リクエストは期限切れになりました。",
            .approvalCancelledNotice: "この承認リクエストはキャンセルされました。",
            .actionOutcomeUnknownTitle: "結果を確認できませんでした",
            .actionOutcomeUnknownBody: "先ほどの操作は受け付けられましたが、最終結果をここで確認できなくなりました。再試行する前に Mac でこのスレッドを確認してください。",
            .actionRejectedTitle: "操作が受け付けられませんでした",
            .actionRejectedBody: "Mac がその操作を受け付けませんでした。再試行する前に、このスレッドを更新して現在の状態を確認してください。",
            .questionCardTitle: "アシスタントからの質問",
            .questionSingleSelectHint: "1つ選択",
            .questionMultiSelectHint: "1つ以上選択",
            .questionCustomAnswerPlaceholder: "自分の回答を入力…",
            .questionSubmitAction: "回答を送信",
            .questionReviewOnMacBadge: "Mac で確認",
            .questionReviewOnMacBody: "この質問は Mac の Atum で回答する必要があります。",
            .questionRecordedPending: "回答を記録しました · Mac の確認待ち",
            .questionDelivered: "回答を Mac に送信しました",
            .questionDeliveryFailed: "回答は記録されましたが、アシスタントへ届けられませんでした。Mac を確認してください。",
            .questionInvalidAnswerNotice: "選択内容を確認して、もう一度回答を送信してください。",
            .hostNeedsSetupBadge: "Mac で設定",
            .pairingSheetTitle: "%1$@ に接続",
            .pairingCodeHeading: "このコードを Mac と照合",
            .pairingCodeHint: "Mac の Atum で Work 設定を開き、この iPhone を選んで 6 桁のコードが一致することを確認してください。",
            .pairingCodeAccessibilityLabel: "ペアリングコード %1$@",
            .pairingWaitingNotice: "Mac での確認を待っています…",
            .hostWorkNotEnabledBadge: "Work 未設定",
            .hostWorkNotEnabledTitle: "%1$@ で Work がオンになっていません",
            .hostWorkNotEnabledBody: "この Mac で Atum を開き、Work をオンにすると個人のスレッドを iPhone で確認できます。",
            .hostUpdateRequiredBadge: "要アップデート",
            .hostUpdateRequiredTitle: "%1$@ の Atum をアップデート",
            .hostUpdateRequiredBody: "iPhone から Work スレッドを確認・承認するには、この Mac の Atum を最新バージョンにアップデートしてください。",
            .errorAppUpdateRequiredTitle: "この iPhone の Atum をアップデート",
            .errorAppUpdateRequiredBody: "Mac の Work に接続するには、最新バージョンの Atum が必要です。",
            .hostRestrictedBadge: "制限あり",
            .hostRestrictedTitle: "%1$@ では利用できません",
            .hostRestrictedBody: "この Mac は組織によって管理されているため、iPhone の個人モードから Work スレッドにアクセスできません。",
            .errorAccessRemovedTitle: "アクセスがオフになりました",
            .errorAccessRemovedBody: "この iPhone はこの Mac の Work へのアクセス権を失いました。Mac の Atum からもう一度ペアリングできます。",
            .hostRemovedNotice: "この Mac はアカウントから削除されました。",
            .errorMacUnreachableTitle: "%1$@ に接続できませんでした",
            .errorMacUnreachableBody: "Mac が起動していてインターネットに接続され、Atum が開いていることを確認してください。",
            .errorVisibilityUnavailableTitle: "Work は一時的に非表示です",
            .errorVisibilityUnavailableBody: "Mac の Atum でスレッドの表示設定を確認できませんでした。Mac で Atum を開くか、しばらくしてからもう一度お試しください。",
            .errorPhoneOfflineTitle: "オフラインです",
            .errorPhoneOfflineBody: "Mac の Work スレッドを見るには、インターネット接続を確認してください。",
            .errorFeatureUnavailableTitle: "このアカウントでは Work を利用できません",
            .errorFeatureUnavailableBody: "このアカウントでは現在、iPhone の Work が有効になっていません。",
            .errorSessionExpiredBody: "セッションの有効期限が切れました。Mac の Work に再接続するには、もう一度サインインしてください。",
            .errorGenericTitle: "問題が発生しました",
            .errorGenericBody: "現在 Work を読み込めませんでした。しばらくしてからもう一度お試しください。",
        ],
        "zh": [
            .headerSubtitlePersonal: "个人 Mac",
            .headerSubtitleHost: "在 %1$@ 上",
            .searchPrompt: "搜索 Work",
            .searchAccessibilityHint: "搜索你的 Work 会话和项目。",
            .filterAccessibilityHint: "按 Mac 或状态筛选会话。",
            .filterByMac: "Mac",
            .filterByStatus: "状态",
            .allMacs: "所有 Mac",
            .hostsSectionTitle: "你的 Mac",
            .hostOnline: "在线",
            .hostAsleep: "休眠中",
            .hostLastSeen: "上次在线：%1$@",
            .tabBadgeApprovalsOne: "1 项待批准",
            .tabBadgeApprovalsCount: "%1$lld 项待批准",
            .groupNeedsYou: "需要你处理",
            .statusActive: "进行中",
            .statusWaitingApproval: "等待你批准",
            .statusWaitingQuestion: "等待你回答",
            .statusQueued: "已排队",
            .statusIdle: "空闲",
            .statusCancelled: "已取消",
            .statusUnknown: "状态未知",
            .pendingCountOne: "1 项待你处理",
            .pendingCountMany: "%1$lld 项待你处理",
            .updatedRelative: "更新于 %1$@",
            .stepsOne: "1 个步骤",
            .stepsCount: "%1$lld 个步骤",
            .diffFilesOne: "1 个文件",
            .diffFilesCount: "%1$lld 个文件",
            .diffSummary: "%1$@ · +%2$lld −%3$lld",
            .executionBadgeMac: "Mac",
            .executionBadgeOnMac: "Mac · %1$@",
            .untitledThread: "未命名会话",
            .untitledProject: "个人项目",
            .emptyNoMacTitle: "未连接 Mac",
            .emptyNoMacBody: "在 Mac 上安装 Atum 并登录同一账号，即可在 iPhone 上查看并批准你的个人 Work 会话。",
            .emptyMacOfflineTitle: "%1$@ 已离线",
            .emptyMacOfflineBody: "会话始终私密保存在你的 Mac 上，离线时不会保存在 iPhone 中。",
            .emptyMacAsleepTitle: "%1$@ 处于休眠状态",
            .emptyMacAsleepBody: "唤醒运行着 Atum 的 Mac，即可查看并回应其中的 Work 会话。",
            .emptyNoProjectsTitle: "尚未向 iPhone 共享项目",
            .emptyNoProjectsBody: "请在 Mac 版 Atum 中打开 Work 设置，选择允许在此 iPhone 上显示的个人项目。",
            .emptyNoTasksTitle: "暂无 Work 会话",
            .emptyNoTasksBody: "你在 Mac 上共享的个人项目中的会话将显示在这里。",
            .emptyFilteredTitle: "没有匹配的会话",
            .emptyFilteredBody: "请尝试其他搜索词或清除筛选条件。",
            .clearFiltersAction: "清除筛选",
            .listGroupPartialNotice: "未能加载全部区块。下拉刷新以重试。",
            .listRefreshingNotice: "正在从 Mac 更新列表…",
            .detailLastUpdated: "上次更新：%1$@",
            .detailLiveStatus: "实时",
            .detailRefreshing: "正在更新会话…",
            .detailReconnectingNotice: "正在重新连接… 显示内容可能略有延迟。",
            .detailOfflineNotice: "当前处于离线状态。重新连接前，会话内容将保持隐藏。",
            .detailMacDisconnectedNotice: "与 %1$@ 的连接已断开。为保护隐私，会话内容已从屏幕上清除。",
            .detailReplacedNotice: "部分动态已跳过。正在从 Mac 重新加载最新视图。",
            .detailWithdrawnTitle: "此会话已不可用",
            .detailWithdrawnBody: "此会话已在 Mac 上被隐藏、移动，或关闭了对 iPhone 的共享。",
            .detailReadOnlyBanner: "此 iPhone 当前仅可查看。如需在此回应，请在 Mac 上开启回复或批准权限。",
            .detailPartialHistoryNotice: "部分较早的消息或详情未在 iPhone 上显示。",
            .detailTruncatedNotice: "仅显示最近动态。请在 Mac 上打开此会话以查看完整内容。",
            .detailRedactedNotice: "部分详情已在 iPhone 上隐藏。请在 Mac 上打开此会话以查看。",
            .detailOlderHistoryButton: "加载更早动态",
            .workItemCommand: "运行了一条命令",
            .workItemCommandRunning: "正在运行命令",
            .workItemFileChange: "编辑了文件",
            .workItemFileChangeRunning: "正在编辑文件",
            .workItemFileRead: "读取了文件",
            .workItemFileReadRunning: "正在读取文件",
            .workItemSearch: "搜索了项目",
            .workItemSearchRunning: "正在搜索项目",
            .workItemTool: "使用了工具",
            .workItemToolRunning: "正在使用工具",
            .workItemPlan: "更新了计划",
            .workItemPlanRunning: "正在制定计划",
            .workItemSubagent: "委派了子任务",
            .workItemSubagentRunning: "正在运行子任务",
            .workItemOther: "完成了一个步骤",
            .workItemOtherRunning: "处理中",
            .roleOwner: "你",
            .roleAssistant: "助手",
            .actionStartTask: "开始任务",
            .actionStartingTask: "正在开始…",
            .actionStopTask: "停止任务",
            .actionStoppingTask: "正在停止…",
            .stopConfirmTitle: "要停止此任务吗？",
            .stopConfirmBody: "助手将停止在你的 Mac 上正在进行的工作。之后你仍可继续发送消息。",
            .replyPlaceholder: "回复此会话",
            .replySendAccessibilityLabel: "发送回复",
            .replySending: "正在发送…",
            .replyStartedNotice: "回复已发送 · 助手已开始处理。",
            .replyQueuedNotice: "回复已排队，将在下一轮处理。",
            .replyFailedNotice: "无法发送回复。你输入的内容仍保留在输入框中。",
            .replyTooLongNotice: "此回复过长。请缩短后再发送；内容已为你保留。",
            .replyNotGrantedNotice: "此 iPhone 尚未开启回复权限。请在 Mac 版 Atum 中开启。",
            .replyConflictNotice: "此消息已发送过另一条不同的回复。请先查看会话再重试。",
            .approvalCardTitle: "需要批准",
            .approvalCommandLabel: "命令",
            .approvalArgumentsLabel: "参数",
            .approvalWorkingFolderLabel: "工作文件夹",
            .approvalTimeoutLabel: "超时时间",
            .approvalTimeoutValue: "%1$lld 秒",
            .approvalBackgroundLabel: "后台运行",
            .approvalBackgroundYes: "是",
            .approvalAgentReasonLabel: "助手说明的原因",
            .approvalAllowOnceAction: "仅允许这一次",
            .approvalDenyAction: "拒绝",
            .approvalAllowConfirmTitle: "要允许此命令运行一次吗？",
            .approvalAllowConfirmBody: "使用面容 ID 或密码确认，即可在你的 Mac 上允许此命令运行一次。",
            .approvalPresencePromptReason: "使用面容 ID 或密码确认以允许此命令运行一次",
            .approvalDenyConfirmTitle: "要拒绝此请求吗？",
            .approvalDenyConfirmBody: "将通知你的 Mac 不要执行此操作。",
            .approvalDenyOnlyNotice: "此请求无法在 iPhone 上批准。你可以在此拒绝，或在 Mac 上查看。",
            .approvalNotGrantedNotice: "此 iPhone 尚未开启批准权限。请在 Mac 上查看或在 Mac 上开启批准权限。",
            .approvalPromptCancelledNotice: "确认已取消，因此此请求已被拒绝。",
            .approvalEvidenceChangedNotice: "在你确认前，此请求内容已发生变化。请查看更新后的详情再重试。",
            .approvalChallengeExpiredNotice: "此次确认已超时。请重新查看请求后再试。",
            .approvalRecordedAllowPending: "已记录允许一次 · 等待 Mac 确认",
            .approvalRecordedDenyPending: "已记录拒绝 · 等待 Mac 确认",
            .approvalDeliveredAllow: "已允许一次 · 已发送至你的 Mac",
            .approvalDeliveredDeny: "已拒绝 · 已发送至你的 Mac",
            .approvalDeliveryFailed: "决定已记录，但未能送达助手。请检查你的 Mac。",
            .approvalDeliveryUnknown: "决定已记录 · 送达状态未知。请检查你的 Mac。",
            .requestResolvedThisPhone: "已在这台 iPhone 上处理",
            .requestResolvedElsewhere: "已在其他地方处理",
            .approvalResolvedOtherDecision: "已在其他地方批准",
            .approvalExpiredNotice: "此批准请求已过期。",
            .approvalCancelledNotice: "此批准请求已取消。",
            .actionOutcomeUnknownTitle: "无法确认操作结果",
            .actionOutcomeUnknownBody: "你先前的操作已收到，但最终结果已无法在此查看。重试前请先在 Mac 上检查此会话。",
            .actionRejectedTitle: "操作未被接受",
            .actionRejectedBody: "你的 Mac 未接受该操作。请刷新此会话以查看当前状态，然后再试。",
            .questionCardTitle: "助手提问",
            .questionSingleSelectHint: "请选择一项",
            .questionMultiSelectHint: "可选择一项或多项",
            .questionCustomAnswerPlaceholder: "输入你的回答…",
            .questionSubmitAction: "发送回答",
            .questionReviewOnMacBadge: "在 Mac 上查看",
            .questionReviewOnMacBody: "此问题需要在 Mac 版 Atum 中回答。",
            .questionRecordedPending: "回答已记录 · 等待 Mac 确认",
            .questionDelivered: "回答已发送至你的 Mac",
            .questionDeliveryFailed: "回答已记录，但未能送达助手。请检查你的 Mac。",
            .questionInvalidAnswerNotice: "请检查你的选择，然后重试发送回答。",
            .hostNeedsSetupBadge: "在 Mac 上设置",
            .pairingSheetTitle: "连接到 %1$@",
            .pairingCodeHeading: "在 Mac 上核对此验证码",
            .pairingCodeHint: "打开 Mac 版 Atum，前往 Work 设置，选择这台 iPhone，并确认六位验证码一致。",
            .pairingCodeAccessibilityLabel: "配对码 %1$@",
            .pairingWaitingNotice: "等待你在 Mac 上确认…",
            .hostWorkNotEnabledBadge: "未开启 Work",
            .hostWorkNotEnabledTitle: "%1$@ 尚未开启 Work",
            .hostWorkNotEnabledBody: "请在此 Mac 上打开 Atum 并开启 Work，即可在 iPhone 上查看其个人会话。",
            .hostUpdateRequiredBadge: "需要更新",
            .hostUpdateRequiredTitle: "更新 %1$@ 上的 Atum",
            .hostUpdateRequiredBody: "此 Mac 需要更新版本的 Atum，才能从 iPhone 查看或批准 Work 会话。",
            .errorAppUpdateRequiredTitle: "更新这台 iPhone 上的 Atum",
            .errorAppUpdateRequiredBody: "需要更新版本的 Atum 才能连接到你 Mac 上的 Work。",
            .hostRestrictedBadge: "受限",
            .hostRestrictedTitle: "无法在 %1$@ 上使用",
            .hostRestrictedBody: "这台 Mac 由组织管理，因此无法从 iPhone 的个人模式访问其 Work 会话。",
            .errorAccessRemovedTitle: "访问权限已关闭",
            .errorAccessRemovedBody: "这台 iPhone 已不再拥有此 Mac 上 Work 的访问权限。你可以在 Mac 版 Atum 中重新配对。",
            .hostRemovedNotice: "这台 Mac 已从你的账号中移除。",
            .errorMacUnreachableTitle: "无法连接到 %1$@",
            .errorMacUnreachableBody: "请确认你的 Mac 已唤醒、已联网，并且正在运行 Atum。",
            .errorVisibilityUnavailableTitle: "Work 暂时隐藏",
            .errorVisibilityUnavailableBody: "Mac 版 Atum 暂时无法确认你的会话可见性设置。请在 Mac 上打开 Atum 或稍后再试。",
            .errorPhoneOfflineTitle: "你已离线",
            .errorPhoneOfflineBody: "请检查网络连接以查看你 Mac 上的 Work 会话。",
            .errorFeatureUnavailableTitle: "此账号暂不支持 Work",
            .errorFeatureUnavailableBody: "此账号目前尚未开启 iPhone 版 Work。",
            .errorSessionExpiredBody: "登录已过期。请重新登录以重新连接 Mac 上的 Work。",
            .errorGenericTitle: "出了点问题",
            .errorGenericBody: "暂时无法加载 Work。请稍后再试。",
        ],
        "zh-Hant": [
            .headerSubtitlePersonal: "個人 Mac",
            .headerSubtitleHost: "在 %1$@ 上",
            .searchPrompt: "搜尋 Work",
            .searchAccessibilityHint: "搜尋你的 Work 工作串與專案。",
            .filterAccessibilityHint: "依 Mac 或狀態篩選工作串。",
            .filterByMac: "Mac",
            .filterByStatus: "狀態",
            .allMacs: "所有 Mac",
            .hostsSectionTitle: "你的 Mac",
            .hostOnline: "線上",
            .hostAsleep: "睡眠中",
            .hostLastSeen: "上次上線：%1$@",
            .tabBadgeApprovalsOne: "1 項待核准",
            .tabBadgeApprovalsCount: "%1$lld 項待核准",
            .groupNeedsYou: "需要你處理",
            .statusActive: "進行中",
            .statusWaitingApproval: "等待你核准",
            .statusWaitingQuestion: "等待你回答",
            .statusQueued: "已排隊",
            .statusIdle: "閒置",
            .statusCancelled: "已取消",
            .statusUnknown: "狀態未知",
            .pendingCountOne: "1 項待你處理",
            .pendingCountMany: "%1$lld 項待你處理",
            .updatedRelative: "更新於 %1$@",
            .stepsOne: "1 個步驟",
            .stepsCount: "%1$lld 個步驟",
            .diffFilesOne: "1 個檔案",
            .diffFilesCount: "%1$lld 個檔案",
            .diffSummary: "%1$@ · +%2$lld −%3$lld",
            .executionBadgeMac: "Mac",
            .executionBadgeOnMac: "Mac · %1$@",
            .untitledThread: "未命名工作串",
            .untitledProject: "個人專案",
            .emptyNoMacTitle: "尚未連接 Mac",
            .emptyNoMacBody: "在 Mac 上安裝 Atum 並登入相同帳號，即可在 iPhone 上查看並核准你的個人 Work 工作串。",
            .emptyMacOfflineTitle: "%1$@ 已離線",
            .emptyMacOfflineBody: "工作串始終私密保存在你的 Mac 上，離線時不會儲存在 iPhone 中。",
            .emptyMacAsleepTitle: "%1$@ 處於睡眠狀態",
            .emptyMacAsleepBody: "喚醒執行著 Atum 的 Mac，即可查看並回應其中的 Work 工作串。",
            .emptyNoProjectsTitle: "尚未向 iPhone 分享專案",
            .emptyNoProjectsBody: "請在 Mac 版 Atum 中開啟 Work 設定，選擇允許在此 iPhone 上顯示的個人專案。",
            .emptyNoTasksTitle: "尚無 Work 工作串",
            .emptyNoTasksBody: "你在 Mac 上分享的個人專案中的工作串將顯示於此。",
            .emptyFilteredTitle: "沒有符合的工作串",
            .emptyFilteredBody: "請嘗試其他搜尋字詞或清除篩選條件。",
            .clearFiltersAction: "清除篩選",
            .listGroupPartialNotice: "無法載入所有區塊。下拉重新整理即可再試一次。",
            .listRefreshingNotice: "正在從 Mac 更新清單…",
            .detailLastUpdated: "上次更新：%1$@",
            .detailLiveStatus: "即時",
            .detailRefreshing: "正在更新工作串…",
            .detailReconnectingNotice: "正在重新連線… 顯示內容可能稍有延遲。",
            .detailOfflineNotice: "目前處於離線狀態。重新連線前，工作串內容將保持隱藏。",
            .detailMacDisconnectedNotice: "與 %1$@ 的連線已中斷。為保護隱私，工作串內容已從畫面上清除。",
            .detailReplacedNotice: "部分動態已略過。正在從 Mac 重新載入最新畫面。",
            .detailWithdrawnTitle: "此工作串已無法使用",
            .detailWithdrawnBody: "此工作串已在 Mac 上被隱藏、移動，或關閉了對 iPhone 的分享。",
            .detailReadOnlyBanner: "此 iPhone 目前僅供檢視。如需在此回應，請在 Mac 上開啟回覆或核准權限。",
            .detailPartialHistoryNotice: "部分較早的訊息或詳細內容未在 iPhone 上顯示。",
            .detailTruncatedNotice: "僅顯示最近動態。請在 Mac 上開啟此工作串以檢視完整內容。",
            .detailRedactedNotice: "部分詳細資料已在 iPhone 上隱藏。請在 Mac 上開啟此工作串以檢視。",
            .detailOlderHistoryButton: "載入較早動態",
            .workItemCommand: "執行了一項指令",
            .workItemCommandRunning: "正在執行指令",
            .workItemFileChange: "編輯了檔案",
            .workItemFileChangeRunning: "正在編輯檔案",
            .workItemFileRead: "讀取了檔案",
            .workItemFileReadRunning: "正在讀取檔案",
            .workItemSearch: "搜尋了專案",
            .workItemSearchRunning: "正在搜尋專案",
            .workItemTool: "使用了工具",
            .workItemToolRunning: "正在使用工具",
            .workItemPlan: "更新了計畫",
            .workItemPlanRunning: "正在擬定計畫",
            .workItemSubagent: "委派了子任務",
            .workItemSubagentRunning: "正在執行子任務",
            .workItemOther: "完成了一個步驟",
            .workItemOtherRunning: "處理中",
            .roleOwner: "你",
            .roleAssistant: "助理",
            .actionStartTask: "開始任務",
            .actionStartingTask: "正在開始…",
            .actionStopTask: "停止任務",
            .actionStoppingTask: "正在停止…",
            .stopConfirmTitle: "要停止此任務嗎？",
            .stopConfirmBody: "助理將停止在你的 Mac 上正在進行的工作。之後你仍可繼續傳送訊息。",
            .replyPlaceholder: "回覆此工作串",
            .replySendAccessibilityLabel: "傳送回覆",
            .replySending: "正在傳送…",
            .replyStartedNotice: "回覆已傳送 · 助理已開始處理。",
            .replyQueuedNotice: "回覆已排隊，將於下一輪處理。",
            .replyFailedNotice: "無法傳送回覆。你輸入的內容仍保留在輸入框中。",
            .replyTooLongNotice: "此回覆過長。請縮短後再傳送；內容已為你保留。",
            .replyNotGrantedNotice: "此 iPhone 尚未開啟回覆權限。請在 Mac 版 Atum 中開啟。",
            .replyConflictNotice: "此訊息已傳送過另一則不同的回覆。請先檢視工作串再試一次。",
            .approvalCardTitle: "需要核准",
            .approvalCommandLabel: "指令",
            .approvalArgumentsLabel: "參數",
            .approvalWorkingFolderLabel: "工作資料夾",
            .approvalTimeoutLabel: "逾時時間",
            .approvalTimeoutValue: "%1$lld 秒",
            .approvalBackgroundLabel: "背景執行",
            .approvalBackgroundYes: "是",
            .approvalAgentReasonLabel: "助理說明的原因",
            .approvalAllowOnceAction: "僅允許這一次",
            .approvalDenyAction: "拒絕",
            .approvalAllowConfirmTitle: "要允許此指令執行一次嗎？",
            .approvalAllowConfirmBody: "使用 Face ID 或密碼確認，即可在你的 Mac 上允許此指令執行一次。",
            .approvalPresencePromptReason: "使用 Face ID 或密碼確認以允許此指令執行一次",
            .approvalDenyConfirmTitle: "要拒絕此請求嗎？",
            .approvalDenyConfirmBody: "將通知你的 Mac 不要執行此操作。",
            .approvalDenyOnlyNotice: "此請求無法在 iPhone 上核准。你可以在此拒絕，或在 Mac 上檢視。",
            .approvalNotGrantedNotice: "此 iPhone 尚未開啟核准權限。請在 Mac 上檢視或在 Mac 上開啟核准權限。",
            .approvalPromptCancelledNotice: "確認已取消，因此此請求已被拒絕。",
            .approvalEvidenceChangedNotice: "在你確認前，此請求內容已有所變更。請檢視更新後的詳細內容再試一次。",
            .approvalChallengeExpiredNotice: "此次確認已逾時。請重新檢視請求後再試一次。",
            .approvalRecordedAllowPending: "已記錄允許一次 · 等待 Mac 確認",
            .approvalRecordedDenyPending: "已記錄拒絕 · 等待 Mac 確認",
            .approvalDeliveredAllow: "已允許一次 · 已傳送至你的 Mac",
            .approvalDeliveredDeny: "已拒絕 · 已傳送至你的 Mac",
            .approvalDeliveryFailed: "決定已記錄，但未能送達助理。請檢查你的 Mac。",
            .approvalDeliveryUnknown: "決定已記錄 · 送達狀態未知。請檢查你的 Mac。",
            .requestResolvedThisPhone: "已在這支 iPhone 上處理",
            .requestResolvedElsewhere: "已在其他地方處理",
            .approvalResolvedOtherDecision: "已在其他地方核准",
            .approvalExpiredNotice: "此核准請求已過期。",
            .approvalCancelledNotice: "此核准請求已取消。",
            .actionOutcomeUnknownTitle: "無法確認操作結果",
            .actionOutcomeUnknownBody: "你先前的操作已收到，但最終結果已無法在此檢視。重試前請先在 Mac 上檢查此工作串。",
            .actionRejectedTitle: "操作未被接受",
            .actionRejectedBody: "你的 Mac 未接受該操作。請重新整理此工作串以檢視目前狀態，然後再試一次。",
            .questionCardTitle: "助理提問",
            .questionSingleSelectHint: "請選擇一項",
            .questionMultiSelectHint: "可選擇一項或多項",
            .questionCustomAnswerPlaceholder: "輸入你的回答…",
            .questionSubmitAction: "傳送回答",
            .questionReviewOnMacBadge: "在 Mac 上檢視",
            .questionReviewOnMacBody: "此問題需要在 Mac 版 Atum 中回答。",
            .questionRecordedPending: "回答已記錄 · 等待 Mac 確認",
            .questionDelivered: "回答已傳送至你的 Mac",
            .questionDeliveryFailed: "回答已記錄，但未能送達助理。請檢查你的 Mac。",
            .questionInvalidAnswerNotice: "請檢查你的選擇，然後再試一次傳送回答。",
            .hostNeedsSetupBadge: "在 Mac 上設定",
            .pairingSheetTitle: "連接至 %1$@",
            .pairingCodeHeading: "在 Mac 上核對此驗證碼",
            .pairingCodeHint: "開啟 Mac 版 Atum，前往 Work 設定，選擇這支 iPhone，並確認六位驗證碼一致。",
            .pairingCodeAccessibilityLabel: "配對碼 %1$@",
            .pairingWaitingNotice: "等待你在 Mac 上確認…",
            .hostWorkNotEnabledBadge: "尚未開啟 Work",
            .hostWorkNotEnabledTitle: "%1$@ 尚未開啟 Work",
            .hostWorkNotEnabledBody: "請在此 Mac 上開啟 Atum 並開啟 Work，即可在 iPhone 上查看其個人工作串。",
            .hostUpdateRequiredBadge: "需要更新",
            .hostUpdateRequiredTitle: "更新 %1$@ 上的 Atum",
            .hostUpdateRequiredBody: "此 Mac 需要較新版本的 Atum，才能從 iPhone 查看或核准 Work 工作串。",
            .errorAppUpdateRequiredTitle: "更新這支 iPhone 上的 Atum",
            .errorAppUpdateRequiredBody: "需要較新版本的 Atum 才能連接至你 Mac 上的 Work。",
            .hostRestrictedBadge: "受限",
            .hostRestrictedTitle: "無法在 %1$@ 上使用",
            .hostRestrictedBody: "這台 Mac 由組織管理，因此無法從 iPhone 的個人模式存取其 Work 工作串。",
            .errorAccessRemovedTitle: "存取權限已關閉",
            .errorAccessRemovedBody: "這支 iPhone 已不再擁有此 Mac 上 Work 的存取權限。你可以在 Mac 版 Atum 中重新配對。",
            .hostRemovedNotice: "這台 Mac 已從你的帳號中移除。",
            .errorMacUnreachableTitle: "無法連線至 %1$@",
            .errorMacUnreachableBody: "請確認你的 Mac 已喚醒、已連線至網路，且正在執行 Atum。",
            .errorVisibilityUnavailableTitle: "Work 暫時隱藏",
            .errorVisibilityUnavailableBody: "Mac 版 Atum 暫時無法確認你的工作串顯示設定。請在 Mac 上開啟 Atum 或稍後再試一次。",
            .errorPhoneOfflineTitle: "你已離線",
            .errorPhoneOfflineBody: "請檢查網路連線以檢視你 Mac 上的 Work 工作串。",
            .errorFeatureUnavailableTitle: "此帳號暫時無法使用 Work",
            .errorFeatureUnavailableBody: "此帳號目前尚未開啟 iPhone 版 Work。",
            .errorSessionExpiredBody: "登入已過期。請重新登入以重新連線至 Mac 上的 Work。",
            .errorGenericTitle: "發生錯誤",
            .errorGenericBody: "暫時無法載入 Work。請稍後再試一次。",
        ],
    ]
}
