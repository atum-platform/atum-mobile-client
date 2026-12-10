import Foundation

// The phone's execution gate for `io.atum.device.request` (audit F4 §2.3,
// plan §2.5 step 4 as amended by §7.2 P1-3/P1-4). Every check must pass, or
// the request is dropped with no EventKit or Contacts call. The gate is a
// pure function over facts the bridge injects from the SDK (encryption info,
// shield), the room proof (`requireVoiceNoteAssistantRoom`), the scene phase
// and the source state; this file imports neither the SDK nor UIKit.
//
// The nine checks, in the order they run:
//  1. Encrypted transport (`encryptionInfo != nil`); cleartext is dropped.
//  2. The SDK-attested sender is one of the owner's own assistants.
//  3. A sender device is present and the strict shield is not red for
//     `unknownDevice` or `mismatchedSender`.
//  9. The closed operation map parses with exact keys and bounds. It runs
//     here because checks 4–7 read the request's fields.
//  4. The room is proven a two-member private Megolm assistant room with
//     that exact assistant.
//  5. `owner_event_id` is in this phone's own-send log within 10 minutes and
//     `nonce` equals the nonce this phone put in that turn's origin hint
//     (closes G1: the hint is Olm-encrypted to the assistant).
//  6. `now < min(expires_at, ownSend + 10 min)` on the phone's own clock.
//  7. `id` is unseen and fewer than 20 requests were served for that owner
//     event. The 21st gets `limit_reached` (no device call).
//  8. Foreground and session currency (`phone_not_open`), then the source
//     switch (`source_off`), then the OS grant (`needs_permission`).
//
// A `respond` verdict for `source_off` / `needs_permission` has already
// passed checks 5 and 8a, so the turn was typed on this phone and the app is
// in front: `AppleSourcesPolicy.contextualPrompt` decides whether a card or
// the OS dialog may show.

/// The strict-shield codes that drop a request (audit G1).
public enum AppleShieldRedFlag: String, Hashable, Sendable {
    case unknownDevice = "unknown_device"
    case mismatchedSender = "mismatched_sender"
}

/// What the SDK reports about how a to-device message arrived.
public struct AppleDeviceTransportFacts: Hashable, Sendable {
    /// `ToDeviceMessage.encryptionInfo != nil`.
    public var isEncrypted: Bool
    /// `encryptionInfo.senderId`: attested. Never the outer `senderId`.
    public var attestedSenderID: String?
    /// `encryptionInfo.senderDeviceId` (claimed; bound by the nonce echo).
    public var senderDeviceID: String?
    /// `shieldStateStrict` when it is red with one of the dropping codes.
    public var shieldRedFlag: AppleShieldRedFlag?

    public init(isEncrypted: Bool, attestedSenderID: String?, senderDeviceID: String?,
                shieldRedFlag: AppleShieldRedFlag? = nil) {
        self.isEncrypted = isEncrypted
        self.attestedSenderID = attestedSenderID
        self.senderDeviceID = senderDeviceID
        self.shieldRedFlag = shieldRedFlag
    }
}

/// The phone's state when a request is judged.
public struct AppleDeviceContextFacts: Hashable, Sendable {
    /// The owner's enrolled own-assistant Matrix user IDs.
    public var ownAssistantIDs: Set<String>
    /// The assistant `requireVoiceNoteAssistantRoom` proved the request's
    /// `room_id` belongs to; nil when the proof failed.
    public var provenRoomAssistantID: String?
    public var now: Date
    public var sceneIsActive: Bool
    public var sessionIsCurrent: Bool
    /// Per source, from `AppleSourcesPolicy.uiState`; a missing source is off.
    public var sources: [AppleSource: AppleSourceUIState]

    public init(ownAssistantIDs: Set<String>, provenRoomAssistantID: String?, now: Date, sceneIsActive: Bool,
                sessionIsCurrent: Bool, sources: [AppleSource: AppleSourceUIState]) {
        self.ownAssistantIDs = ownAssistantIDs
        self.provenRoomAssistantID = provenRoomAssistantID
        self.now = now
        self.sceneIsActive = sceneIsActive
        self.sessionIsCurrent = sessionIsCurrent
        self.sources = sources
    }
}

/// Why a request was dropped without an answer. A closed log code.
public enum AppleDeviceGateDrop: String, Error, Hashable, Sendable {
    case cleartext
    case senderNotOwnAssistant = "sender_not_own_assistant"
    case deviceNotTrusted = "device_not_trusted"
    case malformed
    case roomNotProven = "room_not_proven"
    case notOwnSend = "not_own_send"
    case nonceMismatch = "nonce_mismatch"
    case expired
    case replay
}

