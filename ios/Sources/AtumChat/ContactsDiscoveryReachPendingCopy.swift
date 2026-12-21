import Foundation

/// `REQ-CONTACTS-AUTO-SIGNUP-01`, `REQ-AGENT-DEFAULT-REACHABILITY-01`, &
/// `REQ-BOT-COMMS-SETTINGS-AND-CONTACTS-DEFAULT-01` (`v1.0.24`):
/// Locked five-locale copy table (`copy-contacts-discovery-reach-v1-20261213.md`
/// updated by `locked-copy-contacts-default-and-s2-notices-20261215.md` Part 1A/1B,
/// 2026-12-15) verbatim: 197 keys, 985 strings, Unicode NFC-normalized.
///
/// Desktop (`D0`–`D3`) exports the exact same keys under
/// `src.matrix.contacts-discovery-reach-copy.copies.*`. Once
/// `ios/Vendor/AtumDesign` carries a key, the pinned export value wins
/// (`text(_:locale:arguments:exported:)`). Nothing here is hand-edited into
/// the vendor bundle.
///
/// All 41 parameterized keys use iOS positional printf tokens (`%1$@`, `%2$@`,
/// `%1$lld`, `%2$lld`). `format(_:arguments:)` resolves tokens in a single pass
/// so filled argument values are never re-scanned as format tokens.
public enum ContactsDiscoveryReachPendingCopy {
    public static let canonicalTableSHA256 = "e0e1df18ececaf4e5447ba8d49ab8132b123561cfd4dcc704738cea30aefc1f1"

