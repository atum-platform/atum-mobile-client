import Foundation

// The phone's side of the frozen Platform pack `atum.calls/1`
// (`spec/calls/v1`, REQ-CALLS-VIDEO-MATRIX-RTC-01, Phase 1 slice P2).
//
// Offline only: wire shapes, the call-membership state key, refusal codes and
// how a client handles them, and the one membership state machine a client can
// observe. No transport, no media, no UI. The server is the authority for every
// rule; a client evaluates them only to decide which controls to show.
//
// Not covered by this pack, so nothing here models them: T7i, F11-i and an
// rtc-status resource. The internal resource and the slot machine are
// server-only (gate <-> module) and are not part of the client.

public enum CallsContractV1 {
    public static let contractID = "atum.calls"
    public static let version = 1
    public static let pinnedSHA256 = "a06f86abeb9cf3b0b0d57eea820d15c05ae549849ea415c3b15f0144f518d50e"

    public enum EventType {
        /// The only call-membership type. One state key per device.
        public static let callMember = "org.matrix.msc3401.call.member"
        /// Refused outright with `unsupported_type`; never gated, never read.
        public static let refusedMemberAliases = ["m.call.member", "m.rtc.member"]
        public static let ring = "org.matrix.msc4075.rtc.notification"
        public static let decline = "org.matrix.msc4310.rtc.decline"
        public static let powerLevels = "m.room.power_levels"
    }

    /// Homeserver-relative routes a client calls, both `POST` with the device's own access token.
    public enum Route {
        public static let method = "POST"
        public static let enable = "/_synapse/client/atum/rtc/v1/enable"
        public static let token = "/_synapse/client/atum/rtc/v1/get_token"
    }

    /// The only `slot_id` a client sends.
    public static let slotID = "m.call#ROOM"
    public static let application = "m.call"

    public enum Limits {
        public static let maxParticipants: Int64 = 12
        public static let slotReservationTTLSeconds: Int64 = 30
        public static let sessionStartsPerWindow: Int64 = 6
        public static let sessionStartWindowSeconds: Int64 = 60
        public static let powerLevelCASTTLSeconds: Int64 = 10
        public static let enableAttempts: Int64 = 3
        public static let tokenMaxLifetimeSeconds: Int64 = 600
        public static let unknownCeilingSeconds: Int64 = 900
        public static let internalHMACMaxSkewSeconds: Int64 = 60
        public static let membershipDefaultExpiresMs: Int64 = 14_400_000
        public static let ringLifetimeMs: Int64 = 30_000
        public static let maxEventDelaySeconds: Int64 = 30
        public static let maxDelayedEventsPerUser: Int64 = 8
        public static let tokenNoMembershipRetries: Int64 = 3
        public static let tokenNoMembershipRetryWindowMs: Int64 = 2_000
        public static let tokenRetryAfterCapSeconds: Int64 = 5
        public static let tokenMaxAttempts: Int64 = 3
        public static let mediaKeyDeadlineSeconds: Int64 = 15
        public static let maxHeldKeys: Int64 = 32
    }

    // MARK: Wire types (`contract.json` -> `types`)

    static let mxidPattern = #"@[^:\s]+:[^\s]+"#
    static let roomIDPattern = #"![^:/\\\s]+:[^/\\\s]+|![A-Za-z0-9_-]+"#
    static let deviceIDPattern = #"[!-~](?:[ -~]*[!-~])?"#
    static let reasonCodePattern = #"[a-z][a-z0-9_]*"#
    static let errcodePattern = #"[A-Z][A-Z0-9_.]*"#

    static func mxid(_ value: String) throws -> String {
        try checkedString(value, minimum: 4, maximum: 255, pattern: mxidPattern)
    }
    static func roomID(_ value: String) throws -> String {
        try checkedString(value, minimum: 2, maximum: 255, pattern: roomIDPattern)
    }
    static func deviceID(_ value: String) throws -> String {
        try checkedString(value, minimum: 1, maximum: 255, pattern: deviceIDPattern)
    }

