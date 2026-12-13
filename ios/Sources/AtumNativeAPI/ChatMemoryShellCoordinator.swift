import AtumChat
import Foundation
import Observation

// REQ-AGENT-INCOGNITO-01 C2c: shell wiring policy, live NativeDomainClient
// bridge, and composer send-authority guard for "Pause memory for this chat".
//
// Keeps all fail-closed invariants pure and directly unit-testable under Swift
// 6 strict concurrency checking:
// - Personal assistant rooms only (never human DMs, groups, app bots, company
//   channels/conversations, Team Space chats, Chief of Staff, or threads).
// - Fail-closed visibility: when the server does not advertise enforced
//   `atum.chat-memory/1`, all chat memory UI stays hidden and ordinary sends
//   proceed untouched with zero extra network calls.
// - Protected sends capture `(accountID, roomID, draftFingerprint, generation)`,
//   verify via `ChatMemoryStore.authorizeProtectedSend`, retain ONE
//   `ChatMemoryHeldSend` across redraws on `.hold`, and verify callback key &
//   draft before any dispatch.

/// Live `ChatMemoryClientProtocol` bridge backed by the active `NativeDomainClient`.
/// Rebound atomically whenever `LiveAppModel` switches accounts, reauthenticates,
/// or signs out.
@MainActor
public final class ChatMemoryDomainBridge: ChatMemoryClientProtocol {
    private var client: ChatMemoryClient?

    public init() {}

    public func bind(domainClient: NativeDomainClient?) {
        client = domainClient.map(ChatMemoryClient.init(domainClient:))
    }

    public var isBound: Bool { client != nil }

    public func listRooms(isCurrent: @escaping NativeDispatchGate) async throws -> ChatMemoryListResponse {
        guard let client, isCurrent() else { throw ChatMemoryFailure.cancelled }
        return try await client.listRooms(isCurrent: isCurrent)
    }

    public func fetchRoom(roomID: String, isCurrent: @escaping NativeDispatchGate) async throws -> ChatMemoryRoom {
        guard let client, isCurrent() else { throw ChatMemoryFailure.cancelled }
        return try await client.fetchRoom(roomID: roomID, isCurrent: isCurrent)
    }

    public func setRoomMemory(_ request: ChatMemorySetRequest,
                              isCurrent: @escaping NativeDispatchGate) async throws -> ChatMemoryRoom {
        guard let client, isCurrent() else { throw ChatMemoryFailure.cancelled }
        return try await client.setRoomMemory(request, isCurrent: isCurrent)
    }
}

/// Fail-closed shell eligibility and visibility policy for `atum.chat-memory/1`.
public enum ChatMemoryShellPolicy {
    /// True ONLY for the owner's personal 1:1 assistant room with a canonical
    /// Matrix room ID. Never true for human DMs, groups, app bots, company
    /// channels/conversations, Team Space chats, Chief of Staff rooms, or threads.
    public static func isPersonalAssistantRoom(kind: RoomKind,
                                               admitsWorkConsent: Bool,
                                               isCompanyRoom: Bool,
                                               isConversationRoom: Bool,
                                               isTeamSpaceChat: Bool,
                                               isThread: Bool,
                                               accountID: String,
                                               roomID: String) -> Bool {
        kind == .assistant
            && admitsWorkConsent
            && !isCompanyRoom
            && !isConversationRoom
            && !isTeamSpaceChat
            && !isThread
            && !accountID.isEmpty
            && ChatMemoryContract.isCanonicalRoomID(roomID)
    }

    /// Fail-closed UI visibility predicate:
    /// - Hidden whenever the server has not advertised an enforced room snapshot
    ///   (no snapshot, ineligible included room, or `capability.enforced == false`
    ///   while unpaused).
    /// - Visible when the server advertises an eligible room with enforced
    ///   capability, OR while a pause/resume/toggle/pending-replay is active so
    ///   the owner can always inspect refused/resuming/unknown status.
    public static func presentsControls(for input: ChatMemoryPresentation.Input) -> Bool {
        if input.inFlightTurningOn != nil || input.hasPendingReplay {
            return true
        }
        guard let snapshot = input.snapshot else {
            return false
        }
        if snapshot.state == .excluded || snapshot.state == .resuming {
            return true
        }
        return snapshot.eligible && snapshot.capabilityEnforced
    }

    @available(macOS 14.0, *)
    @MainActor
    public static func presentsControls(store: ChatMemoryStore, key: ChatMemoryRoomKey) -> Bool {
        guard store.activeAccountID == key.accountID,
              ChatMemoryContract.isCanonicalRoomID(key.roomID) else {
            return false
        }
        return presentsControls(for: store.presentationInput(for: key.roomID))
    }
}

