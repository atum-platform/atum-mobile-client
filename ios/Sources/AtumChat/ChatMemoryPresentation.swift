import Foundation

/// REQ-AGENT-INCOGNITO-01 (`atum.chat-memory/1`) C2b: what the "Pause memory
/// for this chat" surfaces show, as pure data. No SwiftUI, no store: the
/// C2a core (`ChatMemoryStore`, AtumNativeAPI) is mapped onto these mirror
/// types by `ChatMemoryPresentationBridge`, and every case resolves to a key
/// of the locked table (`ChatMemoryPendingCopy`), never to a literal string.
///
/// The types nest here because AtumNativeAPI imports this module and already
/// owns the top-level `ChatMemory*` names.
///
/// Rules carried from plan §9.2 and §12:
/// - The header badge shows only when the room is eligible, excluded,
///   confirmed and its capability enforced, with no toggle in flight; it
///   drops at phase 1 of turning off (`turningOff`).
/// - "Turning on" and "turning off" are never presented as paused.
/// - A timeout or 5xx is "couldn't verify", never "did not apply".
/// - A held protected send never offers to send with memory on unless the
///   lock's copy for that reason says so, and never offers it for an unknown
///   status.
public enum ChatMemoryPresentation {
    public typealias Key = ChatMemoryPendingCopy.Key

    // MARK: - Mirror types (wire tokens as raw values)

    /// `CHAT_MEMORY_DISPLAY_STATES`, with the reason a room is ineligible.
    public enum DisplayState: Equatable, Hashable, Sendable {
        case unknown
        case off
        case turningOn
        case on
        case turningOff
        case refused
        case ineligible(IneligibleReason?)

        public var wireToken: String {
            switch self {
            case .unknown: "unknown"
            case .off: "off"
            case .turningOn: "turning_on"
            case .on: "on"
            case .turningOff: "turning_off"
            case .refused: "refused"
            case .ineligible: "ineligible"
            }
        }
    }

    public enum RoomState: String, Equatable, Hashable, CaseIterable, Sendable {
        case included, excluded, resuming
    }

    public enum Enforcement: String, Equatable, Hashable, CaseIterable, Sendable {
        case confirmed, applying
    }

    /// `CHAT_MEMORY_KNOWLEDGE_BASE_STATES`.
    public enum KnowledgeBase: String, Equatable, Hashable, CaseIterable, Sendable {
        case none, reconciling, purged
    }

    /// `CHAT_MEMORY_INELIGIBLE_REASONS`.
    public enum IneligibleReason: String, Equatable, Hashable, CaseIterable, Sendable {
        case noVerifiedBinding = "no_verified_binding"
        case companyCosRoom = "company_cos_room"
        case companyRoom = "company_room"
        case notPersonalAssistantRoom = "not_personal_assistant_room"
        case roomTombstoned = "room_tombstoned"
        case controlsRoom = "controls_room"
        case notJoined = "not_joined"
    }

    /// `CHAT_MEMORY_ERROR_CODES`, plus the client's own timeout / transport
    /// failure (`networkUnknown`).
    public enum ErrorCode: String, Equatable, Hashable, CaseIterable, Sendable {
        case invalid
        case unauthorized
        case notOwnerRoom = "not_owner_room"
        case generationConflict = "generation_conflict"
        case enforcementUnavailable = "enforcement_unavailable"
        case ineligible
        case unavailable
        case networkUnknown = "network_unknown"
    }

    /// The last server snapshot of a room, display only.
    public struct Snapshot: Equatable, Hashable, Sendable {
        public let roomID: String
        public let eligible: Bool
        public let state: RoomState
        public let enforcement: Enforcement
        public let capabilityEnforced: Bool
        public let generation: Int64
        public let resumedAtMs: Int64?
        public let knowledgeBase: KnowledgeBase

        public init(roomID: String, eligible: Bool, state: RoomState, enforcement: Enforcement,
                    capabilityEnforced: Bool, generation: Int64, resumedAtMs: Int64? = nil,
                    knowledgeBase: KnowledgeBase) {
            self.roomID = roomID
            self.eligible = eligible
            self.state = state
            self.enforcement = enforcement
            self.capabilityEnforced = capabilityEnforced
            self.generation = generation
            self.resumedAtMs = resumedAtMs
            self.knowledgeBase = knowledgeBase
        }