    /// Code-point equality. Swift `==` folds canonically equivalent text
    /// (U+212A equals "K"); the provider compares exact code points.
    static func exact(_ left: String, _ right: String) -> Bool {
        left.unicodeScalars.elementsEqual(right.unicodeScalars)
    }

    // MARK: Directions and forbidden fields

    enum Direction {
        case clientToHomeserver, homeserverToClient, memberToRoom

        /// Exact names; every direction also forbids any key containing `secret`.
        var forbidden: Set<String> {
            switch self {
            case .clientToHomeserver: ["user_id", "claimed_user_id", "sender", "access_token", "jwt"]
            case .homeserverToClient: ["access_token", "as_token", "hs_token"]
            case .memberToRoom: ["access_token", "jwt"]
            }
        }
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data, direction: Direction) throws -> T {
        try rejectSecretKeys(JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed))
        return try NativeAPI.decode(type, from: data, forbidden: direction.forbidden)
    }

    /// The pack's `*secret*` wildcard: case-insensitive, at every depth.
    private static func rejectSecretKeys(_ value: Any) throws {
        if let object = value as? [String: Any] {
            for (key, child) in object {
                if key.range(of: "secret", options: .caseInsensitive) != nil { throw ContractViolation.forbiddenField }
                try rejectSecretKeys(child)
            }
        } else if let array = value as? [Any] {
            for child in array { try rejectSecretKeys(child) }
        }
    }
}

// MARK: - Actions and reason codes

/// The five admission actions and which checks each runs (README §3).
public enum CallAction: String, CaseIterable, Sendable {
    case join, refresh, leave, token, maintain

    public struct Checks: Equatable, Sendable {
        public let stateKeyOwnership, callStartRule, liveMembership, capacity, sessionStartBudget: Bool
    }

    public var checks: Checks {
        switch self {
        case .join: Checks(stateKeyOwnership: true, callStartRule: true, liveMembership: false,
                           capacity: true, sessionStartBudget: true)
        case .refresh: Checks(stateKeyOwnership: true, callStartRule: true, liveMembership: true,
                              capacity: false, sessionStartBudget: false)
        case .leave: Checks(stateKeyOwnership: true, callStartRule: false, liveMembership: false,
                            capacity: false, sessionStartBudget: false)
        case .token, .maintain: Checks(stateKeyOwnership: false, callStartRule: true, liveMembership: true,
                                       capacity: false, sessionStartBudget: false)
        }
    }
}

/// `reasons.admission`: one stable code per refused admission.
public enum CallAdmissionReason: String, CaseIterable, Error, Sendable {
    case notOwner = "not_owner", notJoined = "not_joined", notHuman = "not_human", mixedRoom = "mixed_room"
    case callsNotEnabled = "calls_not_enabled", noPeer = "no_peer", callsOff = "calls_off", callFull = "call_full"
    case noMembership = "no_membership", identityMismatch = "identity_mismatch"
    case registryUnknown = "registry_unknown", insufficientPower = "insufficient_power"

    public var httpStatus: Int { self == .registryUnknown ? 503 : 403 }
}

/// `reasons.module`: codes the Synapse module itself raises.
public enum CallModuleReason: String, CaseIterable, Error, Sendable {
    case unsupportedType = "unsupported_type", rateLimited = "rate_limited", callsRestricted = "calls_restricted"
    case conflict, invalidRoom = "invalid_room", noMembership = "no_membership"
    case deviceUnverified = "device_unverified", invalidHMAC = "invalid_hmac"
    case invalidJSON = "invalid_json", invalidRequest = "invalid_request"

    public var httpStatus: Int {
        switch self {
        case .rateLimited: 429
        case .conflict: 409
        case .invalidRoom, .invalidJSON, .invalidRequest: 400
        case .invalidHMAC: 401
        case .unsupportedType, .callsRestricted, .noMembership, .deviceUnverified: 403
        }
    }
}

