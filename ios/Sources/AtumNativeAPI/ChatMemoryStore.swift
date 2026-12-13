import Foundation
import Observation

/// Strict `(accountID, roomID)` cache key (§9.2).
/// Never keyed by display name, alias, or successor room.
public struct ChatMemoryRoomKey: Hashable, Sendable {
    public let accountID: String
    public let roomID: String

    public init(accountID: String, roomID: String) {
        self.accountID = accountID
        self.roomID = roomID
    }
}

/// In-flight or ambiguously completed toggle intent retained for idempotent
/// `requestId` replay on lost reply (`T6.2`).
public struct ChatMemoryPendingToggle: Equatable, Hashable, Sendable {
    public let roomID: String
    public let excluded: Bool
    public let expectedGeneration: Int64
    public let requestId: String

    public init(roomID: String, excluded: Bool, expectedGeneration: Int64, requestId: String) {
        self.roomID = roomID
        self.excluded = excluded
        self.expectedGeneration = expectedGeneration
        self.requestId = requestId
    }
}

/// Typed outcome of a `PUT /api/matrix/v1/chat-memory` toggle attempt.
/// Contains no user-facing copy strings; UI maps cases to locked copy.
public enum ChatMemoryToggleOutcome: Equatable, Sendable {
    case applied(room: ChatMemoryRoom)
    case conflict(authoritativeRoom: ChatMemoryRoom)
    case refused(ChatMemoryRefusalReason)
    case ineligible(reason: ChatMemoryIneligibleReason, room: ChatMemoryRoom?)
    /// Timeout, 5xx, or transport ambiguity: state is `.unknown` (NEVER "did not apply"),
    /// and `pendingReplay` carries the retained `requestId` for idempotent replay (`T6.2`).
    case unknown(pendingReplay: ChatMemoryPendingToggle)
    case failed(ChatMemoryFailure)
}

/// Typed reason a protected send was held by the §9.2 send-authority gate.
public enum ChatMemorySendHoldReason: Equatable, Hashable, Sendable {
    case accountChanged
    case invalidRoomID
    case invalidIntendedGeneration
    case toggleInFlight
    case ineligible(ChatMemoryIneligibleReason)
    case resuming
    case included
    case applying
    case capabilityLost
    case generationChanged(expected: Int64, actual: Int64)
    case unauthorized
    case notOwnerRoom
    case unavailable
    case unknown
}

/// Result of `ChatMemoryStore.authorizeProtectedSend(roomID:intendedGeneration:)`.
public enum ChatMemorySendAuthorityDecision: Equatable, Sendable {
    case allow(room: ChatMemoryRoom)
    case hold(ChatMemorySendHoldReason)
}

/// Account- and room-scoped display state & §9.2 send-authority engine for
/// `REQ-AGENT-INCOGNITO-01` (`atum.chat-memory/1`).
///
/// Guarantees:
/// - Keyed strictly by `(accountID, canonical roomId)` — full wipe + epoch fence on
///   account switch, sign-out, or withdrawal; zero transfer across aliases or successors.
/// - Display cache is strictly display-only and NEVER authorizes a protected send.
/// - Protected badge is true ONLY when `eligible && state == .excluded && enforcement == .confirmed && capability.enforced`
///   and no toggle is in flight or ambiguous; dropped immediately at phase 1 of OFF.
/// - Timeout / 5xx transitions display state to `.unknown` (never "did not apply") and
///   retains `requestId` for idempotent replay (`T6.2`).
/// - Every protected send performs a fresh single-room GET and releases ONLY when all
///   six §9.2 invariants hold (including exact generation equality).
@available(macOS 14.0, *)
@MainActor @Observable
public final class ChatMemoryStore {
    private struct RoomEntry {
        var room: ChatMemoryRoom?
        var displayOverride: ChatMemoryDisplayState?
        var lastAppliedSequence: UInt64 = 0
        var snapshotListRevision: Int64?
        var inFlightToggle: ChatMemoryPendingToggle?
        var unresolvedReplay: ChatMemoryPendingToggle?
    }

    public private(set) var activeAccountID: String?
    public private(set) var lastListRevision: Int64?

    private var entries: [ChatMemoryRoomKey: RoomEntry] = [:]