/// Captures the exact composer draft being authorized so a stale callback or
/// modified draft can never dispatch a message the owner did not approve.
public struct ChatMemoryDraftFingerprint: Equatable, Hashable, Sendable {
    public let text: String
    public let replyTarget: String?
    public let editTarget: String?
    public let attachmentIDs: [String]

    public init(text: String,
                replyTarget: String? = nil,
                editTarget: String? = nil,
                attachmentIDs: [String] = []) {
        self.text = text
        self.replyTarget = replyTarget
        self.editTarget = editTarget
        self.attachmentIDs = attachmentIDs
    }
}

/// Retains ONE `ChatMemoryHeldSend` across SwiftUI redraws and gates protected
/// composer sends through `ChatMemoryStore.authorizeProtectedSend(...)`.
@available(macOS 14.0, *)
@MainActor @Observable
public final class ChatMemoryComposerSendGuard {
    public enum Action: Equatable, Sendable {
        /// Fresh single-room GET returned `.allow` for the matching key & draft.
        case dispatchProtectedSend
        /// Owner explicitly chose "Send with memory on" for the matching key & draft.
        case dispatchOrdinarySend
        /// Owner chose "Pause again" on a held send: open turn-on confirmation.
        case openPauseConfirmation(ChatMemoryRoomKey)
        /// Owner chose "Sign in again" on an unauthorized hold.
        case openSignInAgain
        /// Hold kept in composer, cancelled, or stale callback ignored.
        case none
    }

    public private(set) var isCheckingStatus = false
    public private(set) var heldSend: ChatMemoryHeldSend?
    public private(set) var heldKey: ChatMemoryRoomKey?
    public private(set) var heldDraft: ChatMemoryDraftFingerprint?

    @ObservationIgnored private var checkingKey: ChatMemoryRoomKey?
    @ObservationIgnored private var checkingDraft: ChatMemoryDraftFingerprint?
    @ObservationIgnored private var checkToken: UInt64 = 0

    public init() {}

    /// The waiting banner notice above the composer: `.checkingStatus` while
    /// `authorizeProtectedSend` is in flight, else any toggle-in-flight notice.
    public func bannerNotice(for store: ChatMemoryStore,
                             key: ChatMemoryRoomKey) -> ChatMemoryPresentation.ComposerNotice? {
        if isCheckingStatus, checkingKey == key {
            return .checkingStatus
        }
        guard store.activeAccountID == key.accountID,
              ChatMemoryContract.isCanonicalRoomID(key.roomID) else {
            return nil
        }
        return ChatMemoryPresentation.composerNotice(store.presentationInput(for: key.roomID))
    }

    /// The retained `ChatMemoryHeldSend` if and only if it still matches the
    /// current room key and composer draft.
    public func activeHeldSend(for key: ChatMemoryRoomKey,
                               currentDraft: ChatMemoryDraftFingerprint) -> ChatMemoryHeldSend? {
        guard let heldSend, heldKey == key, heldDraft == currentDraft else { return nil }
        return heldSend
    }

    /// Reconciles retained state against room/account switches and draft edits.
    public func sync(key: ChatMemoryRoomKey?, currentDraft: ChatMemoryDraftFingerprint) {
        guard let key else {
            reset()
            return
        }
        if let heldKey, heldKey != key {
            clearHeldSend()
        } else if let heldDraft, heldDraft != currentDraft {
            clearHeldSend()
        }
        if isCheckingStatus, checkingKey != key || checkingDraft != currentDraft {
            checkToken &+= 1
            isCheckingStatus = false
            checkingKey = nil
            checkingDraft = nil
        }
    }

    /// Clears all in-flight and held state (e.g. account switch, room leave, dismiss).
    public func reset() {
        checkToken &+= 1
        isCheckingStatus = false
        checkingKey = nil
        checkingDraft = nil
        clearHeldSend()
    }

    /// True ONLY when tapping Send must be intercepted by the protected send gate.
    /// Returns `false` for unpaused / unenforced rooms so ordinary sends proceed
    /// untouched with zero extra network calls.
    public func shouldInterceptSend(store: ChatMemoryStore, key: ChatMemoryRoomKey) -> Bool {
        if isCheckingStatus || heldSend != nil {
            return true
        }
        guard store.activeAccountID == key.accountID,
              ChatMemoryContract.isCanonicalRoomID(key.roomID) else {
            return false
        }
        return store.isComposerHeld(roomID: key.roomID)
            || store.requiresProtectedSendAuthorization(roomID: key.roomID)
    }

