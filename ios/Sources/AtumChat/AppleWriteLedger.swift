import CryptoKit
import Foundation

// The device's effect-ID ledger for Apple writes (plan §2.2 W2/W4, §7.1 P0-3,
// §7.2 P1-4, audit F4 §2.3 "Write state machine" and G3). The app's
// `AppleWriteLedgerStore` persists this value (file-protected JSON in the
// app container, scoped by account) and calls `markInFlightAsOutcomeUnknown`
// at startup. The steps:
//
//  1. `begin` writes `pending(effect_id)`, bound to the owner event, the
//     operation, a SHA-256 digest of the validated arguments and the turn's
//     end; persist it before going on. A full ledger answers `unavailable`
//     rather than drop a record whose turn is live.
//  2. Show the exact-preview confirm sheet if `decide` asks for it.
//  3. Save with `commit: true`.
//  4. `finish` writes `done` with the response to repeat.
//
// A crash or throw between 1 and 4 leaves `outcome_unknown`, which is
// terminal: it is never re-executed here, by the platform, or on another
// device. A repeat of an `effect_id` that is `done` returns the stored
// response without a second save, so a same-device retransmit after the
// notification extension swallowed the first answer (G3) is safe. The same
// effect ID with different arguments is a `conflict`: it never gets the
// first write's receipt and never runs.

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
    /// SHA-256 (lowercase hex) of the canonical `(op, args)` JSON. A repeat
    /// of the effect ID with any other digest is a `conflict` (Desktop's
    /// `UtilityWriteLedger`, `write-ledger.ts:33-57`).
    public var argumentsDigest: String
    public var state: AppleWriteState
    public var outcome: AppleWriteOutcome?
    public var updatedAt: Date
    /// The end of the owner turn this write belongs to. Until then the record
    /// is never evicted: it guards the retransmit and the W2 count.
    public var turnExpiresAt: Date

    /// Reclaimable only once terminal and past its turn.
    func isReclaimable(now: Date) -> Bool {
        state != .pending && turnExpiresAt <= now
    }
}

public struct AppleWriteLedger: Codable, Hashable, Sendable {
    /// W2: at most three reminder completions per owner message.
    public static let completionsPerTurn = 3
    /// The owner turn's lifetime (`OwnSendLog.window`): the default
    /// `turnExpiresAt` when the caller does not pass the turn's own end.
    public static let turnLifetime: TimeInterval = OwnSendLog.window
    /// Effect IDs are retransmitted within the 10-minute turn window; a day
    /// is ample. Terminal records past their turn and older than this are
    /// pruned.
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
        /// The effect ID was used for a different write (owner event,
        /// operation or arguments): `conflict`.
        case conflict
        /// The ledger is full of records it may not drop (pending, or within
        /// a live turn): `unavailable`, run nothing. Fails closed so a full
        /// ledger never forgets a live effect ID or a counted completion.
        case unavailable

        /// The status to answer with when nothing runs.
        public var status: AppleDeviceStatus? {
            switch self {
            case .proceed: nil
            case let .replay(outcome): outcome.status
            case .outcomeUnknown: .outcomeUnknown
            case .limitReached: .limitReached
            case .conflict: .conflict
            case .unavailable: .unavailable
            }
        }
    }

    public private(set) var records: [String: AppleWriteRecord] = [:]

    public init() {}

    public func record(effectID: String) -> AppleWriteRecord? {
        records[effectID]
    }

    /// The stable digest of a write: SHA-256 over the canonical (sorted-key)
    /// JSON of `{"args": …, "op": …}` built from the validated arguments.
    public static func argumentsDigest(_ args: AppleDeviceArgs) -> String {
        let canonical = AppleDeviceJSON.object(["op": .string(args.operation.rawValue), "args": args.json])
        return SHA256.hash(data: Data(canonical.encodedString.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Step 1. Only `proceed` may lead to a save. `turnExpiresAt` is the end
    /// of the owner turn (own send + 10 minutes); it defaults to `now` + 10
    /// minutes, which is never earlier than the turn's real end.
    public mutating func begin(effectID: String, ownerEventID: String, args: AppleDeviceArgs,
                               turnExpiresAt: Date? = nil, now: Date) -> Begin {
        let operation = args.operation
        guard operation.isWrite, !effectID.isEmpty, !ownerEventID.isEmpty else { return .conflict }
        let digest = Self.argumentsDigest(args)
        if let existing = records[effectID] {
            guard existing.ownerEventID == ownerEventID, existing.operation == operation,
                  existing.argumentsDigest == digest else { return .conflict }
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
        guard records.count < Self.capacity else { return .unavailable }
        records[effectID] = AppleWriteRecord(effectID: effectID, ownerEventID: ownerEventID, operation: operation,
                                             argumentsDigest: digest, state: .pending, outcome: nil, updatedAt: now,
                                             turnExpiresAt: turnExpiresAt ?? now.addingTimeInterval(Self.turnLifetime))
        return .proceed
    }

    /// `begin` for a parsed write request.
    public mutating func begin(_ request: AppleDeviceRequest, turnExpiresAt: Date? = nil, now: Date) -> Begin {
        begin(effectID: request.effectID ?? "", ownerEventID: request.ownerEventID, args: request.args,
              turnExpiresAt: turnExpiresAt, now: now)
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

    /// Drops terminal records past their turn and the retention, then, at
    /// capacity, the oldest terminal records whose turn has ended. A pending
    /// record, or any record whose turn is still live, is never dropped: if
    /// nothing is reclaimable the ledger stays full and `begin` answers
    /// `unavailable`.
    public mutating func prune(now: Date) {
        records = records.filter {
            !$0.value.isReclaimable(now: now) || now.timeIntervalSince($0.value.updatedAt) < Self.retention
        }
        guard records.count >= Self.capacity else { return }
        let reclaimable = records.values.filter { $0.isReclaimable(now: now) }
            .sorted { ($0.turnExpiresAt, $0.updatedAt, $0.effectID) < ($1.turnExpiresAt, $1.updatedAt, $1.effectID) }
        for record in reclaimable {
            guard records.count >= Self.capacity else { break }
            records[record.effectID] = nil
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