    @ObservationIgnored private let client: any ChatMemoryClientProtocol
    @ObservationIgnored private let requestIDGenerator: @MainActor () -> String
    public private(set) var accountEpoch: UInt64 = 0
    @ObservationIgnored private var sequenceCounter: UInt64 = 0

    public init(client: any ChatMemoryClientProtocol,
                requestIDGenerator: @escaping @MainActor () -> String = { UUID().uuidString.lowercased() }) {
        self.client = client
        self.requestIDGenerator = requestIDGenerator
    }

    // MARK: - Account Lifecycle & Epoch Fencing

    /// Activates an account scope. Switching to a different account wipes all cached
    /// state and advances the epoch fence so late responses from the prior account
    /// cannot mutate live state.
    public func beginAccountScope(_ accountID: String) {
        guard !accountID.isEmpty else {
            clearAccountScope()
            return
        }
        guard activeAccountID != accountID else { return }
        accountEpoch &+= 1
        entries.removeAll(keepingCapacity: false)
        lastListRevision = nil
        activeAccountID = accountID
    }

    /// Full wipe on sign-out or account withdrawal, advancing the epoch fence so any
    /// in-flight read or toggle for the departing account is ignored and blocked.
    public func clearAccountScope() {
        accountEpoch &+= 1
        entries.removeAll(keepingCapacity: false)
        lastListRevision = nil
        activeAccountID = nil
    }

    /// The same account lost or replaced its transport. Retire all callbacks
    /// without forgetting a pause or a PUT whose reply we can no longer use.
    public func invalidateTransport() {
        accountEpoch &+= 1
        lastListRevision = nil
        for (key, var entry) in entries {
            entry.unresolvedReplay = entry.inFlightToggle ?? entry.unresolvedReplay
            entry.inFlightToggle = nil
            entry.displayOverride = .unknown
            entries[key] = entry
        }
    }

    // MARK: - Display Projections (Display Only — NEVER Send Authority)

    /// Exact §9.2 display state for a canonical room ID under the active account.
    public func displayState(for roomID: String) -> ChatMemoryDisplayState {
        guard let key = activeRoomKey(for: roomID), let entry = entries[key] else {
            return .unknown
        }
        if let inFlight = entry.inFlightToggle {
            return inFlight.excluded ? .turningOn : .turningOff
        }
        if entry.unresolvedReplay != nil { return .unknown }
        if let override = entry.displayOverride {
            return override
        }
        return entry.room?.displayState ?? .unknown
    }

    /// §9.2 Protected badge visibility rule.
    /// True ONLY when eligible, excluded, confirmed, capability.enforced, and no
    /// toggle is in flight or degraded to unknown. Dropped immediately at phase 1 of OFF.
    public func showsProtectedBadge(for roomID: String) -> Bool {
        guard let key = activeRoomKey(for: roomID),
              let entry = entries[key],
              entry.inFlightToggle == nil,
              entry.unresolvedReplay == nil,
              entry.displayOverride == nil,
              let room = entry.room else {
            return false
        }
        return room.roomId == roomID && room.showsProtectedBadge
    }

    /// True while a toggle PUT is actively in flight for `roomID` on this device (§9.2).
    public func isComposerHeld(roomID: String) -> Bool {
        guard let key = activeRoomKey(for: roomID) else { return false }
        return entries[key]?.inFlightToggle != nil
    }

    /// Last authoritative server room snapshot cached for display only.
    /// NEVER use this snapshot as send authority.
    public func roomSnapshot(for roomID: String) -> ChatMemoryRoom? {
        guard let key = activeRoomKey(for: roomID) else { return nil }
        return entries[key]?.room
    }

    /// In-flight toggle intent for `roomID`, if one is currently executing.
    public func inFlightToggle(for roomID: String) -> ChatMemoryPendingToggle? {
        guard let key = activeRoomKey(for: roomID) else { return nil }
        return entries[key]?.inFlightToggle
    }

    /// Retained toggle intent awaiting idempotent replay after a lost reply (`T6.2`).
    public func pendingReplay(for roomID: String) -> ChatMemoryPendingToggle? {
        guard let key = activeRoomKey(for: roomID) else { return nil }
        return entries[key]?.unresolvedReplay
    }

