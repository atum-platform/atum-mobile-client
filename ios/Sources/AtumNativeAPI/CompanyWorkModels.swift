import CryptoKit
import Foundation

// REQ-SPACE-WORK-SPLIT-01 Phase 2 Mobile M1a: `atum.company-work/1` & `atum.mobile-native-api/1.7`.
// Frozen contract pack mirror (Plan Rev 4 + §20 Amendments R4-1 & R4-2 + Gate G-ACP HOLD AllowOnce).
//
// Scope for Mobile M1 v1:
// - Team Space -> Work capability check (`GET /api/matrix/v1/company-capabilities` with `Atum-Company-Work: 1`),
//   strictly isolated from frozen `v1.0.12` capability paths.
// - Read-only thread list & thread detail + `Reply` + `Deny` ONLY.
// - NO diff text, NO `Stop`, NO `AllowOnce`, NO `Answer`, NO host/company management.
// - Zero Personal Work imports, zero disk persistence.

// MARK: - Frozen Contract Constants

public enum CompanyWorkContract {
    public static let id = "atum.company-work/1"
    public static let pinnedSHA256 = "ea76cb7fee5e2e4ba2ffccdc61c5922f15fee125c747ab65e9235985fb525ffc"
    public static let mobileNativeContract = "atum.mobile-native-api/1.7"
    public static let mobileNativeContractPin = "f57f0aadd8b21dc882939017a75e6d16896e625c445d3d1441f870e653dcb1c4"

    /// Header sent on `GET /api/matrix/v1/company-capabilities` to request the standalone
    /// Company Work capability profile (§10.4). Never combined with `Atum-Company-Invites`.
    public static let capabilityHeaderName = "Atum-Company-Work"
    public static let capabilityHeaderValue = "1"

    /// Header required on every Company Work teammate Platform route and Company Door route.
    public static let contractHeaderName = "x-atum-company-work-contract"
    public static let contractHeaderValue = "1"

    public static let authScheme = "AtumCompanyWork"
    public static let assertionTyp = "atum-company-work+jwt"
    public static let doorPrefix = "/atum/company/v1"
    public static let signedDomainPrefix = "atum.company-work.v1"

    /// Binding Gate G-ACP decision (`W1c`, 2026-12-14): HOLD `AllowOnce`.
    public static let allowOnceEnabled = false

    // Protocol timing & size limits (§6.1, §6.2, §8, §13)
    public static let assertionLifetimeMinSeconds: Int64 = 1
    public static let assertionLifetimeMaxSeconds: Int64 = 60
    public static let readClockSkewPastExpSeconds: Int64 = 0
    public static let readIatFutureSkewMaxSeconds: Int64 = 30
    public static let ticketLifetimeSeconds: Int64 = 120
    public static let hostSyncFreshnessMaxSeconds: Int64 = 90
    public static let viewMaxAgeSeconds: TimeInterval = 90
    public static let replyTextMaxUTF8Bytes = 16_384
    public static let queueMaxPerThread = 8
    public static let queueMaxPerActor = 3
    public static let listPageSize = 30
    public static let maximumResponseBytes = 1_048_576
}

// MARK: - Wire Primitive Validators

enum CompanyWorkWire {
    static let sha256HexPattern = "[0-9a-f]{64}"
    static let keyIDPattern = "[A-Za-z0-9_-]{43}"
    static let p256SigPattern = "[A-Za-z0-9_-]{85}[AQgw]"
    static let rfc3339UTCPattern = "[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\\.[0-9]{1,6})?Z"
    static let httpsOriginPattern = "https://[a-z0-9][a-z0-9.-]{0,251}[a-z0-9](?::[0-9]{1,5})?"
    static let opaqueIDPattern = "[A-Za-z0-9:._-]{1,256}"
    static let viewTokenPattern = "[A-Za-z0-9._:-]{1,256}"
    static let cursorTokenPattern = "[A-Za-z0-9_-]{8,2048}\\.[A-Za-z0-9_-]{43}"
    static let jwtCompactPattern = "[A-Za-z0-9_-]{10,4096}\\.[A-Za-z0-9_-]{10,8192}\\.[A-Za-z0-9_-]{85}[AQgw]"
    static let noncePattern = "[A-Za-z0-9_-]{16,128}"
    static let asciiPrintablePattern = "[\\x20-\\x7e]+"

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        guard data.count <= CompanyWorkContract.maximumResponseBytes else {
            throw ContractViolation.invalidValue
        }
        return try NativeAPI.decode(type, from: data)
    }

    static func checkedSHA256Hex(_ value: String) throws -> String {
        try checkedString(value, minimum: 64, maximum: 64, pattern: sha256HexPattern)
    }

    static func checkedKeyID(_ value: String) throws -> String {
        try checkedString(value, minimum: 43, maximum: 43, pattern: keyIDPattern)
    }

    static func checkedP256Signature(_ value: String) throws -> String {
        try checkedString(value, minimum: 86, maximum: 86, pattern: p256SigPattern)
    }

    static func checkedRFC3339UTC(_ value: String) throws -> String {
        let matched = try checkedString(value, minimum: 20, maximum: 27, pattern: rfc3339UTCPattern)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if formatter.date(from: matched) != nil { return matched }
        formatter.formatOptions = [.withInternetDateTime]
        guard formatter.date(from: matched) != nil else { throw ContractViolation.invalidValue }
        return matched
    }

    static func checkedHTTPSOrigin(_ value: String) throws -> String {
        let matched = try checkedString(value, minimum: 10, maximum: 268, pattern: httpsOriginPattern)
        guard !matched.contains(".."),
              let components = URLComponents(string: matched),
              components.scheme == "https",
              let host = components.host, !host.isEmpty,
              components.path.isEmpty,
              components.query == nil,
              components.fragment == nil,
              components.user == nil,
              components.password == nil else {
            throw ContractViolation.invalidValue
        }
        return matched
    }

    static func checkedOpaqueID(_ value: String) throws -> String {
        try checkedString(value, minimum: 1, maximum: 256, pattern: opaqueIDPattern)
    }

    static func checkedViewToken(_ value: String) throws -> String {
        try checkedString(value, minimum: 1, maximum: 256, pattern: viewTokenPattern)
    }

    static func checkedCursorToken(_ value: String) throws -> String {
        try checkedString(value, minimum: 52, maximum: 2092, pattern: cursorTokenPattern)
    }

    static func checkedJWTCompact(_ value: String) throws -> String {
        try checkedString(value, minimum: 108, maximum: 12_380, pattern: jwtCompactPattern)
    }

    static func checkedNonce(_ value: String) throws -> String {
        try checkedString(value, minimum: 16, maximum: 128, pattern: noncePattern)
    }

    static func checkedASCIIPrintable(_ value: String, allowEmpty: Bool = false) throws -> String {
        if value.isEmpty {
            guard allowEmpty else { throw ContractViolation.invalidValue }
            return value
        }
        guard value.utf8.allSatisfy({ (0x20...0x7E).contains($0) }) else {
            throw ContractViolation.invalidValue
        }
        return value
    }

    static func decodeBase64URL(_ value: String) throws -> Data {
        do {
            return try PhoneEnrollment.decodeBase64URL(value)
        } catch {
            throw ContractViolation.invalidValue
        }
    }

    /// DER SubjectPublicKeyInfo prefix for P-256 (`id-ecPublicKey`, `prime256v1`, uncompressed point).
    private static let p256SPKIPrefix = Data([
        0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2A, 0x86,
        0x48, 0xCE, 0x3D, 0x02, 0x01, 0x06, 0x08, 0x2A,
        0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07, 0x03,
        0x42, 0x00, 0x04
    ])

    static func p256KeyID(from jwk: CompanyWorkECP256JWK) throws -> String {
        let x = try decodeBase64URL(jwk.x)
        let y = try decodeBase64URL(jwk.y)
        guard x.count == 32, y.count == 32 else { throw ContractViolation.invalidValue }
        var spki = Data(capacity: p256SPKIPrefix.count + 64)
        spki.append(p256SPKIPrefix)
        spki.append(x)
        spki.append(y)
        // Verify the coordinates represent a valid point on P-256.
        _ = try P256.Signing.PublicKey(derRepresentation: spki)
        return PhoneEnrollment.keyID(spki: spki)
    }
}

// MARK: - Core Enums

public enum CompanyWorkRole: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case owner
    case admin
    case member
}

public enum CompanyWorkAuthority: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case read
    case reply
    case approve

    /// In v1 (`allowOnce == false`), `approve` is stored and inert (`reply` equivalent).
    public var canReplyOrDeny: Bool {
        self == .reply || self == .approve
    }
}

public enum CompanyWorkClientKind: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case desktop
    case ios
}

public enum CompanyWorkKeyPurpose: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case identity
    case approval
}

public enum CompanyWorkActionKind: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case reply = "Reply"
    case deny = "Deny"
    case stop = "Stop"
    case allowOnce = "AllowOnce"
    case answer = "Answer"

    /// Enabled on Platform v1 (`Reply`, `Deny`, `Stop`); `AllowOnce` and `Answer` are reserved (`kind_not_enabled`).
    public var isEnabledInContractV1: Bool {
        switch self {
        case .reply, .deny, .stop: return true
        case .allowOnce, .answer: return false
        }
    }

    /// Mobile M1 v1 ships `Reply` and `Deny` ONLY (no `Stop`, no `AllowOnce`, no `Answer`).
    public var isEnabledInMobileM1: Bool {
        self == .reply || self == .deny
    }

    public var requiredKeyPurpose: CompanyWorkKeyPurpose {
        self == .allowOnce ? .approval : .identity
    }
}

public enum CompanyWorkDesignationState: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case active
    case suspended
    case released
    case abandoned
    case erased
}

public enum CompanyWorkSuspendReason: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case workOff = "work_off"
    case custodianLost = "custodian_lost"
    case companyClosed = "company_closed"
}

public enum CompanyWorkProjectAccess: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case onProject = "on_project"
    case noneForYou = "none_for_you"
}

public enum CompanyWorkSpendState: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case on
    case off
    case lowBalance = "low_balance"
    case dailyLimitReached = "daily_limit_reached"
    case payerStopped = "payer_stopped"
}

public enum CompanyWorkTicketState: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case issued
    case redeemed
    case abandoned
    case refused
    case void
    case expired
}

public enum CompanyWorkDenyCause: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case user
    case promptCancelled = "prompt_cancelled"
}

public enum CompanyWorkHostReportedOutcome: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case started
    case queued
    case denied
    case stopped
    case alreadyResolved = "already_resolved"
    case notExecuted = "not_executed"
    case failed
    case unknown
}

// MARK: - Complete Refusal & Error Codes (refusal-codes.vectors.json)

public enum CompanyWorkPlatformRefusalCode: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case capabilityOff = "capability_off"
    case contractUnsupported = "contract_unsupported"
    case notMember = "not_member"
    case noProject = "no_project"
    case authorityDenied = "authority_denied"
    case kindNotEnabled = "kind_not_enabled"
    case hostUnknown = "host_unknown"
    case hostSuspended = "host_suspended"
    case hostReleased = "host_released"
    case hostUnavailable = "host_unavailable"
    case deviceNotRegistered = "device_not_registered"
    case badSignature = "bad_signature"
    case badHostProof = "bad_host_proof"
    case staleBinding = "stale_binding"
    case resumeConflict = "resume_conflict"
    case eraseAuthorized = "erase_authorized"
    case cleanupRequired = "cleanup_required"
    case cleanupSuperseded = "cleanup_superseded"
    case grantSuperseded = "grant_superseded"
    case freshAcceptanceRequired = "fresh_acceptance_required"
    case fundingUnavailable = "funding_unavailable"
    case payerStopped = "payer_stopped"
    case dailyLimit = "daily_limit"
    case ticketVoid = "ticket_void"
    case ticketExpired = "ticket_expired"
    case idempotencyConflict = "idempotency_conflict"
    case rateLimited = "rate_limited"
    case unavailable

    public var expectedHTTPStatus: Int {
        switch self {
        case .badSignature:
            return 400
        case .badHostProof, .grantSuperseded:
            return 401
        case .fundingUnavailable, .payerStopped:
            return 402
        case .capabilityOff, .notMember, .noProject, .authorityDenied, .kindNotEnabled,
             .hostSuspended, .hostReleased, .deviceNotRegistered:
            return 403
        case .hostUnknown:
            return 404
        case .staleBinding, .resumeConflict, .eraseAuthorized, .cleanupRequired,
             .cleanupSuperseded, .freshAcceptanceRequired, .ticketVoid, .idempotencyConflict:
            return 409
        case .ticketExpired:
            return 410
        case .contractUnsupported:
            return 426
        case .dailyLimit, .rateLimited:
            return 429
        case .hostUnavailable, .unavailable:
            return 503
        }
    }

    public var isFundingRefusal: Bool {
        self == .fundingUnavailable || self == .payerStopped || self == .dailyLimit
    }

    public var isAuthorityRefusal: Bool {
        switch self {
        case .capabilityOff, .notMember, .noProject, .authorityDenied, .kindNotEnabled,
             .hostSuspended, .hostReleased, .deviceNotRegistered:
            return true
        default:
            return false
        }
    }
}