/// A request that passed checks 1–7, with the only address its answer may
/// go to: the attested sender and its device.
public struct AppleDeviceAdmission: Hashable, Sendable {
    public var request: AppleDeviceRequest
    public var replyUserID: String
    public var replyDeviceID: String
}

public enum AppleDeviceGateVerdict: Hashable, Sendable {
    /// No answer and no device call.
    case drop(AppleDeviceGateDrop)
    /// Answer with this status; no device call.
    case respond(AppleDeviceAdmission, AppleDeviceStatus)
    /// Every check passed: run the operation (writes then go through
    /// `AppleWriteLedger` and the OD-2 decision).
    case execute(AppleDeviceAdmission)
}

/// The gate and its two pieces of memory. The app keeps one per signed-in
/// session and calls `clear()` on sign-out.
public struct AppleDeviceGate: Hashable, Sendable {
    public var ownSends: OwnSendLog
    public var replay: RequestReplayGuard

    public init(ownSends: OwnSendLog = OwnSendLog(), replay: RequestReplayGuard = RequestReplayGuard()) {
        self.ownSends = ownSends
        self.replay = replay
    }

    /// Checks 1–3 and 9: stateless. The bridge runs this first and proves the
    /// room (an SDK await) only for a request that survives it.
    public static func screen(content: String, transport: AppleDeviceTransportFacts,
                              ownAssistantIDs: Set<String>) -> Result<AppleDeviceRequest, AppleDeviceGateDrop> {
        if let drop = screenTransport(transport, ownAssistantIDs: ownAssistantIDs) { return .failure(drop) }
        guard let request = try? AppleDeviceRequest.parse(content) else { return .failure(.malformed) }
        return .success(request)
    }

    /// `io.atum.device.cancel` passes the same transport checks (1–3).
    public static func screenCancel(content: String, transport: AppleDeviceTransportFacts,
                                    ownAssistantIDs: Set<String>) -> AppleDeviceCancel? {
        guard screenTransport(transport, ownAssistantIDs: ownAssistantIDs) == nil else { return nil }
        return try? AppleDeviceCancel.parse(content)
    }

    /// All nine checks. Admission (check 7) records the request ID and counts
    /// it against its owner event, so call this once per received message.
    public mutating func evaluate(content: String, transport: AppleDeviceTransportFacts,
                                  context: AppleDeviceContextFacts) -> AppleDeviceGateVerdict {
        let request: AppleDeviceRequest
        switch Self.screen(content: content, transport: transport, ownAssistantIDs: context.ownAssistantIDs) {
        case let .failure(drop): return .drop(drop)
        case let .success(value): request = value
        }
        // Checked non-nil by `screenTransport`.
        let sender = transport.attestedSenderID ?? "", device = transport.senderDeviceID ?? ""

        // 4. The room belongs to this exact assistant.
        guard context.provenRoomAssistantID == sender else { return .drop(.roomNotProven) }

        // 5. This phone sent the owner event, in this room, to this assistant,
        //    within 10 minutes, and the nonce is the one it put in the hint.
        guard let sent = ownSends.entry(for: request.ownerEventID, now: context.now),
              sent.roomID == request.roomID, sent.assistantID == sender else { return .drop(.notOwnSend) }
        guard Self.constantTimeEqual(request.nonce, sent.nonce) else { return .drop(.nonceMismatch) }

        // 6. Unexpired on the phone's own clock.
        let deadline = min(request.expiresAt, sent.sentAt.addingTimeInterval(OwnSendLog.window))
        guard context.now < deadline else { return .drop(.expired) }

        // 7. Replay and the per-turn cap.
        let admission = AppleDeviceAdmission(request: request, replyUserID: sender, replyDeviceID: device)
        switch replay.admit(requestID: request.id, ownerEventID: request.ownerEventID, now: context.now) {
        case .replay: return .drop(.replay)
        case .limitReached: return .respond(admission, .limitReached)
        case .admitted: break
        }

        // 8. In front, current session, switch on, OS grant present.
        guard context.sceneIsActive, context.sessionIsCurrent else { return .respond(admission, .phoneNotOpen) }
        if let source = request.operation.source,
           let status = (context.sources[source] ?? .off).gateStatus {
            return .respond(admission, status)
        }
        return .execute(admission)
    }

    /// Sign-out: forget every own send and every seen request.
    public mutating func clear() {
        ownSends.clear()
        replay.clear()
    }