/// The four media-key states every Atum client reports (README §12).
public enum CallMediaKeyState: String, CaseIterable, Sendable {
    case contractBroken = "contract_broken", keysUnavailable = "keys_unavailable"
    case keyTargetUnknown = "key_target_unknown", senderDeviceUnknown = "sender_device_unknown"
}

// MARK: - Event types

public enum CallMembershipEventType {
    /// `true` for the membership type, `false` for any unrelated type. A
    /// membership alias throws `unsupported_type`: it has no ungated path.
    public static func isCallMembership(_ eventType: String) throws -> Bool {
        if CallsContractV1.EventType.refusedMemberAliases.contains(where: { CallsContractV1.exact($0, eventType) }) {
            throw CallModuleReason.unsupportedType
        }
        return CallsContractV1.exact(eventType, CallsContractV1.EventType.callMember)
    }
}

// MARK: - State key (README §4)

/// `<prefix><sender>_<device>_m.call`. The prefix is `_`, or empty in a room
/// whose version matches `org.matrix.msc3757` / `org.matrix.msc3779`. The key
/// is never split on `_`: user and device IDs contain underscores.
public enum CallStateKey {
    static let unprefixedRoomVersionPattern = #"^org\.matrix\.msc(3757|3779)\b"#
    static let prefix = "_"
    static let suffix = "_m.call"

    public static func prefix(forRoomVersion roomVersion: String) -> String {
        roomVersion.range(of: unprefixedRoomVersionPattern, options: .regularExpression) == nil ? prefix : ""
    }

    public static func make(sender: String, deviceID: String, roomVersion: String) throws -> String {
        let sender = try CallsContractV1.mxid(sender)
        let device = try CallsContractV1.deviceID(deviceID)
        return prefix(forRoomVersion: roomVersion) + sender + "_" + device + suffix
    }

    /// The key's device when the key is the sender's own; otherwise `not_owner`.
    public static func ownedDevice(stateKey: String, sender: String, roomVersion: String) throws -> String {
        let key = Array(stateKey.unicodeScalars)
        let head = Array((prefix(forRoomVersion: roomVersion) + sender + "_").unicodeScalars)
        let tail = Array(suffix.unicodeScalars)
        guard key.count > head.count + tail.count,
              key.starts(with: head), key.reversed().starts(with: tail.reversed()) else {
            throw CallAdmissionReason.notOwner
        }
        var device = String.UnicodeScalarView()
        device.append(contentsOf: key[head.count..<(key.count - tail.count)])
        return String(device)
    }

    /// The ownership check of README §4 for a write or a leave. On a non-empty
    /// membership the key's device must equal the content's `device_id`.
    public static func checkOwnership(stateKey: String, sender: String, roomVersion: String,
                                      membership: CallMembership) throws {
        let device = try ownedDevice(stateKey: stateKey, sender: sender, roomVersion: roomVersion)
        if case .member(let content) = membership, !CallsContractV1.exact(content.deviceID, device) {
            throw CallAdmissionReason.notOwner
        }
    }
}

// MARK: - Call membership content (`call_member.content`, `call_member.leave`)