public struct CompanyWorkPersonalFloorDetails: Equatable, Hashable, Sendable, Codable {
    public let reason: String
    public let minimumAcceptanceEpoch: Int64

    public init(minimumAcceptanceEpoch: Int64) throws {
        guard minimumAcceptanceEpoch >= 1, minimumAcceptanceEpoch <= NativeAPI.maximumInteger else {
            throw ContractViolation.invalidValue
        }
        self.reason = CompanyWorkPlatformRefusalCode.freshAcceptanceRequired.rawValue
        self.minimumAcceptanceEpoch = minimumAcceptanceEpoch
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["reason", "minimumAcceptanceEpoch"])
        let rawReason: String = try c.value("reason")
        guard rawReason == CompanyWorkPlatformRefusalCode.freshAcceptanceRequired.rawValue else {
            throw ContractViolation.invalidValue
        }
        reason = rawReason
        minimumAcceptanceEpoch = try c.integer("minimumAcceptanceEpoch", minimum: 1)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(reason, forKey: Field("reason"))
        try c.encode(minimumAcceptanceEpoch, forKey: Field("minimumAcceptanceEpoch"))
    }
}

public struct CompanyWorkPlatformErrorResponse: Equatable, Hashable, Sendable, Decodable {
    public let error: CompanyWorkPlatformRefusalCode
    public let details: CompanyWorkPersonalFloorDetails?

    public init(error: CompanyWorkPlatformRefusalCode, details: CompanyWorkPersonalFloorDetails? = nil) throws {
        if error == .freshAcceptanceRequired {
            guard details != nil else { throw ContractViolation.missingField }
        } else {
            guard details == nil else { throw ContractViolation.unknownField }
        }
        self.error = error
        self.details = details
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        let code: CompanyWorkPlatformRefusalCode = try c.value("error")
        if code == .freshAcceptanceRequired {
            try c.closed(["error", "details"])
            guard c.contains(Field("details")) else { throw ContractViolation.missingField }
            details = try c.value("details", as: CompanyWorkPersonalFloorDetails.self)
        } else {
            try c.closed(["error"])
            details = nil
        }
        error = code
    }

    public static func decode(_ data: Data) throws -> CompanyWorkPlatformErrorResponse {
        try CompanyWorkWire.decode(Self.self, from: data)
    }
}

public enum CompanyWorkDoorRefusalCode: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case authorityChanged = "authority_changed"
    case authorityUnavailable = "authority_unavailable"
    case notAvailable = "not_available"
    case cursorStale = "cursor_stale"
    case viewChanged = "view_changed"
    case visibilityUnavailable = "visibility_unavailable"
    case runChanged = "run_changed"
    case alreadyResolved = "already_resolved"
    case queueFull = "queue_full"
    case badSignature = "bad_signature"
    case idempotencyConflict = "idempotency_conflict"
    case bodyTooLarge = "body_too_large"
    case contractUnsupported = "contract_unsupported"
    case diffForbidden = "diff_forbidden"
    case unavailable

    public var expectedHTTPStatus: Int {
        switch self {
        case .badSignature:
            return 400
        case .authorityChanged, .diffForbidden:
            return 403
        case .notAvailable:
            return 404
        case .cursorStale, .viewChanged, .runChanged, .alreadyResolved, .idempotencyConflict:
            return 409
        case .bodyTooLarge:
            return 413
        case .contractUnsupported:
            return 426
        case .queueFull:
            return 429
        case .authorityUnavailable, .visibilityUnavailable, .unavailable:
            return 503
        }
    }
}

public enum CompanyWorkRequestDecision: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case allowOnce = "allow_once"
    case deny
    case other
}

public enum CompanyWorkResolver: Equatable, Hashable, Sendable, Codable {
    case member(ref: String?, role: CompanyWorkRole)
    case hostLocal
    case unknown

    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let raw = try? single.decode(String.self) {
            guard raw == "unknown" else { throw ContractViolation.invalidValue }
            self = .unknown
            return
        }
        let c = try decoder.container(keyedBy: Field.self)
        if c.contains(Field("via")) {
            try c.closed(["via"])
            guard try c.value("via", as: String.self) == "host_local" else {
                throw ContractViolation.invalidValue
            }
            self = .hostLocal
            return
        }
        try c.closed(["ref", "role"])
        let rawRef = try c.nullable("ref", as: String.self)
        let ref = try rawRef.map { try CompanyMemberRef.checked($0) }
        let role: CompanyWorkRole = try c.value("role")
        self = .member(ref: ref, role: role)
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .unknown:
            var c = encoder.singleValueContainer()
            try c.encode("unknown")
        case .hostLocal:
            var c = encoder.container(keyedBy: Field.self)
            try c.encode("host_local", forKey: Field("via"))
        case let .member(ref, role):
            var c = encoder.container(keyedBy: Field.self)
            if let ref {
                try c.encode(ref, forKey: Field("ref"))
            } else {
                try c.encodeNil(forKey: Field("ref"))
            }
            try c.encode(role, forKey: Field("role"))
        }
    }
}

public struct CompanyWorkAlreadyResolvedDetail: Equatable, Hashable, Sendable, Codable {
    public let decision: CompanyWorkRequestDecision
    public let resolver: CompanyWorkResolver

    public init(decision: CompanyWorkRequestDecision, resolver: CompanyWorkResolver) {
        self.decision = decision
        self.resolver = resolver
    }
}

public struct CompanyWorkDoorErrorResponse: Equatable, Hashable, Sendable, Decodable {
    public let error: CompanyWorkDoorRefusalCode
    public let alreadyResolved: CompanyWorkAlreadyResolvedDetail?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        let code: CompanyWorkDoorRefusalCode = try c.value("error")
        if code == .alreadyResolved {
            try c.closed(["error", "decision", "resolver"])
            let decision: CompanyWorkRequestDecision = try c.value("decision")
            let resolver: CompanyWorkResolver = try c.value("resolver")
            alreadyResolved = CompanyWorkAlreadyResolvedDetail(decision: decision, resolver: resolver)
        } else {
            try c.closed(["error"])
            alreadyResolved = nil
        }
        error = code
    }

    public static func decode(_ data: Data) throws -> CompanyWorkDoorErrorResponse {
        try CompanyWorkWire.decode(Self.self, from: data)
    }
}

// MARK: - Shared Reference Structures

public struct CompanyWorkDesignationRef: Codable, Equatable, Hashable, Sendable {
    public let id: NativeID
    public let epoch: Int64
    public let agen: Int64

    public init(id: NativeID, epoch: Int64, agen: Int64) throws {
        guard epoch >= 1, epoch <= NativeAPI.maximumInteger,
              agen >= 0, agen <= NativeAPI.maximumInteger else {
            throw ContractViolation.invalidValue
        }
        self.id = id
        self.epoch = epoch
        self.agen = agen
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["id", "epoch", "agen"])
        id = try c.value("id")
        epoch = try c.integer("epoch", minimum: 1)
        agen = try c.integer("agen", minimum: 0)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(id, forKey: Field("id"))
        try c.encode(epoch, forKey: Field("epoch"))
        try c.encode(agen, forKey: Field("agen"))
    }
}

public struct CompanyWorkHostRef: Codable, Equatable, Hashable, Sendable {
    public let id: NativeID
    public let epoch: Int64
    public let link: Int64

    public init(id: NativeID, epoch: Int64, link: Int64) throws {
        guard epoch >= 1, epoch <= NativeAPI.maximumInteger,
              link >= 1, link <= NativeAPI.maximumInteger else {
            throw ContractViolation.invalidValue
        }
        self.id = id
        self.epoch = epoch
        self.link = link
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["id", "epoch", "link"])
        id = try c.value("id")
        epoch = try c.integer("epoch", minimum: 1)
        link = try c.integer("link", minimum: 1)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(id, forKey: Field("id"))
        try c.encode(epoch, forKey: Field("epoch"))
        try c.encode(link, forKey: Field("link"))
    }
}

public struct CompanyWorkECP256JWK: Codable, Equatable, Hashable, Sendable {
    public let kty: String
    public let crv: String
    public let x: String
    public let y: String

    public init(x: String, y: String) throws {
        self.kty = "EC"
        self.crv = "P-256"
        self.x = try checkedString(x, minimum: 43, maximum: 43, pattern: "[A-Za-z0-9_-]{43}")
        self.y = try checkedString(y, minimum: 43, maximum: 43, pattern: "[A-Za-z0-9_-]{43}")
        _ = try CompanyWorkWire.p256KeyID(from: self)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["kty", "crv", "x", "y"])
        let rawKty: String = try c.value("kty")
        let rawCrv: String = try c.value("crv")
        guard rawKty == "EC", rawCrv == "P-256" else { throw ContractViolation.invalidValue }
        kty = rawKty
        crv = rawCrv
        x = try c.string("x", minimum: 43, maximum: 43, pattern: "[A-Za-z0-9_-]{43}")
        y = try c.string("y", minimum: 43, maximum: 43, pattern: "[A-Za-z0-9_-]{43}")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(kty, forKey: Field("kty"))
        try c.encode(crv, forKey: Field("crv"))
        try c.encode(x, forKey: Field("x"))
        try c.encode(y, forKey: Field("y"))
    }
}

// MARK: - Capability Profile (§10.4 & spec/mobile-native-api/v1.7)

public struct CompanyWorkCapabilityEntry: Codable, Equatable, Hashable, Sendable {
    public let contract: String
    public let entitled: Bool
    public let enabled: Bool
    public let allowOnce: Bool

    public init(contract: String = CompanyWorkContract.id,
                entitled: Bool,
                enabled: Bool,
                allowOnce: Bool = false) throws {
        guard contract == CompanyWorkContract.id, allowOnce == false else {
            throw ContractViolation.invalidValue
        }
        self.contract = contract
        self.entitled = entitled
        self.enabled = enabled
        self.allowOnce = allowOnce
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["contract", "entitled", "enabled", "allowOnce"])
        let rawContract: String = try c.value("contract")
        guard rawContract == CompanyWorkContract.id else { throw ContractViolation.invalidValue }
        let rawAllowOnce: Bool = try c.value("allowOnce")
        guard rawAllowOnce == false else { throw ContractViolation.invalidValue }
        contract = rawContract
        entitled = try c.value("entitled")
        enabled = try c.value("enabled")
        allowOnce = rawAllowOnce
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(contract, forKey: Field("contract"))
        try c.encode(entitled, forKey: Field("entitled"))
        try c.encode(enabled, forKey: Field("enabled"))
        try c.encode(allowOnce, forKey: Field("allowOnce"))
    }

    /// Entry is visible only when entitled, enabled, and contract-compliant (`allowOnce == false`).
    public var isAvailable: Bool {
        entitled && enabled && !allowOnce
    }
}

public struct CompanyWorkCapabilitiesResponse: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let companies: [NativeID: CompanyWorkCapabilityEntry]

    public static let empty = CompanyWorkCapabilitiesResponse(schemaVersion: 1, companies: [:])

    public init(schemaVersion: Int = 1, companies: [NativeID: CompanyWorkCapabilityEntry]) {
        self.schemaVersion = schemaVersion
        self.companies = companies
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["schemaVersion", "companies"])
        let version = try c.integer("schemaVersion", minimum: 1)
        guard version == 1 else { throw ContractViolation.invalidValue }
        schemaVersion = Int(version)

        let rawCompanies = try c.nestedContainer(keyedBy: Field.self, forKey: Field("companies"))
        var parsed: [NativeID: CompanyWorkCapabilityEntry] = [:]
        parsed.reserveCapacity(rawCompanies.allKeys.count)
        for key in rawCompanies.allKeys {
            let companyID = try NativeID(key.stringValue)
            let entry = try rawCompanies.decode(CompanyWorkCapabilityEntry.self, forKey: key)
            parsed[companyID] = entry
        }
        companies = parsed
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(schemaVersion, forKey: Field("schemaVersion"))
        var nested = c.nestedContainer(keyedBy: Field.self, forKey: Field("companies"))
        for (companyID, entry) in companies.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            try nested.encode(entry, forKey: Field(companyID.rawValue))
        }
    }

    /// Strict decoder for contract verification (throws on `allowOnce == true`, wrong version, or extra fields).
    public static func decode(_ data: Data) throws -> CompanyWorkCapabilitiesResponse {
        try CompanyWorkWire.decode(Self.self, from: data)
    }

    /// Fail-closed decoder for UI gating: any malformed/rejected payload collapses to `.empty`.
    public static func decodeFailClosed(_ data: Data) -> CompanyWorkCapabilitiesResponse {
        (try? decode(data)) ?? .empty
    }

    public func isEnabled(for companyID: NativeID) -> Bool {
        companies[companyID]?.isAvailable ?? false
    }
}

