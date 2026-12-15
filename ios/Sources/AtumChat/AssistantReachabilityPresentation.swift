import Foundation

/// Pure presentation layer for `REQ-AGENT-DEFAULT-REACHABILITY-01` &
/// `REQ-CONTACTS-AUTO-SIGNUP-01` Wave `W4` (`M3a`).
///
/// Sits in `AtumChat` with zero SwiftUI, UIKit, or wire imports. Every user-facing
/// string resolves exclusively through `ContactsDiscoveryReachPendingCopy.Key`
/// (`src.matrix.contacts-discovery-reach-copy.copies.*`) so Desktop (`D0`–`D3`)
/// and Mobile (`M1`–`M3`) stay 1:1 across all five locales.
public enum AssistantReachabilityPresentation {
    public typealias Copy = ContactsDiscoveryReachPendingCopy
    public typealias Key = ContactsDiscoveryReachPendingCopy.Key
    public typealias Argument = ContactsDiscoveryReachPendingCopy.Argument

    /// Owner Decision OD-6 defaults: US$0.50 per contact, US$10 total per month.
    public static let defaultContactCapMicroUsd: Int64 = 500_000
    public static let defaultMonthlyBudgetMicroUsd: Int64 = 10_000_000
    public static let defaultContactCapDisplay = "US$0.50"
    public static let defaultMonthlyBudgetDisplay = "US$10"

    // MARK: - Copy Line

    public struct CopyLine: Equatable, Hashable, Sendable {
        public let key: Key
        public let arguments: [Argument]

        public init(_ key: Key, arguments: [Argument] = []) {
            self.key = key
            self.arguments = arguments
        }

        public func resolve(locale: String) -> String {
            Copy.text(key, locale: locale, arguments: arguments)
        }

        public func resolve(
            locale: String,
            exported: (_ exportKey: String, _ arguments: [Argument]) -> String?
        ) -> String {
            Copy.text(key, locale: locale, arguments: arguments, exported: exported)
        }
    }

    // MARK: - Mirror Types

    public enum AudienceMode: String, CaseIterable, Equatable, Hashable, Sendable {
        case onlyMe = "only_me"
        case friends = "friends"
        case anyoneRequests = "anyone_requests"
        case anyoneFrontDesk = "anyone_front_desk"

        public var allowsOutsideVisitors: Bool {
            self == .anyoneRequests || self == .anyoneFrontDesk
        }
    }

    public enum StrangerSessionState: String, CaseIterable, Equatable, Hashable, Sendable {
        case pendingApproval = "pending_approval"
        case active = "active"
        case paused = "paused"
        case blocked = "blocked"
        case promotedGuest = "promoted_guest"
    }

    public enum SafetyReportReason: String, CaseIterable, Equatable, Hashable, Sendable {
        case spam
        case harassment
        case impersonation
        case other
    }

    public enum LoadStatus: Equatable, Hashable, Sendable {
        case idle
        case loading
        case loaded
        case disabled
        case unavailable
        case failed
    }

    public enum RefusalReason: Equatable, Hashable, Sendable {
        case invalid
        case unauthenticated
        case disabled
        case denied
        case publicDiscoveryUnavailable
        case conflict
        case fundingRequired
        case strangerFundingRequired
        case assistantNotReady
        case paymentSelectionRequired
        case budgetBelowAllocated(allocatedMicroUsd: Int64?)
        case capExceedsBudget
        case unavailable
        case transportUnavailable
        // Visitor-facing refusals (collapsed to neutral privacy-preserving copy)
        case visitorPublicAgentUnavailable
        case visitorFriendsOnly
        case visitorContactsBudgetExhausted
        case visitorCapExhausted
        case visitorRateLimited
        case visitorPaused
        case visitorUnavailable
    }

    public struct PolicySnapshot: Equatable, Hashable, Sendable {
        public let audienceMode: AudienceMode
        public let publicDiscoverable: Bool
        public let fundingReady: Bool
        public let contactsReachSupported: Bool
        public let contactsReach: Bool
        public let contactMonthlyMicroUsd: Int64
        public let contactsMonthlyBudgetMicroUsd: Int64
        public let contactsAllocatedMicroUsd: Int64
        public let contactsSpendMicroUsd: Int64
        public let strangerMonthlyMicroUsd: Int64
        public let strangerDailyTurns: Int
        public let strangerMaxMonthlyVisitors: Int

