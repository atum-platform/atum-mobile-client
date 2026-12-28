import Foundation

/// Locked 5-locale pending copy for RD-7 Mobile Work v1 (`Work 0.1.42`).
///
/// Source: `copy-ios-redesign-rd7-work-20261213.md` (174 net-new keys × 5 locales = 870 NFC strings),
/// plus the 15 `graft*` keys of `locked-copy-work-mobile-graft-20261221.md` (REQ-T3-MOBILE-LITERAL-GRAFT-01
/// P1-E, 75 NFC strings) for the native host states of the literal T3 mobile graft.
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
        // REQ-T3-MOBILE-LITERAL-GRAFT-01 (P1-E): native host states of the literal graft.
        /// Placeholders: {host} (%1$@)
        case graftSignedOutTitle
        case graftSignedOutBody
        /// Placeholders: {host} (%1$@)
        case graftVerifyFailedTitle
        case graftVerifyFailedBody
        /// Placeholders: {code} (%1$@)
        case graftDiagnosticCode
        case graftClockSkewTitle
        case graftClockSkewBody
        case graftSignOutFinishingTitle
        case graftSignOutFinishingBody
        case graftSignOutIncompleteBody
        case graftRelaunchRequiredTitle
        case graftRelaunchRequiredBody
        case graftPreviewOnMacTitle
        case graftPreviewOnMacBody
        case graftOpenOnMac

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
            case .graftSignedOutTitle: return ["%1$@"]
            case .graftVerifyFailedTitle: return ["%1$@"]
            case .graftDiagnosticCode: return ["%1$@"]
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

    // MARK: - Typed Accessors for All 23 Parameterized Keys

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
    public static func graftSignedOutTitle(host: String, locale: String) -> String {
        text(.graftSignedOutTitle, locale: locale, string: host)
    }
    public static func graftVerifyFailedTitle(host: String, locale: String) -> String {
        text(.graftVerifyFailedTitle, locale: locale, string: host)
    }
    /// `code` must be a closed, non-secret diagnostic enum value (never a raw error).
    public static func graftDiagnosticCode(code: String, locale: String) -> String {
        text(.graftDiagnosticCode, locale: locale, string: code)
    }

    static let tables: [String: [Key: String]] = AtumCopyTable.load(
        named: "WorkPendingCopy", bundle: AtumCopyTable.resourceBundle
    ).byLocale(including: [
        .detailWithdrawnTitle: [
            "en": "Thread no longer available",
            "vi": "Luồng này không còn khả dụng",
            "ja": "このスレッドは表示できません",
            "zh": "此会话已不可用",
            "zh-Hant": "此工作串已無法使用",
        ],
        .detailWithdrawnBody: [
            "en": "This thread was hidden, moved, or turned off for iPhone on your Mac.",
            "vi": "Luồng này đã bị ẩn, di chuyển hoặc tắt chia sẻ với iPhone trên máy Mac.",
            "ja": "このスレッドは Mac 上で非表示・移動されたか、iPhone への共有がオフになりました。",
            "zh": "此会话已在 Mac 上被隐藏、移动，或关闭了对 iPhone 的共享。",
            "zh-Hant": "此工作串已在 Mac 上被隱藏、移動，或關閉了對 iPhone 的分享。",
        ],
    ])
}