// MARK: - Work Summary & Host Card (§10.2, §14)

public struct CompanyWorkSpendSummary: Codable, Equatable, Hashable, Sendable {
    public let state: CompanyWorkSpendState
    public let fundingEnabled: Bool
    public let payerStopped: Bool

    public init(state: CompanyWorkSpendState, fundingEnabled: Bool, payerStopped: Bool) {
        self.state = state
        self.fundingEnabled = fundingEnabled
        self.payerStopped = payerStopped
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["state", "fundingEnabled", "payerStopped"])
        state = try c.value("state")
        fundingEnabled = try c.value("fundingEnabled")
        payerStopped = try c.value("payerStopped")
    }
}

public struct CompanyWorkHostCard: Codable, Equatable, Hashable, Sendable {
    public let designationId: NativeID
    public let designationEpoch: Int64
    public let agen: Int64
    public let homeId: NativeID
    public let companyProjectId: NativeID
    public let projectName: String
    public let state: CompanyWorkDesignationState
    public let suspendReason: CompanyWorkSuspendReason?
    public let eraseAuthorized: Bool
    public let memberAuthority: CompanyWorkAuthority
    public let lastSyncAt: String?
    public let online: Bool
    public let endpoint: String?

    public init(designationId: NativeID,
                designationEpoch: Int64,
                agen: Int64,
                homeId: NativeID,
                companyProjectId: NativeID,
                projectName: String,
                state: CompanyWorkDesignationState,
                suspendReason: CompanyWorkSuspendReason?,
                eraseAuthorized: Bool,
                memberAuthority: CompanyWorkAuthority,
                lastSyncAt: String?,
                online: Bool,
                endpoint: String?) throws {
        guard designationEpoch >= 1, designationEpoch <= NativeAPI.maximumInteger,
              agen >= 0, agen <= NativeAPI.maximumInteger else {
            throw ContractViolation.invalidValue
        }
        self.designationId = designationId
        self.designationEpoch = designationEpoch
        self.agen = agen
        self.homeId = homeId
        self.companyProjectId = companyProjectId
        self.projectName = try checkedString(projectName, minimum: 1, maximum: 256)
        self.state = state
        self.suspendReason = suspendReason
        self.eraseAuthorized = eraseAuthorized
        self.memberAuthority = memberAuthority
        self.lastSyncAt = try lastSyncAt.map { try CompanyWorkWire.checkedRFC3339UTC($0) }
        self.online = online
        self.endpoint = try endpoint.map { try CompanyWorkWire.checkedHTTPSOrigin($0) }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed([
            "designationId", "designationEpoch", "agen", "homeId", "companyProjectId",
            "projectName", "state", "suspendReason", "eraseAuthorized", "memberAuthority",
            "lastSyncAt", "online", "endpoint"
        ])
        designationId = try c.value("designationId")
        designationEpoch = try c.integer("designationEpoch", minimum: 1)
        agen = try c.integer("agen", minimum: 0)
        homeId = try c.value("homeId")
        companyProjectId = try c.value("companyProjectId")
        projectName = try c.string("projectName", minimum: 1, maximum: 256)
        state = try c.value("state")
        suspendReason = try c.nullable("suspendReason", as: CompanyWorkSuspendReason.self)
        eraseAuthorized = try c.value("eraseAuthorized")
        memberAuthority = try c.value("memberAuthority")
        lastSyncAt = try c.nullable("lastSyncAt", as: String.self).map { try CompanyWorkWire.checkedRFC3339UTC($0) }
        online = try c.value("online")
        endpoint = try c.nullable("endpoint", as: String.self).map { try CompanyWorkWire.checkedHTTPSOrigin($0) }
    }

    public var cardState: CompanyWorkHostCardState {
        switch state {
        case .active:
            return online ? .ready : .offline(lastSyncAt: lastSyncAt)
        case .suspended:
            if eraseAuthorized { return .eraseAuthorized }
            switch suspendReason {
            case .workOff: return .suspendedWorkOff
            case .custodianLost, .companyClosed, .none: return .suspendedNeedsOwnerOrAdmin
            }
        case .released:
            return eraseAuthorized ? .eraseAuthorized : .releasedSealed
        case .abandoned:
            return .lostUnconfirmed
        case .erased:
            return .unavailable
        }
    }
}

public struct CompanyWorkSummaryResponse: Codable, Equatable, Hashable, Sendable {
    public let companyId: NativeID
    public let contract: String
    public let workEnabled: Bool
    public let allowOnce: Bool
    public let callerRole: CompanyWorkRole
    public let callerAuthority: CompanyWorkAuthority?
    public let projectAccess: CompanyWorkProjectAccess
    public let spend: CompanyWorkSpendSummary?
    public let host: CompanyWorkHostCard?

    public init(companyId: NativeID,
                contract: String = CompanyWorkContract.id,
                workEnabled: Bool,
                allowOnce: Bool = false,
                callerRole: CompanyWorkRole,
                callerAuthority: CompanyWorkAuthority?,
                projectAccess: CompanyWorkProjectAccess,
                spend: CompanyWorkSpendSummary?,
                host: CompanyWorkHostCard?) throws {
        guard contract == CompanyWorkContract.id, allowOnce == false else {
            throw ContractViolation.invalidValue
        }
        try Self.validateScope(
            workEnabled: workEnabled,
            callerRole: callerRole,
            callerAuthority: callerAuthority,
            projectAccess: projectAccess,
            spend: spend,
            host: host
        )
        self.companyId = companyId
        self.contract = contract
        self.workEnabled = workEnabled
        self.allowOnce = allowOnce
        self.callerRole = callerRole
        self.callerAuthority = callerAuthority
        self.projectAccess = projectAccess
        self.spend = spend
        self.host = host
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed([
            "companyId", "contract", "workEnabled", "allowOnce", "callerRole",
            "callerAuthority", "projectAccess", "spend", "host"
        ])
        companyId = try c.value("companyId")
        let rawContract: String = try c.value("contract")
        let rawAllowOnce: Bool = try c.value("allowOnce")
        guard rawContract == CompanyWorkContract.id, rawAllowOnce == false else {
            throw ContractViolation.invalidValue
        }
        contract = rawContract
        workEnabled = try c.value("workEnabled")
        allowOnce = rawAllowOnce
        callerRole = try c.value("callerRole")
        callerAuthority = try c.nullable("callerAuthority", as: CompanyWorkAuthority.self)
        projectAccess = try c.value("projectAccess")
        spend = try c.nullable("spend", as: CompanyWorkSpendSummary.self)
        host = try c.nullable("host", as: CompanyWorkHostCard.self)

        try Self.validateScope(
            workEnabled: workEnabled,
            callerRole: callerRole,
            callerAuthority: callerAuthority,
            projectAccess: projectAccess,
            spend: spend,
            host: host
        )
    }

    private static func validateScope(workEnabled: Bool,
                                      callerRole: CompanyWorkRole,
                                      callerAuthority: CompanyWorkAuthority?,
                                      projectAccess: CompanyWorkProjectAccess,
                                      spend: CompanyWorkSpendSummary?,
                                      host: CompanyWorkHostCard?) throws {
        // Members must never receive company spend summary.
        if callerRole == .member && spend != nil {
            throw ContractViolation.invariant
        }
        // Off-project callers must never receive the host card (including projectName).
        if projectAccess == .noneForYou && host != nil {
            throw ContractViolation.invariant
        }
        if let callerAuthority {
            guard workEnabled, let host, host.state == .active else {
                throw ContractViolation.invariant
            }
            let expected: CompanyWorkAuthority = callerRole == .member ? host.memberAuthority : .approve
            guard callerAuthority == expected else {
                throw ContractViolation.invariant
            }
        }
    }

    public static func decode(_ data: Data) throws -> CompanyWorkSummaryResponse {
        try CompanyWorkWire.decode(Self.self, from: data)
    }
}

// MARK: - §14 State Matrix Models

public enum CompanyWorkEntryState: Equatable, Hashable, Sendable {
    case hidden
    case loading
    case workOff
    case noHost
    case hostListed
    case denied
    case error
}

public enum CompanyWorkHostCardState: Equatable, Hashable, Sendable {
    case ready
    case suspendedWorkOff
    case suspendedNeedsOwnerOrAdmin
    case releasedSealed
    case eraseAuthorized
    case lostUnconfirmed
    case offline(lastSyncAt: String?)
    case needsWorkUpdate
    case unavailable
}

public enum CompanyWorkProjectAccessState: Equatable, Hashable, Sendable {
    case onProject(projectID: NativeID, projectName: String)
    case noneForYou
    case error
}

public enum CompanyWorkThreadListState: Equatable, Hashable, Sendable {
    case loading
    case empty
    case live
    case refreshing
    case unavailable
    case offline
    case denied
}

public enum CompanyWorkThreadDetailState: Equatable, Hashable, Sendable {
    case loading
    case live
    case refreshing
    case replaced
    case partial
    case withdrawn
    case offline
    case unavailable
}

public enum CompanyWorkActorResolution: Equatable, Hashable, Sendable {
    case resolved(displayName: String, memberRef: String)
    case formerMember
    case unknownMember

    public var displayLabel: String {
        switch self {
        case let .resolved(displayName, _): return displayName
        case .formerMember: return "Former member"
        case .unknownMember: return "Unknown member"
        }
    }
}

public enum CompanyWorkRequestState: Equatable, Hashable, Sendable {
    case denyAvailable
    case reviewOnHost
    case readOnly
    case committedUnknown
    case recordedDeliveryPending
    case delivered
    case deliveryFailed
    case deniedByYou
    case resolvedByTeammate(CompanyWorkActorResolution)
    case resolvedAtHost
    case resolverUnknown
    case expired
    case cancelled
}

public enum CompanyWorkFailureReason: Equatable, Hashable, Sendable {
    case offline
    case unavailable
    case conflict
    case rateLimited
    case invalidReply
    case signerUnavailable
    case cancelled
}

public enum CompanyWorkReplyState: Equatable, Hashable, Sendable {
    case idle
    case sending
    case committedUnknown
    case started(messageID: NativeID, runID: String)
    case queued(position: Int?)
    case withdrawnBeforeStart
    case queueFull
    case refusedFunding(CompanyWorkPlatformRefusalCode)
    case refusedAuthority(CompanyWorkPlatformRefusalCode)
    case failed(preservedDraft: String, reason: CompanyWorkFailureReason)
}

// MARK: - JWT Header, Read Assertion Claims, & Ticket Claims (§6.1, §6.3)

public struct CompanyWorkJWTHeader: Codable, Equatable, Hashable, Sendable {
    public let alg: String
    public let typ: String
    public let kid: String

    public init(kid: String) throws {
        self.alg = "EdDSA"
        self.typ = CompanyWorkContract.assertionTyp
        self.kid = try CompanyWorkWire.checkedKeyID(kid)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["alg", "typ", "kid"])
        let rawAlg: String = try c.value("alg")
        let rawTyp: String = try c.value("typ")
        guard rawAlg == "EdDSA", rawTyp == CompanyWorkContract.assertionTyp else {
            throw ContractViolation.invalidValue
        }
        alg = rawAlg
        typ = rawTyp
        kid = try CompanyWorkWire.checkedKeyID(try c.value("kid", as: String.self))
    }

    public static func decode(_ data: Data) throws -> CompanyWorkJWTHeader {
        try CompanyWorkWire.decode(Self.self, from: data)
    }
}

public struct CompanyWorkJWTClient: Codable, Equatable, Hashable, Sendable {
    public let kind: CompanyWorkClientKind
    public let id: NativeID
    public let epoch: Int64
    public let jkt: String

    public init(kind: CompanyWorkClientKind, id: NativeID, epoch: Int64, jkt: String) throws {
        guard epoch >= 1, epoch <= NativeAPI.maximumInteger else { throw ContractViolation.invalidValue }
        self.kind = kind
        self.id = id
        self.epoch = epoch
        self.jkt = try CompanyWorkWire.checkedKeyID(jkt)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["kind", "id", "epoch", "jkt"])
        kind = try c.value("kind")
        id = try c.value("id")
        epoch = try c.integer("epoch", minimum: 1)
        jkt = try CompanyWorkWire.checkedKeyID(try c.value("jkt", as: String.self))
    }
}