    /// True when a send from `roomID` must pass through `authorizeProtectedSend`.
    /// Losing the badge (e.g. a runtime replacement) must not bypass the gate
    /// while the room remains excluded or an ON outcome is still unknown.
    public func requiresProtectedSendAuthorization(roomID: String) -> Bool {
        guard let key = activeRoomKey(for: roomID), let entry = entries[key] else { return false }
        return entry.room?.state == .excluded || entry.inFlightToggle != nil
            || entry.unresolvedReplay != nil
    }

    /// Generation shown by the display cache when the room currently displays the protected badge.
    /// For a send queued behind ON, callers must pass the exact generation produced by their own ON PUT.
    public func displayedProtectedGeneration(for roomID: String) -> Int64? {
        guard showsProtectedBadge(for: roomID), let room = roomSnapshot(for: roomID), room.generation >= 1 else {
            return nil
        }
        return room.generation
    }

    /// A veto after consent, upload or another queued send suspends dispatch.
    /// Only capture this after a fresh allow or an explicit ordinary release.
    public func releaseStillCurrent(for key: ChatMemoryRoomKey) -> NativeDispatchGate {
        let epoch = accountEpoch
        let room = roomSnapshot(for: key.roomID)
        let state = displayState(for: key.roomID)
        return { [weak self] in
            guard let self, self.isAccountEpochCurrent(accountID: key.accountID, epoch: epoch),
                  !self.isComposerHeld(roomID: key.roomID),
                  self.pendingReplay(for: key.roomID) == nil else { return false }
            return self.displayState(for: key.roomID) == state && self.roomSnapshot(for: key.roomID) == room
        }
    }

    // MARK: - Display Cache Refreshes

    /// The list is the discovery response. An empty/unenforced list does not
    /// warrant more background requests for this binding.
    public var needsListRefresh: Bool {
        lastListRevision == nil || entries.values.contains {
            $0.room?.capability.enforced == true || $0.room?.state == .excluded
                || $0.inFlightToggle != nil || $0.unresolvedReplay != nil
        }
    }

    @discardableResult
    public func refreshAll() async -> Result<ChatMemoryListResponse, ChatMemoryFailure> {
        guard let accountID = activeAccountID else { return .failure(.cancelled) }
        let capturedEpoch = accountEpoch
        let seq = nextSequence()
        let gate = dispatchGate(accountID: accountID, epoch: capturedEpoch)

        do {
            let response = try await client.listRooms(isCurrent: gate)
            guard isAccountEpochCurrent(accountID: accountID, epoch: capturedEpoch) else {
                return .failure(.cancelled)
            }
            if let existingRevision = lastListRevision, response.revision < existingRevision {
                // Out-of-order list response: never regress revision, still apply any strictly newer room generation.
                for room in response.rooms {
                    applyRoomSnapshot(room, sequence: seq, accountID: accountID, allowSameGenerationUpdate: false)
                }
            } else {
                lastListRevision = response.revision
                for room in response.rooms {
                    applyRoomSnapshot(room, sequence: seq, accountID: accountID, allowSameGenerationUpdate: true,
                                      listRevision: response.revision)
                }
            }
            return .success(response)
        } catch let failure as ChatMemoryFailure {
            guard isAccountEpochCurrent(accountID: accountID, epoch: capturedEpoch) else {
                return .failure(.cancelled)
            }
            if failure == .unavailable || failure == .unknown {
                markAccountRoomsUnknown(accountID: accountID, sequence: seq)
            }
            return .failure(failure)
        } catch {
            guard isAccountEpochCurrent(accountID: accountID, epoch: capturedEpoch) else {
                return .failure(.cancelled)
            }
            markAccountRoomsUnknown(accountID: accountID, sequence: seq)
            return .failure(.unknown)
        }
    }