    public enum Key: String, CaseIterable, Sendable {
        // 1. `D0` / `M1` — Invitation Accept Auto-Connect Disclosure (Track 1A)
        case inviteAcceptTitle
        case inviteAcceptFromTitle
        case inviteAcceptDisclosureHeading
        case inviteAcceptDisclosureBody
        case inviteAcceptDisclosureGenericBody
        case inviteAcceptDisclosureReachNote
        case inviteAcceptConfirmAction
        case inviteAcceptAcceptingAction
        case inviteAcceptDeclineAction
        case inviteAcceptPostBanner
        case inviteAcceptPostBannerGeneric
        case inviteAcceptedByInviteeBanner
        case inviteAcceptPostOpenContactAction
        case inviteAcceptProvenanceBadge
        case inviteAcceptProvenanceHint
        case inviteAcceptAutoConnectSkippedNotice
        case inviteAcceptBookFullNotice
        case inviteAcceptErrorExpired
        case inviteAcceptErrorUnavailable
        // 2A. Invite-Origin Contacts ("From invitations"), Keep / Remove, & Suggestions (`D1`, `M1`)
        case fromInvitationsSectionTitle
        case fromInvitationsSectionSubtitle
        case fromInvitationsEmptyTitle
        case fromInvitationsEmptyBody
        case keepAction
        case keepingAction
        case keepConfirmTitle
        case keepConfirmBodyReachOff
        case keepConfirmBodyReachOn
        case keepSuccessToast
        case keepSuccessWithReachToast
        case keepConflictReloadNotice
        case keepAlreadyKeptNotice
        case keepErrorUnavailable
        case dismissInviteContactAction
        case dismissInviteContactConfirmTitle
        case dismissInviteContactConfirmBody
        case dismissInviteContactSuccessToast
        case suggestionsSectionTitle
        case suggestionsSectionSubtitle
        case suggestionsEmptyTitle
        case suggestionsEmptyBody
        case suggestionsLoading
        case suggestionsLoadError
        case suggestionsSaveOneAction
        case suggestionsSaveAllAction
        case suggestionsSaveAllProgress
        case suggestionsSaveAllDone
        case suggestionsSaveAllPartialRateLimit
        case suggestionsSaveAllPartialCapReached
        case suggestionsDismissAction
        case suggestionsSourceDirectChat
        case suggestionsSourceTeamSpace
        // 2B. Single-Contact Discovery Picker & Privacy-Safe Lookup (`M2`, `D1`)
        case pickerEntryAction
        case pickerDisclosureTitle
        case pickerDisclosureBody
        case pickerDisclosureContinueAction
        case pickerNoEmailNotice
        case pickerSearching
        case pickerHitTitle
        case pickerHitSaveAction
        case pickerHitMessageAction
        case pickerUnavailableFallback
        case lookupNeutralMissTitle
        case lookupNeutralMissBody
        case lookupInviteAction
        case lookupRateLimited
        case lookupRateLimitedWithWait
        case lookupServiceUnavailable
        // 3A. Assistant Reachability Settings, Onboarding Prompt, Ceilings & Billing Honesty
        case reachSectionTitle
        case reachToggleTitle
        case reachToggleSubtitleOff
        case reachToggleSubtitleOn
        case reachOnboardingTitle
        case reachOnboardingBody
        case reachOnboardingEnableAction
        case reachOnboardingNotNowAction
        case reachConfirmTitle
        case reachConfirmBudgetLine
        case reachConfirmBillingLine
        case reachConfirmFriendsLine
        case reachConfirmInviteKeepLine
        case reachConfirmVisibilityLine
        case reachConfirmAction
        case reachTurningOnAction
        case reachTurnOffConfirmTitle
        case reachTurnOffConfirmBody
        case reachTurnOffConfirmAction
        case reachDefaultsNote
        case reachBlocklistSummary
        case reachPerContactCapLabel
        case reachMonthlyBudgetLabel
        case reachMonthlyUsageSummary
        case reachMonthlySpendDetail
        case reachNonRecyclingNote
        case reachSaveChangesAction
        case reachSavingAction
        case reachErrorBudgetBelowAllocated
        case reachErrorCapAboveBudget
        case reachErrorFundingRequired
        case reachErrorPaymentSelectionRequired
        case reachErrorAssistantNotReady
        case reachErrorUnavailable
        case reachReadErrorBanner
        case saveScreenReachDisclosure
        // 3B. Per-Person Card Control, Block from Assistant, Block Contact & Unblock
        case personCardReachSectionTitle
        case personCardReachAllowedBadge
        case personCardReachNeedsKeepBadge
        case personCardReachDisabledBadge
        case personCardReachBlockedBadge
        case personCardReachToggleLabel
        case personCardReachCapDetail
        case personCardBlockAssistantAction
        case personCardBlockContactAction
        case personCardUnblockAction
        case blockAssistantConfirmTitle
        case blockAssistantConfirmBody
        case blockAllAssistantsOption
        case blockContactConfirmTitle
        case blockContactConfirmBody
        case blockConfirmAction
        case blockingAction
        case blockSuccessToast
        case blockAllSuccessToast
        case blockContactSuccessToast
        case unblockConfirmTitle
        case unblockConfirmBody
        case unblockContactConfirmBody
        case unblockConfirmAction
        case unblockSuccessToast
        case blockActionError
        // 3C. Visitor-Facing Action, Preparing State & Privacy-Preserving Refusals
        case visitorMessageAssistantAction
        case visitorStartingChat
        case visitorPreparingTitle
        case visitorPreparingBody
        case visitorRefusalUnavailable
        case visitorRefusalTryLater
        case visitorRateLimited
        // 4A. Access Policy Selector, Directory Listing & Outside-Visitor Limits
        case policySectionTitle
        case policySectionSubtitle
        case policyModeOnlyMeLabel
        case policyModeOnlyMeHelp
        case policyModeSavedContactsLabel
        case policyModeSavedContactsHelp
        case policyModeAnyoneRequestsLabel
        case policyModeAnyoneRequestsHelp
        case policyModeAnyoneOpenLabel
        case policyModeAnyoneOpenHelp
        case policyAnyoneDisclosure
        case policyDiscoverableToggleLabel
        case policyDiscoverableToggleHelp
        case policyDiscoverableUnavailableNote
        case policyStrangerPoolCapLabel
        case policyStrangerPoolCapHelp
        case policyStrangerMaxVisitorsLabel
        case policySaveAction
        case policySavedToast
        case policySaveError
        // 4B. Owner Outside-Visitor Queue (Approve, Promote to Friend, Pause, Block)
        case strangersSectionTitle
        case strangersPendingHeading
        case strangersActiveHeading
        case strangersBlockedHeading
        case strangersEmptyTitle
        case strangersEmptyBody
        case strangersApproveAction
        case strangersApproveHint
        case strangersPromoteAction
        case strangersPromoteConfirmTitle
        case strangersPromoteConfirmBody
        case strangersPromoteConfirmAction
        case strangersDeclineAction
        case strangersPauseAction
        case strangersResumeAction
        case strangersApprovedToast
        case strangersPromotedToast
        case strangersActionError
        // 4C. Stranger Chat Warning, Report, Block & Leave Sheet
        case strangerChatBanner
        case strangerPendingBanner
        case strangerSafetyMenuAction
        case strangerReportSheetTitle
        case strangerReportSheetSubtitle
        case strangerReportReasonSpam
        case strangerReportReasonHarassment
        case strangerReportReasonImpersonation
        case strangerReportReasonOther
        case strangerReportPrivacyNote
        case strangerReportSubmitAction
        case strangerReportAndLeaveAction
        case strangerReportAndBlockAction
        case strangerLeaveAction
        case strangerReportSuccessToast
        case strangerReportError
        // 4D. Emergency Stop & Paused Notices
        case ownerEmergencyStopBannerTitle
        case ownerEmergencyStopBannerBody
        case ownerPausedNoticeTitle
        case ownerPausedNoticeBody
        case visitorPausedNotice
        case visitorTemporarilyUnavailableNotice

        public static let namespace = "src.matrix.contacts-discovery-reach-copy.copies."
        public var exportKey: String { Self.namespace + rawValue }