        /// The four-part §9.2 rule on the snapshot alone.
        public var meetsProtectedBadgeRule: Bool {
            eligible && state == .excluded && enforcement == .confirmed && capabilityEnforced
        }
    }

    /// Everything the store knows about one `(account, room)` for display.
    public struct Input: Equatable, Sendable {
        public let displayState: DisplayState
        public let snapshot: Snapshot?
        /// A toggle PUT is in flight on this device; `true` = turning on.
        public let inFlightTurningOn: Bool?
        /// A toggle whose reply was lost is retained for replay.
        public let hasPendingReplay: Bool

        public init(displayState: DisplayState, snapshot: Snapshot?, inFlightTurningOn: Bool? = nil,
                    hasPendingReplay: Bool = false) {
            self.displayState = displayState
            self.snapshot = snapshot
            self.inFlightTurningOn = inFlightTurningOn
            self.hasPendingReplay = hasPendingReplay
        }

        public var isComposerHeld: Bool { inFlightTurningOn != nil }
    }

    // MARK: - Badge

    /// §9.2: the header pill. All four parts must hold on the snapshot, the
    /// display state must be `on` (no override, no toggle in flight), and no
    /// toggle may be in flight. Any other state, including `turningOff`
    /// (phase 1 of OFF), hides it.
    public static func showsProtectedBadge(_ input: Input) -> Bool {
        guard input.displayState == .on, input.inFlightTurningOn == nil,
              let snapshot = input.snapshot else { return false }
        return snapshot.meetsProtectedBadgeRule
    }

    // MARK: - Status (chat details and the status sheet)

    public struct KnowledgeBaseLine: Equatable, Sendable {
        public let line: Key
        public let detail: Key
        public let accessibility: Key
    }

    public enum StatusAction: Equatable, Hashable, Sendable {
        /// Re-read the room, or replay the retained toggle when one exists.
        case refreshStatus
        case learnMore
    }

    public struct Toggle: Equatable, Sendable {
        /// The switch reads "Pause memory for this chat": on = paused or pausing.
        public let isOn: Bool
        public let isEnabled: Bool
        public let title: Key
        public let subtitle: Key?
        public let accessibilityLabel: Key
        public let accessibilityHint: Key
    }

    public struct Status: Equatable, Sendable {
        public let displayState: DisplayState
        public let showsProtectedBadge: Bool
        /// The status chip in the sheet (never in the chat header).
        public let chip: Key
        public let title: Key
        public let subtitle: Key
        /// Set when `subtitle` is `stateOffResumedSubtitle`: its `%1$@`.
        public let resumedAtMs: Int64?
        /// The reason line for an ineligible room.
        public let reason: Key?
        public let knowledgeBase: KnowledgeBaseLine?
        public let toggle: Toggle
        public let actions: [StatusAction]
    }

    public static func status(_ input: Input) -> Status {
        let state = input.displayState
        let resumedAtMs: Int64? = state == .off ? input.snapshot?.resumedAtMs : nil
        let toggle = Toggle(
            isOn: toggleIsOn(state),
            isEnabled: toggleIsEnabled(state) && !input.isComposerHeld,
            title: .detailsToggleTitle,
            subtitle: state == .on ? .detailsToggleSubtitleOn : (state == .off ? .detailsToggleSubtitleOff : nil),
            accessibilityLabel: .toggleAccessibilityLabel,
            accessibilityHint: toggleIsOn(state) ? .toggleAccessibilityHintOn : .toggleAccessibilityHintOff)
        var actions: [StatusAction] = []
        if needsRefresh(state) || input.hasPendingReplay { actions.append(.refreshStatus) }
        actions.append(.learnMore)
        return Status(displayState: state,
                      showsProtectedBadge: showsProtectedBadge(input),
                      chip: chip(state),
                      title: title(state),
                      subtitle: resumedAtMs == nil ? subtitle(state) : .stateOffResumedSubtitle,
                      resumedAtMs: resumedAtMs,
                      reason: ineligibleKey(state),
                      knowledgeBase: knowledgeBaseLine(input.snapshot?.knowledgeBase ?? .none),
                      toggle: toggle,
                      actions: actions)
    }

