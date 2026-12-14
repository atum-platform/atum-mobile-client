import AtumChat
import Foundation

// Lossless adapter mapping `AtumNativeAPI` assistant-reachability wire & store
// types onto pure `AssistantReachabilityPresentation` mirror types in `AtumChat`.

public extension AssistantReachabilityPresentation.AudienceMode {
    init(_ mode: AssistantAudienceMode) {
        switch mode {
        case .onlyMe: self = .onlyMe
        case .friends: self = .friends
        case .anyoneRequests: self = .anyoneRequests
        case .anyoneFrontDesk: self = .anyoneFrontDesk
        }
    }
}

public extension AssistantReachabilityPresentation.StrangerSessionState {
    init(_ state: AssistantStrangerSessionState) {
        switch state {
        case .pendingApproval: self = .pendingApproval
        case .active: self = .active
        case .paused: self = .paused
        case .blocked: self = .blocked
        case .promotedGuest: self = .promotedGuest
        }
    }
}

public extension AssistantReachabilityPresentation.SafetyReportReason {
    init(_ reason: AssistantSafetyReportReason) {
        switch reason {
        case .spam: self = .spam
        case .harassment: self = .harassment
        case .impersonation: self = .impersonation
        case .other: self = .other
        }
    }
}

public extension AssistantReachabilityPresentation.PolicySnapshot {
    init(_ policy: AssistantAccessPolicy) {
        self.init(
            audienceMode: AssistantReachabilityPresentation.AudienceMode(policy.audienceMode),
            publicDiscoverable: policy.publicDiscoverable,
            fundingReady: policy.fundingReady,
            contactsReachSupported: policy.contactsReachSupported,
            contactsReach: policy.contactsReach,
            contactMonthlyMicroUsd: policy.contactMonthlyMicroUsd,
            contactsMonthlyBudgetMicroUsd: policy.contactsMonthlyBudgetMicroUsd,
            contactsAllocatedMicroUsd: policy.contactsAllocatedMicroUsd,
            contactsSpendMicroUsd: policy.contactsSpendMicroUsd,
            strangerMonthlyMicroUsd: policy.strangerMonthlyMicroUsd,
            strangerDailyTurns: policy.strangerDailyTurns,
            strangerMaxMonthlyVisitors: policy.strangerMaxMonthlyVisitors
        )
    }
}

public extension AssistantReachabilityPresentation.StrangerItem {
    init(_ session: AssistantStrangerSession) {
        self.init(
            id: session.id.rawValue,
            visitorMxid: session.visitorMxid,
            visitorDisplayName: session.visitorDisplayName,
            roomID: session.room,
            state: AssistantReachabilityPresentation.StrangerSessionState(session.state),
            introNote: session.introNote
        )
    }
}

public extension AssistantReachabilityPresentation.LoadStatus {
    init(_ state: AssistantReachabilityStore.PolicyState) {
        switch state {
        case .idle: self = .idle
        case .loading: self = .loading
        case .loaded: self = .loaded
        case .disabled: self = .disabled
        case .unavailable: self = .unavailable
        case .failed: self = .failed
        }
    }
}

public extension AssistantReachabilityPresentation.RefusalReason {
    init?(_ failure: AssistantReachabilityFailure) {
        switch failure {
        case .cancelled, .mutationInFlight, .unbound:
            return nil
        case .invalid:
            self = .invalid
        case let .validation(validationError):
            switch validationError {
            case .contactCapExceedsMonthlyBudget:
                self = .capExceedsBudget
            case let .contactsBudgetBelowAllocated(allocated):
                self = .budgetBelowAllocated(allocatedMicroUsd: allocated)
            default:
                self = .invalid
            }
        case .unauthenticated:
            self = .unauthenticated
        case .disabled:
            self = .disabled
        case .denied:
            self = .denied
        case .publicDiscoveryUnavailable:
            self = .publicDiscoveryUnavailable
        case .publicAgentUnavailable:
            self = .visitorPublicAgentUnavailable
        case .friendsOnly:
            self = .visitorFriendsOnly
        case .notFound, .conflict:
            self = .conflict
        case .fundingRequired:
            self = .fundingRequired
        case .strangerFundingRequired:
            self = .strangerFundingRequired
        case .assistantNotReady:
            self = .assistantNotReady
        case .paymentSelectionRequired:
            self = .paymentSelectionRequired
        case let .budgetBelowAllocated(allocated):
            self = .budgetBelowAllocated(allocatedMicroUsd: allocated)
        case .contactsBudgetExhausted:
            self = .visitorContactsBudgetExhausted
        case .publicAgentVisitorCap:
            self = .visitorCapExhausted
        case .rateLimited:
            self = .visitorRateLimited
        case .unavailable:
            self = .unavailable
        case .transportUnavailable, .invalidResponse:
            self = .transportUnavailable
        }
    }
}

public extension AssistantReachabilityStore {
    var presentationReachSection: AssistantReachabilityPresentation.ReachSectionPhase {
        AssistantReachabilityPresentation.reachSection(
            status: AssistantReachabilityPresentation.LoadStatus(policyState),
            policy: policy.map(AssistantReachabilityPresentation.PolicySnapshot.init),
            isStale: isPolicyStale
        )
    }

    var presentationStrangersSections: AssistantReachabilityPresentation.StrangersQueueSections {
        // Unblocking does not reopen a closed room. Historical blocked sessions
        // alone are not evidence that a visitor is still blocked.
        let items = (strangersSnapshot?.sessions ?? []).filter {
            $0.state != .blocked || hasActiveVisitorBlock($0.visitorMxid)
        }.map(AssistantReachabilityPresentation.StrangerItem.init)
        return AssistantReachabilityPresentation.groupStrangers(items)
    }
}

public extension PublicAgentStartFailure {
    /// Maps a typed contact-assistant initiator failure onto a locked,
    /// non-technical 5-locale copy key. Returns `nil` for `.cancelled`
    /// (caller dismissed or account scope changed).
    var copyKey: ContactAssistantInitiatorCopy.Key? {
        switch self {
        case .cancelled:
            return nil
        case .unauthorized:
            return .errorSignInRequired
        case .notAllowed:
            return .errorNotAllowed
        case .noAssistantAvailable:
            return .errorNoAssistantAvailable
        case .rateLimited:
            return .errorRateLimited
        case .invalidOwnerMxid, .unavailable, .network, .malformed:
            return .errorUnavailable
        }
    }

    /// Resolves the localized non-technical refusal message for UI display,
    /// returning `nil` when `.cancelled`.
    func localizedMessage(locale: String) -> String? {
        copyKey.map { ContactAssistantInitiatorCopy.text($0, locale: locale) }
    }
}