        /// The positional arguments the key takes, in 1-based order.
        public var argumentKinds: [ArgumentKind] {
            switch self {
            case .inviteAcceptFromTitle: return [.text]
            case .inviteAcceptDisclosureBody: return [.text]
            case .inviteAcceptPostBanner: return [.text]
            case .inviteAcceptedByInviteeBanner: return [.text]
            case .inviteAcceptAutoConnectSkippedNotice: return [.text]
            case .keepConfirmTitle: return [.text]
            case .keepConfirmBodyReachOff: return [.text]
            case .keepConfirmBodyReachOn: return [.text]
            case .keepSuccessToast: return [.text]
            case .keepSuccessWithReachToast: return [.text]
            case .dismissInviteContactConfirmTitle: return [.text]
            case .dismissInviteContactSuccessToast: return [.text]
            case .suggestionsSaveAllProgress: return [.number, .number]
            case .suggestionsSaveAllDone: return [.number]
            case .suggestionsSaveAllPartialRateLimit: return [.number]
            case .suggestionsSaveAllPartialCapReached: return [.number]
            case .lookupRateLimitedWithWait: return [.text]
            case .reachToggleSubtitleOn: return [.text, .text]
            case .reachOnboardingBody: return [.text, .text]
            case .reachConfirmBudgetLine: return [.text, .text]
            case .reachMonthlyUsageSummary: return [.text, .text]
            case .reachMonthlySpendDetail: return [.text, .text]
            case .reachErrorBudgetBelowAllocated: return [.text]
            case .saveScreenReachDisclosure: return [.text]
            case .personCardReachCapDetail: return [.text]
            case .blockAssistantConfirmTitle: return [.text]
            case .blockAssistantConfirmBody: return [.text]
            case .blockContactConfirmTitle: return [.text]
            case .blockContactConfirmBody: return [.text]
            case .blockSuccessToast: return [.text]
            case .blockAllSuccessToast: return [.text]
            case .blockContactSuccessToast: return [.text]
            case .unblockConfirmTitle: return [.text]
            case .unblockConfirmBody: return [.text]
            case .unblockContactConfirmBody: return [.text]
            case .unblockSuccessToast: return [.text]
            case .strangersPromoteConfirmTitle: return [.text]
            case .strangersPromoteConfirmBody: return [.text]
            case .strangersApprovedToast: return [.text]
            case .strangersPromotedToast: return [.text]
            case .strangerChatBanner: return [.text]
            default: return []
            }
        }
    }

    /// `%N$@` takes text, `%N$lld` takes a 64-bit integer (`AtumCopy` parity).
    public enum ArgumentKind: Equatable, Hashable, Sendable {
        case text
        case number
    }

    public enum Argument: Equatable, Hashable, Sendable {
        case text(String)
        case number(Int64)
    }

    public static let locales = ["en", "vi", "ja", "zh", "zh-Hant"]

    static let tables: [String: [Key: String]] = AtumCopyTable.load(
        named: "ContactsDiscoveryReachPendingCopy", bundle: AtumCopyTable.resourceBundle
    ).byLocale(including: [
        .reachErrorFundingRequired: [
            "en": "Add prepaid Protons to your wallet before letting saved contacts message your assistant.",
            "vi": "Thêm Proton trả trước vào ví trước khi cho phép liên hệ đã lưu nhắn tin cho trợ lý.",
            "ja": "保存済みの連絡先からのメッセージを許可する前に、ウォレットへプリペイドの Proton を追加してください。",
            "zh": "允许已保存的联系人给助手发消息前，请先向钱包充值预付 Proton。",
            "zh-Hant": "允許已儲存的聯絡人傳訊息給助理前，請先為錢包加值預付 Proton。",
        ],
    ])

    /// The pending template in `locale` (any spelling; English for an unsupported locale).
    /// Positional tokens remain intact; see `format(_:arguments:)`.
    public static func template(_ key: Key, locale: String) -> String {
        tables[normalized(locale)]?[key] ?? tables["en"]?[key] ?? key.rawValue
    }

    /// The pending value in `locale` with positional arguments filled in one pass.
    public static func text(_ key: Key, locale: String, arguments: [Argument] = []) -> String {
        format(template(key, locale: locale), arguments: arguments)
    }

    /// Pinned-export-wins lookup: when `exported` carries a non-empty value for
    /// `key.exportKey`, it is returned; otherwise the locked pending table is used.
    public static func text(_ key: Key, locale: String, arguments: [Argument] = [],
                            exported: (_ exportKey: String, _ arguments: [Argument]) -> String?) -> String {
        if let value = exported(key.exportKey, arguments), !value.isEmpty { return value }
        return text(key, locale: locale, arguments: arguments)
    }

    /// Maps locale spellings onto the five tables (`zh_TW`, `zh-Hant-HK` → `zh-Hant`;
    /// `zh-Hans`, `zh-CN` → `zh`; `vi-VN` → `vi`).
    public static func normalized(_ locale: String) -> String {
        let code = locale.lowercased().replacingOccurrences(of: "_", with: "-")
        if code.hasPrefix("zh-hant") || code.hasPrefix("zh-tw") || code.hasPrefix("zh-hk") || code.hasPrefix("zh-mo") {
            return "zh-Hant"
        }
        return String(code.prefix(2))
    }

    /// Single-pass positional formatter: `%N$@` fills text, `%N$lld` fills an
    /// integer, `%%` emits a literal `%`. Missing or wrong-kind arguments keep
    /// their token intact rather than silently disappearing. Filled values are
    /// never re-scanned.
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
}
