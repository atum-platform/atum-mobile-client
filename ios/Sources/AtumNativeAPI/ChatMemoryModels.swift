import Foundation

/// Frozen `atum.chat-memory/1` wire contract (`REQ-AGENT-INCOGNITO-01`, Plan §9 & §12).
///
/// Pure fail-closed contract models, strict closed-key JSON decoders, display-state
/// projection, and send-authority predicate. Contains no transport or UI copy strings.
public enum ChatMemoryContract {
    public static let contract = "atum.chat-memory/1"
    public static let version: Int64 = 1
    public static let endpointPath = "/api/matrix/v1/chat-memory"
    public static let endpointURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/chat-memory")!
    public static let maxSafeInteger: Int64 = NativeAPI.maximumInteger

    /// §12 Privacy wording boundary — terms forbidden in contract identifiers,
    /// enum values, error codes, and UI copy for this feature.
    public static let forbiddenCopyTerms: [String] = [
        "incognito",
        "private",
        "secret",
        "hidden",
        "off the record",
        "leaves no trace",
        "disappears",
        "not stored",
        "encrypted",
    ]

    /// Credential and internal SQL/collector fields forbidden at every JSON nesting level.
    static let forbiddenWireFields: Set<String> = [
        "accessToken", "access_token", "refreshToken", "refresh_token",
        "idToken", "id_token", "clientSecret", "client_secret",
        "token", "credential", "password", "leaseToken", "recoveryKey",
        "owner", "principal", "resumeToken", "resumePosition",
        "sinkEpoch", "purgeDue", "purged", "lastRequestId",
    ]

    /// Exact 1:1 equivalent of `/^![!-9;-~]{1,255}:[!-~]{1,255}$/`.
    /// Rejects aliases (`#...`), whitespace, control characters, and non-ASCII scalars.
    public static func isCanonicalRoomID(_ value: String) -> Bool {
        let scalars = Array(value.unicodeScalars)
        guard scalars.count >= 4, scalars.count <= 512, scalars[0].value == 0x21 else {
            return false
        }
        guard let colonIndex = scalars.firstIndex(where: { $0.value == 0x3A }) else {
            return false
        }
        let localCount = colonIndex - 1
        let serverCount = scalars.count - colonIndex - 1
        guard (1...255).contains(localCount), (1...255).contains(serverCount) else {
            return false
        }
        for index in 1..<colonIndex {
            let v = scalars[index].value
            guard (v >= 0x21 && v <= 0x39) || (v >= 0x3B && v <= 0x7E) else { return false }
        }
        for index in (colonIndex + 1)..<scalars.count {
            let v = scalars[index].value
            guard v >= 0x21 && v <= 0x7E else { return false }
        }
        return true
    }

    public static func validateRoomID(_ value: String) throws -> String {
        guard isCanonicalRoomID(value) else { throw ContractViolation.invalidValue }
        return value
    }

    /// Exact 1:1 equivalent of `/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/u`
    /// (canonical lowercase UUID only).
    public static func isCanonicalRequestID(_ value: String) -> Bool {
        (try? NativeID(value)) != nil
    }

    public static func validateRequestID(_ value: String) throws -> String {
        try NativeID(value).rawValue
    }

    /// Checks a candidate string against §12 forbidden terms using case-insensitive
    /// word/token boundaries (treating underscores and hyphens as word separators).
    public static func findForbiddenTerms(in text: String) -> [String] {
        let normalized = text.lowercased()
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
        var hits: [String] = []
        for term in forbiddenCopyTerms {
            let escaped = NSRegularExpression.escapedPattern(for: term)
            let pattern = "(?:^|\\b)" + escaped + "(?:\\b|$)"
            if normalized.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil {
                hits.append(term)
            }
        }
        return hits
    }

    public static func decodeListResponse(_ data: Data) throws -> ChatMemoryListResponse {
        try NativeAPI.decode(ChatMemoryListResponse.self, from: data, forbidden: forbiddenWireFields)
    }

    public static func decodeRoom(_ data: Data) throws -> ChatMemoryRoom {
        try NativeAPI.decode(ChatMemoryRoom.self, from: data, forbidden: forbiddenWireFields)
    }

    public static func decodeSetRequest(_ data: Data) throws -> ChatMemorySetRequest {
        try NativeAPI.decode(ChatMemorySetRequest.self, from: data, forbidden: forbiddenWireFields)
    }