/// A non-empty membership. Known fields are checked; other fields stay open
/// (`additional: any`), with the pack's integer-only numbers.
public struct CallMemberContent: Decodable, Equatable, Sendable {
    public let deviceID: String
    public let application: String?
    public let expires: Int64?
    public let createdTS: Int64?
    public let expiresTS: Int64?
    public let membershipID: String?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        guard c.contains(Field("device_id")) else { throw ContractViolation.missingField }
        deviceID = try CallsContractV1.deviceID(c.value("device_id"))
        application = try c.optional("application", as: String.self)
        if let application, !CallsContractV1.exact(application, CallsContractV1.application) {
            throw ContractViolation.invalidValue
        }
        expires = try c.optional("expires", as: WireInteger.self)?.value
        if let expires, expires < 1 { throw ContractViolation.invalidValue }
        createdTS = try c.optional("created_ts", as: WireInteger.self)?.value
        expiresTS = try c.optional("expires_ts", as: WireInteger.self)?.value
        guard [createdTS, expiresTS].allSatisfy({ ($0 ?? 0) >= 0 }) else { throw ContractViolation.invalidValue }
        membershipID = try c.optional("membershipID", as: String.self).map {
            try checkedString($0, minimum: 1, maximum: 1024)
        }
        for key in c.allKeys where !Self.known.contains(key.stringValue) {
            _ = try c.decode(OpenValue.self, forKey: key)
        }
    }

    static let known: Set<String> = ["device_id", "application", "expires", "created_ts", "expires_ts", "membershipID"]

    /// README §3: `expires_ts` when present, otherwise `created_ts` (or the
    /// event's `origin_server_ts`) plus `expires`, which defaults to 14 400 000 ms.
    public func expiryMs(originServerTS: Int64?) -> Int64? {
        if let expiresTS { return expiresTS }
        guard let start = createdTS ?? originServerTS else { return nil }
        let (sum, overflow) = start.addingReportingOverflow(expires ?? CallsContractV1.Limits.membershipDefaultExpiresMs)
        return overflow ? Int64.max : sum
    }
}

/// `types.any`: strings, integers, booleans, null, arrays and objects of the same.
struct OpenValue: Decodable {
    init(from decoder: Decoder) throws {
        if var list = try? decoder.unkeyedContainer() {
            while !list.isAtEnd { _ = try list.decode(OpenValue.self) }
        } else if let object = try? decoder.container(keyedBy: Field.self) {
            for key in object.allKeys { _ = try object.decode(OpenValue.self, forKey: key) }
        } else {
            let single = try decoder.singleValueContainer()
            if single.decodeNil() || (try? single.decode(Bool.self)) != nil || (try? single.decode(String.self)) != nil {
                return
            }
            _ = try WireInteger(from: decoder)
        }
    }
}

public enum CallMembership: Equatable, Sendable {
    /// The empty content `{}`: a leave, sent directly or as a delayed event.
    case leave
    case member(CallMemberContent)

    /// Any membership content: `{}` is a leave, anything else must be a valid membership.
    public static func decode(_ data: Data) throws -> CallMembership {
        try CallsContractV1.decode(Wire.self, from: data, direction: .memberToRoom).value
    }

    /// Exactly the leave shape: an object with no properties.
    public static func decodeLeave(_ data: Data) throws -> CallMembership {
        let value = try decode(data)
        guard value == .leave else { throw ContractViolation.invalidValue }
        return value
    }

    /// Exactly the membership shape (`call_member.content`).
    public static func decodeMember(_ data: Data) throws -> CallMemberContent {
        try CallsContractV1.decode(CallMemberContent.self, from: data, direction: .memberToRoom)
    }

    private struct Wire: Decodable {
        let value: CallMembership
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            value = c.allKeys.isEmpty ? .leave : .member(try CallMemberContent(from: decoder))
        }
    }
}

// MARK: - "Turn on calls" (README §8)

public struct EnableCallsRequest: Codable, Equatable, Sendable {
    public let roomID: String

    public init(roomID: String) throws { self.roomID = try CallsContractV1.roomID(roomID) }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["room_id"])
        guard c.contains(Field("room_id")) else { throw ContractViolation.missingField }
        try self.init(roomID: c.value("room_id"))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(roomID, forKey: Field("room_id"))
    }

    public static func decode(_ data: Data) throws -> EnableCallsRequest {
        try CallsContractV1.decode(Self.self, from: data, direction: .clientToHomeserver)
    }

    public func encoded() throws -> Data { try CallsWireEncoder.encode(self) }
}