    /// Reserve the check synchronously at the tap, before Swift can run another
    /// task (including a list refresh, a toggle or a second tap).
    public func prepareProtectedSend(
        store: ChatMemoryStore,
        key: ChatMemoryRoomKey,
        draft: ChatMemoryDraftFingerprint,
        currentKey: @escaping @MainActor () -> ChatMemoryRoomKey?,
        currentDraft: @escaping @MainActor () -> ChatMemoryDraftFingerprint
    ) -> @MainActor () async -> Action {
        guard !isCheckingStatus, store.activeAccountID == key.accountID,
              ChatMemoryContract.isCanonicalRoomID(key.roomID),
              currentKey() == key, currentDraft() == draft,
              !store.isComposerHeld(roomID: key.roomID) else { return { .none } }
        if heldSend != nil, heldKey == key, heldDraft == draft { return { .none } }
        guard store.requiresProtectedSendAuthorization(roomID: key.roomID) else {
            clearHeldSend()
            return { .none }
        }
        guard store.pendingReplay(for: key.roomID) == nil,
              let intendedGeneration = store.roomSnapshot(for: key.roomID)?.generation else {
            retainHold(store: store, key: key, draft: draft, intendedGeneration: 0, reason: .unknown)
            return { .none }
        }

        clearHeldSend()
        isCheckingStatus = true
        checkingKey = key
        checkingDraft = draft
        checkToken &+= 1
        let token = checkToken

        let epoch = store.accountEpoch
        return { [self] in
            guard checkToken == token, isCheckingStatus else { return .none }
            guard store.accountEpoch == epoch, currentKey() == key, currentDraft() == draft else {
                reset()
                return .none
            }
            let decision = await store.authorizeProtectedSend(roomID: key.roomID,
                                                              intendedGeneration: intendedGeneration)

            guard checkToken == token else {
                return .none
            }
            isCheckingStatus = false
            checkingKey = nil
            checkingDraft = nil

            guard currentKey() == key,
                  currentDraft() == draft,
                  store.accountEpoch == epoch, store.activeAccountID == key.accountID else {
                return .none
            }

            switch decision {
            case .allow:
                clearHeldSend()
                return .dispatchProtectedSend
            case let .hold(reason):
                retainHold(store: store, key: key, draft: draft,
                           intendedGeneration: intendedGeneration, reason: reason)
                return .none
            }
        }
    }

    /// Handles a `ChatMemoryHeldSend.Resolution` callback. Matches both room key
    /// and draft fingerprint before releasing any send.
    public func handleResolution(store: ChatMemoryStore,
                                 callbackKey: ChatMemoryRoomKey,
                                 resolution: ChatMemoryHeldSend.Resolution,
                                 currentKey: ChatMemoryRoomKey?,
                                 currentDraft: ChatMemoryDraftFingerprint) -> Action {
        guard let heldSend, heldSend.isCurrent,
              store.activeAccountID == callbackKey.accountID,
              let retainedKey = heldKey,
              let retainedDraft = heldDraft,
              retainedKey == callbackKey,
              currentKey == callbackKey,
              retainedDraft == currentDraft else {
            clearHeldSend()
            return .none
        }

        switch resolution {
        case let .checked(.allow(room)):
            guard room.roomId == callbackKey.roomID,
                  room.generation == heldSend.intendedGeneration,
                  store.displayedProtectedGeneration(for: callbackKey.roomID) == room.generation,
                  store.pendingReplay(for: callbackKey.roomID) == nil else {
                retainHold(store: store, key: callbackKey, draft: retainedDraft,
                           intendedGeneration: heldSend.intendedGeneration, reason: .unknown)
                return .none
            }
            clearHeldSend()
            return .dispatchProtectedSend

        case let .checked(.hold(newReason)):
            retainHold(store: store, key: callbackKey, draft: retainedDraft,
                       intendedGeneration: heldSend.intendedGeneration, reason: newReason)
            return .none

        case .sendWithMemoryOn:
            guard case let .dialog(dialog) = heldSend.presentation,
                  dialog.actions.contains(.sendWithMemoryOn) else {
                retainHold(store: store, key: callbackKey, draft: retainedDraft,
                           intendedGeneration: heldSend.intendedGeneration, reason: .unknown)
                return .none
            }
            clearHeldSend()
            return .dispatchOrdinarySend

        case .pauseAgain:
            clearHeldSend()
            return .openPauseConfirmation(callbackKey)

        case .signInAgain:
            clearHeldSend()
            return .openSignInAgain

        case .cancel:
            clearHeldSend()
            return .none
        }
    }

    private func retainHold(store: ChatMemoryStore,
                            key: ChatMemoryRoomKey,
                            draft: ChatMemoryDraftFingerprint,
                            intendedGeneration: Int64,
                            reason: ChatMemorySendHoldReason) {
        heldSend = ChatMemoryHeldSend(store: store, key: key,
                                      intendedGeneration: intendedGeneration,
                                      reason: reason)
        heldKey = key
        heldDraft = draft
    }

    private func clearHeldSend() {
        heldSend = nil
        heldKey = nil
        heldDraft = nil
    }
}