        public var effectiveContactsReach: Bool {
            contactsReachSupported && contactsReach && audienceMode != .onlyMe
        }

        public init(audienceMode: AudienceMode,
                    publicDiscoverable: Bool,
                    fundingReady: Bool,
                    contactsReachSupported: Bool,
                    contactsReach: Bool,
                    contactMonthlyMicroUsd: Int64,
                    contactsMonthlyBudgetMicroUsd: Int64,
                    contactsAllocatedMicroUsd: Int64,
                    contactsSpendMicroUsd: Int64,
                    strangerMonthlyMicroUsd: Int64,
                    strangerDailyTurns: Int,
                    strangerMaxMonthlyVisitors: Int) {
            self.audienceMode = audienceMode
            self.publicDiscoverable = publicDiscoverable
            self.fundingReady = fundingReady
            self.contactsReachSupported = contactsReachSupported
            self.contactsReach = contactsReachSupported ? contactsReach : false
            self.contactMonthlyMicroUsd = contactMonthlyMicroUsd
            self.contactsMonthlyBudgetMicroUsd = contactsMonthlyBudgetMicroUsd
            self.contactsAllocatedMicroUsd = contactsAllocatedMicroUsd
            self.contactsSpendMicroUsd = contactsSpendMicroUsd
            self.strangerMonthlyMicroUsd = strangerMonthlyMicroUsd
            self.strangerDailyTurns = strangerDailyTurns
            self.strangerMaxMonthlyVisitors = strangerMaxMonthlyVisitors
        }
    }

    public struct StrangerItem: Equatable, Hashable, Sendable {
        public let id: String
        public let visitorMxid: String
        public let visitorDisplayName: String
        public let roomID: String
        public let state: StrangerSessionState
        public let introNote: String?

        public init(id: String,
                    visitorMxid: String,
                    visitorDisplayName: String,
                    roomID: String,
                    state: StrangerSessionState,
                    introNote: String? = nil) {
            self.id = id
            self.visitorMxid = visitorMxid
            self.visitorDisplayName = visitorDisplayName
            self.roomID = roomID
            self.state = state
            self.introNote = introNote
        }
    }

    // MARK: - Micro-USD Formatting (OD-6)

    /// Formats micro-USD (`1_000_000 == US$1`) matching the locked OD-6 copy
    /// style (`US$0.50`, `US$10`, `US$1.25`, `US$0`). Never uses floating-point
    /// arithmetic.
    public static func formatMicroUSD(_ microUsd: Int64) -> String {
        let clamped = max(0, microUsd)
        let whole = clamped / 1_000_000
        let remainder = clamped % 1_000_000
        if remainder == 0 {
            return "US$\(whole)"
        }
        // Standard cents when exact to 0.01 USD (e.g. 500_000 -> US$0.50).
        if remainder % 10_000 == 0 {
            let cents = remainder / 10_000
            let padded = cents < 10 ? "0\(cents)" : "\(cents)"
            return "US$\(whole).\(padded)"
        }
        // Sub-cent micro-USD: exact up to 6 fractional digits with trailing zeros trimmed.
        var frac = String(remainder)
        if frac.count < 6 {
            frac = String(repeating: "0", count: 6 - frac.count) + frac
        }
        while frac.count > 2 && frac.hasSuffix("0") {
            frac.removeLast()
        }
        return "US$\(whole).\(frac)"
    }

    // MARK: - Reachability Settings & Confirmations (Track 2A)

    public enum ReachSectionPhase: Equatable, Sendable {
        /// Server route disabled (`404`/`403`) or reach capability omitted: hide entry point.
        case hidden
        /// Initial load in progress: never claim "On" or "Off".
        case loading
        /// Read failed (`503` / network / error) with no loaded snapshot: show error banner, never "Off".
        case readError(banner: Key)
        /// Loaded authoritative state (with optional stale banner when a refresh failed).
        case ready(ReachSectionModel)
    }

