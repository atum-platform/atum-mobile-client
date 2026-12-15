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

    static let tables: [String: [Key: String]] = [
        "en": [
            .inviteAcceptTitle: "Accept invitation",
            .inviteAcceptFromTitle: "Join %1$@ on Atum",
            .inviteAcceptDisclosureHeading: "What happens when you accept",
            .inviteAcceptDisclosureBody: "Accepting adds you and %1$@ to each other’s Personal Contacts—never to a company or Team Space. Either of you can remove or block the other anytime.",
            .inviteAcceptDisclosureGenericBody: "Accepting connects you and adds each of you to the other’s Personal Contacts—never to a company or Team Space. Either of you can remove or block the other anytime.",
            .inviteAcceptDisclosureReachNote: "Contacts added from invitations can’t message your assistant unless you choose Keep.",
            .inviteAcceptConfirmAction: "Accept invitation",
            .inviteAcceptAcceptingAction: "Accepting…",
            .inviteAcceptDeclineAction: "Decline",
            .inviteAcceptPostBanner: "%1$@ was added to your Personal Contacts from this invitation. You can keep, edit, or remove them anytime.",
            .inviteAcceptPostBannerGeneric: "Added to your Personal Contacts from this invitation. You can keep, edit, or remove this contact anytime.",
            .inviteAcceptedByInviteeBanner: "%1$@ accepted your invitation and was added to your Personal Contacts. Choose Keep to save them.",
            .inviteAcceptPostOpenContactAction: "View contact",
            .inviteAcceptProvenanceBadge: "Added via invitation",
            .inviteAcceptProvenanceHint: "Added when an invitation was accepted. Choose Keep to save them as a personal contact.",
            .inviteAcceptAutoConnectSkippedNotice: "Invitation accepted. You can still save %1$@ to your Personal Contacts anytime.",
            .inviteAcceptBookFullNotice: "Invitation accepted. Your Personal Contacts list is full (500 contacts), so this person wasn’t added automatically.",
            .inviteAcceptErrorExpired: "This invitation link is no longer valid or has already been used.",
            .inviteAcceptErrorUnavailable: "Couldn’t finish accepting this invitation right now. Check your connection and try again.",
            .fromInvitationsSectionTitle: "From invitations",
            .fromInvitationsSectionSubtitle: "People added when an invitation was accepted. Choose Keep to save them to your contacts.",
            .fromInvitationsEmptyTitle: "No contacts from invitations",
            .fromInvitationsEmptyBody: "People added through accepted invitations appear here until you keep or remove them.",
            .keepAction: "Keep",
            .keepingAction: "Keeping…",
            .keepConfirmTitle: "Keep %1$@ in your contacts?",
            .keepConfirmBodyReachOff: "This saves %1$@ as a personal contact. Only you can see your saved contacts.",
            .keepConfirmBodyReachOn: "This saves %1$@ as a personal contact. Because your assistant accepts messages from saved contacts, they’ll be able to message your assistant.",
            .keepSuccessToast: "Kept %1$@ in your Personal Contacts.",
            .keepSuccessWithReachToast: "Kept %1$@ in your Personal Contacts. They can now message your assistant under your access settings.",
            .keepConflictReloadNotice: "This contact changed on another device. Loaded the latest version.",
            .keepAlreadyKeptNotice: "Already saved in your Personal Contacts.",
            .keepErrorUnavailable: "Couldn’t keep this contact right now. Try again.",
            .dismissInviteContactAction: "Remove",
            .dismissInviteContactConfirmTitle: "Remove %1$@?",
            .dismissInviteContactConfirmBody: "They’ll be removed from your Personal Contacts and won’t be added back automatically from invitations. Your chats won’t be affected.",
            .dismissInviteContactSuccessToast: "Removed %1$@ from your Personal Contacts.",
            .suggestionsSectionTitle: "Suggested",
            .suggestionsSectionSubtitle: "People you chat with or work alongside. Saving is private to you.",
            .suggestionsEmptyTitle: "No suggestions right now",
            .suggestionsEmptyBody: "People from your direct chats and Team Space who aren’t saved yet will appear here.",
            .suggestionsLoading: "Loading suggestions…",
            .suggestionsLoadError: "Couldn’t load suggestions right now. Try again.",
            .suggestionsSaveOneAction: "Save",
            .suggestionsSaveAllAction: "Save all",
            .suggestionsSaveAllProgress: "Saving %1$lld of %2$lld…",
            .suggestionsSaveAllDone: "Saved %1$lld contacts to your Personal Contacts.",
            .suggestionsSaveAllPartialRateLimit: "Saved %1$lld contacts. Reached the hourly save limit—try saving the rest later.",
            .suggestionsSaveAllPartialCapReached: "Saved %1$lld contacts. Your Personal Contacts list reached its 500-contact limit.",
            .suggestionsDismissAction: "Dismiss",
            .suggestionsSourceDirectChat: "From your chats",
            .suggestionsSourceTeamSpace: "From Team Space",
            .pickerEntryAction: "Pick from device contacts",
            .pickerDisclosureTitle: "Pick one contact at a time",
            .pickerDisclosureBody: "Choose a single person from your device contacts to look up their email on Atum. Atum never reads or uploads your address book.",
            .pickerDisclosureContinueAction: "Choose a contact",
            .pickerNoEmailNotice: "This contact doesn’t have an email address. Enter an email address to search or invite them.",
            .pickerSearching: "Looking up email…",
            .pickerHitTitle: "Found on Atum",
            .pickerHitSaveAction: "Save contact",
            .pickerHitMessageAction: "Message",
            .pickerUnavailableFallback: "Contact picker isn’t available on this device. You can still search by email or @name.",
            .lookupNeutralMissTitle: "Couldn’t show a match",
            .lookupNeutralMissBody: "No matching Atum account is available to show for this email. You can send an invitation link instead.",
            .lookupInviteAction: "Send invitation",
            .lookupRateLimited: "You’ve reached the search limit of 20 lookups per hour. Wait a while before trying again.",
            .lookupRateLimitedWithWait: "You’ve reached the search limit. Try again in %1$@.",
            .lookupServiceUnavailable: "Search is temporarily unavailable. Check your connection and try again.",
            .reachSectionTitle: "Contacts reachability",
            .reachToggleTitle: "Let saved contacts message my assistant",
            .reachToggleSubtitleOff: "Off — only you can message your assistant.",
            .reachToggleSubtitleOn: "Saved contacts can message your assistant by default, capped at %1$@ per contact and %2$@ total per month.",
            .reachOnboardingTitle: "Saved contacts can message your assistant",
            .reachOnboardingBody: "People you save in Personal Contacts can chat with your assistant by default, capped at %1$@ per contact and %2$@ total per month from your prepaid Protons. Turn it off or block anyone anytime.",
            .reachOnboardingEnableAction: "Turn on",
            .reachOnboardingNotNowAction: "Not now",
            .reachConfirmTitle: "Allow saved contacts to message your assistant?",
            .reachConfirmBudgetLine: "Up to %1$@ per contact and at most %2$@ a month in total, from your prepaid Protons.",
            .reachConfirmBillingLine: "Replies are paid only from your prepaid Protons balance—never from a payment card or your personal plan.",
            .reachConfirmFriendsLine: "Your assistant answers saved contacts the same way it answers your friends.",
            .reachConfirmInviteKeepLine: "Contacts added from invitations can’t message your assistant until you choose Keep.",
            .reachConfirmVisibilityLine: "Saved contacts will be able to tell you’ve saved them when they reach your assistant.",
            .reachConfirmAction: "Turn on",
            .reachTurningOnAction: "Turning on…",
            .reachTurnOffConfirmTitle: "Turn off assistant access for saved contacts?",
            .reachTurnOffConfirmBody: "Saved contacts won’t be able to message your assistant anymore. Friends you added individually aren’t affected.",
            .reachTurnOffConfirmAction: "Turn off",
            .reachDefaultsNote: "On for saved contacts by default — capped at US$0.50 per contact and US$10 total per month.",
            .reachBlocklistSummary: "Block any contact anytime from their profile, or turn this off with one tap.",
            .reachPerContactCapLabel: "Monthly limit per contact",
            .reachMonthlyBudgetLabel: "Monthly total limit",
            .reachMonthlyUsageSummary: "%1$@ of %2$@ monthly limit reserved this month",
            .reachMonthlySpendDetail: "%1$@ spent so far this month out of your %2$@ limit.",
            .reachNonRecyclingNote: "Monthly limits reset on the 1st of each month (UTC). Removing a contact or lowering a limit doesn’t free up allowance already used this month.",
            .reachSaveChangesAction: "Save limits",
            .reachSavingAction: "Saving…",
            .reachErrorBudgetBelowAllocated: "Monthly total can’t be lower than the %1$@ already reserved this month. Turn off contact reachability anytime to stop new messages.",
            .reachErrorCapAboveBudget: "The per-contact limit can’t be higher than your monthly total limit.",
            .reachErrorFundingRequired: "Add prepaid Protons to your wallet before letting saved contacts message your assistant.",
            .reachErrorPaymentSelectionRequired: "Switch this assistant to prepaid Protons before turning on contact reachability.",
            .reachErrorAssistantNotReady: "Your assistant needs to be active and running before saved contacts can message it.",
            .reachErrorUnavailable: "Couldn’t update contact reachability right now. Try again in a moment.",
            .reachReadErrorBanner: "Couldn’t load assistant reachability settings. Check your connection and refresh.",
            .saveScreenReachDisclosure: "%1$@ will be able to message your assistant.",
            .personCardReachSectionTitle: "Assistant access",
            .personCardReachAllowedBadge: "Can message your assistant",
            .personCardReachNeedsKeepBadge: "Keep contact to allow assistant access",
            .personCardReachDisabledBadge: "Assistant access off",
            .personCardReachBlockedBadge: "Blocked from your assistant",
            .personCardReachToggleLabel: "Allow messaging my assistant",
            .personCardReachCapDetail: "Up to %1$@ this month",
            .personCardBlockAssistantAction: "Block from assistant",
            .personCardBlockContactAction: "Block contact",
            .personCardUnblockAction: "Unblock",
            .blockAssistantConfirmTitle: "Block %1$@ from your assistant?",
            .blockAssistantConfirmBody: "%1$@ won’t be able to message this assistant anymore, and any active assistant chat with them will close. They won’t be told they were blocked.",
            .blockAllAssistantsOption: "Also block from all of my assistants",
            .blockContactConfirmTitle: "Block %1$@?",
            .blockContactConfirmBody: "%1$@ won’t be able to message you or your assistants, and won’t be told they were blocked.",
            .blockConfirmAction: "Block",
            .blockingAction: "Blocking…",
            .blockSuccessToast: "Blocked %1$@ from your assistant.",
            .blockAllSuccessToast: "Blocked %1$@ from all of your assistants.",
            .blockContactSuccessToast: "Blocked %1$@.",
            .unblockConfirmTitle: "Unblock %1$@?",
            .unblockConfirmBody: "%1$@ will no longer be blocked from reaching your assistant under your current access settings.",
            .unblockContactConfirmBody: "%1$@ will be able to message you again and reach your assistant if your access settings allow it.",
            .unblockConfirmAction: "Unblock",
            .unblockSuccessToast: "Unblocked %1$@.",
            .blockActionError: "Couldn’t update block status right now. Try again.",
            .visitorMessageAssistantAction: "Message their assistant",
            .visitorStartingChat: "Starting chat…",
            .visitorPreparingTitle: "Getting the chat ready…",
            .visitorPreparingBody: "Setting up this assistant conversation. Your first message will go through shortly.",
            .visitorRefusalUnavailable: "This assistant isn’t accepting messages right now.",
            .visitorRefusalTryLater: "This assistant can’t take new messages right now. Try again later.",
            .visitorRateLimited: "You’ve started several assistant chats recently. Wait a while and try again.",
            .policySectionTitle: "Who can message this assistant",
            .policySectionSubtitle: "Choose who can start a chat with your assistant. You can change this anytime.",
            .policyModeOnlyMeLabel: "Only me",
            .policyModeOnlyMeHelp: "Off — only you can message this assistant.",
            .policyModeSavedContactsLabel: "Saved contacts (Default)",
            .policyModeSavedContactsHelp: "Saved contacts and friends you’ve allowed can message this assistant within your monthly limits.",
            .policyModeAnyoneRequestsLabel: "People with a link (with my approval)",
            .policyModeAnyoneRequestsHelp: "Anyone with a link can request a chat. Your assistant replies only after you approve them, using your public bio.",
            .policyModeAnyoneOpenLabel: "Anyone with a link",
            .policyModeAnyoneOpenHelp: "Anyone with a link can message your assistant right away using your public bio, within your monthly limit.",
            .policyAnyoneDisclosure: "Outside visitors see only your public bio. Replies are paid from your prepaid Protons within your monthly visitor limit.",
            .policyDiscoverableToggleLabel: "Show in Atum directory",
            .policyDiscoverableToggleHelp: "Let people find this assistant when searching Atum.",
            .policyDiscoverableUnavailableNote: "Directory listing isn’t available right now.",
            .policyStrangerPoolCapLabel: "Monthly limit for outside visitors",
            .policyStrangerPoolCapHelp: "Covers all replies to visitors outside your contacts each month, from your prepaid Protons.",
            .policyStrangerMaxVisitorsLabel: "Maximum new visitors per month",
            .policySaveAction: "Save access settings",
            .policySavedToast: "Assistant access settings updated.",
            .policySaveError: "Couldn’t update access settings right now. Try again.",
            .strangersSectionTitle: "Outside visitors",
            .strangersPendingHeading: "Waiting for approval",
            .strangersActiveHeading: "Active visitors",
            .strangersBlockedHeading: "Blocked visitors",
            .strangersEmptyTitle: "No outside visitors yet",
            .strangersEmptyBody: "People outside your contacts who message your assistant will appear here.",
            .strangersApproveAction: "Approve",
            .strangersApproveHint: "Lets them chat with your assistant using only your public bio.",
            .strangersPromoteAction: "Add as friend",
            .strangersPromoteConfirmTitle: "Add %1$@ as a friend?",
            .strangersPromoteConfirmBody: "%1$@ will move from public-bio visitor access to your friends access with their own monthly limit.",
            .strangersPromoteConfirmAction: "Add as friend",
            .strangersDeclineAction: "Decline",
            .strangersPauseAction: "Pause",
            .strangersResumeAction: "Resume",
            .strangersApprovedToast: "Approved %1$@ to chat with your assistant.",
            .strangersPromotedToast: "Added %1$@ as a friend.",
            .strangersActionError: "Couldn’t update this visitor right now. Try again.",
            .strangerChatBanner: "You’re chatting with %1$@’s assistant. Replies use only their public bio.",
            .strangerPendingBanner: "Waiting for the owner to approve your chat request. Replies will appear once approved.",
            .strangerSafetyMenuAction: "Report or block",
            .strangerReportSheetTitle: "Report, block, or leave",
            .strangerReportSheetSubtitle: "Tell us if this chat feels abusive, spammy, or unsafe. You can also block or leave anytime.",
            .strangerReportReasonSpam: "Spam or unwanted messages",
            .strangerReportReasonHarassment: "Harassment or abuse",
            .strangerReportReasonImpersonation: "Impersonation or misleading identity",
            .strangerReportReasonOther: "Something else",
            .strangerReportPrivacyNote: "Atum doesn’t tell the other person when you report or block them.",
            .strangerReportSubmitAction: "Send report",
            .strangerReportAndLeaveAction: "Report and leave chat",
            .strangerReportAndBlockAction: "Report, block, and leave",
            .strangerLeaveAction: "Leave chat",
            .strangerReportSuccessToast: "Report sent. Thank you for helping keep Atum safe.",
            .strangerReportError: "Couldn’t send your report right now. Try again.",
            .ownerEmergencyStopBannerTitle: "Assistant messaging temporarily paused",
            .ownerEmergencyStopBannerBody: "New replies to contacts or outside visitors are paused right now for account or service protection. Your settings are saved, and you can still manage or block people anytime.",
            .ownerPausedNoticeTitle: "Assistant access is paused",
            .ownerPausedNoticeBody: "Your assistant isn’t accepting new messages from contacts or outside visitors right now. Turn access back on whenever you’re ready.",
            .visitorPausedNotice: "This conversation is paused and isn’t accepting new messages right now.",
            .visitorTemporarilyUnavailableNotice: "This assistant is temporarily unable to reply. Try again later.",
        ],
        "vi": [
            .inviteAcceptTitle: "Chấp nhận lời mời",
            .inviteAcceptFromTitle: "Kết nối với %1$@ trên Atum",
            .inviteAcceptDisclosureHeading: "Điều gì xảy ra khi bạn chấp nhận",
            .inviteAcceptDisclosureBody: "Khi chấp nhận, bạn và %1$@ sẽ được thêm vào Danh bạ cá nhân của nhau, không bao giờ vào công ty hay Không gian nhóm. Mỗi người đều có thể xóa hoặc chặn bất cứ lúc nào.",
            .inviteAcceptDisclosureGenericBody: "Khi chấp nhận, hai bạn sẽ kết nối và được thêm vào Danh bạ cá nhân của nhau, không bao giờ vào công ty hay Không gian nhóm. Mỗi người đều có thể xóa hoặc chặn bất cứ lúc nào.",
            .inviteAcceptDisclosureReachNote: "Liên hệ được thêm từ lời mời sẽ không thể nhắn tin cho trợ lý của bạn trừ khi bạn chọn Giữ lại.",
            .inviteAcceptConfirmAction: "Chấp nhận lời mời",
            .inviteAcceptAcceptingAction: "Đang chấp nhận…",
            .inviteAcceptDeclineAction: "Từ chối",
            .inviteAcceptPostBanner: "%1$@ đã được thêm vào Danh bạ cá nhân của bạn từ lời mời này. Bạn có thể giữ lại, chỉnh sửa hoặc xóa bất cứ lúc nào.",
            .inviteAcceptPostBannerGeneric: "Đã thêm vào Danh bạ cá nhân của bạn từ lời mời này. Bạn có thể giữ lại, chỉnh sửa hoặc xóa liên hệ này bất cứ lúc nào.",
            .inviteAcceptedByInviteeBanner: "%1$@ đã chấp nhận lời mời của bạn và được thêm vào Danh bạ cá nhân. Chọn Giữ lại để lưu liên hệ này.",
            .inviteAcceptPostOpenContactAction: "Xem liên hệ",
            .inviteAcceptProvenanceBadge: "Thêm qua lời mời",
            .inviteAcceptProvenanceHint: "Được thêm khi một lời mời được chấp nhận. Chọn Giữ lại để lưu làm liên hệ cá nhân.",
            .inviteAcceptAutoConnectSkippedNotice: "Đã chấp nhận lời mời. Bạn vẫn có thể lưu %1$@ vào Danh bạ cá nhân bất cứ lúc nào.",
            .inviteAcceptBookFullNotice: "Đã chấp nhận lời mời. Danh bạ cá nhân của bạn đã đầy (500 liên hệ) nên người này chưa được tự động thêm.",
            .inviteAcceptErrorExpired: "Liên kết lời mời này không còn hiệu lực hoặc đã được sử dụng.",
            .inviteAcceptErrorUnavailable: "Chưa thể hoàn tất việc chấp nhận lời mời lúc này. Kiểm tra kết nối rồi thử lại.",
            .fromInvitationsSectionTitle: "Từ lời mời",
            .fromInvitationsSectionSubtitle: "Những người được thêm khi lời mời được chấp nhận. Chọn Giữ lại để lưu họ vào danh bạ của bạn.",
            .fromInvitationsEmptyTitle: "Chưa có liên hệ nào từ lời mời",
            .fromInvitationsEmptyBody: "Những người được thêm qua lời mời đã chấp nhận sẽ xuất hiện ở đây cho đến khi bạn giữ lại hoặc xóa.",
            .keepAction: "Giữ lại",
            .keepingAction: "Đang giữ lại…",
            .keepConfirmTitle: "Giữ %1$@ trong danh bạ của bạn?",
            .keepConfirmBodyReachOff: "Thao tác này lưu %1$@ làm liên hệ cá nhân. Chỉ mình bạn thấy danh bạ đã lưu của mình.",
            .keepConfirmBodyReachOn: "Thao tác này lưu %1$@ làm liên hệ cá nhân. Vì trợ lý của bạn đang cho phép liên hệ đã lưu nhắn tin, họ sẽ có thể nhắn tin cho trợ lý của bạn.",
            .keepSuccessToast: "Đã giữ %1$@ trong Danh bạ cá nhân của bạn.",
            .keepSuccessWithReachToast: "Đã giữ %1$@ trong Danh bạ cá nhân. Giờ họ có thể nhắn tin cho trợ lý theo cài đặt quyền truy cập của bạn.",
            .keepConflictReloadNotice: "Liên hệ này đã thay đổi trên thiết bị khác. Đã tải phiên bản mới nhất.",
            .keepAlreadyKeptNotice: "Đã được lưu trong Danh bạ cá nhân của bạn.",
            .keepErrorUnavailable: "Chưa thể giữ lại liên hệ này lúc này. Hãy thử lại.",
            .dismissInviteContactAction: "Xóa",
            .dismissInviteContactConfirmTitle: "Xóa %1$@?",
            .dismissInviteContactConfirmBody: "Họ sẽ bị xóa khỏi Danh bạ cá nhân và sẽ không bị tự động thêm lại từ lời mời. Các cuộc trò chuyện của bạn không bị ảnh hưởng.",
            .dismissInviteContactSuccessToast: "Đã xóa %1$@ khỏi Danh bạ cá nhân của bạn.",
            .suggestionsSectionTitle: "Gợi ý",
            .suggestionsSectionSubtitle: "Những người bạn trò chuyện hoặc làm việc cùng. Việc lưu chỉ hiển thị riêng cho bạn.",
            .suggestionsEmptyTitle: "Hiện chưa có gợi ý nào",
            .suggestionsEmptyBody: "Những người từ cuộc trò chuyện trực tiếp và Không gian nhóm chưa được lưu sẽ xuất hiện ở đây.",
            .suggestionsLoading: "Đang tải gợi ý…",
            .suggestionsLoadError: "Chưa thể tải gợi ý lúc này. Hãy thử lại.",
            .suggestionsSaveOneAction: "Lưu",
            .suggestionsSaveAllAction: "Lưu tất cả",
            .suggestionsSaveAllProgress: "Đang lưu %1$lld trên %2$lld…",
            .suggestionsSaveAllDone: "Đã lưu %1$lld liên hệ vào Danh bạ cá nhân của bạn.",
            .suggestionsSaveAllPartialRateLimit: "Đã lưu %1$lld liên hệ. Đã chạm giới hạn lưu mỗi giờ—hãy thử lưu phần còn lại sau.",
            .suggestionsSaveAllPartialCapReached: "Đã lưu %1$lld liên hệ. Danh bạ cá nhân của bạn đã đạt giới hạn 500 liên hệ.",
            .suggestionsDismissAction: "Bỏ qua",
            .suggestionsSourceDirectChat: "Từ cuộc trò chuyện của bạn",
            .suggestionsSourceTeamSpace: "Từ Không gian nhóm",
            .pickerEntryAction: "Chọn từ danh bạ thiết bị",
            .pickerDisclosureTitle: "Chọn từng liên hệ một",
            .pickerDisclosureBody: "Chọn một người từ danh bạ trên thiết bị để tìm email của họ trên Atum. Atum không bao giờ đọc hay tải lên toàn bộ danh bạ của bạn.",
            .pickerDisclosureContinueAction: "Chọn liên hệ",
            .pickerNoEmailNotice: "Liên hệ này không có địa chỉ email. Nhập địa chỉ email để tìm hoặc gửi lời mời.",
            .pickerSearching: "Đang tìm email…",
            .pickerHitTitle: "Tìm thấy trên Atum",
            .pickerHitSaveAction: "Lưu liên hệ",
            .pickerHitMessageAction: "Nhắn tin",
            .pickerUnavailableFallback: "Trình chọn danh bạ không khả dụng trên thiết bị này. Bạn vẫn có thể tìm bằng email hoặc @tên.",
            .lookupNeutralMissTitle: "Không hiển thị được kết quả khớp",
            .lookupNeutralMissBody: "Hiện không có tài khoản Atum phù hợp để hiển thị cho email này. Bạn vẫn có thể gửi liên kết lời mời.",
            .lookupInviteAction: "Gửi lời mời",
            .lookupRateLimited: "Bạn đã chạm giới hạn tìm kiếm 20 lần mỗi giờ. Hãy đợi một lúc trước khi thử lại.",
            .lookupRateLimitedWithWait: "Bạn đã chạm giới hạn tìm kiếm. Hãy thử lại sau %1$@.",
            .lookupServiceUnavailable: "Tính năng tìm kiếm tạm thời không khả dụng. Kiểm tra kết nối rồi thử lại.",
            .reachSectionTitle: "Quyền liên hệ với trợ lý",
            .reachToggleTitle: "Cho phép liên hệ đã lưu nhắn tin cho trợ lý",
            .reachToggleSubtitleOff: "Đang tắt — chỉ mình bạn có thể nhắn tin cho trợ lý.",
            .reachToggleSubtitleOn: "Liên hệ đã lưu có thể nhắn tin cho trợ lý theo mặc định, giới hạn %1$@ mỗi liên hệ và tổng %2$@ mỗi tháng.",
            .reachOnboardingTitle: "Liên hệ đã lưu có thể nhắn tin cho trợ lý",
            .reachOnboardingBody: "Những người bạn lưu trong Danh bạ cá nhân có thể trò chuyện với trợ lý theo mặc định, giới hạn %1$@ mỗi liên hệ và tổng %2$@ mỗi tháng từ Proton trả trước của bạn. Bạn có thể tắt hoặc chặn bất cứ lúc nào.",
            .reachOnboardingEnableAction: "Bật",
            .reachOnboardingNotNowAction: "Để sau",
            .reachConfirmTitle: "Cho phép liên hệ đã lưu nhắn tin cho trợ lý của bạn?",
            .reachConfirmBudgetLine: "Tối đa %1$@ mỗi liên hệ và tổng không quá %2$@ mỗi tháng, từ Proton trả trước của bạn.",
            .reachConfirmBillingLine: "Câu trả lời chỉ trừ từ số dư Proton trả trước của bạn—không bao giờ trừ từ thẻ thanh toán hay gói cá nhân.",
            .reachConfirmFriendsLine: "Trợ lý trả lời liên hệ đã lưu theo cùng cách trả lời bạn bè của bạn.",
            .reachConfirmInviteKeepLine: "Liên hệ được thêm từ lời mời chỉ có thể nhắn tin cho trợ lý sau khi bạn chọn Giữ lại.",
            .reachConfirmVisibilityLine: "Liên hệ đã lưu sẽ biết rằng bạn đã lưu họ khi họ nhắn tin cho trợ lý của bạn.",
            .reachConfirmAction: "Bật",
            .reachTurningOnAction: "Đang bật…",
            .reachTurnOffConfirmTitle: "Tắt quyền nhắn tin cho trợ lý của liên hệ đã lưu?",
            .reachTurnOffConfirmBody: "Liên hệ đã lưu sẽ không thể nhắn tin cho trợ lý nữa. Bạn bè bạn thêm riêng lẻ không bị ảnh hưởng.",
            .reachTurnOffConfirmAction: "Tắt",
            .reachDefaultsNote: "Bật mặc định cho liên hệ đã lưu — giới hạn US$0.50 mỗi liên hệ và tổng US$10 mỗi tháng.",
            .reachBlocklistSummary: "Chặn bất kỳ liên hệ nào từ trang cá nhân của họ, hoặc tắt ngay chỉ với một chạm.",
            .reachPerContactCapLabel: "Hạn mức hằng tháng mỗi liên hệ",
            .reachMonthlyBudgetLabel: "Tổng hạn mức hằng tháng",
            .reachMonthlyUsageSummary: "Đã phân bổ %1$@ trên tổng hạn mức %2$@ tháng này",
            .reachMonthlySpendDetail: "Đã chi %1$@ trong tháng này trên tổng hạn mức %2$@.",
            .reachNonRecyclingNote: "Hạn mức đặt lại vào ngày mùng 1 hằng tháng (UTC). Xóa liên hệ hoặc giảm hạn mức không hoàn lại phần hạn mức đã dùng trong tháng này.",
            .reachSaveChangesAction: "Lưu hạn mức",
            .reachSavingAction: "Đang lưu…",
            .reachErrorBudgetBelowAllocated: "Tổng hạn mức tháng không thể thấp hơn %1$@ đã dành cho tháng này. Bạn có thể tắt quyền liên hệ bất cứ lúc nào để dừng tin nhắn mới.",
            .reachErrorCapAboveBudget: "Hạn mức mỗi liên hệ không thể cao hơn tổng hạn mức hằng tháng.",
            .reachErrorFundingRequired: "Thêm Proton trả trước vào ví trước khi cho phép liên hệ đã lưu nhắn tin cho trợ lý.",
            .reachErrorPaymentSelectionRequired: "Chuyển trợ lý này sang dùng Proton trả trước trước khi bật quyền liên hệ với trợ lý.",
            .reachErrorAssistantNotReady: "Trợ lý của bạn cần đang hoạt động trước khi liên hệ đã lưu có thể nhắn tin.",
            .reachErrorUnavailable: "Hiện chưa cập nhật được quyền liên hệ với trợ lý. Hãy thử lại sau giây lát.",
            .reachReadErrorBanner: "Không tải được cài đặt quyền liên hệ với trợ lý. Kiểm tra kết nối rồi làm mới.",
            .saveScreenReachDisclosure: "%1$@ sẽ có thể nhắn tin cho trợ lý của bạn.",
            .personCardReachSectionTitle: "Quyền truy cập trợ lý",
            .personCardReachAllowedBadge: "Có thể nhắn tin cho trợ lý",
            .personCardReachNeedsKeepBadge: "Giữ lại liên hệ để cấp quyền nhắn cho trợ lý",
            .personCardReachDisabledBadge: "Đã tắt quyền truy cập trợ lý",
            .personCardReachBlockedBadge: "Đã chặn khỏi trợ lý",
            .personCardReachToggleLabel: "Cho phép nhắn tin cho trợ lý",
            .personCardReachCapDetail: "Tối đa %1$@ tháng này",
            .personCardBlockAssistantAction: "Chặn khỏi trợ lý",
            .personCardBlockContactAction: "Chặn liên hệ",
            .personCardUnblockAction: "Bỏ chặn",
            .blockAssistantConfirmTitle: "Chặn %1$@ khỏi trợ lý của bạn?",
            .blockAssistantConfirmBody: "%1$@ sẽ không thể nhắn tin cho trợ lý này nữa và mọi cuộc trò chuyện đang mở với trợ lý sẽ đóng lại. Họ sẽ không được thông báo rằng mình bị chặn.",
            .blockAllAssistantsOption: "Chặn khỏi tất cả trợ lý của tôi",
            .blockContactConfirmTitle: "Chặn %1$@?",
            .blockContactConfirmBody: "%1$@ sẽ không thể nhắn tin cho bạn hoặc trợ lý của bạn, và sẽ không được thông báo rằng mình bị chặn.",
            .blockConfirmAction: "Chặn",
            .blockingAction: "Đang chặn…",
            .blockSuccessToast: "Đã chặn %1$@ khỏi trợ lý của bạn.",
            .blockAllSuccessToast: "Đã chặn %1$@ khỏi tất cả trợ lý của bạn.",
            .blockContactSuccessToast: "Đã chặn %1$@.",
            .unblockConfirmTitle: "Bỏ chặn %1$@?",
            .unblockConfirmBody: "%1$@ sẽ không còn bị chặn tiếp cận trợ lý theo cài đặt quyền truy cập hiện tại của bạn.",
            .unblockContactConfirmBody: "%1$@ sẽ có thể nhắn tin lại cho bạn và tiếp cận trợ lý nếu cài đặt quyền truy cập của bạn cho phép.",
            .unblockConfirmAction: "Bỏ chặn",
            .unblockSuccessToast: "Đã bỏ chặn %1$@.",
            .blockActionError: "Hiện chưa cập nhật được trạng thái chặn. Hãy thử lại.",
            .visitorMessageAssistantAction: "Nhắn tin cho trợ lý của họ",
            .visitorStartingChat: "Đang bắt đầu trò chuyện…",
            .visitorPreparingTitle: "Đang chuẩn bị cuộc trò chuyện…",
            .visitorPreparingBody: "Đang thiết lập cuộc trò chuyện với trợ lý này. Tin nhắn đầu tiên của bạn sẽ được gửi ngay sau đây.",
            .visitorRefusalUnavailable: "Trợ lý này hiện không nhận tin nhắn.",
            .visitorRefusalTryLater: "Trợ lý này hiện chưa thể nhận tin nhắn mới. Hãy thử lại sau.",
            .visitorRateLimited: "Bạn vừa bắt đầu nhiều cuộc trò chuyện với trợ lý gần đây. Hãy đợi một lúc rồi thử lại.",
            .policySectionTitle: "Ai có thể nhắn tin cho trợ lý này",
            .policySectionSubtitle: "Chọn ai có thể bắt đầu trò chuyện với trợ lý của bạn. Bạn có thể thay đổi bất cứ lúc nào.",
            .policyModeOnlyMeLabel: "Chỉ mình tôi",
            .policyModeOnlyMeHelp: "Đang tắt — chỉ mình bạn có thể nhắn tin cho trợ lý này.",
            .policyModeSavedContactsLabel: "Liên hệ đã lưu (Mặc định)",
            .policyModeSavedContactsHelp: "Liên hệ đã lưu và bạn bè bạn cho phép có thể nhắn tin cho trợ lý này trong hạn mức hằng tháng của bạn.",
            .policyModeAnyoneRequestsLabel: "Người có liên kết (cần tôi duyệt)",
            .policyModeAnyoneRequestsHelp: "Bất kỳ ai có liên kết đều có thể gửi yêu cầu trò chuyện. Trợ lý chỉ trả lời sau khi bạn duyệt, dựa trên phần giới thiệu công khai của bạn.",
            .policyModeAnyoneOpenLabel: "Bất kỳ ai có liên kết",
            .policyModeAnyoneOpenHelp: "Bất kỳ ai có liên kết đều có thể nhắn tin ngay cho trợ lý dựa trên phần giới thiệu công khai, trong hạn mức hằng tháng của bạn.",
            .policyAnyoneDisclosure: "Khách bên ngoài chỉ thấy phần giới thiệu công khai của bạn. Câu trả lời trừ từ Proton trả trước trong hạn mức khách hằng tháng của bạn.",
            .policyDiscoverableToggleLabel: "Hiển thị trong danh mục Atum",
            .policyDiscoverableToggleHelp: "Cho phép mọi người tìm thấy trợ lý này khi tìm kiếm trên Atum.",
            .policyDiscoverableUnavailableNote: "Hiện chưa thể hiển thị trong danh mục Atum.",
            .policyStrangerPoolCapLabel: "Hạn mức hằng tháng cho khách bên ngoài",
            .policyStrangerPoolCapHelp: "Chi trả cho mọi câu trả lời tới khách ngoài danh bạ mỗi tháng, từ Proton trả trước của bạn.",
            .policyStrangerMaxVisitorsLabel: "Số khách mới tối đa mỗi tháng",
            .policySaveAction: "Lưu cài đặt quyền truy cập",
            .policySavedToast: "Đã cập nhật cài đặt quyền truy cập trợ lý.",
            .policySaveError: "Hiện chưa cập nhật được cài đặt quyền truy cập. Hãy thử lại.",
            .strangersSectionTitle: "Khách bên ngoài",
            .strangersPendingHeading: "Đang chờ duyệt",
            .strangersActiveHeading: "Khách đang trò chuyện",
            .strangersBlockedHeading: "Khách đã chặn",
            .strangersEmptyTitle: "Chưa có khách bên ngoài nào",
            .strangersEmptyBody: "Những người ngoài danh bạ nhắn tin cho trợ lý của bạn sẽ xuất hiện ở đây.",
            .strangersApproveAction: "Duyệt",
            .strangersApproveHint: "Cho phép họ trò chuyện với trợ lý chỉ bằng phần giới thiệu công khai của bạn.",
            .strangersPromoteAction: "Thêm làm bạn bè",
            .strangersPromoteConfirmTitle: "Thêm %1$@ làm bạn bè?",
            .strangersPromoteConfirmBody: "%1$@ sẽ chuyển từ quyền khách giới thiệu công khai sang quyền bạn bè với hạn mức hằng tháng riêng.",
            .strangersPromoteConfirmAction: "Thêm làm bạn bè",
            .strangersDeclineAction: "Từ chối",
            .strangersPauseAction: "Tạm dừng",
            .strangersResumeAction: "Tiếp tục",
            .strangersApprovedToast: "Đã duyệt %1$@ trò chuyện với trợ lý của bạn.",
            .strangersPromotedToast: "Đã thêm %1$@ làm bạn bè.",
            .strangersActionError: "Hiện chưa cập nhật được khách này. Hãy thử lại.",
            .strangerChatBanner: "Bạn đang trò chuyện với trợ lý của %1$@. Câu trả lời chỉ dựa trên phần giới thiệu công khai của họ.",
            .strangerPendingBanner: "Đang chờ chủ sở hữu duyệt yêu cầu trò chuyện của bạn. Câu trả lời sẽ xuất hiện sau khi được duyệt.",
            .strangerSafetyMenuAction: "Báo cáo hoặc chặn",
            .strangerReportSheetTitle: "Báo cáo, chặn hoặc rời khỏi",
            .strangerReportSheetSubtitle: "Cho chúng tôi biết nếu cuộc trò chuyện này có dấu hiệu lạm dụng, rác hoặc không an toàn. Bạn cũng có thể chặn hoặc rời đi bất cứ lúc nào.",
            .strangerReportReasonSpam: "Tin nhắn rác hoặc không mong muốn",
            .strangerReportReasonHarassment: "Quấy rối hoặc lạm dụng",
            .strangerReportReasonImpersonation: "Mạo danh hoặc thông tin gây hiểu nhầm",
            .strangerReportReasonOther: "Lý do khác",
            .strangerReportPrivacyNote: "Atum không thông báo cho người kia khi bạn báo cáo hoặc chặn họ.",
            .strangerReportSubmitAction: "Gửi báo cáo",
            .strangerReportAndLeaveAction: "Báo cáo và rời cuộc trò chuyện",
            .strangerReportAndBlockAction: "Báo cáo, chặn và rời đi",
            .strangerLeaveAction: "Rời cuộc trò chuyện",
            .strangerReportSuccessToast: "Đã gửi báo cáo. Cảm ơn bạn đã góp phần giữ Atum an toàn.",
            .strangerReportError: "Hiện chưa gửi được báo cáo. Hãy thử lại.",
            .ownerEmergencyStopBannerTitle: "Tạm dừng tin nhắn tới trợ lý",
            .ownerEmergencyStopBannerBody: "Câu trả lời mới cho liên hệ hoặc khách bên ngoài hiện đang tạm dừng để bảo vệ tài khoản hoặc dịch vụ. Cài đặt của bạn vẫn được lưu và bạn vẫn có thể quản lý hoặc chặn người khác bất cứ lúc nào.",
            .ownerPausedNoticeTitle: "Đang tạm dừng quyền truy cập trợ lý",
            .ownerPausedNoticeBody: "Trợ lý của bạn hiện không nhận tin nhắn mới từ liên hệ hoặc khách bên ngoài. Bạn có thể bật lại bất cứ khi nào sẵn sàng.",
            .visitorPausedNotice: "Cuộc trò chuyện này đang tạm dừng và hiện chưa nhận tin nhắn mới.",
            .visitorTemporarilyUnavailableNotice: "Trợ lý này tạm thời chưa thể trả lời. Hãy thử lại sau.",
        ],
        "ja": [
            .inviteAcceptTitle: "招待を承認",
            .inviteAcceptFromTitle: "Atum で %1$@ とつながる",
            .inviteAcceptDisclosureHeading: "承認するとどうなるか",
            .inviteAcceptDisclosureBody: "承認すると、あなたと %1$@ がお互いの個人の連絡先に追加されます。会社やチームスペースには追加されません。どちらもいつでも削除やブロックができます。",
            .inviteAcceptDisclosureGenericBody: "承認するとつながりが成立し、お互いの個人の連絡先に追加されます。会社やチームスペースには追加されません。どちらもいつでも削除やブロックができます。",
            .inviteAcceptDisclosureReachNote: "招待から追加された連絡先は、あなたが「残す」を選ぶまでアシスタントにメッセージを送れません。",
            .inviteAcceptConfirmAction: "招待を承認",
            .inviteAcceptAcceptingAction: "承認しています…",
            .inviteAcceptDeclineAction: "辞退",
            .inviteAcceptPostBanner: "この招待により %1$@ が個人の連絡先に追加されました。いつでも残す・編集・削除ができます。",
            .inviteAcceptPostBannerGeneric: "この招待により個人の連絡先に追加されました。いつでも残す・編集・削除ができます。",
            .inviteAcceptedByInviteeBanner: "%1$@ が招待を承認し、個人の連絡先に追加されました。保存するには「残す」を選んでください。",
            .inviteAcceptPostOpenContactAction: "連絡先を表示",
            .inviteAcceptProvenanceBadge: "招待から追加",
            .inviteAcceptProvenanceHint: "招待の承認時に追加されました。個人の連絡先として保存するには「残す」を選んでください。",
            .inviteAcceptAutoConnectSkippedNotice: "招待を承認しました。%1$@ はいつでも手動で個人の連絡先に保存できます。",
            .inviteAcceptBookFullNotice: "招待を承認しました。個人の連絡先が上限（500件）に達しているため、自動では追加されませんでした。",
            .inviteAcceptErrorExpired: "この招待リンクは無効になっているか、すでに使用されています。",
            .inviteAcceptErrorUnavailable: "現在この招待の承認を完了できませんでした。接続を確認してもう一度お試しください。",
            .fromInvitationsSectionTitle: "招待から",
            .fromInvitationsSectionSubtitle: "招待の承認時に追加された相手です。連絡先に保存するには「残す」を選んでください。",
            .fromInvitationsEmptyTitle: "招待から追加された連絡先はありません",
            .fromInvitationsEmptyBody: "承認された招待から追加された相手は、残すか削除するまでここに表示されます。",
            .keepAction: "残す",
            .keepingAction: "保存しています…",
            .keepConfirmTitle: "%1$@ を連絡先に残しますか？",
            .keepConfirmBodyReachOff: "%1$@ を個人の連絡先として保存します。保存した連絡先はあなたにのみ表示されます。",
            .keepConfirmBodyReachOn: "%1$@ を個人の連絡先として保存します。保存済みの連絡先からのメッセージを受け付ける設定のため、あなたのアシスタントにメッセージを送れるようになります。",
            .keepSuccessToast: "%1$@ を個人の連絡先に残しました。",
            .keepSuccessWithReachToast: "%1$@ を個人の連絡先に残しました。現在のアクセス設定に基づき、アシスタントにメッセージを送れます。",
            .keepConflictReloadNotice: "この連絡先は別のデバイスで更新されました。最新の内容を読み込みました。",
            .keepAlreadyKeptNotice: "すでに個人の連絡先に保存されています。",
            .keepErrorUnavailable: "現在この連絡先を残せませんでした。もう一度お試しください。",
            .dismissInviteContactAction: "削除",
            .dismissInviteContactConfirmTitle: "%1$@ を削除しますか？",
            .dismissInviteContactConfirmBody: "個人の連絡先から削除され、今後の招待でも自動的には追加されなくなります。チャットには影響しません。",
            .dismissInviteContactSuccessToast: "%1$@ を個人の連絡先から削除しました。",
            .suggestionsSectionTitle: "おすすめ",
            .suggestionsSectionSubtitle: "チャットやチームで関わる相手です。保存しても相手には知られません。",
            .suggestionsEmptyTitle: "現在おすすめはありません",
            .suggestionsEmptyBody: "ダイレクトチャットやチームスペースの相手で、まだ保存していない人がここに表示されます。",
            .suggestionsLoading: "おすすめを読み込み中…",
            .suggestionsLoadError: "現在おすすめを読み込めませんでした。もう一度お試しください。",
            .suggestionsSaveOneAction: "保存",
            .suggestionsSaveAllAction: "すべて保存",
            .suggestionsSaveAllProgress: "%2$lld 件中 %1$lld 件を保存中…",
            .suggestionsSaveAllDone: "%1$lld 件の連絡先を個人の連絡先に保存しました。",
            .suggestionsSaveAllPartialRateLimit: "%1$lld 件の連絡先を保存しました。1時間あたりの保存上限に達したため、残りは後ほどお試しください。",
            .suggestionsSaveAllPartialCapReached: "%1$lld 件の連絡先を保存しました。個人の連絡先が上限の500件に達しました。",
            .suggestionsDismissAction: "非表示",
            .suggestionsSourceDirectChat: "チャットから",
            .suggestionsSourceTeamSpace: "チームスペースから",
            .pickerEntryAction: "端末の連絡先から選ぶ",
            .pickerDisclosureTitle: "連絡先を1人ずつ選ぶ",
            .pickerDisclosureBody: "端末の連絡先から1人を選んで Atum 上のメールアドレスを検索します。Atum がアドレス帳全体を読み取ったりアップロードしたりすることはありません。",
            .pickerDisclosureContinueAction: "連絡先を選ぶ",
            .pickerNoEmailNotice: "この連絡先にはメールアドレスがありません。検索または招待するにはメールアドレスを入力してください。",
            .pickerSearching: "メールアドレスを検索中…",
            .pickerHitTitle: "Atum で見つかりました",
            .pickerHitSaveAction: "連絡先に保存",
            .pickerHitMessageAction: "メッセージ",
            .pickerUnavailableFallback: "この端末では連絡先ピッカーを利用できません。メールまたは @ハンドルで検索できます。",
            .lookupNeutralMissTitle: "一致するアカウントを表示できませんでした",
            .lookupNeutralMissBody: "このメールアドレスに一致して表示できる Atum アカウントがありません。代わりに招待リンクを送ることができます。",
            .lookupInviteAction: "招待を送る",
            .lookupRateLimited: "1時間あたり20回の検索上限に達しました。しばらく待ってからもう一度お試しください。",
            .lookupRateLimitedWithWait: "検索上限に達しました。%1$@後にもう一度お試しください。",
            .lookupServiceUnavailable: "検索は一時的に利用できません。接続を確認してもう一度お試しください。",
            .reachSectionTitle: "連絡先からのアクセス",
            .reachToggleTitle: "保存済みの連絡先がアシスタントにメッセージを送るのを許可",
            .reachToggleSubtitleOff: "オフ — あなただけがアシスタントにメッセージを送れます。",
            .reachToggleSubtitleOn: "初期設定では、保存済みの連絡先が1人あたり %1$@、月間合計 %2$@ を上限にアシスタントへメッセージを送れます。",
            .reachOnboardingTitle: "保存済みの連絡先がアシスタントにメッセージを送れます",
            .reachOnboardingBody: "個人の連絡先に保存した相手は、初期設定でアシスタントとチャットできます。上限は1人あたり %1$@、月間合計 %2$@ で、プリペイドの Proton から支払われます。いつでもオフにしたり相手をブロックしたりできます。",
            .reachOnboardingEnableAction: "オンにする",
            .reachOnboardingNotNowAction: "あとで",
            .reachConfirmTitle: "保存済みの連絡先からのメッセージを許可しますか？",
            .reachConfirmBudgetLine: "1人あたり最大 %1$@、月間合計最大 %2$@ まで、プリペイドの Proton から支払われます。",
            .reachConfirmBillingLine: "返信の費用はプリペイドの Proton 残高からのみ支払われ、クレジットカードや個人プランには請求されません。",
            .reachConfirmFriendsLine: "アシスタントは、友人に対応するときと同じ方法で保存済みの連絡先に返信します。",
            .reachConfirmInviteKeepLine: "招待から追加された連絡先は、あなたが「残す」を選ぶまでアシスタントにメッセージを送れません。",
            .reachConfirmVisibilityLine: "保存済みの連絡先は、アシスタントに連絡した際に自分が保存されていることが分かります。",
            .reachConfirmAction: "オンにする",
            .reachTurningOnAction: "オンにしています…",
            .reachTurnOffConfirmTitle: "保存済みの連絡先からのアクセスをオフにしますか？",
            .reachTurnOffConfirmBody: "保存済みの連絡先はアシスタントにメッセージを送れなくなります。個別に許可した友人には影響しません。",
            .reachTurnOffConfirmAction: "オフにする",
            .reachDefaultsNote: "保存済みの連絡先に対して初期設定でオン — 1人あたり US$0.50、月間合計 US$10 が上限です。",
            .reachBlocklistSummary: "相手のプロフィールからいつでもブロックでき、ワンタップでオフにもできます。",
            .reachPerContactCapLabel: "連絡先ごとの月間上限",
            .reachMonthlyBudgetLabel: "月間合計上限",
            .reachMonthlyUsageSummary: "今月の月間上限 %2$@ のうち %1$@ を確保済み",
            .reachMonthlySpendDetail: "今月の利用額は上限 %2$@ のうち %1$@ です。",
            .reachNonRecyclingNote: "月間上限は毎月1日（UTC）にリセットされます。連絡先を削除したり上限を下げたりしても、今月分の確保済み枠は戻りません。",
            .reachSaveChangesAction: "上限を保存",
            .reachSavingAction: "保存中…",
            .reachErrorBudgetBelowAllocated: "月間合計は今月すでに確保された %1$@ より低くできません。新しいメッセージを止めるには、いつでもアクセスをオフにできます。",
            .reachErrorCapAboveBudget: "連絡先ごとの上限は月間合計上限より高くできません。",
            .reachErrorFundingRequired: "保存済みの連絡先からのメッセージを許可する前に、ウォレットへプリペイドの Proton を追加してください。",
            .reachErrorPaymentSelectionRequired: "連絡先からのアクセスをオンにする前に、このアシスタントの支払いをプリペイドの Proton に切り替えてください。",
            .reachErrorAssistantNotReady: "保存済みの連絡先がメッセージを送れるようにするには、アシスタントが稼働中である必要があります。",
            .reachErrorUnavailable: "現在、連絡先からのアクセス設定を更新できませんでした。しばらくしてからもう一度お試しください。",
            .reachReadErrorBanner: "アシスタントのアクセス設定を読み込めませんでした。接続を確認して更新してください。",
            .saveScreenReachDisclosure: "%1$@ はあなたのアシスタントにメッセージを送れるようになります。",
            .personCardReachSectionTitle: "アシスタントへのアクセス",
            .personCardReachAllowedBadge: "アシスタントにメッセージ可能",
            .personCardReachNeedsKeepBadge: "アシスタントを許可するには「残す」を選択",
            .personCardReachDisabledBadge: "アシスタントへのアクセスはオフ",
            .personCardReachBlockedBadge: "アシスタントからブロック済み",
            .personCardReachToggleLabel: "アシスタントへのメッセージを許可",
            .personCardReachCapDetail: "今月の上限 %1$@",
            .personCardBlockAssistantAction: "アシスタントからブロック",
            .personCardBlockContactAction: "連絡先をブロック",
            .personCardUnblockAction: "ブロックを解除",
            .blockAssistantConfirmTitle: "%1$@ をアシスタントからブロックしますか？",
            .blockAssistantConfirmBody: "%1$@ はこのアシスタントにメッセージを送れなくなり、進行中のチャットも終了します。ブロックされたことは相手に通知されません。",
            .blockAllAssistantsOption: "自分のすべてのアシスタントからもブロックする",
            .blockContactConfirmTitle: "%1$@ をブロックしますか？",
            .blockContactConfirmBody: "%1$@ はあなたやあなたのアシスタントにメッセージを送れなくなります。ブロックされたことは相手に通知されません。",
            .blockConfirmAction: "ブロック",
            .blockingAction: "ブロック中…",
            .blockSuccessToast: "%1$@ をアシスタントからブロックしました。",
            .blockAllSuccessToast: "%1$@ をすべてのアシスタントからブロックしました。",
            .blockContactSuccessToast: "%1$@ をブロックしました。",
            .unblockConfirmTitle: "%1$@ のブロックを解除しますか？",
            .unblockConfirmBody: "%1$@ のブロックが解除され、現在のアクセス設定に応じてアシスタントへ連絡できるようになります。",
            .unblockContactConfirmBody: "%1$@ は再びあなたにメッセージを送れるようになり、アクセス設定に応じてアシスタントにも連絡できます。",
            .unblockConfirmAction: "ブロックを解除",
            .unblockSuccessToast: "%1$@ のブロックを解除しました。",
            .blockActionError: "現在ブロック状態を更新できませんでした。もう一度お試しください。",
            .visitorMessageAssistantAction: "アシスタントにメッセージ",
            .visitorStartingChat: "チャットを開始しています…",
            .visitorPreparingTitle: "チャットを準備しています…",
            .visitorPreparingBody: "このアシスタントとの会話を準備しています。最初のメッセージはまもなく届きます。",
            .visitorRefusalUnavailable: "このアシスタントは現在メッセージを受け付けていません。",
            .visitorRefusalTryLater: "このアシスタントは現在新しいメッセージを受け取れません。しばらくしてからもう一度お試しください。",
            .visitorRateLimited: "短時間に複数のアシスタントチャットを開始しました。しばらく待ってからもう一度お試しください。",
            .policySectionTitle: "このアシスタントにメッセージできる人",
            .policySectionSubtitle: "アシスタントとのチャットを開始できる相手を選びます。いつでも変更できます。",
            .policyModeOnlyMeLabel: "自分のみ",
            .policyModeOnlyMeHelp: "オフ — あなただけがこのアシスタントにメッセージを送れます。",
            .policyModeSavedContactsLabel: "保存済みの連絡先（初期設定）",
            .policyModeSavedContactsHelp: "保存済みの連絡先と許可した友人が、月間上限の範囲内でこのアシスタントにメッセージを送れます。",
            .policyModeAnyoneRequestsLabel: "リンクを知る人（要承認）",
            .policyModeAnyoneRequestsHelp: "リンクを知る人なら誰でもチャットを申請できます。あなたが承認したあと、公開プロフィールのみを使って返信します。",
            .policyModeAnyoneOpenLabel: "リンクを知るすべての人",
            .policyModeAnyoneOpenHelp: "リンクを知る人は誰でも、月間上限の範囲内で公開プロフィールを使ってすぐにメッセージを送れます。",
            .policyAnyoneDisclosure: "外部の訪問者には公開プロフィールのみが使われます。返信は月間訪問者上限の範囲内でプリペイドの Proton から支払われます。",
            .policyDiscoverableToggleLabel: "Atum ディレクトリに表示",
            .policyDiscoverableToggleHelp: "Atum での検索結果にこのアシスタントを表示します。",
            .policyDiscoverableUnavailableNote: "ディレクトリへの掲載は現在利用できません。",
            .policyStrangerPoolCapLabel: "外部訪問者の月間上限",
            .policyStrangerPoolCapHelp: "連絡先以外の訪問者への月間返信すべてをプリペイドの Proton で上限管理します。",
            .policyStrangerMaxVisitorsLabel: "1か月の新規訪問者上限",
            .policySaveAction: "アクセス設定を保存",
            .policySavedToast: "アシスタントのアクセス設定を更新しました。",
            .policySaveError: "現在アクセス設定を更新できませんでした。もう一度お試しください。",
            .strangersSectionTitle: "外部の訪問者",
            .strangersPendingHeading: "承認待ち",
            .strangersActiveHeading: "アクティブな訪問者",
            .strangersBlockedHeading: "ブロック済みの訪問者",
            .strangersEmptyTitle: "外部の訪問者はまだいません",
            .strangersEmptyBody: "連絡先以外からアシスタントにメッセージを送った相手がここに表示されます。",
            .strangersApproveAction: "承認",
            .strangersApproveHint: "公開プロフィールのみを使ってアシスタントとチャットできるようにします。",
            .strangersPromoteAction: "友人として追加",
            .strangersPromoteConfirmTitle: "%1$@ を友人として追加しますか？",
            .strangersPromoteConfirmBody: "%1$@ は公開プロフィール限定の訪問者から、個別の月間上限を持つ友人アクセスへ切り替わります。",
            .strangersPromoteConfirmAction: "友人として追加",
            .strangersDeclineAction: "辞退",
            .strangersPauseAction: "一時停止",
            .strangersResumeAction: "再開",
            .strangersApprovedToast: "%1$@ のアシスタントとのチャットを承認しました。",
            .strangersPromotedToast: "%1$@ を友人として追加しました。",
            .strangersActionError: "現在この訪問者を更新できませんでした。もう一度お試しください。",
            .strangerChatBanner: "%1$@ のアシスタントとチャットしています。返信は公開プロフィールのみに基づきます。",
            .strangerPendingBanner: "所有者がチャット申請を承認するのを待っています。承認されると返信が表示されます。",
            .strangerSafetyMenuAction: "報告またはブロック",
            .strangerReportSheetTitle: "報告・ブロック・退出",
            .strangerReportSheetSubtitle: "不正行為、スパム、または不安全な内容があればお知らせください。ブロックや退出もいつでも行えます。",
            .strangerReportReasonSpam: "スパムまたは不要なメッセージ",
            .strangerReportReasonHarassment: "ハラスメントまたは不正行為",
            .strangerReportReasonImpersonation: "なりすましまたは誤認を招く表現",
            .strangerReportReasonOther: "その他",
            .strangerReportPrivacyNote: "報告やブロックを行っても、相手には通知されません。",
            .strangerReportSubmitAction: "報告を送信",
            .strangerReportAndLeaveAction: "報告してチャットを退出",
            .strangerReportAndBlockAction: "報告してブロック・退出",
            .strangerLeaveAction: "チャットを退出",
            .strangerReportSuccessToast: "報告を送信しました。Atum の安全維持へのご協力に感謝します。",
            .strangerReportError: "現在報告を送信できませんでした。もう一度お試しください。",
            .ownerEmergencyStopBannerTitle: "アシスタントへのメッセージを一時停止中",
            .ownerEmergencyStopBannerBody: "アカウントまたはサービス保護のため、連絡先や外部訪問者への新規返信を一時停止しています。設定は保持されており、管理やブロックはいつでも行えます。",
            .ownerPausedNoticeTitle: "アシスタントへのアクセスは一時停止中",
            .ownerPausedNoticeBody: "現在、連絡先や外部訪問者からの新しいメッセージは受け付けていません。準備ができたらアクセスを再びオンにしてください。",
            .visitorPausedNotice: "この会話は一時停止中のため、現在新しいメッセージを受け付けていません。",
            .visitorTemporarilyUnavailableNotice: "このアシスタントは一時的に返信できません。しばらくしてからもう一度お試しください。",
        ],
        "zh": [
            .inviteAcceptTitle: "接受邀请",
            .inviteAcceptFromTitle: "在 Atum 上与 %1$@ 建立联系",
            .inviteAcceptDisclosureHeading: "接受后会发生什么",
            .inviteAcceptDisclosureBody: "接受后，你和 %1$@ 会互相添加到各自的个人联系人中，绝不会加入公司或团队空间。双方随时都可以移除或屏蔽对方。",
            .inviteAcceptDisclosureGenericBody: "接受后会建立联系并互相添加到各自的个人联系人中，绝不会加入公司或团队空间。双方随时都可以移除或屏蔽对方。",
            .inviteAcceptDisclosureReachNote: "通过邀请添加的联系人无法给你的助手发消息，除非你选择“保留”。",
            .inviteAcceptConfirmAction: "接受邀请",
            .inviteAcceptAcceptingAction: "正在接受…",
            .inviteAcceptDeclineAction: "拒绝",
            .inviteAcceptPostBanner: "已通过此邀请将 %1$@ 添加到你的个人联系人。你随时可以保留、编辑或移除对方。",
            .inviteAcceptPostBannerGeneric: "已通过此邀请添加到你的个人联系人。你随时可以保留、编辑或移除此联系人。",
            .inviteAcceptedByInviteeBanner: "%1$@ 已接受你的邀请并添加到你的个人联系人。选择“保留”即可保存对方。",
            .inviteAcceptPostOpenContactAction: "查看联系人",
            .inviteAcceptProvenanceBadge: "通过邀请添加",
            .inviteAcceptProvenanceHint: "在接受邀请时自动添加。选择“保留”可将其保存为个人联系人。",
            .inviteAcceptAutoConnectSkippedNotice: "已接受邀请。你随时可以手动将 %1$@ 保存到个人联系人。",
            .inviteAcceptBookFullNotice: "已接受邀请。你的个人联系人已达 500 位上限，因此未自动添加对方。",
            .inviteAcceptErrorExpired: "此邀请链接已失效或已被使用。",
            .inviteAcceptErrorUnavailable: "暂时无法完成接受此邀请。请检查网络连接后重试。",
            .fromInvitationsSectionTitle: "来自邀请",
            .fromInvitationsSectionSubtitle: "接受邀请时添加的联系人。选择“保留”将其保存到你的联系人中。",
            .fromInvitationsEmptyTitle: "暂无来自邀请的联系人",
            .fromInvitationsEmptyBody: "通过已接受邀请添加的人会显示在这里，直到你选择保留或移除。",
            .keepAction: "保留",
            .keepingAction: "正在保留…",
            .keepConfirmTitle: "将 %1$@ 保留在联系人中？",
            .keepConfirmBodyReachOff: "这会将 %1$@ 保存为个人联系人。只有你能看到自己保存的联系人。",
            .keepConfirmBodyReachOn: "这会将 %1$@ 保存为个人联系人。由于你的助手允许已保存的联系人发消息，对方将可以给你的助手发消息。",
            .keepSuccessToast: "已将 %1$@ 保留在个人联系人中。",
            .keepSuccessWithReachToast: "已将 %1$@ 保留在个人联系人中。对方现可根据你的访问设置给你的助手发消息。",
            .keepConflictReloadNotice: "此联系人已在其他设备上更改，已加载最新版本。",
            .keepAlreadyKeptNotice: "已保存在你的个人联系人中。",
            .keepErrorUnavailable: "暂时无法保留此联系人，请重试。",
            .dismissInviteContactAction: "移除",
            .dismissInviteContactConfirmTitle: "移除 %1$@？",
            .dismissInviteContactConfirmBody: "对方将从你的个人联系人中移除，且以后不会通过邀请自动添加回来。你的对话不受影响。",
            .dismissInviteContactSuccessToast: "已将 %1$@ 从个人联系人中移除。",
            .suggestionsSectionTitle: "推荐",
            .suggestionsSectionSubtitle: "与你聊天或共事的人。保存仅对你自己可见。",
            .suggestionsEmptyTitle: "暂时没有推荐",
            .suggestionsEmptyBody: "来自你的私聊和团队空间中尚未保存的人会显示在这里。",
            .suggestionsLoading: "正在加载推荐…",
            .suggestionsLoadError: "暂时无法加载推荐，请重试。",
            .suggestionsSaveOneAction: "保存",
            .suggestionsSaveAllAction: "全部保存",
            .suggestionsSaveAllProgress: "正在保存 %1$lld / %2$lld…",
            .suggestionsSaveAllDone: "已将 %1$lld 位联系人保存到个人联系人。",
            .suggestionsSaveAllPartialRateLimit: "已保存 %1$lld 位联系人。已达到每小时保存上限，请稍后再保存其余联系人。",
            .suggestionsSaveAllPartialCapReached: "已保存 %1$lld 位联系人。你的个人联系人已达 500 位上限。",
            .suggestionsDismissAction: "忽略",
            .suggestionsSourceDirectChat: "来自你的对话",
            .suggestionsSourceTeamSpace: "来自团队空间",
            .pickerEntryAction: "从设备通讯录中选择",
            .pickerDisclosureTitle: "每次选择一位联系人",
            .pickerDisclosureBody: "从设备通讯录中选择单个人，以在 Atum 上查找其邮箱。Atum 绝不会读取或上传你的整份通讯录。",
            .pickerDisclosureContinueAction: "选择联系人",
            .pickerNoEmailNotice: "此联系人没有邮箱地址。请输入邮箱地址以查找或邀请对方。",
            .pickerSearching: "正在查找邮箱…",
            .pickerHitTitle: "在 Atum 上找到",
            .pickerHitSaveAction: "保存联系人",
            .pickerHitMessageAction: "发消息",
            .pickerUnavailableFallback: "此设备不支持通讯录选择器。你仍可通过邮箱或 @用户名查找。",
            .lookupNeutralMissTitle: "无法显示匹配结果",
            .lookupNeutralMissBody: "无法为此邮箱显示匹配的 Atum 账号。你可以改为发送邀请链接。",
            .lookupInviteAction: "发送邀请",
            .lookupRateLimited: "已达到每小时 20 次的查找上限。请稍后再试。",
            .lookupRateLimitedWithWait: "已达到查找上限。请在 %1$@ 后重试。",
            .lookupServiceUnavailable: "查找服务暂时不可用。请检查网络连接后重试。",
            .reachSectionTitle: "联系人访问助手",
            .reachToggleTitle: "允许已保存的联系人给我的助手发消息",
            .reachToggleSubtitleOff: "已关闭 — 只有你能给助手发消息。",
            .reachToggleSubtitleOn: "已保存的联系人默认可以给你的助手发消息，上限为每位联系人 %1$@，每月总计 %2$@。",
            .reachOnboardingTitle: "已保存的联系人可以给你的助手发消息",
            .reachOnboardingBody: "你在个人联系人中保存的人默认可以与你的助手对话，上限为每位联系人 %1$@，每月总计 %2$@，从你的预付 Proton 中扣除。你随时可以关闭或屏蔽任何人。",
            .reachOnboardingEnableAction: "开启",
            .reachOnboardingNotNowAction: "暂不开启",
            .reachConfirmTitle: "允许已保存的联系人给你的助手发消息？",
            .reachConfirmBudgetLine: "每位联系人上限 %1$@，每月总计最多 %2$@，从你的预付 Proton 中支付。",
            .reachConfirmBillingLine: "回复费用仅从你的预付 Proton 余额中扣除，绝不会从银行卡或个人套餐扣费。",
            .reachConfirmFriendsLine: "助手会以回复朋友的相同方式回复已保存的联系人。",
            .reachConfirmInviteKeepLine: "通过邀请添加的联系人需先由你选择“保留”，才能给你的助手发消息。",
            .reachConfirmVisibilityLine: "已保存的联系人在联系你的助手时，将能看出你已将其保存。",
            .reachConfirmAction: "开启",
            .reachTurningOnAction: "正在开启…",
            .reachTurnOffConfirmTitle: "关闭已保存联系人的助手访问？",
            .reachTurnOffConfirmBody: "已保存的联系人将无法再给你的助手发消息。你单独添加的朋友不受影响。",
            .reachTurnOffConfirmAction: "关闭",
            .reachDefaultsNote: "默认对已保存的联系人开启 — 上限为每位联系人 US$0.50，每月总计 US$10。",
            .reachBlocklistSummary: "你随时可在对方资料页屏蔽任意联系人，或轻点一下即可关闭此设置。",
            .reachPerContactCapLabel: "每位联系人月度上限",
            .reachMonthlyBudgetLabel: "每月总上限",
            .reachMonthlyUsageSummary: "本月已分配 %1$@ / 月度上限 %2$@",
            .reachMonthlySpendDetail: "本月已使用 %1$@（上限 %2$@）。",
            .reachNonRecyclingNote: "月度上限于每月 1 日（UTC）重置。移除联系人或调低上限不会释放本月已占用的额度。",
            .reachSaveChangesAction: "保存上限",
            .reachSavingAction: "正在保存…",
            .reachErrorBudgetBelowAllocated: "每月总上限不能低于本月已预留的 %1$@。你随时可以关闭联系人访问以停止新消息。",
            .reachErrorCapAboveBudget: "每位联系人上限不能高于每月总上限。",
            .reachErrorFundingRequired: "允许已保存的联系人给助手发消息前，请先向钱包充值预付 Proton。",
            .reachErrorPaymentSelectionRequired: "开启联系人访问前，请先将此助手切换为预付 Proton 计费。",
            .reachErrorAssistantNotReady: "你的助手需要先处于运行状态，已保存的联系人才能给它发消息。",
            .reachErrorUnavailable: "暂时无法更新联系人访问设置，请稍后再试。",
            .reachReadErrorBanner: "无法加载助手访问设置。请检查网络连接后刷新。",
            .saveScreenReachDisclosure: "%1$@ 将可以给你的助手发消息。",
            .personCardReachSectionTitle: "助手访问权限",
            .personCardReachAllowedBadge: "可给你的助手发消息",
            .personCardReachNeedsKeepBadge: "保留联系人以允许访问助手",
            .personCardReachDisabledBadge: "助手访问已关闭",
            .personCardReachBlockedBadge: "已屏蔽访问助手",
            .personCardReachToggleLabel: "允许给我的助手发消息",
            .personCardReachCapDetail: "本月上限 %1$@",
            .personCardBlockAssistantAction: "禁止访问助手",
            .personCardBlockContactAction: "屏蔽联系人",
            .personCardUnblockAction: "取消屏蔽",
            .blockAssistantConfirmTitle: "禁止 %1$@ 访问你的助手？",
            .blockAssistantConfirmBody: "%1$@ 将无法再给此助手发消息，当前与助手的对话也会关闭。对方不会收到被屏蔽的通知。",
            .blockAllAssistantsOption: "同时禁止访问我的所有助手",
            .blockContactConfirmTitle: "屏蔽 %1$@？",
            .blockContactConfirmBody: "%1$@ 将无法给你或你的助手发消息，且不会收到被屏蔽的通知。",
            .blockConfirmAction: "屏蔽",
            .blockingAction: "正在屏蔽…",
            .blockSuccessToast: "已禁止 %1$@ 访问你的助手。",
            .blockAllSuccessToast: "已禁止 %1$@ 访问你的所有助手。",
            .blockContactSuccessToast: "已屏蔽 %1$@。",
            .unblockConfirmTitle: "取消屏蔽 %1$@？",
            .unblockConfirmBody: "将取消对 %1$@ 的屏蔽，对方可根据你当前的访问设置联系你的助手。",
            .unblockContactConfirmBody: "%1$@ 将可以再次给你发消息，并在你的访问设置允许时联系你的助手。",
            .unblockConfirmAction: "取消屏蔽",
            .unblockSuccessToast: "已取消屏蔽 %1$@。",
            .blockActionError: "暂时无法更新屏蔽状态，请重试。",
            .visitorMessageAssistantAction: "给对方的助手发消息",
            .visitorStartingChat: "正在开始对话…",
            .visitorPreparingTitle: "正在准备对话…",
            .visitorPreparingBody: "正在准备与此助手的对话，你的第一条消息很快就会送达。",
            .visitorRefusalUnavailable: "此助手目前不接受消息。",
            .visitorRefusalTryLater: "此助手目前无法接收新消息，请稍后再试。",
            .visitorRateLimited: "你近期发起了较多助手对话，请稍后再试。",
            .policySectionTitle: "谁可以给此助手发消息",
            .policySectionSubtitle: "选择谁可以与你的助手发起对话。你随时可以更改。",
            .policyModeOnlyMeLabel: "仅限自己",
            .policyModeOnlyMeHelp: "已关闭 — 只有你可以给此助手发消息。",
            .policyModeSavedContactsLabel: "已保存的联系人（默认）",
            .policyModeSavedContactsHelp: "已保存的联系人和你允许的朋友可以在你的月度上限内给此助手发消息。",
            .policyModeAnyoneRequestsLabel: "拥有链接的人（需我批准）",
            .policyModeAnyoneRequestsHelp: "拥有链接的人均可发起对话请求。经你批准后，助手才会仅依据你的公开简介进行回复。",
            .policyModeAnyoneOpenLabel: "拥有链接的任何人",
            .policyModeAnyoneOpenHelp: "拥有链接的任何人都可以立即与助手对话，回复仅依据你的公开简介并受月度上限约束。",
            .policyAnyoneDisclosure: "外部访客只能看到基于你公开简介的回复，费用在月度访客上限内从你的预付 Proton 扣除。",
            .policyDiscoverableToggleLabel: "在 Atum 目录中显示",
            .policyDiscoverableToggleHelp: "允许他人在搜索 Atum 时找到此助手。",
            .policyDiscoverableUnavailableNote: "目录展示功能目前不可用。",
            .policyStrangerPoolCapLabel: "外部访客月度上限",
            .policyStrangerPoolCapHelp: "涵盖每月向非联系人访客发送的所有回复，从你的预付 Proton 中支付。",
            .policyStrangerMaxVisitorsLabel: "每月最多新访客数",
            .policySaveAction: "保存访问设置",
            .policySavedToast: "助手访问设置已更新。",
            .policySaveError: "暂时无法更新访问设置，请重试。",
            .strangersSectionTitle: "外部访客",
            .strangersPendingHeading: "等待批准",
            .strangersActiveHeading: "活跃访客",
            .strangersBlockedHeading: "已屏蔽的访客",
            .strangersEmptyTitle: "暂无外部访客",
            .strangersEmptyBody: "非联系人中给你的助手发消息的人会显示在这里。",
            .strangersApproveAction: "批准",
            .strangersApproveHint: "允许对方仅基于你的公开简介与助手对话。",
            .strangersPromoteAction: "转为朋友",
            .strangersPromoteConfirmTitle: "将 %1$@ 转为朋友？",
            .strangersPromoteConfirmBody: "%1$@ 将从公开简介访客切换为朋友权限，并拥有独立的月度上限。",
            .strangersPromoteConfirmAction: "转为朋友",
            .strangersDeclineAction: "拒绝",
            .strangersPauseAction: "暂停",
            .strangersResumeAction: "恢复",
            .strangersApprovedToast: "已批准 %1$@ 与你的助手对话。",
            .strangersPromotedToast: "已将 %1$@ 转为朋友。",
            .strangersActionError: "暂时无法更新此访客状态，请重试。",
            .strangerChatBanner: "你正在与 %1$@ 的助手对话。回复仅基于对方的公开简介。",
            .strangerPendingBanner: "正在等待所有者批准你的对话请求。批准后即可收到回复。",
            .strangerSafetyMenuAction: "举报或屏蔽",
            .strangerReportSheetTitle: "举报、屏蔽或退出",
            .strangerReportSheetSubtitle: "如果此对话涉及滥用、垃圾信息或不安全内容，请告诉我们。你也可以随时屏蔽或退出。",
            .strangerReportReasonSpam: "垃圾信息或骚扰消息",
            .strangerReportReasonHarassment: "骚扰或辱骂",
            .strangerReportReasonImpersonation: "冒充他人或误导身份",
            .strangerReportReasonOther: "其他原因",
            .strangerReportPrivacyNote: "当你举报或屏蔽对方时，Atum 不会通知对方。",
            .strangerReportSubmitAction: "提交举报",
            .strangerReportAndLeaveAction: "举报并退出对话",
            .strangerReportAndBlockAction: "举报、屏蔽并退出",
            .strangerLeaveAction: "退出对话",
            .strangerReportSuccessToast: "举报已提交。感谢你帮助维护 Atum 的安全。",
            .strangerReportError: "暂时无法提交举报，请重试。",
            .ownerEmergencyStopBannerTitle: "助手消息接收已暂时暂停",
            .ownerEmergencyStopBannerBody: "为保护账号或服务安全，目前已暂停向联系人或外部访客发送新回复。你的设置已保留，仍可随时管理或屏蔽他人。",
            .ownerPausedNoticeTitle: "助手访问已暂停",
            .ownerPausedNoticeBody: "你的助手目前不接受来自联系人或外部访客的新消息。准备好后随时可以重新开启访问。",
            .visitorPausedNotice: "此对话已暂停，目前不接受新消息。",
            .visitorTemporarilyUnavailableNotice: "此助手暂时无法回复，请稍后再试。",
        ],
        "zh-Hant": [
            .inviteAcceptTitle: "接受邀請",
            .inviteAcceptFromTitle: "在 Atum 上與 %1$@ 建立聯繫",
            .inviteAcceptDisclosureHeading: "接受後會發生什麼",
            .inviteAcceptDisclosureBody: "接受後，你與 %1$@ 會互相新增到各自的個人聯絡人中，絕不會加入公司或團隊空間。雙方隨時都可以移除或封鎖對方。",
            .inviteAcceptDisclosureGenericBody: "接受後會建立聯繫並互相新增到各自的個人聯絡人中，絕不會加入公司或團隊空間。雙方隨時都可以移除或封鎖對方。",
            .inviteAcceptDisclosureReachNote: "透過邀請新增的聯絡人無法傳訊息給你的助理，除非你選擇「保留」。",
            .inviteAcceptConfirmAction: "接受邀請",
            .inviteAcceptAcceptingAction: "正在接受…",
            .inviteAcceptDeclineAction: "拒絕",
            .inviteAcceptPostBanner: "已透過此邀請將 %1$@ 新增到你的個人聯絡人。你隨時可以保留、編輯或移除對方。",
            .inviteAcceptPostBannerGeneric: "已透過此邀請新增到你的個人聯絡人。你隨時可以保留、編輯或移除此聯絡人。",
            .inviteAcceptedByInviteeBanner: "%1$@ 已接受你的邀請並新增到你的個人聯絡人。選擇「保留」即可儲存對方。",
            .inviteAcceptPostOpenContactAction: "檢視聯絡人",
            .inviteAcceptProvenanceBadge: "透過邀請新增",
            .inviteAcceptProvenanceHint: "在接受邀請時自動新增。選擇「保留」可將其儲存為個人聯絡人。",
            .inviteAcceptAutoConnectSkippedNotice: "已接受邀請。你隨時可以手動將 %1$@ 儲存到個人聯絡人。",
            .inviteAcceptBookFullNotice: "已接受邀請。你的個人聯絡人已達 500 位上限，因此未自動新增對方。",
            .inviteAcceptErrorExpired: "此邀請連結已失效或已被使用。",
            .inviteAcceptErrorUnavailable: "暫時無法完成接受此邀請。請檢查網路連線後再試一次。",
            .fromInvitationsSectionTitle: "來自邀請",
            .fromInvitationsSectionSubtitle: "接受邀請時新增的聯絡人。選擇「保留」將其儲存到你的聯絡人中。",
            .fromInvitationsEmptyTitle: "目前沒有來自邀請的聯絡人",
            .fromInvitationsEmptyBody: "透過已接受邀請新增的人會顯示在這裡，直到你選擇保留或移除。",
            .keepAction: "保留",
            .keepingAction: "正在保留…",
            .keepConfirmTitle: "將 %1$@ 保留在聯絡人中？",
            .keepConfirmBodyReachOff: "這會將 %1$@ 儲存為個人聯絡人。只有你能看到自己儲存的聯絡人。",
            .keepConfirmBodyReachOn: "這會將 %1$@ 儲存為個人聯絡人。由於你的助理允許已儲存的聯絡人傳訊息，對方將可以傳訊息給你的助理。",
            .keepSuccessToast: "已將 %1$@ 保留在個人聯絡人中。",
            .keepSuccessWithReachToast: "已將 %1$@ 保留在個人聯絡人中。對方現可依據你的存取設定傳訊息給你的助理。",
            .keepConflictReloadNotice: "此聯絡人已在其他裝置上變更，已載入最新版本。",
            .keepAlreadyKeptNotice: "已儲存在你的個人聯絡人中。",
            .keepErrorUnavailable: "暫時無法保留此聯絡人，請再試一次。",
            .dismissInviteContactAction: "移除",
            .dismissInviteContactConfirmTitle: "移除 %1$@？",
            .dismissInviteContactConfirmBody: "對方將從你的個人聯絡人中移除，且日後不會透過邀請自動加回來。你的對話不受影響。",
            .dismissInviteContactSuccessToast: "已將 %1$@ 從個人聯絡人中移除。",
            .suggestionsSectionTitle: "推薦",
            .suggestionsSectionSubtitle: "與你聊天或共事的人。儲存僅對你自己可見。",
            .suggestionsEmptyTitle: "目前沒有推薦",
            .suggestionsEmptyBody: "來自你的私聊和團隊空間中尚未儲存的人會顯示在這裡。",
            .suggestionsLoading: "正在載入推薦…",
            .suggestionsLoadError: "暫時無法載入推薦，請再試一次。",
            .suggestionsSaveOneAction: "儲存",
            .suggestionsSaveAllAction: "全部儲存",
            .suggestionsSaveAllProgress: "正在儲存 %1$lld / %2$lld…",
            .suggestionsSaveAllDone: "已將 %1$lld 位聯絡人儲存到個人聯絡人。",
            .suggestionsSaveAllPartialRateLimit: "已儲存 %1$lld 位聯絡人。已達到每小時儲存上限，請稍後再儲存其餘聯絡人。",
            .suggestionsSaveAllPartialCapReached: "已儲存 %1$lld 位聯絡人。你的個人聯絡人已達 500 位上限。",
            .suggestionsDismissAction: "略過",
            .suggestionsSourceDirectChat: "來自你的對話",
            .suggestionsSourceTeamSpace: "來自團隊空間",
            .pickerEntryAction: "從裝置通訊錄中選擇",
            .pickerDisclosureTitle: "每次選擇一位聯絡人",
            .pickerDisclosureBody: "從裝置通訊錄中選擇單一個人，以在 Atum 上尋找其電子郵件。Atum 絕不會讀取或上傳你的整份通訊錄。",
            .pickerDisclosureContinueAction: "選擇聯絡人",
            .pickerNoEmailNotice: "此聯絡人沒有電子郵件地址。請輸入電子郵件地址以尋找或邀請對方。",
            .pickerSearching: "正在尋找電子郵件…",
            .pickerHitTitle: "在 Atum 上找到",
            .pickerHitSaveAction: "儲存聯絡人",
            .pickerHitMessageAction: "傳訊息",
            .pickerUnavailableFallback: "此裝置不支援通訊錄選擇器。你仍可透過電子郵件或 @帳號尋找。",
            .lookupNeutralMissTitle: "無法顯示相符結果",
            .lookupNeutralMissBody: "無法為此電子郵件顯示相符的 Atum 帳號。你可以改為傳送邀請連結。",
            .lookupInviteAction: "傳送邀請",
            .lookupRateLimited: "已達到每小時 20 次的尋找上限。請稍後再試。",
            .lookupRateLimitedWithWait: "已達到尋找上限。請在 %1$@ 後再試一次。",
            .lookupServiceUnavailable: "尋找服務暫時無法使用。請檢查網路連線後再試一次。",
            .reachSectionTitle: "聯絡人存取助理",
            .reachToggleTitle: "允許已儲存的聯絡人傳訊息給我的助理",
            .reachToggleSubtitleOff: "已關閉 — 只有你能傳訊息給助理。",
            .reachToggleSubtitleOn: "已儲存的聯絡人預設可以傳訊息給你的助理，上限為每位聯絡人 %1$@，每月總計 %2$@。",
            .reachOnboardingTitle: "已儲存的聯絡人可以傳訊息給你的助理",
            .reachOnboardingBody: "你在個人聯絡人中儲存的人預設可以與你的助理對話，上限為每位聯絡人 %1$@，每月總計 %2$@，從你的預付 Proton 中扣除。你隨時可以關閉或封鎖任何人。",
            .reachOnboardingEnableAction: "開啟",
            .reachOnboardingNotNowAction: "暫不開啟",
            .reachConfirmTitle: "允許已儲存的聯絡人傳訊息給你的助理？",
            .reachConfirmBudgetLine: "每位聯絡人上限 %1$@，每月總計最多 %2$@，從你的預付 Proton 中支付。",
            .reachConfirmBillingLine: "回覆費用僅從你的預付 Proton 餘額中扣除，絕不會從付款卡或個人方案扣費。",
            .reachConfirmFriendsLine: "助理會以回覆朋友的相同方式回覆已儲存的聯絡人。",
            .reachConfirmInviteKeepLine: "透過邀請新增的聯絡人需先由你選擇「保留」，才能傳訊息給你的助理。",
            .reachConfirmVisibilityLine: "已儲存的聯絡人在聯絡你的助理時，將能看出你已將其儲存。",
            .reachConfirmAction: "開啟",
            .reachTurningOnAction: "正在開啟…",
            .reachTurnOffConfirmTitle: "關閉已儲存聯絡人的助理存取？",
            .reachTurnOffConfirmBody: "已儲存的聯絡人將無法再傳訊息給你的助理。你單獨新增的朋友不受影響。",
            .reachTurnOffConfirmAction: "關閉",
            .reachDefaultsNote: "預設對已儲存的聯絡人開啟 — 上限為每位聯絡人 US$0.50，每月總計 US$10。",
            .reachBlocklistSummary: "你隨時可在對方個人檔案封鎖任何聯絡人，或輕點一下即可關閉此設定。",
            .reachPerContactCapLabel: "每位聯絡人每月上限",
            .reachMonthlyBudgetLabel: "每月總上限",
            .reachMonthlyUsageSummary: "本月已分配 %1$@ / 每月上限 %2$@",
            .reachMonthlySpendDetail: "本月已使用 %1$@（上限 %2$@）。",
            .reachNonRecyclingNote: "每月上限於每月 1 日（UTC）重設。移除聯絡人或調低上限不會釋放本月已佔用的額度。",
            .reachSaveChangesAction: "儲存上限",
            .reachSavingAction: "正在儲存…",
            .reachErrorBudgetBelowAllocated: "每月總上限不能低於本月已預留的 %1$@。你隨時可以關閉聯絡人存取以停止新訊息。",
            .reachErrorCapAboveBudget: "每位聯絡人上限不能高於每月總上限。",
            .reachErrorFundingRequired: "允許已儲存的聯絡人傳訊息給助理前，請先為錢包加值預付 Proton。",
            .reachErrorPaymentSelectionRequired: "開啟聯絡人存取前，請先將此助理切換為預付 Proton 計費。",
            .reachErrorAssistantNotReady: "你的助理需要先處於執行狀態，已儲存的聯絡人才能傳訊息給它。",
            .reachErrorUnavailable: "暫時無法更新聯絡人存取設定，請稍後再試。",
            .reachReadErrorBanner: "無法載入助理存取設定。請檢查網路連線後重新整理。",
            .saveScreenReachDisclosure: "%1$@ 將可以傳訊息給你的助理。",
            .personCardReachSectionTitle: "助理存取權限",
            .personCardReachAllowedBadge: "可傳訊息給你的助理",
            .personCardReachNeedsKeepBadge: "保留聯絡人以允許存取助理",
            .personCardReachDisabledBadge: "助理存取已關閉",
            .personCardReachBlockedBadge: "已封鎖存取助理",
            .personCardReachToggleLabel: "允許傳訊息給我的助理",
            .personCardReachCapDetail: "本月上限 %1$@",
            .personCardBlockAssistantAction: "封鎖存取助理",
            .personCardBlockContactAction: "封鎖聯絡人",
            .personCardUnblockAction: "解除封鎖",
            .blockAssistantConfirmTitle: "封鎖 %1$@ 存取你的助理？",
            .blockAssistantConfirmBody: "%1$@ 將無法再傳訊息給此助理，目前與助理的對話也會關閉。對方不會收到被封鎖的通知。",
            .blockAllAssistantsOption: "同時封鎖存取我的所有助理",
            .blockContactConfirmTitle: "封鎖 %1$@？",
            .blockContactConfirmBody: "%1$@ 將無法傳訊息給你或你的助理，且不會收到被封鎖的通知。",
            .blockConfirmAction: "封鎖",
            .blockingAction: "正在封鎖…",
            .blockSuccessToast: "已封鎖 %1$@ 存取你的助理。",
            .blockAllSuccessToast: "已封鎖 %1$@ 存取你的所有助理。",
            .blockContactSuccessToast: "已封鎖 %1$@。",
            .unblockConfirmTitle: "解除封鎖 %1$@？",
            .unblockConfirmBody: "將解除對 %1$@ 的封鎖，對方可依據你目前的存取設定聯絡你的助理。",
            .unblockContactConfirmBody: "%1$@ 將可以再次傳訊息給你，並在你的存取設定允許時聯絡你的助理。",
            .unblockConfirmAction: "解除封鎖",
            .unblockSuccessToast: "已解除封鎖 %1$@。",
            .blockActionError: "暫時無法更新封鎖狀態，請再試一次。",
            .visitorMessageAssistantAction: "傳訊息給對方的助理",
            .visitorStartingChat: "正在開始對話…",
            .visitorPreparingTitle: "正在準備對話…",
            .visitorPreparingBody: "正在準備與此助理的對話，你的第一則訊息很快就會送達。",
            .visitorRefusalUnavailable: "此助理目前不接受訊息。",
            .visitorRefusalTryLater: "此助理目前無法接收新訊息，請稍後再試。",
            .visitorRateLimited: "你近期發起了較多助理對話，請稍後再試。",
            .policySectionTitle: "誰可以傳訊息給此助理",
            .policySectionSubtitle: "選擇誰可以與你的助理發起對話。你隨時可以變更。",
            .policyModeOnlyMeLabel: "僅限自己",
            .policyModeOnlyMeHelp: "已關閉 — 只有你可以傳訊息給此助理。",
            .policyModeSavedContactsLabel: "已儲存的聯絡人（預設）",
            .policyModeSavedContactsHelp: "已儲存的聯絡人和你允許的朋友可以在你的每月上限內傳訊息給此助理。",
            .policyModeAnyoneRequestsLabel: "擁有連結的人（需我核准）",
            .policyModeAnyoneRequestsHelp: "擁有連結的人均可發起對話請求。經你核准後，助理才會僅依據你的公開簡介進行回覆。",
            .policyModeAnyoneOpenLabel: "擁有連結的任何人",
            .policyModeAnyoneOpenHelp: "擁有連結的任何人都可以立即與助理對話，回覆僅依據你的公開簡介並受每月上限約束。",
            .policyAnyoneDisclosure: "外部訪客只能看到基於你公開簡介的回覆，費用在每月訪客上限內從你的預付 Proton 扣除。",
            .policyDiscoverableToggleLabel: "在 Atum 目錄中顯示",
            .policyDiscoverableToggleHelp: "允許他人在搜尋 Atum 時找到此助理。",
            .policyDiscoverableUnavailableNote: "目錄顯示功能目前無法使用。",
            .policyStrangerPoolCapLabel: "外部訪客每月上限",
            .policyStrangerPoolCapHelp: "涵蓋每月向非聯絡人訪客傳送的所有回覆，從你的預付 Proton 中支付。",
            .policyStrangerMaxVisitorsLabel: "每月最多新訪客數",
            .policySaveAction: "儲存存取設定",
            .policySavedToast: "助理存取設定已更新。",
            .policySaveError: "暫時無法更新存取設定，請再試一次。",
            .strangersSectionTitle: "外部訪客",
            .strangersPendingHeading: "等待核准",
            .strangersActiveHeading: "活躍訪客",
            .strangersBlockedHeading: "已封鎖的訪客",
            .strangersEmptyTitle: "目前沒有外部訪客",
            .strangersEmptyBody: "非聯絡人中傳訊息給你的助理的人會顯示在這裡。",
            .strangersApproveAction: "核准",
            .strangersApproveHint: "允許對方僅基於你的公開簡介與助理對話。",
            .strangersPromoteAction: "轉為朋友",
            .strangersPromoteConfirmTitle: "將 %1$@ 轉為朋友？",
            .strangersPromoteConfirmBody: "%1$@ 將從公開簡介訪客切換為朋友權限，並擁有獨立的每月上限。",
            .strangersPromoteConfirmAction: "轉為朋友",
            .strangersDeclineAction: "拒絕",
            .strangersPauseAction: "暫停",
            .strangersResumeAction: "恢復",
            .strangersApprovedToast: "已核准 %1$@ 與你的助理對話。",
            .strangersPromotedToast: "已將 %1$@ 轉為朋友。",
            .strangersActionError: "暫時無法更新此訪客狀態，請再試一次。",
            .strangerChatBanner: "你正在與 %1$@ 的助理對話。回覆僅基於對方的公開簡介。",
            .strangerPendingBanner: "正在等待擁有者核准你的對話請求。核准後即可收到回覆。",
            .strangerSafetyMenuAction: "檢舉或封鎖",
            .strangerReportSheetTitle: "檢舉、封鎖或離開",
            .strangerReportSheetSubtitle: "如果此對話涉及濫用、垃圾訊息或不安全內容，請告訴我們。你也可以隨時封鎖或離開。",
            .strangerReportReasonSpam: "垃圾訊息或騷擾訊息",
            .strangerReportReasonHarassment: "騷擾或濫用",
            .strangerReportReasonImpersonation: "冒充他人或誤導身分",
            .strangerReportReasonOther: "其他原因",
            .strangerReportPrivacyNote: "當你檢舉或封鎖對方時，Atum 不會通知對方。",
            .strangerReportSubmitAction: "送出檢舉",
            .strangerReportAndLeaveAction: "檢舉並離開對話",
            .strangerReportAndBlockAction: "檢舉、封鎖並離開",
            .strangerLeaveAction: "離開對話",
            .strangerReportSuccessToast: "檢舉已送出。感謝你協助維護 Atum 的安全。",
            .strangerReportError: "暫時無法送出檢舉，請再試一次。",
            .ownerEmergencyStopBannerTitle: "助理訊息接收已暫時暫停",
            .ownerEmergencyStopBannerBody: "為保護帳號或服務安全，目前已暫停向聯絡人或外部訪客傳送新回覆。你的設定已保留，仍可隨時管理或封鎖他人。",
            .ownerPausedNoticeTitle: "助理存取已暫停",
            .ownerPausedNoticeBody: "你的助理目前不接受來自聯絡人或外部訪客的新訊息。準備好後隨時可以重新開啟存取。",
            .visitorPausedNotice: "此對話已暫停，目前不接受新訊息。",
            .visitorTemporarilyUnavailableNotice: "此助理暫時無法回覆，請稍後再試。",
        ],
    ]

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