public struct CompanyWorkReadAssertionClaims: Codable, Equatable, Hashable, Sendable {
    public let iss: String
    public let aud: String
    public let sub: String
    public let iat: Int64
    public let exp: Int64
    public let jti: NativeID
    public let space: String
    public let purpose: String
    public let company: NativeID
    public let cgen: Int64
    public let inc: Int64
    public let host: CompanyWorkHostRef
    public let designation: CompanyWorkDesignationRef
    public let env: NativeID
    public let authority: CompanyWorkAuthority
    public let client: CompanyWorkJWTClient

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed([
            "iss", "aud", "sub", "iat", "exp", "jti", "space", "purpose",
            "company", "cgen", "inc", "host", "designation", "env", "authority", "client"
        ])
        iss = try CompanyWorkWire.checkedHTTPSOrigin(try c.value("iss", as: String.self))
        aud = try c.string(
            "aud",
            minimum: 54,
            maximum: 54,
            pattern: "atum-company-work:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"
        )
        sub = try CompanyMemberRef.checked(try c.value("sub", as: String.self))
        iat = try c.integer("iat", minimum: 0)
        exp = try c.integer("exp", minimum: 0)
        jti = try c.value("jti")
        let rawSpace: String = try c.value("space")
        let rawPurpose: String = try c.value("purpose")
        guard rawSpace == "company", rawPurpose == "read" else { throw ContractViolation.invalidValue }
        space = rawSpace
        purpose = rawPurpose
        company = try c.value("company")
        cgen = try c.integer("cgen", minimum: 0)
        inc = try c.integer("inc", minimum: 1)
        host = try c.value("host")
        designation = try c.value("designation")
        env = try c.value("env")
        authority = try c.value("authority")
        client = try c.value("client")

        guard aud == "atum-company-work:\(host.id.rawValue)" else {
            throw ContractViolation.invariant
        }
        let lifetime = exp - iat
        guard lifetime >= CompanyWorkContract.assertionLifetimeMinSeconds,
              lifetime <= CompanyWorkContract.assertionLifetimeMaxSeconds else {
            throw ContractViolation.invariant
        }
    }

    public static func decode(_ data: Data) throws -> CompanyWorkReadAssertionClaims {
        try CompanyWorkWire.decode(Self.self, from: data)
    }

    /// Strict company expiry check (§6.1): reject at `now >= exp` with ZERO clock skew.
    public func isExpired(at nowSeconds: Int64) -> Bool {
        nowSeconds >= exp
    }

    /// Reject `iat` more than 30 seconds ahead of clock (§6.1).
    public func isNotYetValid(at nowSeconds: Int64) -> Bool {
        iat > nowSeconds + CompanyWorkContract.readIatFutureSkewMaxSeconds
    }
}

public struct CompanyWorkTicketActClaim: Codable, Equatable, Hashable, Sendable {
    public let ticket: NativeID
    public let actionId: NativeID
    public let digest: String

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["ticket", "actionId", "digest"])
        ticket = try c.value("ticket")
        actionId = try c.value("actionId")
        digest = try CompanyWorkWire.checkedSHA256Hex(try c.value("digest", as: String.self))
    }
}

public struct CompanyWorkTicketActorClaim: Codable, Equatable, Hashable, Sendable {
    public let ref: String
    public let role: CompanyWorkRole
    public let authority: CompanyWorkAuthority

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["ref", "role", "authority"])
        ref = try CompanyMemberRef.checked(try c.value("ref", as: String.self))
        role = try c.value("role")
        authority = try c.value("authority")
        guard authority.canReplyOrDeny else { throw ContractViolation.invalidValue }
    }
}

public struct CompanyWorkTicketCnfClaim: Codable, Equatable, Hashable, Sendable {
    public let purpose: CompanyWorkKeyPurpose
    public let jkt: String
    public let jwk: CompanyWorkECP256JWK

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["purpose", "jkt", "jwk"])
        purpose = try c.value("purpose")
        guard purpose == .identity else { throw ContractViolation.invalidValue }
        jkt = try CompanyWorkWire.checkedKeyID(try c.value("jkt", as: String.self))
        jwk = try c.value("jwk")
        guard try CompanyWorkWire.p256KeyID(from: jwk) == jkt else {
            throw ContractViolation.invariant
        }
    }
}

public struct CompanyWorkTicketClaims: Codable, Equatable, Hashable, Sendable {
    public let iss: String
    public let aud: String
    public let sub: String
    public let iat: Int64
    public let exp: Int64
    public let jti: NativeID
    public let space: String
    public let purpose: CompanyWorkActionKind
    public let company: NativeID
    public let cgen: Int64
    public let inc: Int64
    public let host: CompanyWorkHostRef
    public let designation: CompanyWorkDesignationRef
    public let env: NativeID
    public let authority: CompanyWorkAuthority
    public let client: CompanyWorkJWTClient
    public let act: CompanyWorkTicketActClaim
    public let actor: CompanyWorkTicketActorClaim
    public let cnf: CompanyWorkTicketCnfClaim
    public let stampedAt: String

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed([
            "iss", "aud", "sub", "iat", "exp", "jti", "space", "purpose",
            "company", "cgen", "inc", "host", "designation", "env", "authority",
            "client", "act", "actor", "cnf", "stampedAt"
        ])
        iss = try CompanyWorkWire.checkedHTTPSOrigin(try c.value("iss", as: String.self))
        aud = try c.string(
            "aud",
            minimum: 54,
            maximum: 54,
            pattern: "atum-company-work:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"
        )
        sub = try CompanyMemberRef.checked(try c.value("sub", as: String.self))
        iat = try c.integer("iat", minimum: 0)
        exp = try c.integer("exp", minimum: 0)
        jti = try c.value("jti")
        let rawSpace: String = try c.value("space")
        guard rawSpace == "company" else { throw ContractViolation.invalidValue }
        space = rawSpace
        purpose = try c.value("purpose")
        guard purpose.isEnabledInContractV1 else { throw ContractViolation.invalidValue }
        company = try c.value("company")
        cgen = try c.integer("cgen", minimum: 0)
        inc = try c.integer("inc", minimum: 1)
        host = try c.value("host")
        designation = try c.value("designation")
        env = try c.value("env")
        authority = try c.value("authority")
        guard authority.canReplyOrDeny else { throw ContractViolation.invalidValue }
        client = try c.value("client")
        act = try c.value("act")
        actor = try c.value("actor")
        cnf = try c.value("cnf")
        stampedAt = try CompanyWorkWire.checkedRFC3339UTC(try c.value("stampedAt", as: String.self))

        guard aud == "atum-company-work:\(host.id.rawValue)",
              exp == iat + CompanyWorkContract.ticketLifetimeSeconds,
              actor.authority == authority,
              cnf.jkt == client.jkt,
              actor.ref == sub else {
            throw ContractViolation.invariant
        }
    }

    public static func decode(_ data: Data) throws -> CompanyWorkTicketClaims {
        try CompanyWorkWire.decode(Self.self, from: data)
    }
}

// MARK: - Mint & Ticket Platform Payloads (§6.1, §6.3, §10.2)

public struct CompanyWorkMintClientRef: Codable, Equatable, Hashable, Sendable {
    public let id: NativeID
    public let epoch: Int64

    public init(id: NativeID, epoch: Int64) throws {
        guard epoch >= 1, epoch <= NativeAPI.maximumInteger else { throw ContractViolation.invalidValue }
        self.id = id
        self.epoch = epoch
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["id", "epoch"])
        id = try c.value("id")
        epoch = try c.integer("epoch", minimum: 1)
    }
}

public struct CompanyWorkMintBody: Codable, Equatable, Hashable, Sendable {
    public let company: NativeID
    public let designation: NativeID
    public let client: CompanyWorkMintClientRef
    public let iat: Int64
    public let nonce: String

    public init(company: NativeID,
                designation: NativeID,
                client: CompanyWorkMintClientRef,
                iat: Int64,
                nonce: String) throws {
        guard iat >= 0, iat <= NativeAPI.maximumInteger else { throw ContractViolation.invalidValue }
        self.company = company
        self.designation = designation
        self.client = client
        self.iat = iat
        self.nonce = try CompanyWorkWire.checkedNonce(nonce)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["company", "designation", "client", "iat", "nonce"])
        company = try c.value("company")
        designation = try c.value("designation")
        client = try c.value("client")
        iat = try c.integer("iat", minimum: 0)
        nonce = try CompanyWorkWire.checkedNonce(try c.value("nonce", as: String.self))
    }
}

public struct CompanyWorkMintRequest: Codable, Equatable, Hashable, Sendable {
    public let body: CompanyWorkMintBody
    public let sig: String

    public init(body: CompanyWorkMintBody, sig: String) throws {
        self.body = body
        self.sig = try CompanyWorkWire.checkedP256Signature(sig)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["body", "sig"])
        body = try c.value("body")
        sig = try CompanyWorkWire.checkedP256Signature(try c.value("sig", as: String.self))
    }

    public static func decode(_ data: Data) throws -> CompanyWorkMintRequest {
        try CompanyWorkWire.decode(Self.self, from: data)
    }
}

public struct CompanyWorkMintResponse: Equatable, Hashable, Sendable, Decodable, CustomStringConvertible, CustomDebugStringConvertible {
    public let assertion: String
    public let expiresAt: Int64
    public let endpoint: String
    public let header: CompanyWorkJWTHeader
    public let claims: CompanyWorkReadAssertionClaims

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["assertion", "expiresAt", "endpoint"])
        let rawAssertion = try CompanyWorkWire.checkedJWTCompact(try c.value("assertion", as: String.self))
        let rawExpiresAt = try c.integer("expiresAt", minimum: 0)
        let rawEndpoint = try CompanyWorkWire.checkedHTTPSOrigin(try c.value("endpoint", as: String.self))

        let parts = rawAssertion.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { throw ContractViolation.invalidValue }
        let headerData = try CompanyWorkWire.decodeBase64URL(String(parts[0]))
        let payloadData = try CompanyWorkWire.decodeBase64URL(String(parts[1]))
        let decodedHeader = try CompanyWorkJWTHeader.decode(headerData)
        let decodedClaims = try CompanyWorkReadAssertionClaims.decode(payloadData)
        guard decodedClaims.exp == rawExpiresAt else { throw ContractViolation.invariant }

        assertion = rawAssertion
        expiresAt = rawExpiresAt
        endpoint = rawEndpoint
        header = decodedHeader
        claims = decodedClaims
    }

    public static func decode(_ data: Data) throws -> CompanyWorkMintResponse {
        try CompanyWorkWire.decode(Self.self, from: data)
    }

    public var description: String {
        "CompanyWorkMintResponse(company=\(claims.company.rawValue), exp=\(expiresAt), redacted)"
    }
    public var debugDescription: String { description }
}

// MARK: - Canonical Action Payloads (§6.2)

public struct CompanyWorkActionClientRef: Codable, Equatable, Hashable, Sendable {
    public let id: NativeID
    public let epoch: Int64
    public let keyPurpose: CompanyWorkKeyPurpose
    public let jkt: String

    public init(id: NativeID,
                epoch: Int64,
                keyPurpose: CompanyWorkKeyPurpose = .identity,
                jkt: String) throws {
        guard epoch >= 1, epoch <= NativeAPI.maximumInteger else { throw ContractViolation.invalidValue }
        self.id = id
        self.epoch = epoch
        self.keyPurpose = keyPurpose
        self.jkt = try CompanyWorkWire.checkedKeyID(jkt)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["id", "epoch", "keyPurpose", "jkt"])
        id = try c.value("id")
        epoch = try c.integer("epoch", minimum: 1)
        keyPurpose = try c.value("keyPurpose")
        jkt = try CompanyWorkWire.checkedKeyID(try c.value("jkt", as: String.self))
    }
}

public struct CompanyWorkReplyAction: Codable, Equatable, Hashable, Sendable {
    public let actionId: NativeID
    public let company: NativeID
    public let designation: CompanyWorkDesignationRef
    public let host: CompanyWorkHostRef
    public let env: NativeID
    public let cgen: Int64
    public let inc: Int64
    public let client: CompanyWorkActionClientRef
    public let thread: String
    public let messageId: NativeID
    public let textSha256: String
    public let iat: Int64
    public let exp: Int64