    public struct ReachSectionModel: Equatable, Sendable {
        public let isToggleOn: Bool
        public let sectionTitle: Key
        public let toggleTitle: Key
        public let toggleSubtitle: CopyLine
        public let usageSummary: CopyLine
        public let spendDetail: CopyLine
        public let nonRecyclingNote: Key
        public let defaultsNote: Key
        public let blocklistSummary: Key
        public let staleBanner: Key?
    }

    public static func reachSection(
        status: LoadStatus,
        policy: PolicySnapshot?,
        isStale: Bool = false
    ) -> ReachSectionPhase {
        switch status {
        case .disabled:
            return .hidden
        case .idle, .loading:
            guard let policy else { return .loading }
            return readyReachPhase(policy: policy, isStale: isStale)
        case .unavailable, .failed:
            guard let policy else { return .readError(banner: .reachReadErrorBanner) }
            return readyReachPhase(policy: policy, isStale: true)
        case .loaded:
            guard let policy else { return .readError(banner: .reachReadErrorBanner) }
            return readyReachPhase(policy: policy, isStale: isStale)
        }
    }

    private static func readyReachPhase(policy: PolicySnapshot, isStale: Bool) -> ReachSectionPhase {
        guard policy.contactsReachSupported else { return .hidden }
        let capText = formatMicroUSD(policy.contactMonthlyMicroUsd)
        let budgetText = formatMicroUSD(policy.contactsMonthlyBudgetMicroUsd)
        let allocatedText = formatMicroUSD(policy.contactsAllocatedMicroUsd)
        let spendText = formatMicroUSD(policy.contactsSpendMicroUsd)
        let isOn = policy.effectiveContactsReach
        // Disabling contact reach preserves separate friend and link access.
        let subtitle: CopyLine
        if isOn {
            subtitle = CopyLine(.reachToggleSubtitleOn, arguments: [.text(capText), .text(budgetText)])
        } else {
            switch policy.audienceMode {
            case .onlyMe: subtitle = CopyLine(.reachToggleSubtitleOff)
            case .friends: subtitle = CopyLine(.reachTurnOffConfirmBody)
            case .anyoneRequests, .anyoneFrontDesk: subtitle = CopyLine(policyModeOption(policy.audienceMode).help)
            }
        }
        return .ready(ReachSectionModel(
            isToggleOn: isOn,
            sectionTitle: .reachSectionTitle,
            toggleTitle: .reachToggleTitle,
            toggleSubtitle: subtitle,
            usageSummary: CopyLine(.reachMonthlyUsageSummary, arguments: [.text(allocatedText), .text(budgetText)]),
            spendDetail: CopyLine(.reachMonthlySpendDetail, arguments: [.text(spendText), .text(budgetText)]),
            nonRecyclingNote: .reachNonRecyclingNote,
            defaultsNote: .reachDefaultsNote,
            blocklistSummary: .reachBlocklistSummary,
            staleBanner: isStale ? .reachReadErrorBanner : nil
        ))
    }

    public struct ReachEnableConfirmation: Equatable, Sendable {
        public let title: Key
        public let budgetLine: CopyLine
        public let billingLine: Key
        public let friendsLine: Key
        public let inviteKeepLine: Key
        public let visibilityLine: Key
        public let confirmAction: Key
        public let confirmingAction: Key
    }

    /// Explicit confirmation model required before enabling contact reachability (§6.8).
    public static func reachEnableConfirmation(
        perContactCapMicroUsd: Int64 = defaultContactCapMicroUsd,
        monthlyBudgetMicroUsd: Int64 = defaultMonthlyBudgetMicroUsd
    ) -> ReachEnableConfirmation {
        let capText = formatMicroUSD(perContactCapMicroUsd)
        let budgetText = formatMicroUSD(monthlyBudgetMicroUsd)
        return ReachEnableConfirmation(
            title: .reachConfirmTitle,
            budgetLine: CopyLine(.reachConfirmBudgetLine, arguments: [.text(capText), .text(budgetText)]),
            billingLine: .reachConfirmBillingLine,
            friendsLine: .reachConfirmFriendsLine,
            inviteKeepLine: .reachConfirmInviteKeepLine,
            visibilityLine: .reachConfirmVisibilityLine,
            confirmAction: .reachConfirmAction,
            confirmingAction: .reachTurningOnAction
        )
    }