    @discardableResult
    public func refreshRoom(roomID: String) async -> Result<ChatMemoryRoom, ChatMemoryFailure> {
        guard let accountID = activeAccountID else { return .failure(.cancelled) }
        guard ChatMemoryContract.isCanonicalRoomID(roomID) else { return .failure(.invalidRequest) }
        let capturedEpoch = accountEpoch
        let seq = nextSequence()
        let gate = dispatchGate(accountID: accountID, epoch: capturedEpoch)

        do {
            let room = try await client.fetchRoom(roomID: roomID, isCurrent: gate)
            guard isAccountEpochCurrent(accountID: accountID, epoch: capturedEpoch) else {
                return .failure(.cancelled)
            }
            guard room.roomId == roomID else {
                markRoomDisplayOverride(.unknown, accountID: accountID, roomID: roomID, sequence: seq)
                return .failure(.unknown)
            }
            applyRoomSnapshot(room, sequence: seq, accountID: accountID, allowSameGenerationUpdate: true)
            return .success(room)
        } catch let failure as ChatMemoryFailure {
            guard isAccountEpochCurrent(accountID: accountID, epoch: capturedEpoch) else {
                return .failure(.cancelled)
            }
            applyReadFailure(failure, accountID: accountID, roomID: roomID, sequence: seq)
            return .failure(failure)
        } catch {
            guard isAccountEpochCurrent(accountID: accountID, epoch: capturedEpoch) else {
                return .failure(.cancelled)
            }
            applyReadFailure(.unknown, accountID: accountID, roomID: roomID, sequence: seq)
            return .failure(.unknown)
        }
    }

    // MARK: - Toggle Lifecycle (Composer Hold, 409 Conflict, T6.2 Idempotent Replay)

    @discardableResult
    public func setMemoryExcluded(roomID: String,
                                  excluded: Bool,
                                  expectedGeneration: Int64? = nil) async -> ChatMemoryToggleOutcome {
        guard let accountID = activeAccountID else { return .failed(.cancelled) }
        guard ChatMemoryContract.isCanonicalRoomID(roomID) else { return .failed(.invalidRequest) }

        let key = ChatMemoryRoomKey(accountID: accountID, roomID: roomID)
        var entry = entries[key] ?? RoomEntry()
        guard entry.inFlightToggle == nil else {
            return .failed(.invalidRequest)
        }

        let resolvedGeneration: Int64
        let resolvedRequestID: String
        if let replay = entry.unresolvedReplay,
           replay.excluded == excluded,
           expectedGeneration == nil || expectedGeneration == replay.expectedGeneration {
            // T6.2: Reuse the exact retained requestId and expectedGeneration for idempotent replay.
            resolvedGeneration = replay.expectedGeneration
            resolvedRequestID = replay.requestId
        } else {
            guard let gen = expectedGeneration ?? entry.room?.generation,
                  (0...ChatMemoryContract.maxSafeInteger).contains(gen) else {
                return .failed(.unknown)
            }
            resolvedGeneration = gen
            resolvedRequestID = requestIDGenerator()
        }

        let request: ChatMemorySetRequest
        do {
            request = try ChatMemorySetRequest(roomId: roomID,
                                               excluded: excluded,
                                               expectedGeneration: resolvedGeneration,
                                               requestId: resolvedRequestID)
        } catch {
            return .failed(.invalidRequest)
        }

        let pending = ChatMemoryPendingToggle(roomID: roomID,
                                              excluded: excluded,
                                              expectedGeneration: resolvedGeneration,
                                              requestId: resolvedRequestID)
        let isReplay = entry.unresolvedReplay == pending
        entry.inFlightToggle = pending
        entries[key] = entry

        let capturedEpoch = accountEpoch
        let seq = nextSequence()
        let gate = dispatchGate(accountID: accountID, epoch: capturedEpoch)

        do {
            let room = try await client.setRoomMemory(request, isCurrent: gate)
            guard isAccountEpochCurrent(accountID: accountID, epoch: capturedEpoch) else {
                return .failed(.cancelled)
            }
            var updated = entries[key] ?? RoomEntry()
            updated.inFlightToggle = nil
            updated.unresolvedReplay = nil
            entries[key] = updated
            // The stored outcome proves which generation our PUT produced. A
            // later GET may already have observed capability loss at that generation.
            applyRoomSnapshot(room, sequence: seq, accountID: accountID, allowSameGenerationUpdate: !isReplay)
            return .applied(room: room)
        } catch let failure as ChatMemoryFailure {
            guard isAccountEpochCurrent(accountID: accountID, epoch: capturedEpoch) else {
                return .failed(.cancelled)
            }
            return handleToggleFailure(failure, pending: pending, key: key, sequence: seq)
        } catch {
            guard isAccountEpochCurrent(accountID: accountID, epoch: capturedEpoch) else {
                return .failed(.cancelled)
            }
            return handleToggleFailure(.unknown, pending: pending, key: key, sequence: seq)
        }
    }