    public static func chip(_ state: DisplayState) -> Key {
        switch state {
        case .unknown: .badgeStatusUnknown
        case .off: .stateOffTitle
        case .turningOn: .badgeTurningOn
        case .on: .badgeActive
        case .turningOff: .badgeTurningOff
        case .refused: .badgeNotEnforced
        case .ineligible: .stateIneligibleTitle
        }
    }

    public static func title(_ state: DisplayState) -> Key {
        switch state {
        case .unknown: .stateUnknownTitle
        case .off: .stateOffTitle
        case .turningOn: .stateTurningOnTitle
        case .on: .stateOnTitle
        case .turningOff: .stateTurningOffTitle
        case .refused: .stateRefusedTitle
        case .ineligible: .stateIneligibleTitle
        }
    }

    public static func subtitle(_ state: DisplayState) -> Key {
        switch state {
        case .unknown: .stateUnknownSubtitle
        case .off: .stateOffSubtitle
        case .turningOn: .stateTurningOnSubtitle
        case .on: .stateOnSubtitle
        case .turningOff: .stateTurningOffSubtitle
        case .refused: .stateRefusedSubtitle
        case .ineligible: .stateIneligibleSubtitle
        }
    }

    /// The switch is on while the room is excluded on the server, whether
    /// confirmed, pausing, or not enforced. It never claims more than that:
    /// the title and chip say which.
    static func toggleIsOn(_ state: DisplayState) -> Bool {
        switch state {
        case .on, .turningOn, .refused: true
        case .unknown, .off, .turningOff, .ineligible: false
        }
    }

    /// The owner may start a change only from a settled, known state.
    static func toggleIsEnabled(_ state: DisplayState) -> Bool {
        switch state {
        case .off, .on, .refused: true
        case .unknown, .turningOn, .turningOff, .ineligible: false
        }
    }

    static func needsRefresh(_ state: DisplayState) -> Bool {
        switch state {
        case .unknown, .refused: true
        case .off, .on, .turningOn, .turningOff, .ineligible: false
        }
    }

    public static func knowledgeBaseLine(_ state: KnowledgeBase) -> KnowledgeBaseLine? {
        switch state {
        case .none: nil
        case .reconciling: KnowledgeBaseLine(line: .kbStatusReconciling, detail: .kbStatusReconcilingDetail,
                                             accessibility: .kbStatusReconcilingAccessibility)
        case .purged: KnowledgeBaseLine(line: .kbStatusPurged, detail: .kbStatusPurgedDetail,
                                        accessibility: .kbStatusPurgedAccessibility)
        }
    }

    static func ineligibleKey(_ state: DisplayState) -> Key? {
        guard case let .ineligible(reason) = state else { return nil }
        return ineligibleReason(reason)
    }

    /// The reason line; `nil` (an unrecognised reason) falls back.
    public static func ineligibleReason(_ reason: IneligibleReason?) -> Key {
        switch reason {
        case .noVerifiedBinding: .ineligibleNoVerifiedBinding
        case .companyCosRoom: .ineligibleCompanyCosRoom
        case .companyRoom: .ineligibleCompanyRoom
        case .notPersonalAssistantRoom: .ineligibleNotPersonalAssistantRoom
        case .roomTombstoned: .ineligibleRoomTombstoned
        case .controlsRoom: .ineligibleControlsRoom
        case .notJoined: .ineligibleNotJoined
        case nil: .ineligibleFallback
        }
    }

    // MARK: - Errors and confirmations

    public enum FeedbackAction: Equatable, Hashable, Sendable {
        case refreshStatus
        case signInAgain
    }

    public struct Feedback: Equatable, Sendable {
        public let message: Key
        public let action: FeedbackAction?
        /// A confirmation to announce, rather than a problem to show.
        public let isConfirmation: Bool
    }