    public struct ReachDisableConfirmation: Equatable, Sendable {
        public let title: Key
        public let body: Key
        public let confirmAction: Key
    }

    public static func reachDisableConfirmation() -> ReachDisableConfirmation {
        ReachDisableConfirmation(
            title: .reachTurnOffConfirmTitle,
            body: .reachTurnOffConfirmBody,
            confirmAction: .reachTurnOffConfirmAction
        )
    }

    public static func saveScreenReachDisclosure(personName: String, effectiveReachOn: Bool) -> CopyLine? {
        guard effectiveReachOn else { return nil }
        return CopyLine(.saveScreenReachDisclosure, arguments: [.text(personName)])
    }

    // MARK: - Person Card Reach & Block Presentation (Track 2A §3B)

    public enum PersonCardReachBadge: Equatable, Sendable {
        case blocked
        case needsKeep
        case allowed
        case disabled

        public var copyKey: Key {
            switch self {
            case .blocked: return .personCardReachBlockedBadge
            case .needsKeep: return .personCardReachNeedsKeepBadge
            case .allowed: return .personCardReachAllowedBadge
            case .disabled: return .personCardReachDisabledBadge
            }
        }
    }

    public static func personCardReachBadge(
        isBlocked: Bool,
        isInviteOrigin: Bool,
        effectiveReachOn: Bool
    ) -> PersonCardReachBadge {
        if isBlocked { return .blocked }
        if isInviteOrigin { return .needsKeep }
        return effectiveReachOn ? .allowed : .disabled
    }

    public struct BlockConfirmation: Equatable, Sendable {
        public let title: CopyLine
        public let body: CopyLine
        public let blockAllAssistantsOption: Key
        public let confirmAction: Key
        public let blockingAction: Key
    }

    public static func blockAssistantConfirmation(personName: String) -> BlockConfirmation {
        BlockConfirmation(
            title: CopyLine(.blockAssistantConfirmTitle, arguments: [.text(personName)]),
            body: CopyLine(.blockAssistantConfirmBody, arguments: [.text(personName)]),
            blockAllAssistantsOption: .blockAllAssistantsOption,
            confirmAction: .blockConfirmAction,
            blockingAction: .blockingAction
        )
    }

    public struct UnblockConfirmation: Equatable, Sendable {
        public let title: CopyLine
        public let body: CopyLine
        public let confirmAction: Key
    }

    public static func unblockAssistantConfirmation(personName: String) -> UnblockConfirmation {
        UnblockConfirmation(
            title: CopyLine(.unblockConfirmTitle, arguments: [.text(personName)]),
            body: CopyLine(.unblockConfirmBody, arguments: [.text(personName)]),
            confirmAction: .unblockConfirmAction
        )
    }

    public static func blockSuccessToast(personName: String, blockAllAssistants: Bool) -> CopyLine {
        CopyLine(blockAllAssistants ? .blockAllSuccessToast : .blockSuccessToast, arguments: [.text(personName)])
    }

    public static func unblockSuccessToast(personName: String) -> CopyLine {
        CopyLine(.unblockSuccessToast, arguments: [.text(personName)])
    }

    // MARK: - Access Policy Selector (Track 2B §4A)

    public struct PolicyModeOption: Equatable, Sendable {
        public let mode: AudienceMode
        public let label: Key
        public let help: Key
    }

    public static func policyModeOption(_ mode: AudienceMode) -> PolicyModeOption {
        switch mode {
        case .onlyMe:
            return PolicyModeOption(mode: mode, label: .policyModeOnlyMeLabel, help: .policyModeOnlyMeHelp)
        case .friends:
            return PolicyModeOption(mode: mode, label: .policyModeSavedContactsLabel, help: .policyModeSavedContactsHelp)
        case .anyoneRequests:
            return PolicyModeOption(mode: mode, label: .policyModeAnyoneRequestsLabel, help: .policyModeAnyoneRequestsHelp)
        case .anyoneFrontDesk:
            return PolicyModeOption(mode: mode, label: .policyModeAnyoneOpenLabel, help: .policyModeAnyoneOpenHelp)
        }
    }