    /// Explicitly replays a retained pending toggle after a lost reply (`T6.2`),
    /// sending the exact same `requestId` and `expectedGeneration`.
    @discardableResult
    public func replayPendingToggle(roomID: String) async -> ChatMemoryToggleOutcome {
        guard let key = activeRoomKey(for: roomID),
              let replay = entries[key]?.unresolvedReplay else {
            return .failed(.invalidRequest)
        }
        return await setMemoryExcluded(roomID: roomID,
                                       excluded: replay.excluded,
                                       expectedGeneration: replay.expectedGeneration)
    }

    // MARK: - §9.2 Send Authority Gate (Fresh Single-Room GET ONLY)

    /// Evaluates §9.2 send authority for a protected send (a message sent from a room
    /// showing as protected, or queued behind "turn on").
    ///
    /// ALWAYS performs a fresh single-room `GET /api/matrix/v1/chat-memory?roomId=<id>`.
    /// NEVER trusts the display cache or a PUT/replayed PUT response.
    /// Releases (`.allow`) ONLY when all six §9.2 invariants hold:
    /// 1. Same active account and exact `roomId` match;
    /// 2. `eligible == true`;
    /// 3. `state == .excluded`;
    /// 4. `enforcement == .confirmed`;
    /// 5. `capability.enforced == true`;
    /// 6. `generation == intendedGeneration` (exact match; newer excluded generation holds).
    public func authorizeProtectedSend(roomID: String,
                                       intendedGeneration: Int64) async -> ChatMemorySendAuthorityDecision {
        guard let accountID = activeAccountID else {
            return .hold(.accountChanged)
        }
        guard ChatMemoryContract.isCanonicalRoomID(roomID) else {
            return .hold(.invalidRoomID)
        }
        guard (1...ChatMemoryContract.maxSafeInteger).contains(intendedGeneration) else {
            return .hold(.invalidIntendedGeneration)
        }
        guard !isComposerHeld(roomID: roomID) else {
            return .hold(.toggleInFlight)
        }
        guard pendingReplay(for: roomID) == nil else { return .hold(.unknown) }

        let capturedEpoch = accountEpoch
        let seq = nextSequence()
        let gate = dispatchGate(accountID: accountID, epoch: capturedEpoch)

        let freshRoom: ChatMemoryRoom
        do {
            freshRoom = try await client.fetchRoom(roomID: roomID, isCurrent: gate)
        } catch let failure as ChatMemoryFailure {
            guard isAccountEpochCurrent(accountID: accountID, epoch: capturedEpoch) else {
                return .hold(.accountChanged)
            }
            applyReadFailure(failure, accountID: accountID, roomID: roomID, sequence: seq)
            return .hold(mapSendHoldFailure(failure))
        } catch {
            guard isAccountEpochCurrent(accountID: accountID, epoch: capturedEpoch) else {
                return .hold(.accountChanged)
            }
            applyReadFailure(.unknown, accountID: accountID, roomID: roomID, sequence: seq)
            return .hold(.unknown)
        }

        guard isAccountEpochCurrent(accountID: accountID, epoch: capturedEpoch) else {
            return .hold(.accountChanged)
        }
        guard freshRoom.roomId == roomID else {
            markRoomDisplayOverride(.unknown, accountID: accountID, roomID: roomID, sequence: seq)
            return .hold(.unknown)
        }

        let key = ChatMemoryRoomKey(accountID: accountID, roomID: roomID)
        let previous = entries[key]

        // Always reconcile display cache from the fresh server snapshot when not regressive.
        applyRoomSnapshot(freshRoom, sequence: seq, accountID: accountID, allowSameGenerationUpdate: true)

        // If a toggle started while the send-authority GET was in flight, hold the send.
        guard !isComposerHeld(roomID: roomID) else {
            return .hold(.toggleInFlight)
        }
        guard pendingReplay(for: roomID) == nil else { return .hold(.unknown) }

        // Fail closed if the store already observed a strictly newer server generation.
        if let previouslyKnownGeneration = previous?.room?.generation, freshRoom.generation < previouslyKnownGeneration {
            return .hold(.generationChanged(expected: intendedGeneration, actual: previouslyKnownGeneration))
        }

        if !freshRoom.eligible {
            return .hold(.ineligible(freshRoom.ineligibleReason ?? .noVerifiedBinding))
        }
        switch freshRoom.state {
        case .resuming:
            return .hold(.resuming)
        case .included:
            return .hold(.included)
        case .excluded:
            break
        }
        if !freshRoom.capability.enforced {
            return .hold(.capabilityLost)
        }
        if freshRoom.enforcement == .applying {
            return .hold(.applying)
        }
        if freshRoom.generation != intendedGeneration {
            return .hold(.generationChanged(expected: intendedGeneration, actual: freshRoom.generation))
        }
        guard freshRoom.authorizesProtectedSend(expectedRoomId: roomID, expectedGeneration: intendedGeneration) else {
            return .hold(.unknown)
        }
        // A delayed GET can predate a failed OFF or a newer read that lost
        // eligibility/capability without a generation bump. Such evidence can
        // veto a send, never grant one.
        if let previous, previous.lastAppliedSequence > seq,
           previous.displayOverride != nil || previous.room?.showsProtectedBadge != true {
            return .hold(.unknown)
        }
        guard !Task.isCancelled else { return .hold(.unknown) }
        return .allow(room: freshRoom)
    }