    public init(actionId: NativeID,
                company: NativeID,
                designation: CompanyWorkDesignationRef,
                host: CompanyWorkHostRef,
                env: NativeID,
                cgen: Int64,
                inc: Int64,
                client: CompanyWorkActionClientRef,
                thread: String,
                messageId: NativeID,
                textSha256: String,
                iat: Int64,
                exp: Int64) throws {
        guard cgen >= 0, cgen <= NativeAPI.maximumInteger,
              inc >= 1, inc <= NativeAPI.maximumInteger,
              iat >= 0, iat <= NativeAPI.maximumInteger,
              exp == iat + CompanyWorkContract.ticketLifetimeSeconds,
              client.keyPurpose == .identity else {
            throw ContractViolation.invariant
        }
        self.actionId = actionId
        self.company = company
        self.designation = designation
        self.host = host
        self.env = env
        self.cgen = cgen
        self.inc = inc
        self.client = client
        self.thread = try CompanyWorkWire.checkedOpaqueID(thread)
        self.messageId = messageId
        self.textSha256 = try CompanyWorkWire.checkedSHA256Hex(textSha256)
        self.iat = iat
        self.exp = exp
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed([
            "actionId", "company", "designation", "host", "env", "cgen", "inc",
            "client", "thread", "messageId", "textSha256", "iat", "exp"
        ])
        actionId = try c.value("actionId")
        company = try c.value("company")
        designation = try c.value("designation")
        host = try c.value("host")
        env = try c.value("env")
        cgen = try c.integer("cgen", minimum: 0)
        inc = try c.integer("inc", minimum: 1)
        client = try c.value("client")
        thread = try CompanyWorkWire.checkedOpaqueID(try c.value("thread", as: String.self))
        messageId = try c.value("messageId")
        textSha256 = try CompanyWorkWire.checkedSHA256Hex(try c.value("textSha256", as: String.self))
        iat = try c.integer("iat", minimum: 0)
        exp = try c.integer("exp", minimum: 0)

        guard client.keyPurpose == .identity,
              exp == iat + CompanyWorkContract.ticketLifetimeSeconds else {
            throw ContractViolation.invariant
        }
    }
}

public struct CompanyWorkDenyAction: Codable, Equatable, Hashable, Sendable {
    public let actionId: NativeID
    public let company: NativeID
    public let designation: CompanyWorkDesignationRef
    public let host: CompanyWorkHostRef
    public let env: NativeID
    public let cgen: Int64
    public let inc: Int64
    public let client: CompanyWorkActionClientRef
    public let thread: String
    public let request: String
    public let evidenceSha256: String?
    public let cause: CompanyWorkDenyCause?
    public let iat: Int64
    public let exp: Int64

    public init(actionId: NativeID,
                company: NativeID,
                designation: CompanyWorkDesignationRef,
                host: CompanyWorkHostRef,
                env: NativeID,
                cgen: Int64,
                inc: Int64,
                client: CompanyWorkActionClientRef,
                thread: String,
                request: String,
                evidenceSha256: String?,
                cause: CompanyWorkDenyCause?,
                iat: Int64,
                exp: Int64) throws {
        guard cgen >= 0, cgen <= NativeAPI.maximumInteger,
              inc >= 1, inc <= NativeAPI.maximumInteger,
              iat >= 0, iat <= NativeAPI.maximumInteger,
              exp == iat + CompanyWorkContract.ticketLifetimeSeconds,
              client.keyPurpose == .identity else {
            throw ContractViolation.invariant
        }
        self.actionId = actionId
        self.company = company
        self.designation = designation
        self.host = host
        self.env = env
        self.cgen = cgen
        self.inc = inc
        self.client = client
        self.thread = try CompanyWorkWire.checkedOpaqueID(thread)
        self.request = try CompanyWorkWire.checkedOpaqueID(request)
        self.evidenceSha256 = try evidenceSha256.map { try CompanyWorkWire.checkedSHA256Hex($0) }
        self.cause = cause
        self.iat = iat
        self.exp = exp
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed([
            "actionId", "company", "designation", "host", "env", "cgen", "inc",
            "client", "thread", "request", "evidenceSha256", "cause", "iat", "exp"
        ])
        actionId = try c.value("actionId")
        company = try c.value("company")
        designation = try c.value("designation")
        host = try c.value("host")
        env = try c.value("env")
        cgen = try c.integer("cgen", minimum: 0)
        inc = try c.integer("inc", minimum: 1)
        client = try c.value("client")
        thread = try CompanyWorkWire.checkedOpaqueID(try c.value("thread", as: String.self))
        request = try CompanyWorkWire.checkedOpaqueID(try c.value("request", as: String.self))
        evidenceSha256 = try c.nullable("evidenceSha256", as: String.self).map { try CompanyWorkWire.checkedSHA256Hex($0) }
        cause = try c.nullable("cause", as: CompanyWorkDenyCause.self)
        iat = try c.integer("iat", minimum: 0)
        exp = try c.integer("exp", minimum: 0)

        guard client.keyPurpose == .identity,
              exp == iat + CompanyWorkContract.ticketLifetimeSeconds else {
            throw ContractViolation.invariant
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(actionId, forKey: Field("actionId"))
        try c.encode(company, forKey: Field("company"))
        try c.encode(designation, forKey: Field("designation"))
        try c.encode(host, forKey: Field("host"))
        try c.encode(env, forKey: Field("env"))
        try c.encode(cgen, forKey: Field("cgen"))
        try c.encode(inc, forKey: Field("inc"))
        try c.encode(client, forKey: Field("client"))
        try c.encode(thread, forKey: Field("thread"))
        try c.encode(request, forKey: Field("request"))
        if let evidenceSha256 {
            try c.encode(evidenceSha256, forKey: Field("evidenceSha256"))
        } else {
            try c.encodeNil(forKey: Field("evidenceSha256"))
        }
        if let cause {
            try c.encode(cause, forKey: Field("cause"))
        } else {
            try c.encodeNil(forKey: Field("cause"))
        }
        try c.encode(iat, forKey: Field("iat"))
        try c.encode(exp, forKey: Field("exp"))
    }
}

/// Contract-pack Stop payload (included strictly for frozen-pack fixture conformance;
/// Mobile M1 v1 never issues or submits `Stop`).
public struct CompanyWorkStopAction: Codable, Equatable, Hashable, Sendable {
    public let actionId: NativeID
    public let company: NativeID
    public let designation: CompanyWorkDesignationRef
    public let host: CompanyWorkHostRef
    public let env: NativeID
    public let cgen: Int64
    public let inc: Int64
    public let client: CompanyWorkActionClientRef
    public let thread: String
    public let run: String
    public let iat: Int64
    public let exp: Int64

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed([
            "actionId", "company", "designation", "host", "env", "cgen", "inc",
            "client", "thread", "run", "iat", "exp"
        ])
        actionId = try c.value("actionId")
        company = try c.value("company")
        designation = try c.value("designation")
        host = try c.value("host")
        env = try c.value("env")
        cgen = try c.integer("cgen", minimum: 0)
        inc = try c.integer("inc", minimum: 1)
        client = try c.value("client")
        thread = try CompanyWorkWire.checkedOpaqueID(try c.value("thread", as: String.self))
        run = try CompanyWorkWire.checkedOpaqueID(try c.value("run", as: String.self))
        iat = try c.integer("iat", minimum: 0)
        exp = try c.integer("exp", minimum: 0)

        guard client.keyPurpose == .identity,
              exp == iat + CompanyWorkContract.ticketLifetimeSeconds else {
            throw ContractViolation.invariant
        }
    }
}

public enum CompanyWorkTicketIssueRequest: Codable, Equatable, Hashable, Sendable {
    case reply(action: CompanyWorkReplyAction, sig: String)
    case deny(action: CompanyWorkDenyAction, sig: String)
    case stop(action: CompanyWorkStopAction, sig: String)

    public var kind: CompanyWorkActionKind {
        switch self {
        case .reply: return .reply
        case .deny: return .deny
        case .stop: return .stop
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["kind", "action", "sig"])
        let kind: CompanyWorkActionKind = try c.value("kind")
        let sig = try CompanyWorkWire.checkedP256Signature(try c.value("sig", as: String.self))
        switch kind {
        case .reply:
            self = .reply(action: try c.value("action"), sig: sig)
        case .deny:
            self = .deny(action: try c.value("action"), sig: sig)
        case .stop:
            self = .stop(action: try c.value("action"), sig: sig)
        case .allowOnce, .answer:
            // Reserved kinds MUST fail closed per Gate G-ACP HOLD.
            throw ContractViolation.invalidValue
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        switch self {
        case let .reply(action, sig):
            try c.encode(CompanyWorkActionKind.reply, forKey: Field("kind"))
            try c.encode(action, forKey: Field("action"))
            try c.encode(sig, forKey: Field("sig"))
        case let .deny(action, sig):
            try c.encode(CompanyWorkActionKind.deny, forKey: Field("kind"))
            try c.encode(action, forKey: Field("action"))
            try c.encode(sig, forKey: Field("sig"))
        case let .stop(action, sig):
            try c.encode(CompanyWorkActionKind.stop, forKey: Field("kind"))
            try c.encode(action, forKey: Field("action"))
            try c.encode(sig, forKey: Field("sig"))
        }
    }

    public static func decode(_ data: Data) throws -> CompanyWorkTicketIssueRequest {
        try CompanyWorkWire.decode(Self.self, from: data)
    }
}

public struct CompanyWorkTicketIssueResponse: Equatable, Hashable, Sendable, Decodable, CustomStringConvertible, CustomDebugStringConvertible {
    public let ticket: String
    public let ticketId: NativeID
    public let actionId: NativeID
    public let kind: CompanyWorkActionKind
    public let digest: String
    public let expiresAt: Int64
    public let stampedAt: String
    public let endpoint: String
    public let header: CompanyWorkJWTHeader
    public let claims: CompanyWorkTicketClaims

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["ticket", "ticketId", "actionId", "kind", "digest", "expiresAt", "stampedAt", "endpoint"])
        let rawTicket = try CompanyWorkWire.checkedJWTCompact(try c.value("ticket", as: String.self))
        let rawTicketId: NativeID = try c.value("ticketId")
        let rawActionId: NativeID = try c.value("actionId")
        let rawKind: CompanyWorkActionKind = try c.value("kind")
        guard rawKind.isEnabledInContractV1 else { throw ContractViolation.invalidValue }
        let rawDigest = try CompanyWorkWire.checkedSHA256Hex(try c.value("digest", as: String.self))
        let rawExpiresAt = try c.integer("expiresAt", minimum: 0)
        let rawStampedAt = try CompanyWorkWire.checkedRFC3339UTC(try c.value("stampedAt", as: String.self))
        let rawEndpoint = try CompanyWorkWire.checkedHTTPSOrigin(try c.value("endpoint", as: String.self))

        let parts = rawTicket.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { throw ContractViolation.invalidValue }
        let headerData = try CompanyWorkWire.decodeBase64URL(String(parts[0]))
        let payloadData = try CompanyWorkWire.decodeBase64URL(String(parts[1]))
        let decodedHeader = try CompanyWorkJWTHeader.decode(headerData)
        let decodedClaims = try CompanyWorkTicketClaims.decode(payloadData)

        guard decodedClaims.purpose == rawKind,
              decodedClaims.act.ticket == rawTicketId,
              decodedClaims.act.actionId == rawActionId,
              decodedClaims.act.digest == rawDigest,
              decodedClaims.exp == rawExpiresAt,
              decodedClaims.stampedAt == rawStampedAt else {
            throw ContractViolation.invariant
        }

        ticket = rawTicket
        ticketId = rawTicketId
        actionId = rawActionId
        kind = rawKind
        digest = rawDigest
        expiresAt = rawExpiresAt
        stampedAt = rawStampedAt
        endpoint = rawEndpoint
        header = decodedHeader
        claims = decodedClaims
    }

    public static func decode(_ data: Data) throws -> CompanyWorkTicketIssueResponse {
        try CompanyWorkWire.decode(Self.self, from: data)
    }

    public var description: String {
        "CompanyWorkTicketIssueResponse(kind=\(kind.rawValue), ticketId=\(ticketId.rawValue), redacted)"
    }
    public var debugDescription: String { description }
}

// MARK: - Actions Attribution, JWKS, & Platform Fixture Schemas

public struct CompanyWorkActionAttributionEntry: Codable, Equatable, Hashable, Sendable {
    public let ticketId: NativeID
    public let actionId: NativeID
    public let kind: CompanyWorkActionKind
    public let actorRef: String?
    public let actorErased: Bool
    public let role: CompanyWorkRole
    public let authority: CompanyWorkAuthority
    public let clientKind: CompanyWorkClientKind
    public let state: CompanyWorkTicketState
    public let issuedAt: String
    public let redeemedAt: String?
    public let settledAt: String?
    public let hostReportedOutcome: CompanyWorkHostReportedOutcome?
    public let hostReportedAt: String?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed([
            "ticketId", "actionId", "kind", "actorRef", "actorErased", "role",
            "authority", "clientKind", "state", "issuedAt", "redeemedAt", "settledAt",
            "hostReportedOutcome", "hostReportedAt"
        ])
        ticketId = try c.value("ticketId")
        actionId = try c.value("actionId")
        kind = try c.value("kind")
        guard kind.isEnabledInContractV1 else { throw ContractViolation.invalidValue }
        actorRef = try c.nullable("actorRef", as: String.self).map { try CompanyMemberRef.checked($0) }
        actorErased = try c.value("actorErased")
        guard actorErased == (actorRef == nil) else { throw ContractViolation.invariant }
        role = try c.value("role")
        authority = try c.value("authority")
        clientKind = try c.value("clientKind")
        state = try c.value("state")
        issuedAt = try CompanyWorkWire.checkedRFC3339UTC(try c.value("issuedAt", as: String.self))
        redeemedAt = try c.nullable("redeemedAt", as: String.self).map { try CompanyWorkWire.checkedRFC3339UTC($0) }
        settledAt = try c.nullable("settledAt", as: String.self).map { try CompanyWorkWire.checkedRFC3339UTC($0) }
        hostReportedOutcome = try c.nullable("hostReportedOutcome", as: CompanyWorkHostReportedOutcome.self)
        hostReportedAt = try c.nullable("hostReportedAt", as: String.self).map { try CompanyWorkWire.checkedRFC3339UTC($0) }
    }
}