    public static func decodeGetQuery(_ data: Data) throws -> ChatMemoryGetQuery {
        try NativeAPI.decode(ChatMemoryGetQuery.self, from: data, forbidden: forbiddenWireFields)
    }

    public static func decodeErrorResponse(_ data: Data) throws -> ChatMemoryErrorResponse {
        try NativeAPI.decode(ChatMemoryErrorResponse.self, from: data, forbidden: forbiddenWireFields)
    }
}

public enum ChatMemoryRoomState: String, Codable, Hashable, CaseIterable, Sendable {
    case included
    case excluded
    case resuming
}

public enum ChatMemoryEnforcementState: String, Codable, Hashable, CaseIterable, Sendable {
    case confirmed
    case applying
}

public enum ChatMemoryKnowledgeBaseState: String, Codable, Hashable, CaseIterable, Sendable {
    case none
    case reconciling
    case purged
}

public enum ChatMemoryIneligibleReason: String, Codable, Hashable, CaseIterable, Sendable {
    case noVerifiedBinding = "no_verified_binding"
    case companyCosRoom = "company_cos_room"
    case companyRoom = "company_room"
    case notPersonalAssistantRoom = "not_personal_assistant_room"
    case roomTombstoned = "room_tombstoned"
    case controlsRoom = "controls_room"
    case notJoined = "not_joined"
}

public enum ChatMemoryErrorCode: String, Codable, Hashable, CaseIterable, Sendable {
    case invalid
    case unauthorized
    case notOwnerRoom = "not_owner_room"
    case generationConflict = "generation_conflict"
    case enforcementUnavailable = "enforcement_unavailable"
    case ineligible
    case unavailable

    public var httpStatus: Int {
        switch self {
        case .invalid: return 400
        case .unauthorized: return 401
        case .notOwnerRoom: return 403
        case .generationConflict: return 409
        case .enforcementUnavailable: return 409
        case .ineligible: return 422
        case .unavailable: return 503
        }
    }
}

public enum ChatMemoryRefusalReason: String, Codable, Hashable, CaseIterable, Sendable {
    case enforcementUnavailable = "enforcement_unavailable"
    case notOwnerRoom = "not_owner_room"
}

/// §9.2 Display-state projection for a room. Pure typed state; UI maps cases to locked copy.
public enum ChatMemoryDisplayState: Equatable, Hashable, Sendable {
    case unknown
    case off
    case turningOn
    case on
    case turningOff
    case refused(ChatMemoryRefusalReason)
    case ineligible(ChatMemoryIneligibleReason)

    /// Canonical contract token matching `CHAT_MEMORY_DISPLAY_STATES` in `chat-memory.ts`.
    public var wireToken: String {
        switch self {
        case .unknown: return "unknown"
        case .off: return "off"
        case .turningOn: return "turning_on"
        case .on: return "on"
        case .turningOff: return "turning_off"
        case .refused: return "refused"
        case .ineligible: return "ineligible"
        }
    }
}

public struct ChatMemoryCapability: Decodable, Equatable, Hashable, Sendable {
    public let enforced: Bool

    public init(enforced: Bool) {
        self.enforced = enforced
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["enforced"])
        enforced = try c.value("enforced")
    }
}

public struct ChatMemoryRoom: Decodable, Equatable, Hashable, Sendable {
    public let roomId: String
    public let eligible: Bool
    public let ineligibleReason: ChatMemoryIneligibleReason?
    public let capability: ChatMemoryCapability
    public let state: ChatMemoryRoomState
    public let generation: Int64
    public let enforcement: ChatMemoryEnforcementState
    public let resumedAtMs: Int64?
    public let knowledgeBase: ChatMemoryKnowledgeBaseState