public enum EnableCallsResponse: Decodable, Equatable, Sendable {
    /// The one-key power-levels event was written.
    case enabled(roomID: String, eventID: String)
    /// Calls were already on; nothing was written.
    case alreadyOn(roomID: String)

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        guard c.contains(Field("status")), c.contains(Field("room_id")) else { throw ContractViolation.missingField }
        let status: String = try c.value("status")
        let roomID = try CallsContractV1.roomID(c.value("room_id"))
        if CallsContractV1.exact(status, "enabled") {
            try c.closed(["status", "room_id", "event_id"])
            guard c.contains(Field("event_id")) else { throw ContractViolation.missingField }
            self = .enabled(roomID: roomID,
                            eventID: try c.string("event_id", minimum: 2, maximum: 255, pattern: #"\$[^\s]+"#))
        } else if CallsContractV1.exact(status, "already_on") {
            try c.closed(["status", "room_id"])
            self = .alreadyOn(roomID: roomID)
        } else {
            throw ContractViolation.invalidValue
        }
    }

    public static func decode(_ data: Data) throws -> EnableCallsResponse {
        try CallsContractV1.decode(Self.self, from: data, direction: .homeserverToClient)
    }
}

// MARK: - Token route (`F-3`, README §11)

/// `{"room_id", "slot_id": "m.call#ROOM", "member": {"id": "<MXID>:<deviceID>", "claimed_device_id"}}`.
/// Never a user ID field: identity comes from the access token.
public struct CallTokenRequest: Codable, Equatable, Sendable {
    public let roomID: String
    public let memberID: String
    public let claimedDeviceID: String

    public init(roomID: String, userID: String, deviceID: String) throws {
        try self.init(roomID: roomID,
                      memberID: CallsContractV1.mxid(userID) + ":" + CallsContractV1.deviceID(deviceID),
                      claimedDeviceID: deviceID)
    }

    private init(roomID: String, memberID: String, claimedDeviceID: String) throws {
        self.roomID = try CallsContractV1.roomID(roomID)
        self.memberID = try checkedString(memberID, minimum: 6, maximum: 511,
                                          pattern: #"@[^:\s]+:[^\s]+:[!-~](?:[ -~]*[!-~])?"#)
        self.claimedDeviceID = try CallsContractV1.deviceID(claimedDeviceID)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["room_id", "slot_id", "member"])
        guard ["room_id", "slot_id", "member"].allSatisfy({ c.contains(Field($0)) }) else {
            throw ContractViolation.missingField
        }
        guard CallsContractV1.exact(try c.value("slot_id"), CallsContractV1.slotID) else {
            throw ContractViolation.invalidValue
        }
        let member = try c.nestedContainer(keyedBy: Field.self, forKey: Field("member"))
        try member.closed(["id", "claimed_device_id"])
        guard member.contains(Field("id")), member.contains(Field("claimed_device_id")) else {
            throw ContractViolation.missingField
        }
        try self.init(roomID: c.value("room_id"), memberID: member.value("id"),
                      claimedDeviceID: member.value("claimed_device_id"))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(roomID, forKey: Field("room_id"))
        try c.encode(CallsContractV1.slotID, forKey: Field("slot_id"))
        var member = c.nestedContainer(keyedBy: Field.self, forKey: Field("member"))
        try member.encode(memberID, forKey: Field("id"))
        try member.encode(claimedDeviceID, forKey: Field("claimed_device_id"))
    }

    public static func decode(_ data: Data) throws -> CallTokenRequest {
        try CallsContractV1.decode(Self.self, from: data, direction: .clientToHomeserver)
    }