    public static func error(_ code: ErrorCode) -> Feedback {
        switch code {
        case .invalid: Feedback(message: .errorInvalid, action: nil, isConfirmation: false)
        case .unauthorized: Feedback(message: .errorUnauthorized, action: .signInAgain, isConfirmation: false)
        case .notOwnerRoom: Feedback(message: .errorNotOwnerRoom, action: nil, isConfirmation: false)
        case .generationConflict:
            Feedback(message: .errorGenerationConflict, action: nil, isConfirmation: false)
        case .enforcementUnavailable:
            Feedback(message: .errorEnforcementUnavailable, action: .refreshStatus, isConfirmation: false)
        case .ineligible: Feedback(message: .errorIneligible, action: nil, isConfirmation: false)
        case .unavailable: Feedback(message: .errorUnavailable, action: .refreshStatus, isConfirmation: false)
        case .networkUnknown: Feedback(message: .errorNetworkUnknown, action: .refreshStatus, isConfirmation: false)
        }
    }

    public static func actionLabel(_ action: FeedbackAction) -> Key {
        switch action {
        case .refreshStatus: .errorRefreshStatusAction
        case .signInAgain: .errorSignInAgainAction
        }
    }

    /// The outcome of one toggle attempt, mirrored from `ChatMemoryToggleOutcome`.
    public enum ToggleResult: Equatable, Sendable {
        /// The server answered; the room now displays this state.
        case applied(DisplayState)
        /// Another device changed it first; the latest status is shown.
        case conflict
        case error(ErrorCode)
        case ineligible(IneligibleReason?)
        /// The account changed or the view went away: say nothing.
        case cancelled
    }

    /// What to tell the owner after a toggle. `nil` when the status line
    /// already says it (turning off) or nothing should be said.
    public static func feedback(_ result: ToggleResult) -> Feedback? {
        switch result {
        case let .applied(state):
            switch state {
            case .on: Feedback(message: .toastPausedConfirmed, action: nil, isConfirmation: true)
            case .turningOn: Feedback(message: .toastStillApplying, action: nil, isConfirmation: true)
            case .off: Feedback(message: .toastResumedConfirmed, action: nil, isConfirmation: true)
            case .refused: error(.enforcementUnavailable)
            case .unknown: error(.networkUnknown)
            case let .ineligible(reason):
                Feedback(message: ineligibleReason(reason), action: nil, isConfirmation: false)
            case .turningOff: nil
            }
        case .conflict: error(.generationConflict)
        case let .error(code): error(code)
        case let .ineligible(reason): Feedback(message: ineligibleReason(reason), action: nil, isConfirmation: false)
        case .cancelled: nil
        }
    }

    // MARK: - Sheets: turn on, turn off, how it works

    public struct Sheet: Equatable, Sendable {
        public struct Section: Equatable, Sendable {
            public let heading: Key?
            public let bullets: [Key]
        }

        public let title: Key
        /// The lead line: `turnOnSubtitle`, or the turn-off warning.
        public let lead: Key?
        public let sections: [Section]
        public let confirm: Key?
        public let confirming: Key?
        public let cancel: Key
        /// Every sheet links to "How this works" except that sheet itself.
        public let learnMore: Key?
    }

    public static let turnOnSheet = Sheet(
        title: .turnOnTitle,
        lead: .turnOnSubtitle,
        sections: [.init(heading: nil, bullets: [
            .turnOnBulletNotSaved, .turnOnBulletExistingKnowledge, .turnOnBulletKnowledgeBaseRemoved,
            .turnOnBulletChatsAndThreads, .turnOnBulletFilesAndTasks, .turnOnBulletWaitForConfirmation,
        ])],
        confirm: .turnOnConfirmAction,
        confirming: .turnOnConfirmingAction,
        cancel: .turnOnCancelAction,
        learnMore: .detailsLearnMoreAction)

    /// D6: the warning leads, because protection ends as soon as turning off begins.
    public static let turnOffSheet = Sheet(
        title: .turnOffTitle,
        lead: .turnOffWarning,
        sections: [.init(heading: nil, bullets: [.turnOffBulletStartsAgain, .turnOffBulletThreads])],
        confirm: .turnOffConfirmAction,
        confirming: .turnOffConfirmingAction,
        cancel: .turnOffCancelAction,
        learnMore: .detailsLearnMoreAction)

