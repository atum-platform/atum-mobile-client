import AtumChat
import Foundation

// REQ-AGENT-INCOGNITO-01 C2b: maps the C2a core (`ChatMemoryRoom`,
// `ChatMemoryStore`, toggle outcomes, send holds) onto the pure
// `ChatMemoryPresentation` mirror types in AtumChat. One-to-one and lossless
// for everything the UI shows. The store owns all room state and authority.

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
    /// Capture what the owner saw before opening a sheet. SwiftUI may reuse
    /// its presentation state across a change of account or conversation.
    func confirmation(for key: ChatMemoryRoomKey, excluded: Bool) -> ChatMemoryConfirmation? {
        guard activeAccountID == key.accountID,
              let room = roomSnapshot(for: key.roomID), room.roomId == key.roomID else { return nil }
        let toggle = presentationStatus(for: key.roomID).toggle
        guard toggle.isEnabled, toggle.isOn != excluded else { return nil }
        return ChatMemoryConfirmation(key: key, generation: room.generation, excluded: excluded)
    }

    func confirm(_ change: ChatMemoryConfirmation, for key: ChatMemoryRoomKey) async -> ChatMemoryToggleOutcome {
        guard confirmation(for: key, excluded: change.excluded) == change else { return .failed(.cancelled) }
        return await setMemoryExcluded(roomID: key.roomID, excluded: change.excluded,
                                       expectedGeneration: change.generation)
    }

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

public struct ChatMemoryConfirmation: Identifiable, Hashable, Sendable {
    public let key: ChatMemoryRoomKey
    public let generation: Int64
    public let excluded: Bool
    public var id: Self { self }
    public var sheet: ChatMemoryPresentation.Sheet {
        excluded ? ChatMemoryPresentation.turnOnSheet : ChatMemoryPresentation.turnOffSheet
    }
}

/// A single decision for the original held draft, shared by the card and alert.
/// The composer receives a checked result, never a raw "send paused" tap.
@available(macOS 14.0, *)
@MainActor
public final class ChatMemoryHeldSend {
    public enum Resolution: Equatable, Sendable {
        case checked(ChatMemorySendAuthorityDecision)
        case sendWithMemoryOn, pauseAgain, signInAgain, cancel
    }

    private let store: ChatMemoryStore
    public let key: ChatMemoryRoomKey
    private let intendedGeneration: Int64
    private let reason: ChatMemorySendHoldReason
    private var consumed = false

    public init(store: ChatMemoryStore, key: ChatMemoryRoomKey, intendedGeneration: Int64,
                reason: ChatMemorySendHoldReason) {
        self.store = store
        self.key = key
        self.intendedGeneration = intendedGeneration
        self.reason = reason
    }

    public var presentation: ChatMemoryPresentation.HoldPresentation {
        guard store.activeAccountID == key.accountID else { return ChatMemoryPresentation.hold(.accountChanged) }
        guard ChatMemoryContract.isCanonicalRoomID(key.roomID) else { return ChatMemoryPresentation.hold(.invalidRoomID) }
        if let toggle = store.inFlightToggle(for: key.roomID) {
            return ChatMemoryPresentation.hold(.toggleInFlight(turningOn: toggle.excluded))
        }
        // A later observation may invalidate a dialog while it is visible.
        // It can only remove choices, never authorize a protected release.
        let state = store.displayState(for: key.roomID)
        switch reason {
        case let .generationChanged(expected, actual):
            // A regressive GET also yields generationChanged. The newer
            // known room may already be resuming or have lost enforcement.
            guard expected == intendedGeneration, actual > expected,
                  store.displayedProtectedGeneration(for: key.roomID) == actual else {
                return ChatMemoryPresentation.hold(.unknown)
            }
        case .included where state != .off, .capabilityLost where state != .refused(.enforcementUnavailable),
             .toggleInFlight:
            return ChatMemoryPresentation.hold(.unknown)
        case let .ineligible(reason) where state != .ineligible(reason):
            return ChatMemoryPresentation.hold(.unknown)
        default: break
        }
        return ChatMemoryPresentation.hold(.init(reason, turningOn: nil))
    }

    public func resolve(_ action: ChatMemoryPresentation.HoldAction) async -> Resolution? {
        guard !consumed else { return nil }
        consumed = true
        guard store.activeAccountID == key.accountID else { return .checked(.hold(.accountChanged)) }
        guard case let .dialog(dialog) = presentation, dialog.actions.contains(action) else {
            return .checked(.hold(.unknown))
        }
        let generation: Int64
        switch action {
        case let .confirmSendPaused(current): generation = current
        case .retryCheck: generation = intendedGeneration
        case .sendWithMemoryOn: return .sendWithMemoryOn
        case .pauseAgain: return .pauseAgain
        case .signInAgain: return .signInAgain
        case .cancel: return .cancel
        }
        return .checked(await store.authorizeProtectedSend(roomID: key.roomID, intendedGeneration: generation))
    }
}