    public static var allPolicyModeOptions: [PolicyModeOption] {
        AudienceMode.allCases.map(policyModeOption)
    }

    public static func showsAnyoneDisclosure(for mode: AudienceMode) -> Bool {
        mode.allowsOutsideVisitors
    }

    public static func canEnableDiscoverable(mode: AudienceMode, discoveryUnavailable: Bool) -> Bool {
        mode != .onlyMe && !discoveryUnavailable
    }

    // MARK: - Owner Refusal Mapping

    /// Maps an owner-facing reachability or policy write refusal onto a locked
    /// jargon-free copy line.
    public static func ownerPolicyError(_ reason: RefusalReason) -> CopyLine {
        switch reason {
        case .fundingRequired, .strangerFundingRequired:
            return CopyLine(.reachErrorFundingRequired)
        case .paymentSelectionRequired:
            return CopyLine(.reachErrorPaymentSelectionRequired)
        case .assistantNotReady:
            return CopyLine(.reachErrorAssistantNotReady)
        case let .budgetBelowAllocated(allocated):
            if let allocated {
                return CopyLine(.reachErrorBudgetBelowAllocated, arguments: [.text(formatMicroUSD(allocated))])
            }
            return CopyLine(.reachErrorUnavailable)
        case .capExceedsBudget:
            return CopyLine(.reachErrorCapAboveBudget)
        case .publicDiscoveryUnavailable:
            return CopyLine(.policyDiscoverableUnavailableNote)
        case .invalid, .unauthenticated, .disabled, .denied, .conflict, .unavailable, .transportUnavailable,
             .visitorPublicAgentUnavailable, .visitorFriendsOnly, .visitorContactsBudgetExhausted,
             .visitorCapExhausted, .visitorRateLimited, .visitorPaused, .visitorUnavailable:
            return CopyLine(.policySaveError)
        }
    }

    /// Maps a contact-reach toggle/ceiling refusal onto a locked copy line.
    public static func ownerReachError(_ reason: RefusalReason) -> CopyLine {
        switch reason {
        case .fundingRequired, .strangerFundingRequired:
            return CopyLine(.reachErrorFundingRequired)
        case .paymentSelectionRequired:
            return CopyLine(.reachErrorPaymentSelectionRequired)
        case .assistantNotReady:
            return CopyLine(.reachErrorAssistantNotReady)
        case let .budgetBelowAllocated(allocated):
            if let allocated {
                return CopyLine(.reachErrorBudgetBelowAllocated, arguments: [.text(formatMicroUSD(allocated))])
            }
            return CopyLine(.reachErrorUnavailable)
        case .capExceedsBudget:
            return CopyLine(.reachErrorCapAboveBudget)
        default:
            return CopyLine(.reachErrorUnavailable)
        }
    }

    public static func blockActionError() -> CopyLine {
        CopyLine(.blockActionError)
    }

    public static func strangerActionError() -> CopyLine {
        CopyLine(.strangersActionError)
    }

    // MARK: - Zero-Enumeration-Leak Visitor Refusal Mapping (§6.8, §10.2 P4)

    /// Maps any visitor-facing start or reach refusal onto strictly uniform,
    /// privacy-preserving copy. Never reveals whether the owner blocked the
    /// visitor, turned off reachability, hasn't tapped Keep, retired the
    /// assistant, or hit a monthly spending ceiling.
    public static func visitorRefusal(_ reason: RefusalReason) -> CopyLine {
        switch reason {
        case .visitorPublicAgentUnavailable, .visitorFriendsOnly, .disabled, .denied:
            return CopyLine(.visitorRefusalUnavailable)
        case .visitorContactsBudgetExhausted, .visitorCapExhausted, .visitorUnavailable,
             .unavailable, .transportUnavailable, .fundingRequired, .strangerFundingRequired,
             .assistantNotReady, .paymentSelectionRequired, .budgetBelowAllocated:
            return CopyLine(.visitorRefusalTryLater)
        case .visitorRateLimited:
            return CopyLine(.visitorRateLimited)
        case .visitorPaused:
            return CopyLine(.visitorPausedNotice)
        case .invalid, .unauthenticated, .publicDiscoveryUnavailable, .conflict, .capExceedsBudget:
            return CopyLine(.visitorTemporarilyUnavailableNotice)
        }
    }