    public static let infoSheet = Sheet(
        title: .infoTitle,
        lead: nil,
        sections: [
            .init(heading: .infoSectionWhenOnHeading,
                  bullets: [.infoBulletNoNewMemory, .infoBulletStillKnows, .infoBulletKbRemoved]),
            .init(heading: .infoSectionWhatStaysHeading,
                  bullets: [.infoBulletTranscriptStays, .infoBulletEarlierMemoriesStay, .infoBulletFilesTasksSaved]),
            .init(heading: .infoSectionTimingHeading,
                  bullets: [.infoBulletWholeChatThreads, .infoBulletWaitOn, .infoBulletResumeBoundary]),
        ],
        confirm: nil,
        confirming: nil,
        cancel: .infoCloseAction,
        learnMore: nil)

    /// The seven things §12 says the owner must be able to see.
    public enum Disclosure: Int, CaseIterable, Sendable {
        case transcriptStays = 1
        case earlierSavesStay
        case filesAndTasksSaved
        case resumeStartsAgainEarlierStaysOut
        case turningOffEndsProtection
        case waitForConfirmation
        case wholeChatIncludingThreads
    }

    /// The lock's §7.2 coverage table: which keys carry each disclosure.
    public static func keys(for disclosure: Disclosure) -> Set<Key> {
        switch disclosure {
        case .transcriptStays: [.turnOnBulletChatsAndThreads, .infoBulletTranscriptStays]
        case .earlierSavesStay: [.turnOnBulletExistingKnowledge, .infoBulletEarlierMemoriesStay, .kbStatusPurgedDetail]
        case .filesAndTasksSaved: [.turnOnBulletFilesAndTasks, .infoBulletFilesTasksSaved]
        case .resumeStartsAgainEarlierStaysOut:
            [.turnOffBulletStartsAgain, .infoBulletResumeBoundary, .stateOffResumedSubtitle, .toastResumedConfirmed]
        case .turningOffEndsProtection:
            [.turnOffWarning, .infoBulletResumeBoundary, .stateTurningOffSubtitle, .sendHeldResumingBody]
        case .waitForConfirmation:
            [.turnOnBulletWaitForConfirmation, .infoBulletWaitOn, .stateTurningOnSubtitle, .toastStillApplying]
        case .wholeChatIncludingThreads:
            [.turnOnBulletChatsAndThreads, .turnOffBulletThreads, .infoBulletWholeChatThreads]
        }
    }

    /// The disclosures a sheet carries.
    public static func disclosures(in sheet: Sheet) -> Set<Disclosure> {
        let shown = Set([sheet.lead].compactMap { $0 } + sheet.sections.flatMap(\.bullets))
        return Set(Disclosure.allCases.filter { !keys(for: $0).isDisjoint(with: shown) })
    }

    // MARK: - Composer and §9.2 send authority

    /// The line above the composer while sending waits.
    public enum ComposerNotice: Equatable, Sendable {
        /// A toggle is in flight on this device: sending waits for it.
        case holdTurningOn
        case holdTurningOff
        /// The fresh single-room check runs before a protected send.
        case checkingStatus
        /// A queued message's status changed while it waited (§7.1).
        case staleResend

        public var key: Key {
            switch self {
            case .holdTurningOn: .composerHoldTurningOn
            case .holdTurningOff: .composerHoldTurningOff
            case .checkingStatus: .composerCheckingStatus
            case .staleResend: .sendStaleResendNotice
            }
        }
    }

    /// `nil` unless a toggle is in flight on this device.
    public static func composerNotice(_ input: Input) -> ComposerNotice? {
        guard let turningOn = input.inFlightTurningOn else { return nil }
        return turningOn ? .holdTurningOn : .holdTurningOff
    }