    public func encoded() throws -> Data { try CallsWireEncoder.encode(self) }
}

/// The 200 answer. `jwt` is a bearer credential: it never appears in a
/// description, debug output or reflection.
public struct CallTokenGrant: Decodable, Equatable, Sendable, CustomStringConvertible,
    CustomDebugStringConvertible, CustomReflectable {
    public let url: String
    public let jwt: String

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["url", "jwt"])
        guard c.contains(Field("url")), c.contains(Field("jwt")) else { throw ContractViolation.missingField }
        url = try c.string("url", minimum: 6, maximum: 2048, pattern: #"wss?://[^\s?#]+"#)
        jwt = try c.string("jwt", minimum: 5, maximum: 4096,
                           pattern: #"[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+"#)
    }

    public static func decode(_ data: Data) throws -> CallTokenGrant {
        try CallsContractV1.decode(Self.self, from: data, direction: .homeserverToClient)
    }

    public var description: String { "CallTokenGrant(url: \(url), jwt: <redacted>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["url": url, "jwt": "<redacted>"]) }
}

// MARK: - Refusals (README §3.1, §11)

/// A refusal body. The gate and signer send `{"errcode", "reason", "error"}`;
/// the module sends `{"errcode", "error"}` (plus `retry_after_ms` on a rate
/// limit) with no `reason`. Clients read `reason ?? error`.
public struct CallsRefusal: Equatable, Sendable {
    public enum Shape: Sendable { case gate, module }

    public let shape: Shape
    public let errcode: String
    public let reason: String?
    public let error: String
    public let retryAfterMs: Int64?

    public var code: String { reason ?? error }

    public static func decode(_ data: Data) throws -> CallsRefusal {
        if let gate = try? decodeGate(data) { return gate }
        return try decodeModule(data)
    }

    public static func decodeGate(_ data: Data) throws -> CallsRefusal {
        try CallsContractV1.decode(GateWire.self, from: data, direction: .homeserverToClient).value
    }

    public static func decodeModule(_ data: Data) throws -> CallsRefusal {
        try CallsContractV1.decode(ModuleWire.self, from: data, direction: .homeserverToClient).value
    }

    private struct GateWire: Decodable {
        let value: CallsRefusal
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["errcode", "reason", "error"])
            guard ["errcode", "reason", "error"].allSatisfy({ c.contains(Field($0)) }) else {
                throw ContractViolation.missingField
            }
            value = CallsRefusal(
                shape: .gate,
                errcode: try c.string("errcode", minimum: 3, maximum: 64, pattern: CallsContractV1.errcodePattern),
                reason: try c.string("reason", minimum: 1, maximum: 64, pattern: CallsContractV1.reasonCodePattern),
                error: try c.string("error", minimum: 1, maximum: 256), retryAfterMs: nil)
        }
    }

    private struct ModuleWire: Decodable {
        let value: CallsRefusal
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["errcode", "error", "retry_after_ms"])
            guard c.contains(Field("errcode")), c.contains(Field("error")) else { throw ContractViolation.missingField }
            let retry = try c.optional("retry_after_ms", as: WireInteger.self)?.value
            if let retry, retry < 0 { throw ContractViolation.invalidValue }
            value = CallsRefusal(
                shape: .module,
                errcode: try c.string("errcode", minimum: 3, maximum: 64, pattern: CallsContractV1.errcodePattern),
                reason: nil, error: try c.string("error", minimum: 1, maximum: 256), retryAfterMs: retry)
        }
    }
}

/// How a client handles a refused token request (`token_endpoint.errors`).
public enum CallTokenErrorHandling: String, Sendable {
    /// Never retried. Any code a client does not know is terminal.
    case terminal
    /// `no_membership`: retried three times over two seconds.
    case retryNoMembership = "retry_three_times_over_two_seconds"
    /// Wait `Retry-After` capped at 5 s (5 s when absent), at most three attempts.
    case boundedBackoff = "bounded_backoff"

    static let table: [(status: Int, code: String, handling: CallTokenErrorHandling)] = [
        (403, "device_unverified", .terminal), (403, "identity_mismatch", .terminal),
        (403, "not_joined", .terminal), (403, "not_human", .terminal), (403, "mixed_room", .terminal),
        (403, "calls_not_enabled", .terminal), (403, "no_peer", .terminal), (403, "calls_off", .terminal),
        (403, "no_membership", .retryNoMembership),
        (503, "registry_unknown", .boundedBackoff), (503, "signer_unavailable", .boundedBackoff),
        (503, "synapse_unavailable", .boundedBackoff), (429, "M_LIMIT_EXCEEDED", .boundedBackoff),
    ]

