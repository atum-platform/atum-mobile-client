import Foundation

// The device's effect-ID ledger for Apple writes (plan §2.2 W2/W4, §7.1 P0-3,
// §7.2 P1-4, audit F4 §2.3 "Write state machine" and G3). The app's
// `AppleWriteLedgerStore` persists this value (file-protected JSON in the
// app container, scoped by account) and calls `markInFlightAsOutcomeUnknown`
// at startup. The steps:
//
//  1. `begin` writes `pending(effect_id)`; persist it before going on.
//  2. Show the exact-preview confirm sheet if `decide` asks for it.
//  3. Save with `commit: true`.
//  4. `finish` writes `done` with the response to repeat.
//
// A crash or throw between 1 and 4 leaves `outcome_unknown`, which is
// terminal: it is never re-executed here, by the platform, or on another
// device. A repeat of an `effect_id` that is `done` returns the stored
// response without a second save, so a same-device retransmit after the
// notification extension swallowed the first answer (G3) is safe.

/// Where a write lands: the OS default calendar or reminder list (or the
/// completed reminder's list).
public struct AppleWriteDestination: Hashable, Sendable {
    /// Proven strictly personal: not shared and not subscribed.
    public var verifiedPersonal: Bool

    public init(verifiedPersonal: Bool) {
        self.verifiedPersonal = verifiedPersonal
    }

    /// EventKit has no public sharing API (audit G4), so only a local,
    /// unsubscribed calendar or list is verified personal. iCloud, CalDAV,
    /// Exchange, subscription and birthday calendars are not.
    public static func eventKit(isLocal: Bool, isSubscribed: Bool) -> AppleWriteDestination {
        AppleWriteDestination(verifiedPersonal: isLocal && !isSubscribed)
    }
}

/// OD-2's answer for one write.
public enum AppleWriteDecision: Hashable, Sendable {
    /// Save with no dialog; the reply echoes what was saved.
    case autoSave
    /// Show the exact preview on this phone first.
    case confirmRequired(reason: Reason)

    /// One reason line on the confirm sheet, in priority order.
    public enum Reason: String, Hashable, Sendable {
        /// Changing or removing an existing item (Wave 2+ `calendar.update`).
        case mutationRequiresConfirm = "mutation"
        /// The turn is not a live personal owner turn.
        case notLiveOwnerTurn = "not_live_owner_turn"
        /// Untrusted external content was read earlier in the turn.
        case externalContentRead = "external_content"
        /// The destination is shared, or cannot be shown to be personal.
        case destinationUnverifiedOrShared = "destination_unverified"
    }
}

public enum AppleWriteState: String, Codable, Hashable, Sendable {
    case pending
    case done
    case outcomeUnknown = "outcome_unknown"
}

/// The known outcome of a write that reached `done`: `ok` with the device's
/// echo, or a terminal answer that saved nothing (`cancelled`,
/// `confirm_required` on timeout, `conflict`).
public struct AppleWriteOutcome: Codable, Hashable, Sendable {
    public var status: AppleDeviceStatus
    public var result: AppleDeviceJSON?

    public init(status: AppleDeviceStatus, result: AppleDeviceJSON? = nil) {
        self.status = status
        self.result = status == .ok ? result : nil
    }
}

public struct AppleWriteRecord: Codable, Hashable, Sendable {
    public var effectID: String
    public var ownerEventID: String
    public var operation: AppleDeviceOperation
    public var state: AppleWriteState
    public var outcome: AppleWriteOutcome?
    public var updatedAt: Date
}

public struct AppleWriteLedger: Codable, Hashable, Sendable {
    /// W2: at most three reminder completions per owner message.
    public static let completionsPerTurn = 3
    /// Effect IDs are retransmitted within the 10-minute turn window; a day
    /// is ample. Records older than this are pruned.
    public static let retention: TimeInterval = 86_400
    public static let capacity = 512

    public enum Begin: Hashable, Sendable {
        /// New effect, recorded `pending`: persist, then run it.
        case proceed
        /// Already done: answer with this, run nothing.
        case replay(AppleWriteOutcome)
        /// Pending or unknown: answer `outcome_unknown`, run nothing.
        case outcomeUnknown
        /// The fourth completion for this owner message: `limit_reached`.
        case limitReached
        /// The effect ID was used for a different write: `conflict`.
        case conflict

        /// The status to answer with when nothing runs.
        public var status: AppleDeviceStatus? {
            switch self {
            case .proceed: nil
            case let .replay(outcome): outcome.status
            case .outcomeUnknown: .outcomeUnknown
            case .limitReached: .limitReached
            case .conflict: .conflict
            }
        }
    }