    /// Mirror of `ChatMemorySendHoldReason`.
    public enum HoldReason: Equatable, Hashable, Sendable {
        case accountChanged
        case invalidRoomID
        case invalidIntendedGeneration
        case toggleInFlight(turningOn: Bool)
        case ineligible(IneligibleReason?)
        case resuming
        case included
        case applying
        case capabilityLost
        /// The room is paused again under a newer change; `current` is the
        /// generation the owner would now confirm.
        case generationChanged(current: Int64)
        case unauthorized
        case notOwnerRoom
        case unavailable
        case unknown
    }

    /// What the owner may do with a held message. Each is explicit; none
    /// sends quietly.
    public enum HoldAction: Equatable, Hashable, Sendable {
        /// Re-run the fresh check against this newer generation (the owner
        /// confirmed they still want it sent while paused).
        case confirmSendPaused(generation: Int64)
        /// Send as an ordinary message, saved like any other.
        case sendWithMemoryOn
        case pauseAgain
        case retryCheck
        case signInAgain
        case cancel

        public var label: Key {
            switch self {
            case .confirmSendPaused: .sendHeldActionConfirmSendPaused
            case .sendWithMemoryOn: .sendHeldActionSendUnpaused
            case .pauseAgain: .sendHeldActionPauseAgain
            case .retryCheck: .sendHeldActionRetryCheck
            case .signInAgain: .errorSignInAgainAction
            case .cancel: .sendHeldActionCancel
            }
        }

        /// True for the one action that lets the message out with memory on.
        public var sendsWithMemoryOn: Bool { self == .sendWithMemoryOn }
    }

    public enum HoldPresentation: Equatable, Sendable {
        /// Sending waits in the composer; no decision is asked for.
        case composer(ComposerNotice)
        /// The message was held; the owner decides.
        case dialog(HoldDialog)
    }

    public struct HoldDialog: Equatable, Sendable {
        public let title: Key
        public let body: Key
        /// Always `sendHeldDraftKeptNote`: the message is still in the composer.
        public let draftNote: Key
        public let reason: Key?
        /// In order; the first is the suggested one. `cancel` is always last.
        public let actions: [HoldAction]
    }

    public static func hold(_ reason: HoldReason) -> HoldPresentation {
        func dialog(_ title: Key, _ body: Key, reason: Key? = nil, _ actions: [HoldAction]) -> HoldPresentation {
            .dialog(HoldDialog(title: title, body: body, draftNote: .sendHeldDraftKeptNote, reason: reason,
                               actions: actions + [.cancel]))
        }
        switch reason {
        case let .toggleInFlight(turningOn):
            return .composer(turningOn ? .holdTurningOn : .holdTurningOff)
        case .applying:
            return dialog(.stateTurningOnTitle, .stateTurningOnSubtitle, [.retryCheck])
        case let .generationChanged(current):
            return dialog(.sendHeldChangedPausedAgainTitle, .sendHeldChangedPausedAgainBody,
                          [.confirmSendPaused(generation: current)])
        case .included:
            return dialog(.sendHeldNoLongerPausedTitle, .sendHeldNoLongerPausedBody,
                          [.pauseAgain, .sendWithMemoryOn])
        case .resuming:
            return dialog(.sendHeldResumingTitle, .sendHeldResumingBody, [.retryCheck, .sendWithMemoryOn])
        case .capabilityLost:
            return dialog(.sendHeldCapabilityLostTitle, .sendHeldCapabilityLostBody, [.retryCheck, .sendWithMemoryOn])
        case let .ineligible(reasonCode):
            return dialog(.sendHeldIneligibleTitle, .sendHeldIneligibleBody, reason: ineligibleReason(reasonCode),
                          [.sendWithMemoryOn])
        case .unauthorized:
            return dialog(.sendHeldUnknownTitle, .sendHeldUnknownBody, reason: .errorUnauthorized, [.signInAgain])
        case .notOwnerRoom:
            return dialog(.sendHeldUnknownTitle, .sendHeldUnknownBody, reason: .errorNotOwnerRoom, [.retryCheck])
        case .unavailable, .unknown:
            return dialog(.sendHeldUnknownTitle, .sendHeldUnknownBody, [.retryCheck])
        case .accountChanged, .invalidRoomID, .invalidIntendedGeneration:
            return dialog(.sendHeldUnknownTitle, .sendHeldUnknownBody, [])
        }
    }
}