    // MARK: - Strangers Queue Grouping (Track 2B §4B)

    public struct StrangersQueueSections: Equatable, Sendable {
        public let pending: [StrangerItem]
        public let active: [StrangerItem]
        public let blocked: [StrangerItem]

        public var isEmpty: Bool {
            pending.isEmpty && active.isEmpty && blocked.isEmpty
        }
    }

    public static func groupStrangers(_ sessions: [StrangerItem]) -> StrangersQueueSections {
        var pending: [StrangerItem] = []
        var active: [StrangerItem] = []
        var blocked: [StrangerItem] = []
        for item in sessions {
            switch item.state {
            case .pendingApproval:
                pending.append(item)
            case .active, .paused:
                active.append(item)
            case .blocked:
                blocked.append(item)
            case .promotedGuest:
                // Promoted guests belong in the Friends list, not the outside-visitor queue.
                break
            }
        }
        return StrangersQueueSections(pending: pending, active: active, blocked: blocked)
    }

    public struct PromoteConfirmation: Equatable, Sendable {
        public let title: CopyLine
        public let body: CopyLine
        public let confirmAction: Key
    }

    public static func promoteStrangerConfirmation(visitorName: String) -> PromoteConfirmation {
        PromoteConfirmation(
            title: CopyLine(.strangersPromoteConfirmTitle, arguments: [.text(visitorName)]),
            body: CopyLine(.strangersPromoteConfirmBody, arguments: [.text(visitorName)]),
            confirmAction: .strangersPromoteConfirmAction
        )
    }

    // MARK: - App Review 1.2 Report, Block & Leave Sheet (Track 2B §4C)

    public struct SafetyReasonOption: Equatable, Sendable {
        public let reason: SafetyReportReason
        public let label: Key
    }

    public struct SafetySheetModel: Equatable, Sendable {
        public let menuAction: Key
        public let title: Key
        public let subtitle: Key
        public let privacyNote: Key
        public let reasons: [SafetyReasonOption]
        public let submitAction: Key
        public let reportAndLeaveAction: Key
        public let reportBlockAndLeaveAction: Key
        public let leaveAction: Key
        public let successToast: Key
        public let errorMessage: Key
    }

    public static func reportReasonKey(_ reason: SafetyReportReason) -> Key {
        switch reason {
        case .spam: return .strangerReportReasonSpam
        case .harassment: return .strangerReportReasonHarassment
        case .impersonation: return .strangerReportReasonImpersonation
        case .other: return .strangerReportReasonOther
        }
    }

    public static func safetySheetModel() -> SafetySheetModel {
        SafetySheetModel(
            menuAction: .strangerSafetyMenuAction,
            title: .strangerReportSheetTitle,
            subtitle: .strangerReportSheetSubtitle,
            privacyNote: .strangerReportPrivacyNote,
            reasons: SafetyReportReason.allCases.map { SafetyReasonOption(reason: $0, label: reportReasonKey($0)) },
            submitAction: .strangerReportSubmitAction,
            reportAndLeaveAction: .strangerReportAndLeaveAction,
            reportBlockAndLeaveAction: .strangerReportAndBlockAction,
            leaveAction: .strangerLeaveAction,
            successToast: .strangerReportSuccessToast,
            errorMessage: .strangerReportError
        )
    }

    // MARK: - Emergency Stop & Paused Notices (Track 2B §4D)

    public struct NoticeBanner: Equatable, Sendable {
        public let title: Key
        public let body: Key
    }

    public static func ownerEmergencyStopBanner() -> NoticeBanner {
        NoticeBanner(title: .ownerEmergencyStopBannerTitle, body: .ownerEmergencyStopBannerBody)
    }

    public static func ownerPausedNotice() -> NoticeBanner {
        NoticeBanner(title: .ownerPausedNoticeTitle, body: .ownerPausedNoticeBody)
    }
}