public struct CompanyWorkActionsListResponse: Codable, Equatable, Hashable, Sendable {
    public let companyId: NativeID
    public let thread: String
    public let actions: [CompanyWorkActionAttributionEntry]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["companyId", "thread", "actions"])
        companyId = try c.value("companyId")
        thread = try CompanyWorkWire.checkedOpaqueID(try c.value("thread", as: String.self))
        let rows: [CompanyWorkActionAttributionEntry] = try c.value("actions")
        guard rows.count <= 200 else { throw ContractViolation.invalidValue }
        actions = rows
    }

    public static func decode(_ data: Data) throws -> CompanyWorkActionsListResponse {
        try CompanyWorkWire.decode(Self.self, from: data)
    }
}

public struct CompanyWorkJWKSKey: Codable, Equatable, Hashable, Sendable {
    public let kty: String
    public let crv: String
    public let x: String
    public let kid: String
    public let alg: String
    public let use: String

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["kty", "crv", "x", "kid", "alg", "use"])
        let rawKty: String = try c.value("kty")
        let rawCrv: String = try c.value("crv")
        let rawAlg: String = try c.value("alg")
        let rawUse: String = try c.value("use")
        guard rawKty == "OKP", rawCrv == "Ed25519", rawAlg == "EdDSA", rawUse == "sig" else {
            throw ContractViolation.invalidValue
        }
        kty = rawKty
        crv = rawCrv
        x = try c.string("x", minimum: 43, maximum: 43, pattern: "[A-Za-z0-9_-]{43}")
        kid = try CompanyWorkWire.checkedKeyID(try c.value("kid", as: String.self))
        alg = rawAlg
        use = rawUse
    }
}

public struct CompanyWorkJWKSResponse: Codable, Equatable, Hashable, Sendable {
    public let keys: [CompanyWorkJWKSKey]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["keys"])
        let decoded: [CompanyWorkJWKSKey] = try c.value("keys")
        guard (1...8).contains(decoded.count) else { throw ContractViolation.invalidValue }
        keys = decoded
    }

    public static func decode(_ data: Data) throws -> CompanyWorkJWKSResponse {
        try CompanyWorkWire.decode(Self.self, from: data)
    }
}

// MARK: - RD-7 Boundary Refusal Fixtures (B4, §3)

public enum CompanyWorkRD7BoundaryRefusal: Equatable, Hashable, Sendable, Decodable {
    case companyHost(deviceServiceId: NativeID,
                     environmentId: NativeID,
                     projectId: String,
                     workspaceDigest: String,
                     designationState: CompanyWorkDesignationState,
                     confirmedSealOnly: Bool)
    case claimedProject(deviceServiceId: NativeID,
                        environmentId: NativeID,
                        projectId: String,
                        workspaceDigest: String,
                        companyId: NativeID,
                        companyProjectId: NativeID)

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        let boundaryId: String = try c.value("boundaryId")
        let personalAdmitted: Bool = try c.value("personalScopeAdmitted")
        guard personalAdmitted == false else { throw ContractViolation.invariant }

        let doorRefusal = try c.nestedContainer(keyedBy: Field.self, forKey: Field("rd7DoorRefusal"))
        try doorRefusal.closed(["status", "body"])
        guard try doorRefusal.integer("status", minimum: 400) == 404 else { throw ContractViolation.invariant }
        let doorBody = try doorRefusal.nestedContainer(keyedBy: Field.self, forKey: Field("body"))
        try doorBody.closed(["error"])
        guard try doorBody.value("error", as: String.self) == "not_available" else {
            throw ContractViolation.invariant
        }

        switch boundaryId {
        case "B4-company-host":
            try c.closed([
                "boundaryId", "rd7Rule", "deviceServiceId", "environmentId", "projectId",
                "workspaceDigest", "designationState", "confirmedSealOnly", "classificationRecord",
                "rd7PlatformMintRefusal", "rd7DoorRefusal", "personalScopeAdmitted"
            ])
            guard try c.value("rd7Rule", as: String.self) == "C1" else { throw ContractViolation.invalidValue }
            let record = try c.nestedContainer(keyedBy: Field.self, forKey: Field("classificationRecord"))
            try record.closed(["classification", "basis"])
            guard try record.value("classification", as: String.self) == "restricted",
                  try record.value("basis", as: String.self) == "company_host" else {
                throw ContractViolation.invalidValue
            }
            let mintRefusal = try c.nestedContainer(keyedBy: Field.self, forKey: Field("rd7PlatformMintRefusal"))
            try mintRefusal.closed(["status", "body"])
            guard try mintRefusal.integer("status", minimum: 400) == 403 else { throw ContractViolation.invariant }
            let mintBody = try mintRefusal.nestedContainer(keyedBy: Field.self, forKey: Field("body"))
            try mintBody.closed(["error"])
            guard try mintBody.value("error", as: String.self) == "host_restricted" else {
                throw ContractViolation.invariant
            }
            self = .companyHost(
                deviceServiceId: try c.value("deviceServiceId"),
                environmentId: try c.value("environmentId"),
                projectId: try CompanyWorkWire.checkedOpaqueID(try c.value("projectId", as: String.self)),
                workspaceDigest: try CompanyWorkWire.checkedSHA256Hex(try c.value("workspaceDigest", as: String.self)),
                designationState: try c.value("designationState"),
                confirmedSealOnly: try c.value("confirmedSealOnly")
            )
        case "B4-claimed-project":
            try c.closed([
                "boundaryId", "rd7Rule", "deviceServiceId", "environmentId", "projectId",
                "workspaceDigest", "companyId", "companyProjectId", "classificationRecord",
                "rd7DoorRefusal", "personalScopeAdmitted"
            ])
            guard try c.value("rd7Rule", as: String.self) == "C3" else { throw ContractViolation.invalidValue }
            let record = try c.nestedContainer(keyedBy: Field.self, forKey: Field("classificationRecord"))
            try record.closed(["classification", "basis"])
            guard try record.value("classification", as: String.self) == "company",
                  try record.value("basis", as: String.self) == "company_claim" else {
                throw ContractViolation.invalidValue
            }
            self = .claimedProject(
                deviceServiceId: try c.value("deviceServiceId"),
                environmentId: try c.value("environmentId"),
                projectId: try CompanyWorkWire.checkedOpaqueID(try c.value("projectId", as: String.self)),
                workspaceDigest: try CompanyWorkWire.checkedSHA256Hex(try c.value("workspaceDigest", as: String.self)),
                companyId: try c.value("companyId"),
                companyProjectId: try c.value("companyProjectId")
            )
        default:
            throw ContractViolation.invalidValue
        }
    }

    public static func decode(_ data: Data) throws -> CompanyWorkRD7BoundaryRefusal {
        try CompanyWorkWire.decode(Self.self, from: data)
    }
}

// MARK: - Company Door Wire Models (/atum/company/v1/*, M1 v1: Read + Reply + Deny ONLY)

public struct CompanyWorkDoorStatusResponse: Codable, Equatable, Hashable, Sendable {
    public let contract: String
    public let company: NativeID
    public let designation: CompanyWorkDesignationRef
    public let env: NativeID
    public let view: String
    public let authority: CompanyWorkAuthority
    public let allowOnce: Bool
    public let serverTime: Int64

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["contract", "company", "designation", "env", "view", "authority", "allowOnce", "serverTime"])
        let rawContract: String = try c.value("contract")
        let rawAllowOnce: Bool = try c.value("allowOnce")
        guard rawContract == CompanyWorkContract.id, rawAllowOnce == false else {
            throw ContractViolation.invalidValue
        }
        contract = rawContract
        company = try c.value("company")
        designation = try c.value("designation")
        env = try c.value("env")
        view = try CompanyWorkWire.checkedViewToken(try c.value("view", as: String.self))
        authority = try c.value("authority")
        allowOnce = rawAllowOnce
        serverTime = try c.integer("serverTime", minimum: 0)
    }

    public static func decode(_ data: Data) throws -> CompanyWorkDoorStatusResponse {
        try CompanyWorkWire.decode(Self.self, from: data)
    }
}

public enum CompanyWorkThreadGroup: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case needsYou = "needs_you"
    case running
    case recent
}

public struct CompanyWorkThreadsQuery: Codable, Equatable, Hashable, Sendable {
    public let group: CompanyWorkThreadGroup
    public let cursor: String?

    public init(group: CompanyWorkThreadGroup, cursor: String? = nil) throws {
        self.group = group
        self.cursor = try cursor.map { try CompanyWorkWire.checkedCursorToken($0) }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        // Closed set strictly rejects forbidden `ifView`.
        try c.closed(["group", "cursor"])
        group = try c.value("group")
        cursor = try c.optional("cursor", as: String.self).map { try CompanyWorkWire.checkedCursorToken($0) }
    }

    public static func decode(_ data: Data) throws -> CompanyWorkThreadsQuery {
        try CompanyWorkWire.decode(Self.self, from: data)
    }
}

public struct CompanyWorkRowDiffSummary: Codable, Equatable, Hashable, Sendable {
    public let files: Int64
    public let additions: Int64
    public let deletions: Int64

    public init(files: Int64, additions: Int64, deletions: Int64) throws {
        guard files >= 0, additions >= 0, deletions >= 0 else { throw ContractViolation.invalidValue }
        self.files = files
        self.additions = additions
        self.deletions = deletions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["files", "additions", "deletions"])
        files = try c.integer("files", minimum: 0)
        additions = try c.integer("additions", minimum: 0)
        deletions = try c.integer("deletions", minimum: 0)
    }
}

public enum CompanyWorkRequestKind: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case approval
    case question
}

public struct CompanyWorkRowPending: Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let kind: CompanyWorkRequestKind
    public let createdAt: String

    public init(id: String, kind: CompanyWorkRequestKind, createdAt: String) throws {
        self.id = try CompanyWorkWire.checkedOpaqueID(id)
        self.kind = kind
        self.createdAt = try CompanyWorkWire.checkedRFC3339UTC(createdAt)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["id", "kind", "createdAt"])
        id = try CompanyWorkWire.checkedOpaqueID(try c.value("id", as: String.self))
        kind = try c.value("kind")
        createdAt = try CompanyWorkWire.checkedRFC3339UTC(try c.value("createdAt", as: String.self))
    }
}

public enum CompanyWorkThreadRowState: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case needsYou = "needs_you"
    case running
    case failed
    case idle
}

public struct CompanyWorkThreadRow: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let project: String
    public let branch: String?
    public let state: CompanyWorkThreadRowState
    public let steps: Int64
    public let elapsedMs: Int64
    public let updatedAt: String
    public let diff: CompanyWorkRowDiffSummary?
    public let pending: CompanyWorkRowPending?
    public let pendingCount: Int64

    public init(id: String,
                title: String,
                project: String,
                branch: String?,
                state: CompanyWorkThreadRowState,
                steps: Int64,
                elapsedMs: Int64,
                updatedAt: String,
                diff: CompanyWorkRowDiffSummary?,
                pending: CompanyWorkRowPending?,
                pendingCount: Int64) throws {
        self.id = try CompanyWorkWire.checkedOpaqueID(id)
        self.title = try checkedString(title, minimum: 0, maximum: 512)
        self.project = try checkedString(project, minimum: 1, maximum: 256)
        self.branch = try branch.map { try checkedString($0, minimum: 1, maximum: 256) }
        self.state = state
        guard steps >= 0, elapsedMs >= 0, pendingCount >= 0 else { throw ContractViolation.invalidValue }
        if state == .needsYou {
            guard pending != nil, pendingCount >= 1 else { throw ContractViolation.invariant }
        } else {
            guard pending == nil, pendingCount == 0 else { throw ContractViolation.invariant }
        }
        self.steps = steps
        self.elapsedMs = elapsedMs
        self.updatedAt = try CompanyWorkWire.checkedRFC3339UTC(updatedAt)
        self.diff = diff
        self.pending = pending
        self.pendingCount = pendingCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed([
            "id", "title", "project", "branch", "state", "steps", "elapsedMs",
            "updatedAt", "diff", "pending", "pendingCount"
        ])
        id = try CompanyWorkWire.checkedOpaqueID(try c.value("id", as: String.self))
        title = try c.string("title", minimum: 0, maximum: 512)
        project = try c.string("project", minimum: 1, maximum: 256)
        branch = try c.nullable("branch", as: String.self).map { try checkedString($0, minimum: 1, maximum: 256) }
        state = try c.value("state")
        steps = try c.integer("steps", minimum: 0)
        elapsedMs = try c.integer("elapsedMs", minimum: 0)
        updatedAt = try CompanyWorkWire.checkedRFC3339UTC(try c.value("updatedAt", as: String.self))
        diff = try c.nullable("diff", as: CompanyWorkRowDiffSummary.self)
        pending = try c.nullable("pending", as: CompanyWorkRowPending.self)
        pendingCount = try c.integer("pendingCount", minimum: 0)

        if state == .needsYou {
            guard pending != nil, pendingCount >= 1 else { throw ContractViolation.invariant }
        } else {
            guard pending == nil, pendingCount == 0 else { throw ContractViolation.invariant }
        }
    }
}