    public private(set) var records: [String: AppleWriteRecord] = [:]

    public init() {}

    public func record(effectID: String) -> AppleWriteRecord? {
        records[effectID]
    }

    /// Step 1. Only `proceed` may lead to a save.
    public mutating func begin(effectID: String, ownerEventID: String, operation: AppleDeviceOperation,
                               now: Date) -> Begin {
        guard operation.isWrite, !effectID.isEmpty, !ownerEventID.isEmpty else { return .conflict }
        if let existing = records[effectID] {
            guard existing.ownerEventID == ownerEventID, existing.operation == operation else { return .conflict }
            switch existing.state {
            case .done: return existing.outcome.map(Begin.replay) ?? .outcomeUnknown
            case .pending, .outcomeUnknown: return .outcomeUnknown
            }
        }
        if operation == .remindersComplete,
           completionCount(ownerEventID: ownerEventID) >= Self.completionsPerTurn {
            return .limitReached
        }
        prune(now: now)
        records[effectID] = AppleWriteRecord(effectID: effectID, ownerEventID: ownerEventID, operation: operation,
                                             state: .pending, outcome: nil, updatedAt: now)
        return .proceed
    }

    /// Step 4: the save returned (or the person cancelled before it). Only a
    /// pending record moves; a terminal one never changes.
    public mutating func finish(effectID: String, outcome: AppleWriteOutcome, now: Date) {
        guard var record = records[effectID], record.state == .pending else { return }
        record.state = .done
        record.outcome = outcome
        record.updatedAt = now
        records[effectID] = record
    }

    /// The save threw, or its result cannot be known.
    public mutating func markOutcomeUnknown(effectID: String, now: Date) {
        guard var record = records[effectID], record.state == .pending else { return }
        record.state = .outcomeUnknown
        record.updatedAt = now
        records[effectID] = record
    }

    /// Startup: a `pending` record survived a killed process, so its save may
    /// or may not have happened. Returns how many records moved.
    @discardableResult
    public mutating func markInFlightAsOutcomeUnknown() -> Int {
        var moved = 0
        for (effectID, record) in records where record.state == .pending {
            records[effectID]?.state = .outcomeUnknown
            moved += 1
        }
        return moved
    }

    /// Completions begun for this owner message, in any state: a pending or
    /// unknown one may have saved, so it counts.
    public func completionCount(ownerEventID: String) -> Int {
        records.values.filter { $0.ownerEventID == ownerEventID && $0.operation == .remindersComplete }.count
    }

    /// Drops terminal records past the retention, then the oldest terminal
    /// ones over capacity. A pending record is never dropped.
    public mutating func prune(now: Date) {
        records = records.filter { $0.value.state == .pending || now.timeIntervalSince($0.value.updatedAt) < Self.retention }
        while records.count >= Self.capacity,
              let oldest = records.values.filter({ $0.state != .pending }).min(by: { $0.updatedAt < $1.updatedAt }) {
            records[oldest.effectID] = nil
        }
    }

    /// Sign-out or account deletion.
    public mutating func purge() {
        records.removeAll()
    }

    /// OD-2 (plan §7.4, binding for P0-3). Auto-save only when the turn is a
    /// live personal owner turn, no untrusted external content was read in
    /// it, the write creates or completes (never changes or removes), and the
    /// destination is verified personal. Otherwise the exact preview, with
    /// the first reason that applies.
    public static func decide(kind: AppleWriteKind, liveOwnerTurn: Bool, externalContentReadInTurn: Bool,
                              destination: AppleWriteDestination) -> AppleWriteDecision {
        if kind == .update || kind == .delete { return .confirmRequired(reason: .mutationRequiresConfirm) }
        if !liveOwnerTurn { return .confirmRequired(reason: .notLiveOwnerTurn) }
        if externalContentReadInTurn { return .confirmRequired(reason: .externalContentRead) }
        if !destination.verifiedPersonal { return .confirmRequired(reason: .destinationUnverifiedOrShared) }
        return .autoSave
    }

    /// `decide` for a parsed request. A read is not a write and gets nil.
    public static func decide(_ request: AppleDeviceRequest, liveOwnerTurn: Bool,
                              destination: AppleWriteDestination) -> AppleWriteDecision? {
        guard let kind = request.operation.writeKind,
              let external = request.args.externalContentReadInTurn else { return nil }
        return decide(kind: kind, liveOwnerTurn: liveOwnerTurn, externalContentReadInTurn: external,
                      destination: destination)
    }
}