    public init(roomId: String,
                eligible: Bool,
                ineligibleReason: ChatMemoryIneligibleReason? = nil,
                capability: ChatMemoryCapability,
                state: ChatMemoryRoomState,
                generation: Int64,
                enforcement: ChatMemoryEnforcementState,
                resumedAtMs: Int64? = nil,
                knowledgeBase: ChatMemoryKnowledgeBaseState) throws {
        self.roomId = try ChatMemoryContract.validateRoomID(roomId)
        self.eligible = eligible
        self.ineligibleReason = ineligibleReason
        self.capability = capability
        self.state = state
        guard (0...ChatMemoryContract.maxSafeInteger).contains(generation) else {
            throw ContractViolation.invalidValue
        }
        self.generation = generation
        self.enforcement = enforcement
        if let resumedAtMs {
            guard (0...ChatMemoryContract.maxSafeInteger).contains(resumedAtMs) else {
                throw ContractViolation.invalidValue
            }
        }
        self.resumedAtMs = resumedAtMs
        self.knowledgeBase = knowledgeBase
        try validateInvariants()
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed([
            "roomId",
            "eligible",
            "ineligibleReason",
            "capability",
            "state",
            "generation",
            "enforcement",
            "resumedAtMs",
            "knowledgeBase",
        ])
        let rawRoomId: String = try c.value("roomId")
        roomId = try ChatMemoryContract.validateRoomID(rawRoomId)
        eligible = try c.value("eligible")
        ineligibleReason = try c.optional("ineligibleReason")
        capability = try c.value("capability")
        state = try c.value("state")
        generation = try c.integer("generation")
        enforcement = try c.value("enforcement")
        if let rawResumed = try c.optional("resumedAtMs", as: WireInteger.self) {
            guard (0...ChatMemoryContract.maxSafeInteger).contains(rawResumed.value) else {
                throw ContractViolation.invalidValue
            }
            resumedAtMs = rawResumed.value
        } else {
            resumedAtMs = nil
        }
        knowledgeBase = try c.value("knowledgeBase")
        try validateInvariants()
    }

    private func validateInvariants() throws {
        if eligible && ineligibleReason != nil {
            throw ContractViolation.invariant
        }
        if !eligible && ineligibleReason == nil {
            throw ContractViolation.invariant
        }
        if generation == 0 {
            guard state == .included,
                  enforcement == .confirmed,
                  resumedAtMs == nil,
                  knowledgeBase == .none else {
                throw ContractViolation.invariant
            }
        }
        if resumedAtMs != nil && state != .included {
            throw ContractViolation.invariant
        }
        if state != .excluded && enforcement == .applying {
            throw ContractViolation.invariant
        }
    }

    /// §9.2 Display badge rule:
    /// Shown ONLY when the room is eligible, excluded, confirmed, and capability is enforced.
    /// Dropped immediately at phase 1 of OFF (`resuming`).
    public var showsProtectedBadge: Bool {
        eligible && state == .excluded && enforcement == .confirmed && capability.enforced
    }

    /// §9.2 Display-state projection from a validated room snapshot.
    public var displayState: ChatMemoryDisplayState {
        if !eligible {
            return .ineligible(ineligibleReason ?? .noVerifiedBinding)
        }
        switch state {
        case .resuming:
            return .turningOff
        case .included:
            return .off
        case .excluded:
            if !capability.enforced {
                return .refused(.enforcementUnavailable)
            }
            return enforcement == .confirmed ? .on : .turningOn
        }
    }

    /// §9.2 Client send-authority predicate.
    /// Must ONLY be evaluated against a fresh single-room GET (never display cache or replayed PUT).
    public func authorizesProtectedSend(expectedRoomId: String, expectedGeneration: Int64) -> Bool {
        guard (1...ChatMemoryContract.maxSafeInteger).contains(expectedGeneration) else {
            return false
        }
        return roomId == expectedRoomId
            && eligible
            && state == .excluded
            && enforcement == .confirmed
            && capability.enforced
            && generation == expectedGeneration
    }
}

public struct ChatMemoryListResponse: Decodable, Equatable, Sendable {
    public let v: Int64
    public let revision: Int64
    public let rooms: [ChatMemoryRoom]

    public init(v: Int64 = ChatMemoryContract.version, revision: Int64, rooms: [ChatMemoryRoom]) throws {
        guard v == ChatMemoryContract.version,
              (0...ChatMemoryContract.maxSafeInteger).contains(revision) else {
            throw ContractViolation.invalidValue
        }
        try Self.validateUniqueRoomIDs(rooms)
        self.v = v
        self.revision = revision
        self.rooms = rooms
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["v", "revision", "rooms"])
        let version = try c.integer("v", minimum: 1)
        guard version == ChatMemoryContract.version else {
            throw ContractViolation.invalidValue
        }
        v = version
        revision = try c.integer("revision")
        rooms = try c.value("rooms")
        try Self.validateUniqueRoomIDs(rooms)
    }

    private static func validateUniqueRoomIDs(_ rooms: [ChatMemoryRoom]) throws {
        var seen = Set<String>()
        seen.reserveCapacity(rooms.count)
        for room in rooms {
            guard seen.insert(room.roomId).inserted else {
                throw ContractViolation.invariant
            }
        }
    }
}