public struct CompanyWorkThreadCounts: Codable, Equatable, Hashable, Sendable {
    public let needsYou: Int64
    public let running: Int64
    public let recent: Int64

    public init(needsYou: Int64, running: Int64, recent: Int64) throws {
        guard needsYou >= 0, running >= 0, recent >= 0 else { throw ContractViolation.invalidValue }
        self.needsYou = needsYou
        self.running = running
        self.recent = recent
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["needs_you", "running", "recent"])
        needsYou = try c.integer("needs_you", minimum: 0)
        running = try c.integer("running", minimum: 0)
        recent = try c.integer("recent", minimum: 0)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(needsYou, forKey: Field("needs_you"))
        try c.encode(running, forKey: Field("running"))
        try c.encode(recent, forKey: Field("recent"))
    }
}

public struct CompanyWorkThreadsFirstPageResponse: Codable, Equatable, Hashable, Sendable {
    public let view: String
    public let counts: CompanyWorkThreadCounts
    public let threads: [CompanyWorkThreadRow]
    public let next: String?

    public init(view: String,
                counts: CompanyWorkThreadCounts,
                threads: [CompanyWorkThreadRow],
                next: String?) throws {
        guard threads.count <= CompanyWorkContract.listPageSize else { throw ContractViolation.invalidValue }
        self.view = try CompanyWorkWire.checkedViewToken(view)
        self.counts = counts
        self.threads = threads
        self.next = try next.map { try CompanyWorkWire.checkedCursorToken($0) }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        // Closed set strictly rejects forbidden `unchanged`.
        try c.closed(["view", "counts", "threads", "next"])
        view = try CompanyWorkWire.checkedViewToken(try c.value("view", as: String.self))
        counts = try c.value("counts")
        let rows: [CompanyWorkThreadRow] = try c.value("threads")
        guard rows.count <= CompanyWorkContract.listPageSize else { throw ContractViolation.invalidValue }
        threads = rows
        next = try c.nullable("next", as: String.self).map { try CompanyWorkWire.checkedCursorToken($0) }
    }

    public static func decode(_ data: Data) throws -> CompanyWorkThreadsFirstPageResponse {
        try CompanyWorkWire.decode(Self.self, from: data)
    }
}

public struct CompanyWorkThreadsNextPageResponse: Codable, Equatable, Hashable, Sendable {
    public let view: String
    public let threads: [CompanyWorkThreadRow]
    public let next: String?

    public init(view: String, threads: [CompanyWorkThreadRow], next: String?) throws {
        guard threads.count <= CompanyWorkContract.listPageSize else { throw ContractViolation.invalidValue }
        self.view = try CompanyWorkWire.checkedViewToken(view)
        self.threads = threads
        self.next = try next.map { try CompanyWorkWire.checkedCursorToken($0) }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["view", "threads", "next"])
        view = try CompanyWorkWire.checkedViewToken(try c.value("view", as: String.self))
        let rows: [CompanyWorkThreadRow] = try c.value("threads")
        guard rows.count <= CompanyWorkContract.listPageSize else { throw ContractViolation.invalidValue }
        threads = rows
        next = try c.nullable("next", as: String.self).map { try CompanyWorkWire.checkedCursorToken($0) }
    }

    public static func decode(_ data: Data) throws -> CompanyWorkThreadsNextPageResponse {
        try CompanyWorkWire.decode(Self.self, from: data)
    }
}

public struct CompanyWorkActorStamp: Codable, Equatable, Hashable, Sendable {
    public let ref: String?
    public let role: CompanyWorkRole
    public let authority: CompanyWorkAuthority
    public let via: CompanyWorkClientKind
    public let ticket: NativeID
    public let stampedAt: String

    public init(ref: String?,
                role: CompanyWorkRole,
                authority: CompanyWorkAuthority,
                via: CompanyWorkClientKind,
                ticket: NativeID,
                stampedAt: String) throws {
        self.ref = try ref.map { try CompanyMemberRef.checked($0) }
        self.role = role
        self.authority = authority
        self.via = via
        self.ticket = ticket
        self.stampedAt = try CompanyWorkWire.checkedRFC3339UTC(stampedAt)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["ref", "role", "authority", "via", "ticket", "stampedAt"])
        ref = try c.nullable("ref", as: String.self).map { try CompanyMemberRef.checked($0) }
        role = try c.value("role")
        authority = try c.value("authority")
        via = try c.value("via")
        ticket = try c.value("ticket")
        stampedAt = try CompanyWorkWire.checkedRFC3339UTC(try c.value("stampedAt", as: String.self))
    }
}

public enum CompanyWorkMessageRole: String, Codable, Equatable, Hashable, Sendable {
    case owner
    case assistant
    case member
}

public enum CompanyWorkQueuedReplyState: String, Codable, Equatable, Hashable, Sendable {
    case queued
    case withdrawn
}

public enum CompanyWorkWorkItemKind: String, Codable, Equatable, Hashable, Sendable {
    case command
    case fileChange = "file_change"
    case fileRead = "file_read"
    case search
    case tool
    case plan
    case subagent
    case other
}

public enum CompanyWorkWorkItemStatus: String, Codable, Equatable, Hashable, Sendable {
    case running
    case done
    case failed
}

public enum CompanyWorkRequestStatus: String, Codable, Equatable, Hashable, Sendable {
    case pending
    case resolved
    case expired
    case cancelled
}

public enum CompanyWorkRequestDelivery: String, Codable, Equatable, Hashable, Sendable {
    case pending
    case delivered
    case failed
    case unknown
}

public enum CompanyWorkRemoteReason: String, Codable, Equatable, Hashable, Sendable {
    case reviewOnHost = "review_on_host"
    case notGranted = "not_granted"
}

public struct CompanyWorkRequestRemoteControls: Codable, Equatable, Hashable, Sendable {
    public let allow: Bool
    public let deny: Bool
    public let answer: Bool
    public let reason: CompanyWorkRemoteReason?

    public init(allow: Bool = false, deny: Bool, answer: Bool = false, reason: CompanyWorkRemoteReason?) throws {
        // Gate G-ACP HOLD: allow & answer are ALWAYS false in v1.
        guard allow == false, answer == false else { throw ContractViolation.invalidValue }
        self.allow = allow
        self.deny = deny
        self.answer = answer
        self.reason = reason
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["allow", "deny", "answer", "reason"])
        let rawAllow: Bool = try c.value("allow")
        let rawDeny: Bool = try c.value("deny")
        let rawAnswer: Bool = try c.value("answer")
        guard rawAllow == false, rawAnswer == false else { throw ContractViolation.invalidValue }
        allow = rawAllow
        deny = rawDeny
        answer = rawAnswer
        reason = try c.nullable("reason", as: CompanyWorkRemoteReason.self)
    }
}

public struct CompanyWorkRequestItem: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let at: String
    public let kind: CompanyWorkRequestKind
    public let status: CompanyWorkRequestStatus
    public let decision: CompanyWorkRequestDecision?
    public let resolver: CompanyWorkResolver?
    public let delivery: CompanyWorkRequestDelivery?
    public let remote: CompanyWorkRequestRemoteControls

    public init(id: String,
                at: String,
                kind: CompanyWorkRequestKind,
                status: CompanyWorkRequestStatus,
                decision: CompanyWorkRequestDecision?,
                resolver: CompanyWorkResolver?,
                delivery: CompanyWorkRequestDelivery?,
                remote: CompanyWorkRequestRemoteControls) throws {
        self.id = try CompanyWorkWire.checkedOpaqueID(id)
        self.at = try CompanyWorkWire.checkedRFC3339UTC(at)
        self.kind = kind
        self.status = status
        self.decision = decision
        self.resolver = resolver
        self.delivery = delivery
        self.remote = remote
        try Self.validate(kind: kind, status: status, decision: decision, resolver: resolver, delivery: delivery, remote: remote)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["id", "at", "type", "kind", "status", "decision", "resolver", "delivery", "remote"])
        guard try c.value("type", as: String.self) == "request" else { throw ContractViolation.invalidValue }
        id = try CompanyWorkWire.checkedOpaqueID(try c.value("id", as: String.self))
        at = try CompanyWorkWire.checkedRFC3339UTC(try c.value("at", as: String.self))
        kind = try c.value("kind")
        status = try c.value("status")
        decision = try c.nullable("decision", as: CompanyWorkRequestDecision.self)
        resolver = try c.nullable("resolver", as: CompanyWorkResolver.self)
        delivery = try c.nullable("delivery", as: CompanyWorkRequestDelivery.self)
        remote = try c.value("remote")
        try Self.validate(kind: kind, status: status, decision: decision, resolver: resolver, delivery: delivery, remote: remote)
    }

    private static func validate(kind: CompanyWorkRequestKind,
                                 status: CompanyWorkRequestStatus,
                                 decision: CompanyWorkRequestDecision?,
                                 resolver: CompanyWorkResolver?,
                                 delivery: CompanyWorkRequestDelivery?,
                                 remote: CompanyWorkRequestRemoteControls) throws {
        guard remote.allow == false, remote.answer == false else { throw ContractViolation.invalidValue }
        switch status {
        case .pending:
            guard decision == nil, resolver == nil, delivery == nil else {
                throw ContractViolation.invariant
            }
            switch kind {
            case .approval:
                if remote.deny {
                    guard remote.reason == .reviewOnHost else { throw ContractViolation.invariant }
                } else {
                    guard remote.reason == .notGranted else { throw ContractViolation.invariant }
                }
            case .question:
                guard remote.deny == false, remote.reason == .reviewOnHost else {
                    throw ContractViolation.invariant
                }
            }
        case .resolved, .expired, .cancelled:
            guard remote.deny == false, remote.reason == nil else {
                throw ContractViolation.invariant
            }
        }
    }
}

public enum CompanyWorkThreadItem: Equatable, Hashable, Sendable, Decodable, Identifiable {
    case message(id: String, at: String, role: CompanyWorkMessageRole, actor: CompanyWorkActorStamp?, text: String)
    case queuedReply(id: String, at: String, state: CompanyWorkQueuedReplyState, actor: CompanyWorkActorStamp, text: String)
    case work(id: String, at: String, kind: CompanyWorkWorkItemKind, status: CompanyWorkWorkItemStatus)
    case request(CompanyWorkRequestItem)

    public var id: String {
        switch self {
        case let .message(id, _, _, _, _): return id
        case let .queuedReply(id, _, _, _, _): return id
        case let .work(id, _, _, _): return id
        case let .request(item): return item.id
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        let type: String = try c.value("type")
        switch type {
        case "message":
            let role: CompanyWorkMessageRole = try c.value("role")
            let id = try CompanyWorkWire.checkedOpaqueID(try c.value("id", as: String.self))
            let at = try CompanyWorkWire.checkedRFC3339UTC(try c.value("at", as: String.self))
            let text = try c.string("text", minimum: 0, maximum: 65_536)
            if role == .member {
                try c.closed(["id", "at", "type", "role", "actor", "text"])
                let actor: CompanyWorkActorStamp = try c.value("actor")
                self = .message(id: id, at: at, role: role, actor: actor, text: text)
            } else {
                try c.closed(["id", "at", "type", "role", "text"])
                self = .message(id: id, at: at, role: role, actor: nil, text: text)
            }
        case "queued_reply":
            try c.closed(["id", "at", "type", "state", "actor", "text"])
            let id = try CompanyWorkWire.checkedOpaqueID(try c.value("id", as: String.self))
            let at = try CompanyWorkWire.checkedRFC3339UTC(try c.value("at", as: String.self))
            let state: CompanyWorkQueuedReplyState = try c.value("state")
            let actor: CompanyWorkActorStamp = try c.value("actor")
            let text = try c.string("text", minimum: 0, maximum: CompanyWorkContract.replyTextMaxUTF8Bytes)
            self = .queuedReply(id: id, at: at, state: state, actor: actor, text: text)
        case "work":
            try c.closed(["id", "at", "type", "kind", "status"])
            let id = try CompanyWorkWire.checkedOpaqueID(try c.value("id", as: String.self))
            let at = try CompanyWorkWire.checkedRFC3339UTC(try c.value("at", as: String.self))
            let kind: CompanyWorkWorkItemKind = try c.value("kind")
            let status: CompanyWorkWorkItemStatus = try c.value("status")
            self = .work(id: id, at: at, kind: kind, status: status)
        case "request":
            self = .request(try CompanyWorkRequestItem(from: decoder))
        default:
            throw ContractViolation.invalidValue
        }
    }
}

public struct CompanyWorkBindingStamp: Codable, Equatable, Hashable, Sendable {
    public let designation: NativeID
    public let homeId: NativeID

