import AtumChat
import Foundation

// REQ-AGENT-INCOGNITO-01 C2b: maps the C2a core (`ChatMemoryRoom`,
// `ChatMemoryStore`, toggle outcomes, send holds) onto the pure
// `ChatMemoryPresentation` mirror types in AtumChat. One-to-one and lossless
// for everything the UI shows; no state, no copy.

public extension ChatMemoryPresentation.Snapshot {
    init(_ room: ChatMemoryRoom) {
        self.init(roomID: room.roomId,
                  eligible: room.eligible,
                  state: ChatMemoryPresentation.RoomState(room.state),
                  enforcement: room.enforcement == .confirmed ? .confirmed : .applying,
                  capabilityEnforced: room.capability.enforced,
                  generation: room.generation,
                  resumedAtMs: room.resumedAtMs,
                  knowledgeBase: ChatMemoryPresentation.KnowledgeBase(room.knowledgeBase))
    }
}

public extension ChatMemoryPresentation.RoomState {
    init(_ state: ChatMemoryRoomState) {
        switch state {
        case .included: self = .included
        case .excluded: self = .excluded
        case .resuming: self = .resuming
        }
    }
}

public extension ChatMemoryPresentation.KnowledgeBase {
    init(_ state: ChatMemoryKnowledgeBaseState) {
        switch state {
        case .none: self = .none
        case .reconciling: self = .reconciling
        case .purged: self = .purged
        }
    }
}

public extension ChatMemoryPresentation.IneligibleReason {
    init(_ reason: ChatMemoryIneligibleReason) {
        switch reason {
        case .noVerifiedBinding: self = .noVerifiedBinding
        case .companyCosRoom: self = .companyCosRoom
        case .companyRoom: self = .companyRoom
        case .notPersonalAssistantRoom: self = .notPersonalAssistantRoom
        case .roomTombstoned: self = .roomTombstoned
        case .controlsRoom: self = .controlsRoom
        case .notJoined: self = .notJoined
        }
    }
}

public extension ChatMemoryPresentation.DisplayState {
    init(_ state: ChatMemoryDisplayState) {
        switch state {
        case .unknown: self = .unknown
        case .off: self = .off
        case .turningOn: self = .turningOn
        case .on: self = .on
        case .turningOff: self = .turningOff
        case .refused: self = .refused
        case let .ineligible(reason): self = .ineligible(ChatMemoryPresentation.IneligibleReason(reason))
        }
    }
}

public extension ChatMemoryPresentation.ErrorCode {
    /// `nil` for a cancelled request (nothing to say).
    init?(_ failure: ChatMemoryFailure) {
        switch failure {
        case .invalidRequest: self = .invalid
        case .unauthorized: self = .unauthorized
        case .notOwnerRoom: self = .notOwnerRoom
        case .generationConflict: self = .generationConflict
        case .enforcementUnavailable: self = .enforcementUnavailable
        case .ineligible: self = .ineligible
        case .unavailable: self = .unavailable
        case .unknown: self = .networkUnknown
        case .cancelled: return nil
        }
    }
}

public extension ChatMemoryPresentation.ToggleResult {
    /// `displayState` is the store's state for the room after the outcome
    /// was applied, so "applied" reports what the owner now sees.
    init(_ outcome: ChatMemoryToggleOutcome, displayState: ChatMemoryDisplayState) {
        switch outcome {
        case .applied:
            self = .applied(ChatMemoryPresentation.DisplayState(displayState))
        case .conflict:
            self = .conflict
        case let .refused(reason):
            self = .error(reason == .notOwnerRoom ? .notOwnerRoom : .enforcementUnavailable)
        case let .ineligible(reason, _):
            self = .ineligible(ChatMemoryPresentation.IneligibleReason(reason))
        case .unknown:
            self = .error(.networkUnknown)
        case let .failed(failure):
            switch failure {
            case .cancelled: self = .cancelled
            case .generationConflict: self = .conflict
            case let .ineligible(reason, _): self = .ineligible(ChatMemoryPresentation.IneligibleReason(reason))
            default: self = ChatMemoryPresentation.ErrorCode(failure).map { .error($0) } ?? .cancelled
            }
        }
    }
}

public extension ChatMemoryPresentation.HoldReason {
    /// `turningOn` is the direction of the toggle in flight, when there is one.
    init(_ reason: ChatMemorySendHoldReason, turningOn: Bool?) {
        switch reason {
        case .accountChanged: self = .accountChanged
        case .invalidRoomID: self = .invalidRoomID
        case .invalidIntendedGeneration: self = .invalidIntendedGeneration
        case .toggleInFlight: self = .toggleInFlight(turningOn: turningOn ?? true)
        case let .ineligible(code): self = .ineligible(ChatMemoryPresentation.IneligibleReason(code))
        case .resuming: self = .resuming
        case .included: self = .included
        case .applying: self = .applying
        case .capabilityLost: self = .capabilityLost
        case let .generationChanged(_, actual): self = .generationChanged(current: actual)
        case .unauthorized: self = .unauthorized
        case .notOwnerRoom: self = .notOwnerRoom
        case .unavailable: self = .unavailable
        case .unknown: self = .unknown
        }
    }
}

@available(macOS 14.0, *)
public extension ChatMemoryStore {
    /// The display input for `roomID` under the active account. Display only;
    /// never send authority.
    func presentationInput(for roomID: String) -> ChatMemoryPresentation.Input {
        ChatMemoryPresentation.Input(
            displayState: ChatMemoryPresentation.DisplayState(displayState(for: roomID)),
            snapshot: roomSnapshot(for: roomID).map(ChatMemoryPresentation.Snapshot.init),
            inFlightTurningOn: inFlightToggle(for: roomID)?.excluded,
            hasPendingReplay: pendingReplay(for: roomID) != nil)
    }

    /// The status block. Its badge verdict equals the store's: `displayState`
    /// is `on` only with no toggle in flight, no override, and a snapshot
    /// meeting all four parts (`presentsProtectedBadge` checks both anyway).
    func presentationStatus(for roomID: String) -> ChatMemoryPresentation.Status {
        ChatMemoryPresentation.status(presentationInput(for: roomID))
    }

    /// The header pill: the presentation rule and the store's rule must agree.
    func presentsProtectedBadge(for roomID: String) -> Bool {
        showsProtectedBadge(for: roomID) && ChatMemoryPresentation.showsProtectedBadge(presentationInput(for: roomID))
    }
}