    // MARK: - Internal Helpers

    private func activeRoomKey(for roomID: String) -> ChatMemoryRoomKey? {
        guard let accountID = activeAccountID, ChatMemoryContract.isCanonicalRoomID(roomID) else {
            return nil
        }
        return ChatMemoryRoomKey(accountID: accountID, roomID: roomID)
    }

    private func nextSequence() -> UInt64 {
        sequenceCounter &+= 1
        return sequenceCounter
    }

    private func isAccountEpochCurrent(accountID: String, epoch: UInt64) -> Bool {
        activeAccountID == accountID && accountEpoch == epoch
    }

    private func dispatchGate(accountID: String, epoch: UInt64) -> NativeDispatchGate {
        { [weak self] in
            self?.isAccountEpochCurrent(accountID: accountID, epoch: epoch) == true
        }
    }

    private func applyRoomSnapshot(_ incoming: ChatMemoryRoom,
                                   sequence: UInt64,
                                   accountID: String,
                                   allowSameGenerationUpdate: Bool,
                                   listRevision: Int64? = nil) {
        let key = ChatMemoryRoomKey(accountID: accountID, roomID: incoming.roomId)
        var entry = entries[key] ?? RoomEntry()

        if let existing = entry.room {
            if incoming.generation < existing.generation {
                // T6.3: Out-of-order reply with lower generation is discarded.
                return
            }
            if incoming.generation == existing.generation {
                // Between two list snapshots the server's revision outranks
                // local request order. Single-room reads have no such revision.
                let newerList = entry.displayOverride == nil && listRevision.map { revision in
                    entry.snapshotListRevision.map { revision > $0 } ?? false
                } == true
                guard allowSameGenerationUpdate, newerList || sequence >= entry.lastAppliedSequence else {
                    return
                }
            }
        } else if sequence < entry.lastAppliedSequence {
            return
        }

        entry.room = incoming
        entry.snapshotListRevision = listRevision
        entry.displayOverride = nil
        entry.lastAppliedSequence = max(entry.lastAppliedSequence, sequence)
        // Reads cannot identify which device advanced the generation. Retain
        // our request ID until the PUT is resolved or explicitly superseded.
        entries[key] = entry
    }

    private func applyReadFailure(_ failure: ChatMemoryFailure,
                                  accountID: String,
                                  roomID: String,
                                  sequence: UInt64) {
        switch failure {
        case .cancelled:
            return
        case .notOwnerRoom:
            markRoomDisplayOverride(.refused(.notOwnerRoom), accountID: accountID, roomID: roomID, sequence: sequence)
        case let .ineligible(reason, room):
            if let room, room.roomId == roomID {
                applyRoomSnapshot(room, sequence: sequence, accountID: accountID, allowSameGenerationUpdate: true)
            } else {
                markRoomDisplayOverride(.ineligible(reason), accountID: accountID, roomID: roomID, sequence: sequence)
            }
        case .unavailable, .unknown, .unauthorized, .invalidRequest, .enforcementUnavailable, .generationConflict:
            markRoomDisplayOverride(.unknown, accountID: accountID, roomID: roomID, sequence: sequence)
        }
    }