    /// Matches the status with `reason ?? error`, then with `errcode` (a 429
    /// is recognised by its status and `M_LIMIT_EXCEEDED`). No body, or an
    /// unknown pair, is terminal.
    public static func classify(status: Int, refusal: CallsRefusal?) -> CallTokenErrorHandling {
        guard let refusal else { return .terminal }
        for candidate in [refusal.code, refusal.errcode] {
            if let row = table.first(where: { $0.status == status && CallsContractV1.exact($0.code, candidate) }) {
                return row.handling
            }
        }
        return .terminal
    }

    public static func classify(status: Int, body: Data) -> CallTokenErrorHandling {
        classify(status: status, refusal: try? CallsRefusal.decode(body))
    }

    /// Seconds to wait before the next bounded-backoff attempt: `Retry-After`
    /// in whole seconds, capped at 5; 5 when the header is absent or unusable.
    public static func backoffSeconds(retryAfter header: String?) -> Int64 {
        let cap = CallsContractV1.Limits.tokenRetryAfterCapSeconds
        guard let text = header?.trimmingCharacters(in: .whitespaces), !text.isEmpty, text.count <= 18,
              text.unicodeScalars.allSatisfy({ ("0"..."9").contains($0) }), let seconds = Int64(text) else {
            return cap
        }
        return min(seconds, cap)
    }
}

// MARK: - Ended call membership (`state_machines.ended_call_membership`)

/// A membership that was in the room while calls were off. It is never live
/// again: once ended it can only be cleared by its owner's leave or expire.
public enum EndedCallMembership {
    public enum State: String, CaseIterable, Sendable {
        case live, ended, cleared, expired
        public var isTerminal: Bool { self == .cleared || self == .expired }
    }

    public enum Event: String, CaseIterable, Sendable {
        case callsOff = "calls_off", cleanupRefusedByPowerLevels = "cleanup_refused_by_power_levels"
        case callsOn = "calls_on", ownerLeaveSent = "owner_leave_sent", expiresPassed = "expires_passed"
    }

    public static let initial: State = .live

    public static func next(from state: State, on event: Event) -> State? {
        switch (state, event) {
        case (.live, .callsOff): .ended
        case (.ended, .cleanupRefusedByPowerLevels), (.ended, .callsOn): .ended
        case (.ended, .ownerLeaveSent): .cleared
        case (.ended, .expiresPassed): .expired
        default: nil
        }
    }

    public struct Step: Decodable, Equatable, Sendable {
        public let from, to, event: String

        public init(from: String, to: String, event: String) {
            (self.from, self.to, self.event) = (from, to, event)
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["from", "to", "event"])
            guard ["from", "to", "event"].allSatisfy({ c.contains(Field($0)) }) else {
                throw ContractViolation.missingField
            }
            try self.init(from: c.value("from"), to: c.value("to"), event: c.value("event"))
        }
    }

    public struct IllegalTransition: Error, Equatable, Sendable {
        public let index: Int
    }

    /// A sequence fixture: `{"steps": [{"from", "to", "event"}, ...]}`.
    public static func decodeSteps(_ data: Data) throws -> [Step] {
        try NativeAPI.decode(StepsWire.self, from: data, forbidden: []).steps
    }

    /// Replays the steps from `live`; each must start where the last ended
    /// and be a declared transition. Returns the final state.
    @discardableResult
    public static func replay(_ steps: [Step]) throws -> State {
        guard !steps.isEmpty else { throw IllegalTransition(index: 0) }
        var state = initial
        for (index, step) in steps.enumerated() {
            guard let from = State.allCases.first(where: { CallsContractV1.exact($0.rawValue, step.from) }),
                  let to = State.allCases.first(where: { CallsContractV1.exact($0.rawValue, step.to) }),
                  let event = Event.allCases.first(where: { CallsContractV1.exact($0.rawValue, step.event) }),
                  from == state, next(from: from, on: event) == to else {
                throw IllegalTransition(index: index)
            }
            state = to
        }
        return state
    }

    private struct StepsWire: Decodable {
        let steps: [Step]
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["steps"])
            guard c.contains(Field("steps")) else { throw ContractViolation.missingField }
            steps = try c.value("steps")
        }
    }
}

// MARK: - Encoding

enum CallsWireEncoder {
    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
}