    private static func screenTransport(_ transport: AppleDeviceTransportFacts,
                                        ownAssistantIDs: Set<String>) -> AppleDeviceGateDrop? {
        guard transport.isEncrypted else { return .cleartext }
        guard let sender = transport.attestedSenderID, !sender.isEmpty, ownAssistantIDs.contains(sender) else {
            return .senderNotOwnAssistant
        }
        guard let device = transport.senderDeviceID, !device.isEmpty, transport.shieldRedFlag == nil else {
            return .deviceNotTrusted
        }
        return nil
    }

    /// Byte-wise comparison whose time does not depend on where the inputs
    /// differ. Empty never matches.
    static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8), right = Array(rhs.utf8)
        guard !left.isEmpty, left.count == right.count else { return false }
        var difference: UInt8 = 0
        for index in left.indices { difference |= left[index] ^ right[index] }
        return difference == 0
    }
}

/// The owner turns this phone sent to an assistant in the last 10 minutes,
/// written on the send queue's `sentEvent` together with the origin hint.
/// Bounded; expired entries never answer and are pruned on every write.
public struct OwnSendLog: Hashable, Sendable {
    public static let window: TimeInterval = 600
    public static let capacity = 256

    public struct Entry: Hashable, Sendable {
        public var roomID: String
        public var assistantID: String
        public var nonce: String
        public var sentAt: Date

        public init(roomID: String, assistantID: String, nonce: String, sentAt: Date) {
            self.roomID = roomID
            self.assistantID = assistantID
            self.nonce = nonce
            self.sentAt = sentAt
        }
    }

    public private(set) var entries: [String: Entry] = [:]

    public init() {}

    public mutating func record(ownerEventID: String, roomID: String, assistantID: String, nonce: String,
                                sentAt: Date) {
        guard !ownerEventID.isEmpty, !roomID.isEmpty, !assistantID.isEmpty, !nonce.isEmpty else { return }
        prune(now: sentAt)
        entries[ownerEventID] = Entry(roomID: roomID, assistantID: assistantID, nonce: nonce, sentAt: sentAt)
        while entries.count > Self.capacity,
              let oldest = entries.min(by: { $0.value.sentAt < $1.value.sentAt })?.key {
            entries[oldest] = nil
        }
    }

    /// The entry while it is live: sent no later than `now` and less than 10
    /// minutes before it.
    public func entry(for ownerEventID: String, now: Date) -> Entry? {
        guard let entry = entries[ownerEventID] else { return nil }
        let age = now.timeIntervalSince(entry.sentAt)
        return age >= 0 && age < Self.window ? entry : nil
    }

    /// Prompt authority: a turn typed or spoken on this phone, still live.
    public func contains(ownerEventID: String, now: Date) -> Bool {
        entry(for: ownerEventID, now: now) != nil
    }

    public mutating func prune(now: Date) {
        entries = entries.filter { now.timeIntervalSince($0.value.sentAt) < Self.window }
    }

    public mutating func clear() {
        entries.removeAll()
    }
}

/// Seen request IDs and the per-owner-event served count (cap 20). Entries
/// outlive the 10-minute own-send window by a margin, so an evicted ID can
/// only belong to a turn the gate already refuses at checks 5–6.
public struct RequestReplayGuard: Hashable, Sendable {
    public static let perTurnCap = 20
    public static let seenCapacity = 1_024
    public static let retention: TimeInterval = OwnSendLog.window + 300

    public enum Admission: Hashable, Sendable {
        case admitted
        case replay
        case limitReached
    }

    struct Served: Hashable, Sendable {
        var count: Int
        var lastAt: Date
    }

    private(set) var seen: [String: Date] = [:]
    private(set) var served: [String: Served] = [:]

    public init() {}

    public mutating func admit(requestID: String, ownerEventID: String, now: Date) -> Admission {
        prune(now: now)
        guard seen[requestID] == nil else { return .replay }
        seen[requestID] = now
        while seen.count > Self.seenCapacity, let oldest = seen.min(by: { $0.value < $1.value })?.key {
            seen[oldest] = nil
        }
        var turn = served[ownerEventID] ?? Served(count: 0, lastAt: now)
        guard turn.count < Self.perTurnCap else { return .limitReached }
        turn.count += 1
        turn.lastAt = now
        served[ownerEventID] = turn
        return .admitted
    }

    public func servedCount(ownerEventID: String) -> Int {
        served[ownerEventID]?.count ?? 0
    }

    public mutating func prune(now: Date) {
        seen = seen.filter { now.timeIntervalSince($0.value) < Self.retention }
        served = served.filter { now.timeIntervalSince($0.value.lastAt) < Self.retention }
    }

    public mutating func clear() {
        seen.removeAll()
        served.removeAll()
    }
}