public struct ChatMemoryGetQuery: Decodable, Equatable, Sendable {
    public let roomId: String?

    public init(roomId: String? = nil) throws {
        if let roomId {
            self.roomId = try ChatMemoryContract.validateRoomID(roomId)
        } else {
            self.roomId = nil
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["roomId"])
        if let raw: String = try c.optional("roomId") {
            roomId = try ChatMemoryContract.validateRoomID(raw)
        } else {
            roomId = nil
        }
    }
}

public struct ChatMemorySetRequest: Codable, Equatable, Hashable, Sendable {
    public let v: Int64
    public let roomId: String
    public let excluded: Bool
    public let expectedGeneration: Int64
    public let requestId: String

    public init(roomId: String,
                excluded: Bool,
                expectedGeneration: Int64,
                requestId: String) throws {
        self.v = ChatMemoryContract.version
        self.roomId = try ChatMemoryContract.validateRoomID(roomId)
        self.excluded = excluded
        guard (0...ChatMemoryContract.maxSafeInteger).contains(expectedGeneration) else {
            throw ContractViolation.invalidValue
        }
        self.expectedGeneration = expectedGeneration
        self.requestId = try ChatMemoryContract.validateRequestID(requestId)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["v", "roomId", "excluded", "expectedGeneration", "requestId"])
        let version = try c.integer("v", minimum: 1)
        guard version == ChatMemoryContract.version else {
            throw ContractViolation.invalidValue
        }
        v = version
        roomId = try ChatMemoryContract.validateRoomID(c.value("roomId"))
        excluded = try c.value("excluded")
        expectedGeneration = try c.integer("expectedGeneration")
        requestId = try ChatMemoryContract.validateRequestID(c.value("requestId"))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(v, forKey: Field("v"))
        try c.encode(roomId, forKey: Field("roomId"))
        try c.encode(excluded, forKey: Field("excluded"))
        try c.encode(expectedGeneration, forKey: Field("expectedGeneration"))
        try c.encode(requestId, forKey: Field("requestId"))
    }
}

public enum ChatMemoryErrorResponse: Decodable, Equatable, Sendable {
    case invalid(message: String?)
    case unauthorized(message: String?)
    case notOwnerRoom(message: String?)
    case generationConflict(room: ChatMemoryRoom)
    case enforcementUnavailable(message: String?)
    case ineligible(reason: ChatMemoryIneligibleReason, room: ChatMemoryRoom?)
    case unavailable(message: String?)

    public var code: ChatMemoryErrorCode {
        switch self {
        case .invalid: return .invalid
        case .unauthorized: return .unauthorized
        case .notOwnerRoom: return .notOwnerRoom
        case .generationConflict: return .generationConflict
        case .enforcementUnavailable: return .enforcementUnavailable
        case .ineligible: return .ineligible
        case .unavailable: return .unavailable
        }
    }

    public var expectedHTTPStatus: Int { code.httpStatus }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        let code: ChatMemoryErrorCode = try c.value("error")
        switch code {
        case .generationConflict:
            try c.closed(["error", "room"])
            let room: ChatMemoryRoom = try c.value("room")
            self = .generationConflict(room: room)
        case .ineligible:
            try c.closed(["error", "reason", "room"])
            let reason: ChatMemoryIneligibleReason = try c.value("reason")
            let room: ChatMemoryRoom? = try c.optional("room")
            self = .ineligible(reason: reason, room: room)
        case .invalid, .unauthorized, .notOwnerRoom, .enforcementUnavailable, .unavailable:
            try c.closed(["error", "message"])
            let message = try c.optional("message", as: String.self).map {
                try checkedString($0, minimum: 1, maximum: 256)
            }
            switch code {
            case .invalid: self = .invalid(message: message)
            case .unauthorized: self = .unauthorized(message: message)
            case .notOwnerRoom: self = .notOwnerRoom(message: message)
            case .enforcementUnavailable: self = .enforcementUnavailable(message: message)
            case .unavailable: self = .unavailable(message: message)
            case .generationConflict, .ineligible:
                throw ContractViolation.invalidValue
            }
        }
    }
}