    public init(designation: NativeID, homeId: NativeID) {
        self.designation = designation
        self.homeId = homeId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["designation", "homeId"])
        designation = try c.value("designation")
        homeId = try c.value("homeId")
    }
}

public struct CompanyWorkThreadDetailResponse: Equatable, Hashable, Sendable, Decodable {
    public let view: String
    public let companyBinding: CompanyWorkBindingStamp
    public let row: CompanyWorkThreadRow
    public let activeRunId: String?
    public let items: [CompanyWorkThreadItem]
    public let older: String?
    public let events: String

    public init(view: String,
                companyBinding: CompanyWorkBindingStamp,
                row: CompanyWorkThreadRow,
                activeRunId: String?,
                items: [CompanyWorkThreadItem],
                older: String?,
                events: String) throws {
        guard items.count <= 200 else { throw ContractViolation.invalidValue }
        self.view = try CompanyWorkWire.checkedViewToken(view)
        self.companyBinding = companyBinding
        self.row = row
        self.activeRunId = try activeRunId.map { try CompanyWorkWire.checkedOpaqueID($0) }
        self.items = items
        self.older = try older.map { try CompanyWorkWire.checkedCursorToken($0) }
        self.events = try CompanyWorkWire.checkedCursorToken(events)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["view", "companyBinding", "row", "activeRunId", "items", "older", "events"])
        view = try CompanyWorkWire.checkedViewToken(try c.value("view", as: String.self))
        companyBinding = try c.value("companyBinding")
        row = try c.value("row")
        activeRunId = try c.nullable("activeRunId", as: String.self).map { try CompanyWorkWire.checkedOpaqueID($0) }
        let decodedItems: [CompanyWorkThreadItem] = try c.value("items")
        guard decodedItems.count <= 200 else { throw ContractViolation.invalidValue }
        items = decodedItems
        older = try c.nullable("older", as: String.self).map { try CompanyWorkWire.checkedCursorToken($0) }
        events = try CompanyWorkWire.checkedCursorToken(try c.value("events", as: String.self))
    }

    public static func decode(_ data: Data) throws -> CompanyWorkThreadDetailResponse {
        try CompanyWorkWire.decode(Self.self, from: data)
    }
}

// MARK: - Door Mutation Requests & Responses (Reply & Deny ONLY for Mobile M1 v1)

public struct CompanyWorkDoorReplyRequest: Encodable, Equatable, Hashable, Sendable {
    public let ticket: String
    public let action: CompanyWorkReplyAction
    public let sig: String
    public let text: String

    public init(ticket: String, action: CompanyWorkReplyAction, sig: String, text: String) throws {
        let utf8 = Data(text.utf8)
        guard !utf8.isEmpty, utf8.count <= CompanyWorkContract.replyTextMaxUTF8Bytes else {
            throw ContractViolation.invalidValue
        }
        guard CompanyWorkCanonicalAction.sha256Hex(utf8) == action.textSha256 else {
            throw ContractViolation.invariant
        }
        self.ticket = try CompanyWorkWire.checkedJWTCompact(ticket)
        self.action = action
        self.sig = try CompanyWorkWire.checkedP256Signature(sig)
        self.text = text
    }
}

public enum CompanyWorkRecordedReplyState: String, Codable, Equatable, Hashable, Sendable {
    case started
    case queued
}

public enum CompanyWorkDoorReplyResponse: Equatable, Hashable, Sendable, Decodable {
    case recorded(state: CompanyWorkRecordedReplyState, messageId: NativeID, runId: String, at: String)
    case prunedUnknown

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        if c.contains(Field("outcome")) {
            try c.closed(["outcome", "committed", "reason"])
            guard try c.value("outcome", as: String.self) == "unknown",
                  try c.value("committed", as: Bool.self) == true,
                  try c.value("reason", as: String.self) == "events_pruned" else {
                throw ContractViolation.invalidValue
            }
            self = .prunedUnknown
            return
        }
        try c.closed(["recorded"])
        let rec = try c.nestedContainer(keyedBy: Field.self, forKey: Field("recorded"))
        try rec.closed(["state", "messageId", "runId", "at"])
        self = .recorded(
            state: try rec.value("state"),
            messageId: try rec.value("messageId"),
            runId: try CompanyWorkWire.checkedOpaqueID(try rec.value("runId", as: String.self)),
            at: try CompanyWorkWire.checkedRFC3339UTC(try rec.value("at", as: String.self))
        )
    }

    public static func decode(_ data: Data) throws -> CompanyWorkDoorReplyResponse {
        try CompanyWorkWire.decode(Self.self, from: data)
    }
}

public struct CompanyWorkDoorDenyRequest: Encodable, Equatable, Hashable, Sendable {
    public let ticket: String
    public let action: CompanyWorkDenyAction
    public let sig: String

    public init(ticket: String, action: CompanyWorkDenyAction, sig: String) throws {
        self.ticket = try CompanyWorkWire.checkedJWTCompact(ticket)
        self.action = action
        self.sig = try CompanyWorkWire.checkedP256Signature(sig)
    }
}

public enum CompanyWorkDoorDenyResponse: Equatable, Hashable, Sendable, Decodable {
    case recorded(request: String, at: String, delivery: CompanyWorkRequestDelivery)
    case prunedUnknown

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        if c.contains(Field("outcome")) {
            try c.closed(["outcome", "committed", "reason"])
            guard try c.value("outcome", as: String.self) == "unknown",
                  try c.value("committed", as: Bool.self) == true,
                  try c.value("reason", as: String.self) == "events_pruned" else {
                throw ContractViolation.invalidValue
            }
            self = .prunedUnknown
            return
        }
        try c.closed(["recorded", "delivery"])
        let rec = try c.nestedContainer(keyedBy: Field.self, forKey: Field("recorded"))
        try rec.closed(["decision", "request", "at"])
        guard try rec.value("decision", as: String.self) == "deny" else {
            throw ContractViolation.invalidValue
        }
        let delivery: CompanyWorkRequestDelivery = try c.value("delivery")
        guard delivery == .pending else { throw ContractViolation.invalidValue }
        self = .recorded(
            request: try CompanyWorkWire.checkedOpaqueID(try rec.value("request", as: String.self)),
            at: try CompanyWorkWire.checkedRFC3339UTC(try rec.value("at", as: String.self)),
            delivery: delivery
        )
    }

    public static func decode(_ data: Data) throws -> CompanyWorkDoorDenyResponse {
        try CompanyWorkWire.decode(Self.self, from: data)
    }
}

// MARK: - Role & Permission Matrix Evaluator (§5.1–§5.3)

public enum CompanyWorkMatrixAction: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case configureWorkAndSpend = "configure_work_and_spend"
    case designateAndReleaseHost = "designate_and_release_host"
    case setMemberAuthority = "set_member_authority"
    case changeProjectAudience = "change_project_audience"
    case seeHostCardAndProject = "see_host_card_and_project"
    case listAndReadThreads = "list_and_read_threads"
    case readDiffDesktop = "read_diff_desktop"
    case readDiffIOS = "read_diff_ios"
    case reply
    case denyRequest = "deny_request"
    case stopRun = "stop_run"
    case allowOnce = "allow_once"
    case answerQuestion = "answer_question"
    case hostOnlyControls = "host_only_controls"
    case createRemoteThreadOrProject = "create_remote_thread_or_project"
}

public struct CompanyWorkCallerProfile: Equatable, Hashable, Sendable {
    public enum PrincipalKind: String, Sendable, Equatable, Hashable { case human, agent }
    public enum MembershipState: String, Sendable, Equatable, Hashable { case active, invited, revoking, removed, none }

    public let principalKind: PrincipalKind
    public let humanActive: Bool
    public let companyOpen: Bool
    public let membershipState: MembershipState
    public let role: CompanyWorkRole?
    public let onProject: Bool
    public let designationActive: Bool
    public let workSwitchOn: Bool
    public let memberAuthority: CompanyWorkAuthority

    public init(principalKind: PrincipalKind,
                humanActive: Bool,
                companyOpen: Bool,
                membershipState: MembershipState,
                role: CompanyWorkRole?,
                onProject: Bool,
                designationActive: Bool,
                workSwitchOn: Bool,
                memberAuthority: CompanyWorkAuthority) {
        self.principalKind = principalKind
        self.humanActive = humanActive
        self.companyOpen = companyOpen
        self.membershipState = membershipState
        self.role = role
        self.onProject = onProject
        self.designationActive = designationActive
        self.workSwitchOn = workSwitchOn
        self.memberAuthority = memberAuthority
    }
}

public enum CompanyWorkMatrixDenialReason: String, Equatable, Hashable, Sendable {
    case notMember = "not_member"
    case noProject = "no_project"
    case authorityDenied = "authority_denied"
    case kindNotEnabled = "kind_not_enabled"
    case hostOnly = "host_only"
    case notInV1 = "not_in_v1"
    case diffForbidden = "diff_forbidden"
    case hostSuspended = "host_suspended"
}

public enum CompanyWorkActionVerdict: Equatable, Hashable, Sendable {
    case allowed(effectiveAuthority: CompanyWorkAuthority?)
    case denied(reason: CompanyWorkMatrixDenialReason)
}

public enum CompanyWorkPermissionMatrix {
    /// Exact §5.1 effective authority computation (`atum_private.company_work_authority`).
    public static func effectiveAuthority(for caller: CompanyWorkCallerProfile) -> CompanyWorkAuthority? {
        guard caller.principalKind == .human,
              caller.humanActive,
              caller.companyOpen,
              caller.membershipState == .active,
              let role = caller.role,
              caller.designationActive,
              caller.workSwitchOn,
              caller.onProject else {
            return nil
        }
        switch role {
        case .owner, .admin: return .approve
        case .member: return caller.memberAuthority
        }
    }

    /// Exact §5.3 matrix evaluator (`approve` inert = `reply` in v1 per Gate G-ACP HOLD).
    public static func evaluate(caller: CompanyWorkCallerProfile,
                                action: CompanyWorkMatrixAction) -> CompanyWorkActionVerdict {
        guard caller.principalKind == .human,
              caller.humanActive,
              caller.companyOpen,
              caller.membershipState == .active,
              let role = caller.role else {
            return .denied(reason: .notMember)
        }
        let isAdmin = (role == .owner || role == .admin)
        switch action {
        case .configureWorkAndSpend, .setMemberAuthority, .changeProjectAudience:
            return isAdmin ? .allowed(effectiveAuthority: nil) : .denied(reason: .authorityDenied)
        case .designateAndReleaseHost:
            guard isAdmin else { return .denied(reason: .authorityDenied) }
            guard caller.onProject else { return .denied(reason: .noProject) }
            return .allowed(effectiveAuthority: nil)
        case .allowOnce, .answerQuestion:
            return .denied(reason: .kindNotEnabled)
        case .hostOnlyControls:
            return .denied(reason: .hostOnly)
        case .createRemoteThreadOrProject:
            return .denied(reason: .notInV1)
        case .seeHostCardAndProject, .listAndReadThreads, .readDiffDesktop, .readDiffIOS,
             .reply, .denyRequest, .stopRun:
            guard caller.onProject else { return .denied(reason: .noProject) }
            guard caller.workSwitchOn && caller.designationActive else { return .denied(reason: .hostSuspended) }
            guard let effective = effectiveAuthority(for: caller) else { return .denied(reason: .authorityDenied) }
            if action == .readDiffIOS {
                return .denied(reason: .diffForbidden)
            }
            if action == .seeHostCardAndProject || action == .listAndReadThreads || action == .readDiffDesktop {
                return .allowed(effectiveAuthority: effective)
            }
            if effective.canReplyOrDeny {
                return .allowed(effectiveAuthority: effective)
            }
            return .denied(reason: .authorityDenied)
        }
    }
}