    private func markRoomDisplayOverride(_ state: ChatMemoryDisplayState,
                                         accountID: String,
                                         roomID: String,
                                         sequence: UInt64) {
        let key = ChatMemoryRoomKey(accountID: accountID, roomID: roomID)
        var entry = entries[key] ?? RoomEntry()
        guard sequence >= entry.lastAppliedSequence else { return }
        entry.displayOverride = state
        entry.lastAppliedSequence = sequence
        entries[key] = entry
    }

    private func markAccountRoomsUnknown(accountID: String, sequence: UInt64) {
        for (key, var entry) in entries where key.accountID == accountID {
            guard entry.inFlightToggle == nil, sequence >= entry.lastAppliedSequence else { continue }
            entry.displayOverride = .unknown
            entry.lastAppliedSequence = sequence
            entries[key] = entry
        }
    }

    private func handleToggleFailure(_ failure: ChatMemoryFailure,
                                     pending: ChatMemoryPendingToggle,
                                     key: ChatMemoryRoomKey,
                                     sequence: UInt64) -> ChatMemoryToggleOutcome {
        var entry = entries[key] ?? RoomEntry()
        entry.inFlightToggle = nil

        switch failure {
        case let .generationConflict(authoritativeRoom):
            // T6.1: Update display cache from server's authoritative Room and surface conflict.
            entry.unresolvedReplay = nil
            entries[key] = entry
            applyRoomSnapshot(authoritativeRoom,
                              sequence: sequence,
                              accountID: key.accountID,
                              allowSameGenerationUpdate: true)
            return .conflict(authoritativeRoom: authoritativeRoom)

        case .enforcementUnavailable:
            entry.unresolvedReplay = nil
            entry.displayOverride = .refused(.enforcementUnavailable)
            entry.lastAppliedSequence = max(entry.lastAppliedSequence, sequence)
            entries[key] = entry
            return .refused(.enforcementUnavailable)

        case let .ineligible(reason, room):
            entry.unresolvedReplay = nil
            entries[key] = entry
            if let room, room.roomId == key.roomID {
                applyRoomSnapshot(room, sequence: sequence, accountID: key.accountID, allowSameGenerationUpdate: true)
            } else {
                markRoomDisplayOverride(.ineligible(reason),
                                        accountID: key.accountID,
                                        roomID: key.roomID,
                                        sequence: sequence)
            }
            return .ineligible(reason: reason, room: room)

        case .notOwnerRoom:
            entry.unresolvedReplay = nil
            entry.displayOverride = .refused(.notOwnerRoom)
            entry.lastAppliedSequence = max(entry.lastAppliedSequence, sequence)
            entries[key] = entry
            return .refused(.notOwnerRoom)

        case .unavailable, .unknown:
            // §9.2 & T6.2: Timeout / 5xx -> `.unknown` (NEVER "did not apply"),
            // retaining the exact `requestId` for idempotent replay.
            entry.unresolvedReplay = pending
            entry.displayOverride = .unknown
            entry.lastAppliedSequence = max(entry.lastAppliedSequence, sequence)
            entries[key] = entry
            return .unknown(pendingReplay: pending)

        case .unauthorized, .cancelled:
            entry.unresolvedReplay = pending
            entry.displayOverride = .unknown
            entry.lastAppliedSequence = max(entry.lastAppliedSequence, sequence)
            entries[key] = entry
            return .failed(failure)

        case .invalidRequest:
            entry.unresolvedReplay = nil
            entries[key] = entry
            return .failed(.invalidRequest)
        }
    }

    private func mapSendHoldFailure(_ failure: ChatMemoryFailure) -> ChatMemorySendHoldReason {
        switch failure {
        case .unauthorized:
            return .unauthorized
        case .notOwnerRoom:
            return .notOwnerRoom
        case let .ineligible(reason, _):
            return .ineligible(reason)
        case .unavailable:
            return .unavailable
        case .invalidRequest:
            return .invalidRoomID
        case .unknown, .cancelled, .enforcementUnavailable, .generationConflict:
            return .unknown
        }
    }
}
