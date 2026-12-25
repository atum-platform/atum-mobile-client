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

@available(macOS 14.0, *)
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

@available(macOS 14.0, *)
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

/// `REQ-A-TALKS-TO-B-BOT-INITIATOR-01` Slice B: the Personal Contacts card's
/// "Message assistant" action, kept free of SwiftUI so its gating, double-tap
/// guard and late-result fence are unit tested.
///
/// One attempt runs at a time. Every attempt carries a ticket; switching
/// contact, dismissing the card or an account change calls `reset()`, after
/// which a late answer for the old ticket is dropped silently.
public struct ContactAssistantInitiatorFlow: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case idle
        /// Waiting for the server to start (or reuse) the chat.
        case opening
        /// The server answered; the chat is still arriving on this phone.
        case preparing
        /// A calm, non-technical refusal is shown (never `.cancelled`).
        case failed(PublicAgentStartFailure)
    }

    public struct Ticket: Equatable, Sendable {
        public let subject: String
        fileprivate let attempt: UInt64
    }

    public enum Settlement: Equatable, Sendable {
        /// Close the card and open this room.
        case open(roomID: String)
        /// Show `errorMessage(locale:)` inline; the card stays open.
        case showError
        /// Stale ticket, another contact, or cancelled: do nothing.
        case ignored
    }

    public private(set) var phase: Phase = .idle
    private var attempt: UInt64 = 0
    private var inFlight: Ticket?

    public init() {}

    /// Only a saved contact who is an Atum person (a valid human Matrix ID that
    /// is not the signed-in account) and only when the shell wired the action.
    public static func isOffered(subject: String, ownUserID: String?, isSavedContact: Bool,
                                 subjectUnavailable: Bool, hasAction: Bool) -> Bool {
        guard hasAction, isSavedContact, !subjectUnavailable,
              let ownUserID, !ownUserID.isEmpty, subject != ownUserID,
              (try? PublicAgentStartRequest(ownerMxid: subject)) != nil else { return false }
        return true
    }

    public var isInFlight: Bool { inFlight != nil }

    /// Starts an attempt for `subject`; nil while one is already running.
    public mutating func begin(subject: String) -> Ticket? {
        guard inFlight == nil else { return nil }
        attempt &+= 1
        let ticket = Ticket(subject: subject, attempt: attempt)
        inFlight = ticket
        phase = .opening
        return ticket
    }

    /// The server answered for `ticket`; the room is still on its way.
    public mutating func accepted(_ ticket: Ticket) {
        guard inFlight == ticket else { return }
        phase = .preparing
    }

    /// Settles `ticket`. A ticket that is no longer current, a card now
    /// showing another person, and `.cancelled` all leave the card quiet.
    public mutating func settle(_ result: PublicAgentStartResult, ticket: Ticket,
                                currentSubject: String) -> Settlement {
        guard inFlight == ticket else { return .ignored }
        inFlight = nil
        guard ticket.subject == currentSubject else {
            phase = .idle
            return .ignored
        }
        switch result {
        case let .started(response):
            phase = .idle
            return .open(roomID: response.room)
        case .failed(.cancelled):
            phase = .idle
            return .ignored
        case let .failed(failure):
            phase = .failed(failure)
            return .showError
        }
    }

    /// Contact switched, card dismissed or account changed: drops any
    /// attempt in flight and any error shown.
    public mutating func reset() {
        attempt &+= 1
        inFlight = nil
        phase = .idle
    }

    /// The in-flight line ("Opening…" / "Getting … ready…"), nil otherwise.
    public var statusKey: ContactAssistantInitiatorCopy.Key? {
        switch phase {
        case .opening: return .openingAssistantChat
        case .preparing: return .preparingAssistantChat
        case .idle, .failed: return nil
        }
    }

    /// The refusal's copy key, nil unless a refusal is shown.
    public var errorKey: ContactAssistantInitiatorCopy.Key? {
        guard case let .failed(failure) = phase else { return nil }
        return failure.copyKey
    }

    public func errorMessage(locale: String) -> String? {
        errorKey.map { ContactAssistantInitiatorCopy.text($0, locale: locale) }
    }
}
