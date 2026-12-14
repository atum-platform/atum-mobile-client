import CryptoKit
import Foundation

// MARK: - Validation Helpers

enum MobileWorkWireCheck {
    static let sha256Pattern = "[0-9a-f]{64}"
    static let base64URLPattern = "[A-Za-z0-9_-]+"
    static let keyIDPattern = "[A-Za-z0-9_-]{43}"
    static let p256SigPattern = "[A-Za-z0-9_-]{86}"
    static let rfc3339Pattern = "[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]{1,6})?Z"
    static let httpsOriginPattern = "https://[a-z0-9][a-z0-9.-]{0,251}[a-z0-9](:[0-9]{1,5})?"
    static let opaqueIDPattern = "[A-Za-z0-9:._-]{1,256}"
    static let viewTokenPattern = "[A-Za-z0-9._:-]{1,256}"
    static let cursorTokenPattern = "[A-Za-z0-9_-]{8,2048}\\.[A-Za-z0-9_-]{43}"
    static let jwtCompactPattern = "[A-Za-z0-9_-]{10,4096}\\.[A-Za-z0-9_-]{10,8192}\\.[A-Za-z0-9_-]{10,1024}"
    static let displayNamePattern = "[^\\u{0000}-\\u{001f}\\u{007f}-\\u{009f}]{1,64}"

    static let phoneToPlatformForbidden: Set<String> = [
        "owner", "owner_principal", "principal", "company_work", "state", "revoke_seq",
        "accessToken", "access_token", "refreshToken", "refresh_token", "idToken", "id_token",
        "clientSecret", "client_secret", "token", "credential", "password", "leaseToken", "recoveryKey",
    ]
    static let platformToPhoneForbidden: Set<String> = [
        "company_work", "private_key", "secret",
        "accessToken", "access_token", "refreshToken", "refresh_token", "idToken", "id_token",
        "clientSecret", "client_secret", "token", "credential", "password", "leaseToken", "recoveryKey",
    ]
    static let phoneToDoorQueryForbidden: Set<String> = [
        "ifView", "unchanged", "mode", "model", "runtimeMode", "attachments", "outputSchema",
        "accessToken", "access_token", "refreshToken", "refresh_token", "idToken", "id_token",
        "clientSecret", "client_secret", "token", "credential", "password", "leaseToken", "recoveryKey",
    ]
    static let phoneToDoorMutationForbidden: Set<String> = [
        "ifView", "unchanged", "mode", "model", "runtimeMode", "attachments", "outputSchema",
        "acceptForSession", "acceptAlways",
        "accessToken", "access_token", "refreshToken", "refresh_token", "idToken", "id_token",
        "clientSecret", "client_secret", "token", "credential", "password", "leaseToken", "recoveryKey",
    ]
    static let doorToPhoneForbidden: Set<String> = [
        "unchanged", "payload_json", "ownerIntake", "phoneAnswerable", "company_work",
        "rawCommand", "diffText", "toolPayload",
        "accessToken", "access_token", "refreshToken", "refresh_token", "idToken", "id_token",
        "clientSecret", "client_secret", "token", "credential", "password", "leaseToken", "recoveryKey",
    ]
    static let internalDoorForbidden: Set<String> = [
        "ifView", "unchanged",
        "accessToken", "access_token", "refreshToken", "refresh_token", "idToken", "id_token",
        "clientSecret", "client_secret", "token", "credential", "password", "leaseToken", "recoveryKey",
    ]
    static let workRoute17SignedForbidden: Set<String> = [
        "workspacePath", "projectName", "threadContent", "transcript", "company_work",
        "accessToken", "access_token", "refreshToken", "refresh_token", "idToken", "id_token",
        "clientSecret", "client_secret", "token", "credential", "password", "leaseToken", "recoveryKey",
    ]
    static let workRoute17UnsignedForbidden: Set<String> = [
        "owner", "ownerPrincipal", "owner_principal", "classification", "basis", "generation",
        "workspacePath", "projectName", "threadContent", "transcript", "company_work",
        "accessToken", "access_token", "refreshToken", "refresh_token", "idToken", "id_token",
        "clientSecret", "client_secret", "token", "credential", "password", "leaseToken", "recoveryKey",
    ]
    static let workRoute17ResponseForbidden: Set<String> = [
        "privateKey", "workspacePath", "projectName", "company_work",
        "accessToken", "access_token", "refreshToken", "refresh_token", "idToken", "id_token",
        "clientSecret", "client_secret", "token", "credential", "password", "leaseToken", "recoveryKey",
    ]

    static func sha256(_ c: KeyedDecodingContainer<Field>, _ key: String) throws -> String {
        try c.string(key, minimum: 64, maximum: 64, pattern: sha256Pattern)
    }
    static func nullableSha256(_ c: KeyedDecodingContainer<Field>, _ key: String) throws -> String? {
        guard let value: String = try c.nullable(key) else { return nil }
        return try checkedString(value, minimum: 64, maximum: 64, pattern: sha256Pattern)
    }
    static func base64URL(_ c: KeyedDecodingContainer<Field>, _ key: String, max: Int = 8_192) throws -> String {
        try c.string(key, minimum: 1, maximum: max, pattern: base64URLPattern)
    }
    static func keyID(_ c: KeyedDecodingContainer<Field>, _ key: String) throws -> String {
        try c.string(key, minimum: 43, maximum: 43, pattern: keyIDPattern)
    }
    static func p256Sig(_ c: KeyedDecodingContainer<Field>, _ key: String) throws -> String {
        try c.string(key, minimum: 86, maximum: 86, pattern: p256SigPattern)
    }
    static func rfc3339(_ c: KeyedDecodingContainer<Field>, _ key: String) throws -> String {
        try c.string(key, minimum: 20, maximum: 27, pattern: rfc3339Pattern)
    }
    static func nullableRFC3339(_ c: KeyedDecodingContainer<Field>, _ key: String) throws -> String? {
        guard let value: String = try c.nullable(key) else { return nil }
        return try checkedString(value, minimum: 20, maximum: 27, pattern: rfc3339Pattern)
    }
    static func httpsOrigin(_ c: KeyedDecodingContainer<Field>, _ key: String) throws -> String {
        try c.string(key, minimum: 10, maximum: 270, pattern: httpsOriginPattern)
    }
    static func opaqueID(_ c: KeyedDecodingContainer<Field>, _ key: String) throws -> String {
        try c.string(key, minimum: 1, maximum: 256, pattern: opaqueIDPattern)
    }
    static func viewToken(_ c: KeyedDecodingContainer<Field>, _ key: String) throws -> String {
        try c.string(key, minimum: 1, maximum: 256, pattern: viewTokenPattern)
    }
    static func cursorToken(_ c: KeyedDecodingContainer<Field>, _ key: String) throws -> String {
        try c.string(key, minimum: 52, maximum: 2_092, pattern: cursorTokenPattern)
    }
    static func nullableCursorToken(_ c: KeyedDecodingContainer<Field>, _ key: String) throws -> String? {
        guard let value: String = try c.nullable(key) else { return nil }
        return try checkedString(value, minimum: 52, maximum: 2_092, pattern: cursorTokenPattern)
    }
    static func displayName(_ c: KeyedDecodingContainer<Field>, _ key: String) throws -> String {
        try c.string(key, minimum: 1, maximum: 64, pattern: displayNamePattern)
    }
}

// MARK: - Shared Enums & Value Types

public enum MobileWorkPurpose: String, Codable, Hashable, CaseIterable, Sendable {
    case read, reply, decide
}

public enum MobileWorkThreadGroup: String, Codable, Hashable, CaseIterable, Sendable {
    case needsYou = "needs_you"
    case running
    case recent
}

public enum MobileWorkRowState: String, Codable, Hashable, Sendable {
    case needsYou = "needs_you"
    case running, failed, idle
}

public enum MobileWorkKind: String, Codable, Hashable, Sendable {
    case command
    case fileChange = "file_change"
    case fileRead = "file_read"
    case search, tool, plan, subagent, other
}

public enum MobileWorkStatus: String, Codable, Hashable, Sendable {
    case running, done, failed
}

public enum MobileWorkRequestKind: String, Codable, Hashable, Sendable {
    case approval, question
}

public enum MobileWorkRequestStatus: String, Codable, Hashable, Sendable {
    case pending, resolved, expired, cancelled
}

public enum MobileWorkDecision: String, Codable, Hashable, Sendable {
    case allowOnce = "allow_once"
    case deny
}

public enum MobileWorkItemDecision: String, Codable, Hashable, Sendable {
    case allowOnce = "allow_once"
    case deny, other
}

public enum MobileWorkDecisionCause: String, Codable, Hashable, Sendable {
    case user
    case promptCancelled = "prompt_cancelled"
}

public enum MobileWorkResolver: String, Codable, Hashable, Sendable {
    case thisPhone = "this_phone"
    case elsewhere
}

public enum MobileWorkDeliveryState: String, Codable, Hashable, Sendable {
    case pending, delivered, failed, unknown
}

public enum MobileWorkRemoteReason: String, Codable, Hashable, Sendable {
    case reviewOnMac = "review_on_mac"
    case notGranted = "not_granted"
}

public struct MobileWorkMacRef: Codable, Equatable, Hashable, Sendable {
    public let id: NativeID
    public let epoch: Int64
    public let route: Int64

    public init(id: NativeID, epoch: Int64, route: Int64) {
        self.id = id
        self.epoch = epoch
        self.route = route
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["id", "epoch", "route"])
        id = try c.value("id")
        epoch = try c.integer("epoch", minimum: 1)
        route = try c.integer("route", minimum: 1)
    }
}

public struct MobileWorkPhoneRef: Codable, Equatable, Hashable, Sendable {
    public let id: NativeID
    public let epoch: Int64

    public init(id: NativeID, epoch: Int64) {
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

public struct MobileWorkViewRevision: Codable, Equatable, Hashable, Sendable {
    public let processEpoch: NativeID
    public let settingsGen: Int64
    public let scopeGen: Int64
    public let chainDigest: String
    public let rev: Int64

    public init(processEpoch: NativeID, settingsGen: Int64, scopeGen: Int64, chainDigest: String, rev: Int64) {
        self.processEpoch = processEpoch
        self.settingsGen = settingsGen
        self.scopeGen = scopeGen
        self.chainDigest = chainDigest
        self.rev = rev
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["processEpoch", "settingsGen", "scopeGen", "chainDigest", "rev"])
        processEpoch = try c.value("processEpoch")
        settingsGen = try c.integer("settingsGen", minimum: 0)
        scopeGen = try c.integer("scopeGen", minimum: 0)
        chainDigest = try MobileWorkWireCheck.sha256(c, "chainDigest")
        rev = try c.integer("rev", minimum: 0)
    }
}

// MARK: - Platform Wire Models (`spec/work-phone/v1`)

public struct MobileWorkPhoneRegisterBody: Codable, Equatable, Sendable {
    public let phoneId: NativeID
    public let displayName: String
    public let identityKey: String
    public let approvalKey: String
    public let epoch: Int64
    public let issuedAt: Int64
    public let previousApprovalKid: String?

    public init(phoneId: NativeID, displayName: String, identityKey: String, approvalKey: String,
                epoch: Int64, issuedAt: Int64, previousApprovalKid: String? = nil) {
        self.phoneId = phoneId
        self.displayName = displayName
        self.identityKey = identityKey
        self.approvalKey = approvalKey
        self.epoch = epoch
        self.issuedAt = issuedAt
        self.previousApprovalKid = previousApprovalKid
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["phoneId", "displayName", "identityKey", "approvalKey", "epoch", "issuedAt", "previousApprovalKid"])
        phoneId = try c.value("phoneId")
        displayName = try MobileWorkWireCheck.displayName(c, "displayName")
        identityKey = try MobileWorkWireCheck.base64URL(c, "identityKey")
        approvalKey = try MobileWorkWireCheck.base64URL(c, "approvalKey")
        guard identityKey != approvalKey else { throw ContractViolation.invariant }
        epoch = try c.integer("epoch", minimum: 1)
        issuedAt = try c.integer("issuedAt", minimum: 0)
        if let prev: String = try c.optional("previousApprovalKid") {
            previousApprovalKid = try checkedString(prev, minimum: 43, maximum: 43, pattern: MobileWorkWireCheck.keyIDPattern)
        } else {
            previousApprovalKid = nil
        }
    }
}

public struct MobileWorkPhoneRegisterSignatures: Codable, Equatable, Sendable {
    public let identity: String
    public let approval: String
    public let previousApproval: String?

    public init(identity: String, approval: String, previousApproval: String? = nil) {
        self.identity = identity
        self.approval = approval
        self.previousApproval = previousApproval
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["identity", "approval", "previousApproval"])
        identity = try MobileWorkWireCheck.p256Sig(c, "identity")
        approval = try MobileWorkWireCheck.p256Sig(c, "approval")
        if let prev: String = try c.optional("previousApproval") {
            previousApproval = try checkedString(prev, minimum: 86, maximum: 86, pattern: MobileWorkWireCheck.p256SigPattern)
        } else {
            previousApproval = nil
        }
    }
}

public struct MobileWorkPhoneRegisterRequest: Codable, Equatable, Sendable {
    public let body: MobileWorkPhoneRegisterBody
    public let sigs: MobileWorkPhoneRegisterSignatures

    public init(body: MobileWorkPhoneRegisterBody, sigs: MobileWorkPhoneRegisterSignatures) {
        self.body = body
        self.sigs = sigs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["body", "sigs"])
        body = try c.value("body")
        sigs = try c.value("sigs")
        guard (body.previousApprovalKid == nil) == (sigs.previousApproval == nil) else {
            throw ContractViolation.invalidValue
        }
    }

    public static func decode(_ data: Data) throws -> MobileWorkPhoneRegisterRequest {
        try NativeAPI.decode(MobileWorkPhoneRegisterRequest.self, from: data,
                             forbidden: MobileWorkWireCheck.phoneToPlatformForbidden)
    }
}

public struct MobileWorkPhoneRegisterResponse: Decodable, Equatable, Sendable {
    public enum State: String, Decodable, Equatable, Sendable { case active }

    public let phoneId: NativeID
    public let epoch: Int64
    public let state: State
    public let identityKeyId: String
    public let approvalKeyId: String

    public init(phoneId: NativeID, epoch: Int64, state: State = .active, identityKeyId: String, approvalKeyId: String) {
        self.phoneId = phoneId
        self.epoch = epoch
        self.state = state
        self.identityKeyId = identityKeyId
        self.approvalKeyId = approvalKeyId
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["phoneId", "epoch", "state", "identityKeyId", "approvalKeyId"])
        phoneId = try c.value("phoneId")
        epoch = try c.integer("epoch", minimum: 1)
        state = try c.value("state")
        identityKeyId = try MobileWorkWireCheck.keyID(c, "identityKeyId")
        approvalKeyId = try MobileWorkWireCheck.keyID(c, "approvalKeyId")
    }

    public static func decode(_ data: Data) throws -> MobileWorkPhoneRegisterResponse {
        try NativeAPI.decode(MobileWorkPhoneRegisterResponse.self, from: data,
                             forbidden: MobileWorkWireCheck.platformToPhoneForbidden)
    }
}

public struct MobileWorkPhoneRevokeResponse: Decodable, Equatable, Sendable {
    public enum State: String, Decodable, Equatable, Sendable { case revoked }

    public let phoneId: NativeID
    public let state: State

    public init(phoneId: NativeID, state: State = .revoked) {
        self.phoneId = phoneId
        self.state = state
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["phoneId", "state"])
        phoneId = try c.value("phoneId")
        state = try c.value("state")
    }

    public static func decode(_ data: Data) throws -> MobileWorkPhoneRevokeResponse {
        try NativeAPI.decode(MobileWorkPhoneRevokeResponse.self, from: data,
                             forbidden: MobileWorkWireCheck.platformToPhoneForbidden)
    }
}

public struct MobileWorkHostLiveness: Decodable, Equatable, Sendable {
    public enum State: String, Decodable, Equatable, Sendable { case online, sleeping, offline }
    public let state: State
    public let lastSeenAt: String?

    public init(state: State, lastSeenAt: String?) {
        self.state = state
        self.lastSeenAt = lastSeenAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["state", "lastSeenAt"])
        state = try c.value("state")
        lastSeenAt = try MobileWorkWireCheck.nullableRFC3339(c, "lastSeenAt")
    }
}

public enum MobileWorkHostWorkState: String, Decodable, Equatable, Sendable {
    case ready
    case notSetUp = "not_set_up"
    case needsUpdate = "needs_update"
}

public enum MobileWorkHostAccessState: String, Decodable, Equatable, Sendable {
    case ready
    case needsSetupOnMac = "needs_setup_on_mac"
    case restricted
    case unavailable
}

public struct MobileWorkHostSummary: Decodable, Equatable, Identifiable, Sendable {
    public var id: NativeID { deviceServiceId }
    public let deviceServiceId: NativeID
    public let displayName: String
    public let enrollmentEpoch: Int64
    public let identityKey: String
    public let liveness: MobileWorkHostLiveness
    public let work: MobileWorkHostWorkState
    public let access: MobileWorkHostAccessState
    public let purposes: [MobileWorkPurpose]

    public init(deviceServiceId: NativeID, displayName: String, enrollmentEpoch: Int64, identityKey: String,
                liveness: MobileWorkHostLiveness, work: MobileWorkHostWorkState,
                access: MobileWorkHostAccessState, purposes: [MobileWorkPurpose]) {
        self.deviceServiceId = deviceServiceId
        self.displayName = displayName
        self.enrollmentEpoch = enrollmentEpoch
        self.identityKey = identityKey
        self.liveness = liveness
        self.work = work
        self.access = access
        self.purposes = purposes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["deviceServiceId", "displayName", "enrollmentEpoch", "identityKey",
                      "liveness", "work", "access", "purposes"])
        deviceServiceId = try c.value("deviceServiceId")
        displayName = try MobileWorkWireCheck.displayName(c, "displayName")
        enrollmentEpoch = try c.integer("enrollmentEpoch", minimum: 1)
        identityKey = try MobileWorkWireCheck.base64URL(c, "identityKey")
        liveness = try c.value("liveness")
        work = try c.value("work")
        access = try c.value("access")
        purposes = try c.value("purposes")
        guard Set(purposes).count == purposes.count else { throw ContractViolation.invalidValue }
        if access == .ready {
            guard purposes.contains(.read), (1...3).contains(purposes.count) else {
                throw ContractViolation.invalidValue
            }
        } else {
            guard purposes.isEmpty else { throw ContractViolation.invalidValue }
        }
    }
}

public struct MobileWorkHostsResponse: Decodable, Equatable, Sendable {
    public let revision: Int64
    public let hosts: [MobileWorkHostSummary]

    public init(revision: Int64, hosts: [MobileWorkHostSummary]) {
        self.revision = revision
        self.hosts = hosts
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["revision", "hosts"])
        revision = try c.integer("revision", minimum: 0)
        hosts = try c.value("hosts")
        guard hosts.count <= 64 else { throw ContractViolation.invalidValue }
    }

    public static func decode(_ data: Data) throws -> MobileWorkHostsResponse {
        try NativeAPI.decode(MobileWorkHostsResponse.self, from: data,
                             forbidden: MobileWorkWireCheck.platformToPhoneForbidden)
    }
}

public struct MobileWorkMintRequest: Codable, Equatable, Sendable {
    public let deviceServiceId: NativeID
    public let purpose: MobileWorkPurpose
    public let iat: Int64
    public let nonce: String
    public let sig: String

    public init(deviceServiceId: NativeID, purpose: MobileWorkPurpose, iat: Int64, nonce: String, sig: String) {
        self.deviceServiceId = deviceServiceId
        self.purpose = purpose
        self.iat = iat
        self.nonce = nonce
        self.sig = sig
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["deviceServiceId", "purpose", "iat", "nonce", "sig"])
        deviceServiceId = try c.value("deviceServiceId")
        purpose = try c.value("purpose")
        iat = try c.integer("iat", minimum: 0)
        nonce = try c.string("nonce", minimum: 16, maximum: 128, pattern: "[A-Za-z0-9_-]{16,128}")
        sig = try MobileWorkWireCheck.p256Sig(c, "sig")
    }

    public static func decode(_ data: Data) throws -> MobileWorkMintRequest {
        try NativeAPI.decode(MobileWorkMintRequest.self, from: data,
                             forbidden: MobileWorkWireCheck.phoneToPlatformForbidden)
    }
}

public struct MobileWorkMintResponse: Decodable, Equatable, Sendable {
    public let assertion: String
    public let expiresAt: Int64
    public let endpoint: String

    public init(assertion: String, expiresAt: Int64, endpoint: String) {
        self.assertion = assertion
        self.expiresAt = expiresAt
        self.endpoint = endpoint
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["assertion", "expiresAt", "endpoint"])
        assertion = try c.string("assertion", minimum: 32, maximum: 13_314,
                                 pattern: MobileWorkWireCheck.jwtCompactPattern)
        expiresAt = try c.integer("expiresAt", minimum: 0)
        endpoint = try MobileWorkWireCheck.httpsOrigin(c, "endpoint")
    }

    public static func decode(_ data: Data) throws -> MobileWorkMintResponse {
        try NativeAPI.decode(MobileWorkMintResponse.self, from: data,
                             forbidden: MobileWorkWireCheck.platformToPhoneForbidden)
    }
}

public struct MobileWorkJWKSKey: Decodable, Equatable, Sendable {
    public let kty: String
    public let crv: String
    public let x: String
    public let kid: String
    public let alg: String
    public let use: String

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["kty", "crv", "x", "kid", "alg", "use"])
        kty = try c.string("kty", minimum: 1, maximum: 16)
        crv = try c.string("crv", minimum: 1, maximum: 16)
        x = try c.string("x", minimum: 43, maximum: 43, pattern: "[A-Za-z0-9_-]{43}")
        kid = try MobileWorkWireCheck.keyID(c, "kid")
        alg = try c.string("alg", minimum: 1, maximum: 16)
        use = try c.string("use", minimum: 1, maximum: 16)
        guard kty == "OKP", crv == "Ed25519", alg == "EdDSA", use == "sig" else {
            throw ContractViolation.invalidValue
        }
    }
}

public struct MobileWorkJWKSResponse: Decodable, Equatable, Sendable {
    public let keys: [MobileWorkJWKSKey]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["keys"])
        keys = try c.value("keys")
        guard (1...16).contains(keys.count) else { throw ContractViolation.invalidValue }
    }

    public static func decode(_ data: Data) throws -> MobileWorkJWKSResponse {
        try NativeAPI.decode(MobileWorkJWKSResponse.self, from: data,
                             forbidden: MobileWorkWireCheck.platformToPhoneForbidden)
    }
}

public enum MobileWorkPlatformRefusalCode: String, Decodable, Equatable, CaseIterable, Sendable {
    case capabilityOff = "capability_off"
    case contractUnsupported = "contract_unsupported"
    case phoneUnknown = "phone_unknown"
    case phoneRevoked = "phone_revoked"
    case badSignature = "bad_signature"
    case hostUnknown = "host_unknown"
    case hostRevoked = "host_revoked"
    case hostRestricted = "host_restricted"
    case hostUnavailable = "host_unavailable"
    case notPaired = "not_paired"
    case rateLimited = "rate_limited"
    case unavailable

    public var expectedStatus: Int {
        switch self {
        case .badSignature: return 400
        case .capabilityOff, .phoneRevoked, .hostRevoked, .hostRestricted, .notPaired: return 403
        case .phoneUnknown, .hostUnknown: return 404
        case .contractUnsupported: return 426
        case .rateLimited: return 429
        case .hostUnavailable, .unavailable: return 503
        }
    }
}

public struct MobileWorkPlatformError: Decodable, Error, Equatable, Sendable {
    public let error: MobileWorkPlatformRefusalCode

    public init(error: MobileWorkPlatformRefusalCode) {
        self.error = error
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["error"])
        error = try c.value("error")
    }

    public static func decode(_ data: Data) throws -> MobileWorkPlatformError {
        try NativeAPI.decode(MobileWorkPlatformError.self, from: data,
                             forbidden: MobileWorkWireCheck.platformToPhoneForbidden)
    }
}

// MARK: - Assertion Header & Claims (`atum-work-phone+jwt`)

public struct MobileWorkAssertionHeader: Decodable, Equatable, Sendable {
    public let alg: String
    public let typ: String
    public let kid: String

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["alg", "typ", "kid"])
        alg = try c.string("alg", minimum: 1, maximum: 16)
        typ = try c.string("typ", minimum: 1, maximum: 64)
        kid = try MobileWorkWireCheck.keyID(c, "kid")
        guard alg == "EdDSA", typ == MobileWorkContract.assertionType else {
            throw ContractViolation.invalidValue
        }
    }

    public static func decode(_ data: Data) throws -> MobileWorkAssertionHeader {
        try NativeAPI.decode(MobileWorkAssertionHeader.self, from: data,
                             forbidden: MobileWorkWireCheck.platformToPhoneForbidden)
    }
}

public struct MobileWorkAssertionConfirmation: Decodable, Equatable, Sendable {
    public let jkt: String

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["jkt"])
        jkt = try MobileWorkWireCheck.keyID(c, "jkt")
    }
}

public struct MobileWorkAssertionClaims: Decodable, Equatable, Sendable {
    public let iss: String
    public let aud: String
    public let sub: NativeID
    public let iat: Int64
    public let exp: Int64
    public let jti: NativeID
    public let space: String
    public let purpose: MobileWorkPurpose
    public let mac: MobileWorkMacRef
    public let env: NativeID
    public let phone: MobileWorkPhoneRef
    public let cnf: MobileWorkAssertionConfirmation
    public let grantGen: Int64
    public let clsGen: Int64

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["iss", "aud", "sub", "iat", "exp", "jti", "space", "purpose",
                      "mac", "env", "phone", "cnf", "grant_gen", "cls_gen"])
        iss = try MobileWorkWireCheck.httpsOrigin(c, "iss")
        aud = try c.string("aud", minimum: 16, maximum: 64)
        sub = try c.value("sub")
        iat = try c.integer("iat", minimum: 0)
        exp = try c.integer("exp", minimum: 0)
        jti = try c.value("jti")
        space = try c.string("space", minimum: 1, maximum: 32)
        guard space == "personal" else { throw ContractViolation.invalidValue }
        purpose = try c.value("purpose")
        mac = try c.value("mac")
        env = try c.value("env")
        phone = try c.value("phone")
        cnf = try c.value("cnf")
        grantGen = try c.integer("grant_gen", minimum: 1)
        clsGen = try c.integer("cls_gen", minimum: 0)
        // Frozen invariants: aud == "atum-work-phone:" + mac.id, 1 <= exp - iat <= 60.
        guard aud == "atum-work-phone:\(mac.id.rawValue)",
              exp > iat,
              exp - iat <= MobileWorkContract.assertionLifetimeMaxSeconds else {
            throw ContractViolation.invariant
        }
    }

    public static func decode(_ data: Data) throws -> MobileWorkAssertionClaims {
        try NativeAPI.decode(MobileWorkAssertionClaims.self, from: data,
                             forbidden: MobileWorkWireCheck.platformToPhoneForbidden)
    }
}

// MARK: - Door Wire Models (`/atum/phone/v1/*`)

public struct MobileWorkDoorGranted: Decodable, Equatable, Sendable {
    public let reply: Bool
    public let decide: Bool

    public init(reply: Bool, decide: Bool) {
        self.reply = reply
        self.decide = decide
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["reply", "decide"])
        reply = try c.value("reply")
        decide = try c.value("decide")
    }
}

public struct MobileWorkDoorStatusResponse: Decodable, Equatable, Sendable {
    public enum Visibility: String, Decodable, Equatable, Sendable { case verified, unavailable }

    public let door: String
    public let visibility: Visibility
    public let projects: Int64
    public let granted: MobileWorkDoorGranted

    public init(door: String = MobileWorkContract.workPhoneID, visibility: Visibility,
                projects: Int64, granted: MobileWorkDoorGranted) {
        self.door = door
        self.visibility = visibility
        self.projects = projects
        self.granted = granted
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["door", "visibility", "projects", "granted"])
        door = try c.string("door", minimum: 1, maximum: 64)
        guard door == MobileWorkContract.workPhoneID else { throw ContractViolation.invalidValue }
        visibility = try c.value("visibility")
        projects = try c.integer("projects", minimum: 0)
        granted = try c.value("granted")
    }

    public static func decode(_ data: Data) throws -> MobileWorkDoorStatusResponse {
        try NativeAPI.decode(MobileWorkDoorStatusResponse.self, from: data,
                             forbidden: MobileWorkWireCheck.doorToPhoneForbidden)
    }
}

public struct MobileWorkThreadsQuery: Codable, Equatable, Sendable {
    public let group: MobileWorkThreadGroup
    public let cursor: String?

    public init(group: MobileWorkThreadGroup, cursor: String? = nil) {
        self.group = group
        self.cursor = cursor
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["group", "cursor"])
        group = try c.value("group")
        if let raw: String = try c.optional("cursor") {
            cursor = try checkedString(raw, minimum: 52, maximum: 2_092, pattern: MobileWorkWireCheck.cursorTokenPattern)
        } else {
            cursor = nil
        }
    }

    public static func decode(_ data: Data) throws -> MobileWorkThreadsQuery {
        try NativeAPI.decode(MobileWorkThreadsQuery.self, from: data,
                             forbidden: MobileWorkWireCheck.phoneToDoorQueryForbidden)
    }
}

public struct MobileWorkRowDiff: Decodable, Equatable, Sendable {
    public let files: Int64
    public let additions: Int64
    public let deletions: Int64

    public init(files: Int64, additions: Int64, deletions: Int64) {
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

public struct MobileWorkRowPending: Decodable, Equatable, Sendable {
    public let id: String
    public let kind: MobileWorkRequestKind
    public let createdAt: String

    public init(id: String, kind: MobileWorkRequestKind, createdAt: String) {
        self.id = id
        self.kind = kind
        self.createdAt = createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["id", "kind", "createdAt"])
        id = try MobileWorkWireCheck.opaqueID(c, "id")
        kind = try c.value("kind")
        createdAt = try MobileWorkWireCheck.rfc3339(c, "createdAt")
    }
}

public struct MobileWorkThreadRow: Decodable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let project: String
    public let branch: String?
    public let state: MobileWorkRowState
    public let steps: Int64
    public let elapsedMs: Int64
    public let updatedAt: String
    public let diff: MobileWorkRowDiff?
    public let pending: MobileWorkRowPending?
    public let pendingCount: Int64

    public init(id: String, title: String, project: String, branch: String?, state: MobileWorkRowState,
                steps: Int64, elapsedMs: Int64, updatedAt: String, diff: MobileWorkRowDiff?,
                pending: MobileWorkRowPending?, pendingCount: Int64) {
        self.id = id
        self.title = title
        self.project = project
        self.branch = branch
        self.state = state
        self.steps = steps
        self.elapsedMs = elapsedMs
        self.updatedAt = updatedAt
        self.diff = diff
        self.pending = pending
        self.pendingCount = pendingCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["id", "title", "project", "branch", "state", "steps",
                      "elapsedMs", "updatedAt", "diff", "pending", "pendingCount"])
        id = try MobileWorkWireCheck.opaqueID(c, "id")
        title = try c.string("title", minimum: 0, maximum: 512)
        project = try c.string("project", minimum: 1, maximum: 256)
        if let rawBranch: String = try c.nullable("branch") {
            branch = try checkedString(rawBranch, minimum: 1, maximum: 256)
        } else {
            branch = nil
        }
        state = try c.value("state")
        steps = try c.integer("steps", minimum: 0)
        elapsedMs = try c.integer("elapsedMs", minimum: 0)
        updatedAt = try MobileWorkWireCheck.rfc3339(c, "updatedAt")
        diff = try c.nullable("diff")
        pending = try c.nullable("pending")
        pendingCount = try c.integer("pendingCount", minimum: 0)
        // Strict blocking-pending invariant (Astra R2 P1-2):
        // needs_you iff pending != nil && pendingCount >= 1; otherwise pending == nil && pendingCount == 0.
        if state == .needsYou {
            guard pending != nil, pendingCount >= 1 else { throw ContractViolation.invalidValue }
        } else {
            guard pending == nil, pendingCount == 0 else { throw ContractViolation.invalidValue }
        }
    }
}

public struct MobileWorkThreadCounts: Decodable, Equatable, Sendable {
    public let needsYou: Int64
    public let running: Int64
    public let recent: Int64

    public init(needsYou: Int64, running: Int64, recent: Int64) {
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
}

public struct MobileWorkThreadsFirstPageResponse: Decodable, Equatable, Sendable {
    public let view: String
    public let counts: MobileWorkThreadCounts
    public let threads: [MobileWorkThreadRow]
    public let next: String?

    public init(view: String, counts: MobileWorkThreadCounts, threads: [MobileWorkThreadRow], next: String?) {
        self.view = view
        self.counts = counts
        self.threads = threads
        self.next = next
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["view", "counts", "threads", "next"])
        view = try MobileWorkWireCheck.viewToken(c, "view")
        counts = try c.value("counts")
        threads = try c.value("threads")
        guard threads.count <= MobileWorkContract.listPageSize else { throw ContractViolation.invalidValue }
        next = try MobileWorkWireCheck.nullableCursorToken(c, "next")
    }

    public static func decode(_ data: Data) throws -> MobileWorkThreadsFirstPageResponse {
        try NativeAPI.decode(MobileWorkThreadsFirstPageResponse.self, from: data,
                             forbidden: MobileWorkWireCheck.doorToPhoneForbidden)
    }
}

public struct MobileWorkThreadsNextPageResponse: Decodable, Equatable, Sendable {
    public let view: String
    public let threads: [MobileWorkThreadRow]
    public let next: String?

    public init(view: String, threads: [MobileWorkThreadRow], next: String?) {
        self.view = view
        self.threads = threads
        self.next = next
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["view", "threads", "next"])
        view = try MobileWorkWireCheck.viewToken(c, "view")
        threads = try c.value("threads")
        guard threads.count <= MobileWorkContract.listPageSize else { throw ContractViolation.invalidValue }
        next = try MobileWorkWireCheck.nullableCursorToken(c, "next")
    }

    public static func decode(_ data: Data) throws -> MobileWorkThreadsNextPageResponse {
        try NativeAPI.decode(MobileWorkThreadsNextPageResponse.self, from: data,
                             forbidden: MobileWorkWireCheck.doorToPhoneForbidden)
    }
}

public struct MobileWorkEvidenceWire: Decodable, Equatable, Sendable {
    public let canonicalB64: String
    public let sha256: String

    public init(canonicalB64: String, sha256: String) {
        self.canonicalB64 = canonicalB64
        self.sha256 = sha256
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["canonicalB64", "sha256"])
        canonicalB64 = try MobileWorkWireCheck.base64URL(c, "canonicalB64")
        sha256 = try MobileWorkWireCheck.sha256(c, "sha256")
    }
}

public struct MobileWorkQuestionOption: Decodable, Equatable, Sendable {
    public let index: Int
    public let label: String
    public let description: String

    public init(index: Int, label: String, description: String) {
        self.index = index
        self.label = label
        self.description = description
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["index", "label", "description"])
        let rawIndex = try c.integer("index", minimum: 0)
        guard let intIndex = Int(exactly: rawIndex) else { throw ContractViolation.invalidValue }
        index = intIndex
        label = try c.string("label", minimum: 1, maximum: 512)
        description = try c.string("description", minimum: 0, maximum: 1_024)
    }
}

public struct MobileWorkQuestion: Decodable, Equatable, Identifiable, Sendable {
    public let id: String
    public let header: String
    public let prompt: String
    public let multiSelect: Bool
    public let required: Bool
    public let allowCustom: Bool
    public let options: [MobileWorkQuestionOption]

    public init(id: String, header: String, prompt: String, multiSelect: Bool,
                required: Bool, allowCustom: Bool, options: [MobileWorkQuestionOption]) {
        self.id = id
        self.header = header
        self.prompt = prompt
        self.multiSelect = multiSelect
        self.required = required
        self.allowCustom = allowCustom
        self.options = options
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["id", "header", "prompt", "multiSelect", "required", "allowCustom", "options"])
        id = try MobileWorkWireCheck.opaqueID(c, "id")
        header = try c.string("header", minimum: 0, maximum: 256)
        prompt = try c.string("prompt", minimum: 1, maximum: 4_096)
        multiSelect = try c.value("multiSelect")
        required = try c.value("required")
        allowCustom = try c.value("allowCustom")
        options = try c.value("options")
        guard options.count <= 32 else { throw ContractViolation.invalidValue }
    }
}

public struct MobileWorkRemoteActions: Decodable, Equatable, Sendable {
    public let allow: Bool
    public let deny: Bool
    public let answer: Bool
    public let reason: MobileWorkRemoteReason?

    public init(allow: Bool, deny: Bool, answer: Bool, reason: MobileWorkRemoteReason?) {
        self.allow = allow
        self.deny = deny
        self.answer = answer
        self.reason = reason
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["allow", "deny", "answer", "reason"])
        allow = try c.value("allow")
        deny = try c.value("deny")
        answer = try c.value("answer")
        reason = try c.nullable("reason")
    }
}

public struct MobileWorkMessageItem: Decodable, Equatable, Sendable {
    public enum Role: String, Decodable, Equatable, Sendable { case owner, assistant }
    public let id: String
    public let at: String
    public let role: Role
    public let text: String

    public init(id: String, at: String, role: Role, text: String) {
        self.id = id
        self.at = at
        self.role = role
        self.text = text
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["id", "at", "type", "role", "text"])
        guard (try c.string("type", minimum: 1, maximum: 32)) == "message" else {
            throw ContractViolation.invalidValue
        }
        id = try MobileWorkWireCheck.opaqueID(c, "id")
        at = try MobileWorkWireCheck.rfc3339(c, "at")
        role = try c.value("role")
        text = try c.string("text", minimum: 0, maximum: 65_536)
    }
}

public struct MobileWorkActivityItem: Decodable, Equatable, Sendable {
    public let id: String
    public let at: String
    public let kind: MobileWorkKind
    public let status: MobileWorkStatus

    public init(id: String, at: String, kind: MobileWorkKind, status: MobileWorkStatus) {
        self.id = id
        self.at = at
        self.kind = kind
        self.status = status
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["id", "at", "type", "kind", "status"])
        guard (try c.string("type", minimum: 1, maximum: 32)) == "work" else {
            throw ContractViolation.invalidValue
        }
        id = try MobileWorkWireCheck.opaqueID(c, "id")
        at = try MobileWorkWireCheck.rfc3339(c, "at")
        kind = try c.value("kind")
        status = try c.value("status")
    }
}

public struct MobileWorkRequestItem: Decodable, Equatable, Sendable {
    public let id: String
    public let at: String
    public let kind: MobileWorkRequestKind
    public let status: MobileWorkRequestStatus
    public let decision: MobileWorkItemDecision?
    public let resolver: MobileWorkResolver?
    public let delivery: MobileWorkDeliveryState?
    public let evidence: MobileWorkEvidenceWire?
    public let questions: [MobileWorkQuestion]?
    public let remote: MobileWorkRemoteActions

    public init(id: String, at: String, kind: MobileWorkRequestKind, status: MobileWorkRequestStatus,
                decision: MobileWorkItemDecision?, resolver: MobileWorkResolver?,
                delivery: MobileWorkDeliveryState?, evidence: MobileWorkEvidenceWire?,
                questions: [MobileWorkQuestion]?, remote: MobileWorkRemoteActions) {
        self.id = id
        self.at = at
        self.kind = kind
        self.status = status
        self.decision = decision
        self.resolver = resolver
        self.delivery = delivery
        self.evidence = evidence
        self.questions = questions
        self.remote = remote
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["id", "at", "type", "kind", "status", "decision", "resolver",
                      "delivery", "evidence", "questions", "remote"])
        guard (try c.string("type", minimum: 1, maximum: 32)) == "request" else {
            throw ContractViolation.invalidValue
        }
        id = try MobileWorkWireCheck.opaqueID(c, "id")
        at = try MobileWorkWireCheck.rfc3339(c, "at")
        kind = try c.value("kind")
        status = try c.value("status")
        decision = try c.nullable("decision")
        resolver = try c.nullable("resolver")
        delivery = try c.nullable("delivery")
        evidence = try c.nullable("evidence")
        questions = try c.nullable("questions")
        remote = try c.value("remote")

        // Validate exact closed union variants from work-phone/v1 `item_request`.
        switch kind {
        case .approval:
            guard questions == nil else { throw ContractViolation.invalidValue }
            if status == .pending {
                guard decision == nil, resolver == nil, delivery == nil, !remote.answer else {
                    throw ContractViolation.invalidValue
                }
                if remote.allow {
                    guard evidence != nil, remote.deny, remote.reason == nil else {
                        throw ContractViolation.invalidValue
                    }
                } else if remote.deny {
                    guard evidence == nil, remote.reason == .reviewOnMac else {
                        throw ContractViolation.invalidValue
                    }
                } else {
                    guard remote.reason == .notGranted else { throw ContractViolation.invalidValue }
                }
            } else {
                guard !remote.allow, !remote.deny, !remote.answer, remote.reason == nil else {
                    throw ContractViolation.invalidValue
                }
            }
        case .question:
            guard evidence == nil, let qs = questions, (1...16).contains(qs.count) else {
                throw ContractViolation.invalidValue
            }
            if status == .pending {
                guard decision == nil, resolver == nil, delivery == nil, !remote.allow, !remote.deny else {
                    throw ContractViolation.invalidValue
                }
                if remote.answer {
                    guard remote.reason == nil else { throw ContractViolation.invalidValue }
                } else {
                    guard remote.reason == .reviewOnMac || remote.reason == .notGranted else {
                        throw ContractViolation.invalidValue
                    }
                }
            } else {
                guard !remote.allow, !remote.deny, !remote.answer, remote.reason == nil else {
                    throw ContractViolation.invalidValue
                }
            }
        }
    }

    public static func decode(_ data: Data) throws -> MobileWorkRequestItem {
        try NativeAPI.decode(MobileWorkRequestItem.self, from: data,
                             forbidden: MobileWorkWireCheck.doorToPhoneForbidden)
    }
}

public enum MobileWorkItem: Decodable, Equatable, Identifiable, Sendable {
    case message(MobileWorkMessageItem)
    case work(MobileWorkActivityItem)
    case request(MobileWorkRequestItem)

    public var id: String {
        switch self {
        case let .message(item): return item.id
        case let .work(item): return item.id
        case let .request(item): return item.id
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        let type = try c.string("type", minimum: 1, maximum: 32)
        switch type {
        case "message": self = .message(try MobileWorkMessageItem(from: decoder))
        case "work": self = .work(try MobileWorkActivityItem(from: decoder))
        case "request": self = .request(try MobileWorkRequestItem(from: decoder))
        default: throw ContractViolation.invalidValue
        }
    }
}

public struct MobileWorkThreadDetailResponse: Decodable, Equatable, Sendable {
    public let view: String
    public let thread: MobileWorkThreadRow
    public let items: [MobileWorkItem]
    public let history: String?
    public let events: String
    public let partial: Bool

    public init(view: String, thread: MobileWorkThreadRow, items: [MobileWorkItem],
                history: String?, events: String, partial: Bool) {
        self.view = view
        self.thread = thread
        self.items = items
        self.history = history
        self.events = events
        self.partial = partial
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["view", "thread", "items", "history", "events", "partial"])
        view = try MobileWorkWireCheck.viewToken(c, "view")
        thread = try c.value("thread")
        items = try c.value("items")
        history = try MobileWorkWireCheck.nullableCursorToken(c, "history")
        events = try MobileWorkWireCheck.cursorToken(c, "events")
        partial = try c.value("partial")
    }

    public static func decode(_ data: Data) throws -> MobileWorkThreadDetailResponse {
        try NativeAPI.decode(MobileWorkThreadDetailResponse.self, from: data,
                             forbidden: MobileWorkWireCheck.doorToPhoneForbidden)
    }
}

public struct MobileWorkThreadHistoryResponse: Decodable, Equatable, Sendable {
    public let view: String
    public let items: [MobileWorkItem]
    public let history: String?

    public init(view: String, items: [MobileWorkItem], history: String?) {
        self.view = view
        self.items = items
        self.history = history
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["view", "items", "history"])
        view = try MobileWorkWireCheck.viewToken(c, "view")
        items = try c.value("items")
        history = try MobileWorkWireCheck.nullableCursorToken(c, "history")
    }

    public static func decode(_ data: Data) throws -> MobileWorkThreadHistoryResponse {
        try NativeAPI.decode(MobileWorkThreadHistoryResponse.self, from: data,
                             forbidden: MobileWorkWireCheck.doorToPhoneForbidden)
    }
}

public enum MobileWorkEvent: Decodable, Equatable, Sendable {
    case item(seq: Int64, item: MobileWorkItem)
    case row(seq: Int64, row: MobileWorkThreadRow)

    public var seq: Int64 {
        switch self {
        case let .item(seq, _), let .row(seq, _): return seq
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        let seq = try c.integer("seq", minimum: 1)
        if c.contains(Field("item")) {
            try c.closed(["seq", "item"])
            self = .item(seq: seq, item: try c.value("item"))
        } else if c.contains(Field("row")) {
            try c.closed(["seq", "row"])
            self = .row(seq: seq, row: try c.value("row"))
        } else {
            throw ContractViolation.missingField
        }
    }
}

public enum MobileWorkEventsResponse: Decodable, Equatable, Sendable {
    case events(view: String, events: [MobileWorkEvent], cursor: String)
    case withdrawn
    case replaced

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        if c.contains(Field("withdrawn")) {
            try c.closed(["withdrawn"])
            guard (try c.value("withdrawn", as: Bool.self)) == true else { throw ContractViolation.invalidValue }
            self = .withdrawn
        } else if c.contains(Field("replaced")) {
            try c.closed(["replaced"])
            guard (try c.value("replaced", as: Bool.self)) == true else { throw ContractViolation.invalidValue }
            self = .replaced
        } else {
            try c.closed(["view", "events", "cursor"])
            let view = try MobileWorkWireCheck.viewToken(c, "view")
            let events: [MobileWorkEvent] = try c.value("events")
            guard events.count <= MobileWorkContract.eventsReplayMaxEvents else {
                throw ContractViolation.invalidValue
            }
            let cursor = try MobileWorkWireCheck.cursorToken(c, "cursor")
            self = .events(view: view, events: events, cursor: cursor)
        }
    }

    public static func decode(_ data: Data) throws -> MobileWorkEventsResponse {
        try NativeAPI.decode(MobileWorkEventsResponse.self, from: data,
                             forbidden: MobileWorkWireCheck.doorToPhoneForbidden)
    }
}

public enum MobileWorkCursorPayload: Decodable, Equatable, Sendable {
    case list(contract: String, mac: NativeID, phone: NativeID, grantGen: Int64,
              view: MobileWorkViewRevision, group: MobileWorkThreadGroup, offset: Int64)
    case history(contract: String, mac: NativeID, phone: NativeID, grantGen: Int64,
                 view: MobileWorkViewRevision, thread: String, beforeSeq: Int64)
    case events(contract: String, mac: NativeID, phone: NativeID, grantGen: Int64,
                view: MobileWorkViewRevision, thread: String, afterSeq: Int64)

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        let kind = try c.string("kind", minimum: 1, maximum: 16)
        let contract = try c.string("contract", minimum: 1, maximum: 64)
        guard contract == MobileWorkContract.workPhoneID else { throw ContractViolation.invalidValue }
        let mac: NativeID = try c.value("mac")
        let phone: NativeID = try c.value("phone")
        let grantGen = try c.integer("grantGen", minimum: 1)
        let view: MobileWorkViewRevision = try c.value("view")
        switch kind {
        case "list":
            try c.closed(["kind", "contract", "mac", "phone", "grantGen", "view", "group", "offset"])
            self = .list(contract: contract, mac: mac, phone: phone, grantGen: grantGen, view: view,
                         group: try c.value("group"), offset: try c.integer("offset", minimum: 0))
        case "history":
            try c.closed(["kind", "contract", "mac", "phone", "grantGen", "view", "thread", "beforeSeq"])
            self = .history(contract: contract, mac: mac, phone: phone, grantGen: grantGen, view: view,
                            thread: try MobileWorkWireCheck.opaqueID(c, "thread"),
                            beforeSeq: try c.integer("beforeSeq", minimum: 0))
        case "events":
            try c.closed(["kind", "contract", "mac", "phone", "grantGen", "view", "thread", "afterSeq"])
            self = .events(contract: contract, mac: mac, phone: phone, grantGen: grantGen, view: view,
                           thread: try MobileWorkWireCheck.opaqueID(c, "thread"),
                           afterSeq: try c.integer("afterSeq", minimum: 0))
        default:
            throw ContractViolation.invalidValue
        }
    }

    public static func decode(_ data: Data) throws -> MobileWorkCursorPayload {
        try NativeAPI.decode(MobileWorkCursorPayload.self, from: data,
                             forbidden: MobileWorkWireCheck.internalDoorForbidden)
    }
}

// MARK: - Signed Mutations (Reply, Answer, Challenge, Decision)

public struct MobileWorkReplyEnvelope: Codable, Equatable, Sendable {
    public let owner: NativeID
    public let mac: MobileWorkMacRef
    public let env: NativeID
    public let phone: MobileWorkPhoneRef
    public let thread: String
    public let messageId: NativeID
    public let textSha256: String
    public let iat: Int64

    public init(owner: NativeID, mac: MobileWorkMacRef, env: NativeID, phone: MobileWorkPhoneRef,
                thread: String, messageId: NativeID, textSha256: String, iat: Int64) {
        self.owner = owner
        self.mac = mac
        self.env = env
        self.phone = phone
        self.thread = thread
        self.messageId = messageId
        self.textSha256 = textSha256
        self.iat = iat
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["owner", "mac", "env", "phone", "thread", "messageId", "textSha256", "iat"])
        owner = try c.value("owner")
        mac = try c.value("mac")
        env = try c.value("env")
        phone = try c.value("phone")
        thread = try MobileWorkWireCheck.opaqueID(c, "thread")
        messageId = try c.value("messageId")
        textSha256 = try MobileWorkWireCheck.sha256(c, "textSha256")
        iat = try c.integer("iat", minimum: 0)
    }
}

public struct MobileWorkReplyRequest: Codable, Equatable, Sendable {
    public let envelope: MobileWorkReplyEnvelope
    public let sig: String
    public let text: String

    public init(envelope: MobileWorkReplyEnvelope, sig: String, text: String) {
        self.envelope = envelope
        self.sig = sig
        self.text = text
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["envelope", "sig", "text"])
        envelope = try c.value("envelope")
        sig = try MobileWorkWireCheck.p256Sig(c, "sig")
        let rawText: String = try c.value("text")
        guard !rawText.isEmpty, rawText.utf8.count <= MobileWorkContract.replyTextMaxUTF8Bytes else {
            throw ContractViolation.invalidValue
        }
        text = rawText
    }

    public static func decode(_ data: Data) throws -> MobileWorkReplyRequest {
        try NativeAPI.decode(MobileWorkReplyRequest.self, from: data,
                             forbidden: MobileWorkWireCheck.phoneToDoorMutationForbidden)
    }
}

/// Astra R3: accepted-but-pruned unknown outcome is explicitly distinct from delivery uncertainty.
public struct MobileWorkPrunedUnknownOutcome: Decodable, Equatable, Sendable {
    public let outcome: String
    public let committed: Bool
    public let reason: String

    public init(outcome: String = "unknown", committed: Bool = true, reason: String = "events_pruned") {
        self.outcome = outcome
        self.committed = committed
        self.reason = reason
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["outcome", "committed", "reason"])
        outcome = try c.string("outcome", minimum: 1, maximum: 32)
        committed = try c.value("committed")
        reason = try c.string("reason", minimum: 1, maximum: 64)
        guard outcome == "unknown", committed == true, reason == "events_pruned" else {
            throw ContractViolation.invalidValue
        }
    }
}

public enum MobileWorkReplyResponse: Decodable, Equatable, Sendable {
    public enum ReplyState: String, Decodable, Equatable, Sendable { case started, queued }

    case recorded(state: ReplyState, messageId: NativeID, at: String)
    case unknownCommitted(MobileWorkPrunedUnknownOutcome)

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        if c.contains(Field("outcome")) {
            self = .unknownCommitted(try MobileWorkPrunedUnknownOutcome(from: decoder))
        } else {
            try c.closed(["recorded"])
            let rec = try c.nestedContainer(keyedBy: Field.self, forKey: Field("recorded"))
            try rec.closed(["state", "messageId", "at"])
            self = .recorded(
                state: try rec.value("state"),
                messageId: try rec.value("messageId"),
                at: try MobileWorkWireCheck.rfc3339(rec, "at")
            )
        }
    }

    public static func decode(_ data: Data) throws -> MobileWorkReplyResponse {
        try NativeAPI.decode(MobileWorkReplyResponse.self, from: data,
                             forbidden: MobileWorkWireCheck.doorToPhoneForbidden)
    }
}

public enum MobileWorkQuestionAnswerValue: Codable, Equatable, Sendable {
    case selected([Int])
    case custom(String)
    case skipped

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        if c.contains(Field("selected")) {
            try c.closed(["selected"])
            let indices: [Int64] = try c.value("selected", as: [WireInteger].self).map(\.value)
            guard (1...32).contains(indices.count), Set(indices).count == indices.count else {
                throw ContractViolation.invalidValue
            }
            let ints = try indices.map { raw -> Int in
                guard raw >= 0, let value = Int(exactly: raw) else { throw ContractViolation.invalidValue }
                return value
            }
            self = .selected(ints)
        } else if c.contains(Field("custom")) {
            try c.closed(["custom"])
            let text: String = try c.value("custom")
            guard !text.isEmpty, text.utf8.count <= MobileWorkContract.replyTextMaxUTF8Bytes else {
                throw ContractViolation.invalidValue
            }
            self = .custom(text)
        } else if c.contains(Field("skipped")) {
            try c.closed(["skipped"])
            guard (try c.value("skipped", as: Bool.self)) == true else {
                throw ContractViolation.invalidValue
            }
            self = .skipped
        } else {
            throw ContractViolation.invalidValue
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        switch self {
        case let .selected(indices):
            try c.encode(indices, forKey: Field("selected"))
        case let .custom(text):
            try c.encode(text, forKey: Field("custom"))
        case .skipped:
            try c.encode(true, forKey: Field("skipped"))
        }
    }
}

public struct MobileWorkAnswerEnvelope: Codable, Equatable, Sendable {
    public let owner: NativeID
    public let mac: MobileWorkMacRef
    public let env: NativeID
    public let phone: MobileWorkPhoneRef
    public let thread: String
    public let request: String
    public let answersSha256: String
    public let iat: Int64

    public init(owner: NativeID, mac: MobileWorkMacRef, env: NativeID, phone: MobileWorkPhoneRef,
                thread: String, request: String, answersSha256: String, iat: Int64) {
        self.owner = owner
        self.mac = mac
        self.env = env
        self.phone = phone
        self.thread = thread
        self.request = request
        self.answersSha256 = answersSha256
        self.iat = iat
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["owner", "mac", "env", "phone", "thread", "request", "answersSha256", "iat"])
        owner = try c.value("owner")
        mac = try c.value("mac")
        env = try c.value("env")
        phone = try c.value("phone")
        thread = try MobileWorkWireCheck.opaqueID(c, "thread")
        request = try MobileWorkWireCheck.opaqueID(c, "request")
        answersSha256 = try MobileWorkWireCheck.sha256(c, "answersSha256")
        iat = try c.integer("iat", minimum: 0)
    }
}

public struct MobileWorkAnswerRequest: Codable, Equatable, Sendable {
    public let envelope: MobileWorkAnswerEnvelope
    public let sig: String
    public let answers: [String: MobileWorkQuestionAnswerValue]

    public init(envelope: MobileWorkAnswerEnvelope, sig: String, answers: [String: MobileWorkQuestionAnswerValue]) {
        self.envelope = envelope
        self.sig = sig
        self.answers = answers
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["envelope", "sig", "answers"])
        envelope = try c.value("envelope")
        sig = try MobileWorkWireCheck.p256Sig(c, "sig")
        answers = try c.value("answers")
        guard (1...16).contains(answers.count) else { throw ContractViolation.invalidValue }
        for key in answers.keys {
            _ = try checkedString(key, minimum: 1, maximum: 256, pattern: MobileWorkWireCheck.opaqueIDPattern)
        }
    }

    public static func decode(_ data: Data) throws -> MobileWorkAnswerRequest {
        try NativeAPI.decode(MobileWorkAnswerRequest.self, from: data,
                             forbidden: MobileWorkWireCheck.phoneToDoorMutationForbidden)
    }
}

public enum MobileWorkAnswerResponse: Decodable, Equatable, Sendable {
    case recorded(at: String, delivery: MobileWorkDeliveryState)
    case unknownCommitted(MobileWorkPrunedUnknownOutcome)

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        if c.contains(Field("outcome")) {
            self = .unknownCommitted(try MobileWorkPrunedUnknownOutcome(from: decoder))
        } else {
            try c.closed(["recorded", "delivery"])
            let rec = try c.nestedContainer(keyedBy: Field.self, forKey: Field("recorded"))
            try rec.closed(["at"])
            let at = try MobileWorkWireCheck.rfc3339(rec, "at")
            let delivery: MobileWorkDeliveryState = try c.value("delivery")
            guard delivery == .pending else { throw ContractViolation.invalidValue }
            self = .recorded(at: at, delivery: delivery)
        }
    }

    public static func decode(_ data: Data) throws -> MobileWorkAnswerResponse {
        try NativeAPI.decode(MobileWorkAnswerResponse.self, from: data,
                             forbidden: MobileWorkWireCheck.doorToPhoneForbidden)
    }
}

public struct MobileWorkChallengeRequest: Codable, Equatable, Sendable {
    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed([])
    }

    public static func decode(_ data: Data) throws -> MobileWorkChallengeRequest {
        try NativeAPI.decode(MobileWorkChallengeRequest.self, from: data,
                             forbidden: MobileWorkWireCheck.phoneToDoorMutationForbidden)
    }
}

public struct MobileWorkChallengeResponse: Decodable, Equatable, Sendable {
    public let challenge: String
    public let evidenceSha256: String?
    public let expiresAt: Int64

    public init(challenge: String, evidenceSha256: String?, expiresAt: Int64) {
        self.challenge = challenge
        self.evidenceSha256 = evidenceSha256
        self.expiresAt = expiresAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["challenge", "evidenceSha256", "expiresAt"])
        challenge = try MobileWorkWireCheck.keyID(c, "challenge")
        evidenceSha256 = try MobileWorkWireCheck.nullableSha256(c, "evidenceSha256")
        expiresAt = try c.integer("expiresAt", minimum: 0)
    }

    public static func decode(_ data: Data) throws -> MobileWorkChallengeResponse {
        try NativeAPI.decode(MobileWorkChallengeResponse.self, from: data,
                             forbidden: MobileWorkWireCheck.doorToPhoneForbidden)
    }
}

/// Challenge lifecycle state machine (`work-phone/v1` `challenge_lifecycle`).
public enum MobileWorkChallengeLifecycleState: String, Decodable, Equatable, Sendable {
    case live, consumed, expired, voided

    public var isTerminal: Bool { self != .live }

    public enum Event: String, Decodable, Equatable, Sendable {
        case decisionRecorded = "decision_recorded"
        case ttlElapsed = "ttl_elapsed"
        case reissued
        case requestSettled = "request_settled"
        case viewChanged = "view_changed"
        case scopeOrGrantChanged = "scope_or_grant_changed"
        case doorRestarted = "door_restarted"
    }

    public func next(on event: Event) -> MobileWorkChallengeLifecycleState? {
        guard self == .live else { return nil }
        switch event {
        case .decisionRecorded: return .consumed
        case .ttlElapsed: return .expired
        case .reissued, .requestSettled, .viewChanged, .scopeOrGrantChanged, .doorRestarted:
            return .voided
        }
    }
}

public struct MobileWorkDecisionEnvelope: Codable, Equatable, Sendable {
    public let owner: NativeID
    public let mac: MobileWorkMacRef
    public let env: NativeID
    public let phone: MobileWorkPhoneRef
    public let thread: String
    public let request: String
    public let challenge: String
    public let evidenceSha256: String?
    public let decision: MobileWorkDecision
    public let cause: MobileWorkDecisionCause?
    public let iat: Int64
    public let exp: Int64

    public init(owner: NativeID, mac: MobileWorkMacRef, env: NativeID, phone: MobileWorkPhoneRef,
                thread: String, request: String, challenge: String, evidenceSha256: String?,
                decision: MobileWorkDecision, cause: MobileWorkDecisionCause?, iat: Int64, exp: Int64) {
        self.owner = owner
        self.mac = mac
        self.env = env
        self.phone = phone
        self.thread = thread
        self.request = request
        self.challenge = challenge
        self.evidenceSha256 = evidenceSha256
        self.decision = decision
        self.cause = cause
        self.iat = iat
        self.exp = exp
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["owner", "mac", "env", "phone", "thread", "request", "challenge",
                      "evidenceSha256", "decision", "cause", "iat", "exp"])
        owner = try c.value("owner")
        mac = try c.value("mac")
        env = try c.value("env")
        phone = try c.value("phone")
        thread = try MobileWorkWireCheck.opaqueID(c, "thread")
        request = try MobileWorkWireCheck.opaqueID(c, "request")
        challenge = try MobileWorkWireCheck.keyID(c, "challenge")
        evidenceSha256 = try MobileWorkWireCheck.nullableSha256(c, "evidenceSha256")
        decision = try c.value("decision")
        cause = try c.nullable("cause")
        iat = try c.integer("iat", minimum: 0)
        exp = try c.integer("exp", minimum: 0)

        // Frozen variants & invariants:
        // allow_once requires non-null evidenceSha256 and cause != .promptCancelled;
        // 1 <= exp - iat <= 120.
        if decision == .allowOnce {
            guard evidenceSha256 != nil, cause != .promptCancelled else {
                throw ContractViolation.invalidValue
            }
        }
        guard exp > iat, exp - iat <= MobileWorkContract.challengeTTLSeconds else {
            throw ContractViolation.invariant
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(owner, forKey: Field("owner"))
        try c.encode(mac, forKey: Field("mac"))
        try c.encode(env, forKey: Field("env"))
        try c.encode(phone, forKey: Field("phone"))
        try c.encode(thread, forKey: Field("thread"))
        try c.encode(request, forKey: Field("request"))
        try c.encode(challenge, forKey: Field("challenge"))
        try c.encode(evidenceSha256, forKey: Field("evidenceSha256"))
        try c.encode(decision, forKey: Field("decision"))
        try c.encode(cause, forKey: Field("cause"))
        try c.encode(iat, forKey: Field("iat"))
        try c.encode(exp, forKey: Field("exp"))
    }
}

public struct MobileWorkDecisionRequest: Codable, Equatable, Sendable {
    public let envelope: MobileWorkDecisionEnvelope
    public let sig: String

    public init(envelope: MobileWorkDecisionEnvelope, sig: String) {
        self.envelope = envelope
        self.sig = sig
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["envelope", "sig"])
        envelope = try c.value("envelope")
        sig = try MobileWorkWireCheck.p256Sig(c, "sig")
    }

    public static func decode(_ data: Data) throws -> MobileWorkDecisionRequest {
        try NativeAPI.decode(MobileWorkDecisionRequest.self, from: data,
                             forbidden: MobileWorkWireCheck.phoneToDoorMutationForbidden)
    }
}

public enum MobileWorkDecisionResponse: Decodable, Equatable, Sendable {
    case recorded(decision: MobileWorkDecision, at: String, delivery: MobileWorkDeliveryState)
    case unknownCommitted(MobileWorkPrunedUnknownOutcome)

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        if c.contains(Field("outcome")) {
            self = .unknownCommitted(try MobileWorkPrunedUnknownOutcome(from: decoder))
        } else {
            try c.closed(["recorded", "delivery"])
            let rec = try c.nestedContainer(keyedBy: Field.self, forKey: Field("recorded"))
            try rec.closed(["decision", "at"])
            let decision: MobileWorkDecision = try rec.value("decision")
            let at = try MobileWorkWireCheck.rfc3339(rec, "at")
            let delivery: MobileWorkDeliveryState = try c.value("delivery")
            guard delivery == .pending else { throw ContractViolation.invalidValue }
            self = .recorded(decision: decision, at: at, delivery: delivery)
        }
    }

    public static func decode(_ data: Data) throws -> MobileWorkDecisionResponse {
        try NativeAPI.decode(MobileWorkDecisionResponse.self, from: data,
                             forbidden: MobileWorkWireCheck.doorToPhoneForbidden)
    }
}

public enum MobileWorkDoorSimpleRefusalCode: String, Decodable, Equatable, CaseIterable, Sendable {
    case notAvailable = "not_available"
    case cursorStale = "cursor_stale"
    case viewChanged = "view_changed"
    case visibilityUnavailable = "visibility_unavailable"
    case grantRevoked = "grant_revoked"
    case purposeDenied = "purpose_denied"
    case badSignature = "bad_signature"
    case invalidAnswer = "invalid_answer"
    case answerUnsupported = "answer_unsupported"
    case challengeExpired = "challenge_expired"
    case evidenceChanged = "evidence_changed"
    case evidenceRequired = "evidence_required"
    case idempotencyConflict = "idempotency_conflict"
    case bodyTooLarge = "body_too_large"
    case contractUnsupported = "contract_unsupported"
    case unavailable

    public var expectedStatus: Int {
        switch self {
        case .badSignature, .invalidAnswer: return 400
        case .grantRevoked, .purposeDenied: return 403
        case .notAvailable: return 404
        case .cursorStale, .viewChanged, .answerUnsupported, .evidenceChanged,
             .evidenceRequired, .idempotencyConflict: return 409
        case .challengeExpired: return 410
        case .bodyTooLarge: return 413
        case .contractUnsupported: return 426
        case .visibilityUnavailable, .unavailable: return 503
        }
    }
}

public enum MobileWorkDoorError: Decodable, Error, Equatable, Sendable {
    case simple(MobileWorkDoorSimpleRefusalCode)
    case alreadyResolved(decision: MobileWorkItemDecision, resolver: MobileWorkResolver)

    public var expectedStatus: Int {
        switch self {
        case let .simple(code): return code.expectedStatus
        case .alreadyResolved: return 409
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        let code = try c.string("error", minimum: 1, maximum: 64)
        if code == "already_resolved" {
            try c.closed(["error", "decision", "resolver"])
            self = .alreadyResolved(decision: try c.value("decision"), resolver: try c.value("resolver"))
        } else {
            try c.closed(["error"])
            guard let simple = MobileWorkDoorSimpleRefusalCode(rawValue: code) else {
                throw ContractViolation.invalidValue
            }
            self = .simple(simple)
        }
    }

    public static func decode(_ data: Data) throws -> MobileWorkDoorError {
        try NativeAPI.decode(MobileWorkDoorError.self, from: data,
                             forbidden: MobileWorkWireCheck.doorToPhoneForbidden)
    }
}

// MARK: - `work-route/v1.7` Wire Models, `HostStatement`, & `x-atum-invariants`

public struct MobileWorkHostGrant: Codable, Equatable, Sendable {
    public let phoneId: NativeID
    public let phoneEpoch: Int64
    public let purpose: MobileWorkPurpose
    public let generation: Int64

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["phoneId", "phoneEpoch", "purpose", "generation"])
        phoneId = try c.value("phoneId")
        phoneEpoch = try c.integer("phoneEpoch", minimum: 1)
        purpose = try c.value("purpose")
        generation = try c.integer("generation", minimum: 1)
    }
}

public struct MobileWorkHostStatement: Codable, Equatable, Sendable {
    public let deviceServiceId: NativeID
    public let enrollmentEpoch: Int64
    public let routeEpoch: Int64
    public let owner: NativeID
    public let environmentId: NativeID
    public let environmentKeyPem: String
    public let endpoint: String
    public let doorContract: String
    public let managed: Bool
    public let grants: [MobileWorkHostGrant]
    public let classGen: Int64
    public let issuedAt: Int64
    public let expiresAt: Int64

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["deviceServiceId", "enrollmentEpoch", "routeEpoch", "owner",
                      "environmentId", "environmentKeyPem", "endpoint", "doorContract",
                      "managed", "grants", "classGen", "issuedAt", "expiresAt"])
        deviceServiceId = try c.value("deviceServiceId")
        enrollmentEpoch = try c.integer("enrollmentEpoch", minimum: 1)
        routeEpoch = try c.integer("routeEpoch", minimum: 1)
        owner = try c.value("owner")
        environmentId = try c.value("environmentId")
        environmentKeyPem = try c.string("environmentKeyPem", minimum: 32, maximum: 512)
        endpoint = try MobileWorkWireCheck.httpsOrigin(c, "endpoint")
        doorContract = try c.string("doorContract", minimum: 1, maximum: 64)
        guard doorContract == MobileWorkContract.workPhoneID else {
            throw ContractViolation.invalidValue
        }
        managed = try c.value("managed")
        grants = try c.value("grants")
        classGen = try c.integer("classGen", minimum: 0)
        issuedAt = try c.integer("issuedAt", minimum: 0)
        expiresAt = try c.integer("expiresAt", minimum: 0)
        // Enforce `wp_host_statement_lifetime_bounds`: 1 <= expiresAt - issuedAt <= 900_000.
        let lifetime = expiresAt - issuedAt
        guard (MobileWorkContract.hostStatementMinTTLMs...MobileWorkContract.hostStatementMaxTTLMs).contains(lifetime) else {
            throw ContractViolation.invariant
        }
    }
}

public struct MobileWorkHostSetRequest: Decodable, Equatable, Sendable {
    public let statement: MobileWorkHostStatement
    public let ttlMs: Int64
    public let signature: String
    public let environmentSig: String

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["statement", "ttlMs", "signature", "environmentSig"])
        statement = try c.value("statement")
        ttlMs = try c.integer("ttlMs", minimum: MobileWorkContract.hostStatementMinTTLMs)
        guard ttlMs <= MobileWorkContract.hostStatementMaxTTLMs else {
            throw ContractViolation.invalidValue
        }
        signature = try MobileWorkWireCheck.p256Sig(c, "signature")
        environmentSig = try MobileWorkWireCheck.p256Sig(c, "environmentSig")
        // Enforce `wp_host_statement_ttl_matches`: statement.expiresAt == statement.issuedAt + ttlMs.
        guard statement.expiresAt == statement.issuedAt + ttlMs else {
            throw ContractViolation.invariant
        }
    }

    public static func decode(_ data: Data) throws -> MobileWorkHostSetRequest {
        try NativeAPI.decode(MobileWorkHostSetRequest.self, from: data,
                             forbidden: MobileWorkWireCheck.workRoute17SignedForbidden)
    }
}

public struct MobileWorkHostSetResponse: Decodable, Equatable, Sendable {
    public let deviceServiceId: NativeID
    public let enrollmentEpoch: Int64
    public let routeEpoch: Int64
    public let environmentId: NativeID
    public let expiresAt: Int64
    public let recordedAt: Int64

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["deviceServiceId", "enrollmentEpoch", "routeEpoch", "environmentId", "expiresAt", "recordedAt"])
        deviceServiceId = try c.value("deviceServiceId")
        enrollmentEpoch = try c.integer("enrollmentEpoch", minimum: 1)
        routeEpoch = try c.integer("routeEpoch", minimum: 1)
        environmentId = try c.value("environmentId")
        expiresAt = try c.integer("expiresAt", minimum: 0)
        recordedAt = try c.integer("recordedAt", minimum: 0)
    }

    public static func decode(_ data: Data) throws -> MobileWorkHostSetResponse {
        try NativeAPI.decode(MobileWorkHostSetResponse.self, from: data,
                             forbidden: MobileWorkWireCheck.workRoute17ResponseForbidden)
    }
}

public struct MobileWorkHostClearRequest: Decodable, Equatable, Sendable {
    public let deviceServiceId: NativeID

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["deviceServiceId"])
        deviceServiceId = try c.value("deviceServiceId")
    }

    public static func decode(_ data: Data) throws -> MobileWorkHostClearRequest {
        try NativeAPI.decode(MobileWorkHostClearRequest.self, from: data,
                             forbidden: MobileWorkWireCheck.workRoute17UnsignedForbidden)
    }
}

public struct MobileWorkHostClearResponse: Decodable, Equatable, Sendable {
    public let deviceServiceId: NativeID
    public let cleared: Bool

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["deviceServiceId", "cleared"])
        deviceServiceId = try c.value("deviceServiceId")
        cleared = try c.value("cleared")
    }

    public static func decode(_ data: Data) throws -> MobileWorkHostClearResponse {
        try NativeAPI.decode(MobileWorkHostClearResponse.self, from: data,
                             forbidden: MobileWorkWireCheck.workRoute17ResponseForbidden)
    }
}

public struct MobileWorkDirectoryReadRequest: Decodable, Equatable, Sendable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed([])
    }

    public static func decode(_ data: Data) throws -> MobileWorkDirectoryReadRequest {
        try NativeAPI.decode(MobileWorkDirectoryReadRequest.self, from: data,
                             forbidden: MobileWorkWireCheck.workRoute17UnsignedForbidden)
    }
}

public struct MobileWorkDirectoryPhoneEntry: Decodable, Equatable, Sendable {
    public let phoneId: NativeID
    public let displayName: String
    public let identityKey: String
    public let identityKeyId: String
    public let approvalKey: String
    public let approvalKeyId: String
    public let epoch: Int64
    public let state: String
    public let registeredAt: String

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["phoneId", "displayName", "identityKey", "identityKeyId",
                      "approvalKey", "approvalKeyId", "epoch", "state", "registeredAt"])
        phoneId = try c.value("phoneId")
        displayName = try MobileWorkWireCheck.displayName(c, "displayName")
        identityKey = try MobileWorkWireCheck.base64URL(c, "identityKey")
        identityKeyId = try MobileWorkWireCheck.keyID(c, "identityKeyId")
        approvalKey = try MobileWorkWireCheck.base64URL(c, "approvalKey")
        approvalKeyId = try MobileWorkWireCheck.keyID(c, "approvalKeyId")
        epoch = try c.integer("epoch", minimum: 1)
        state = try c.string("state", minimum: 1, maximum: 16)
        guard state == "active" else { throw ContractViolation.invalidValue }
        registeredAt = try MobileWorkWireCheck.rfc3339(c, "registeredAt")
    }
}

public struct MobileWorkDirectoryReadResponse: Decodable, Equatable, Sendable {
    public let phones: [MobileWorkDirectoryPhoneEntry]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["phones"])
        phones = try c.value("phones")
        guard phones.count <= MobileWorkContract.maxActivePhonesPerOwner else {
            throw ContractViolation.invalidValue
        }
    }

    public static func decode(_ data: Data) throws -> MobileWorkDirectoryReadResponse {
        try NativeAPI.decode(MobileWorkDirectoryReadResponse.self, from: data,
                             forbidden: MobileWorkWireCheck.workRoute17ResponseForbidden)
    }
}

public struct MobileWorkProjectAttestation: Codable, Equatable, Sendable {
    public let deviceServiceId: NativeID
    public let enrollmentEpoch: Int64
    public let owner: NativeID
    public let environmentId: NativeID
    public let projectId: String
    public let workspaceDigest: String
    public let managed: Bool
    public let attestation: String
    public let attestedAt: Int64

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["deviceServiceId", "enrollmentEpoch", "owner", "environmentId",
                      "projectId", "workspaceDigest", "managed", "attestation", "attestedAt"])
        deviceServiceId = try c.value("deviceServiceId")
        enrollmentEpoch = try c.integer("enrollmentEpoch", minimum: 1)
        owner = try c.value("owner")
        environmentId = try c.value("environmentId")
        projectId = try MobileWorkWireCheck.opaqueID(c, "projectId")
        workspaceDigest = try MobileWorkWireCheck.sha256(c, "workspaceDigest")
        managed = try c.value("managed")
        attestation = try c.string("attestation", minimum: 1, maximum: 32)
        guard attestation == "owner_personal" else { throw ContractViolation.invalidValue }
        attestedAt = try c.integer("attestedAt", minimum: 0)
    }
}

public struct MobileWorkProjectClassifyRequest: Decodable, Equatable, Sendable {
    public let attestation: MobileWorkProjectAttestation
    public let signature: String

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["attestation", "signature"])
        attestation = try c.value("attestation")
        signature = try MobileWorkWireCheck.p256Sig(c, "signature")
    }

    public static func decode(_ data: Data) throws -> MobileWorkProjectClassifyRequest {
        try NativeAPI.decode(MobileWorkProjectClassifyRequest.self, from: data,
                             forbidden: MobileWorkWireCheck.workRoute17SignedForbidden)
    }
}

public struct MobileWorkProjectClassificationRecord: Decodable, Equatable, Sendable {
    public enum Classification: String, Decodable, Equatable, Sendable { case personal, company, restricted }
    public enum Basis: String, Decodable, Equatable, Sendable {
        case ownerAttested = "owner_attested"
        case companyClaim = "company_claim"
        case companyHost = "company_host"
        case managedMac = "managed_mac"
    }

    public let deviceServiceId: NativeID
    public let environmentId: NativeID
    public let projectId: String
    public let workspaceDigest: String
    public let classification: Classification
    public let basis: Basis
    public let generation: Int64
    public let attestedAt: String?
    public let updatedAt: String

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["deviceServiceId", "environmentId", "projectId", "workspaceDigest",
                      "classification", "basis", "generation", "attestedAt", "updatedAt"])
        deviceServiceId = try c.value("deviceServiceId")
        environmentId = try c.value("environmentId")
        projectId = try MobileWorkWireCheck.opaqueID(c, "projectId")
        workspaceDigest = try MobileWorkWireCheck.sha256(c, "workspaceDigest")
        classification = try c.value("classification")
        basis = try c.value("basis")
        generation = try c.integer("generation", minimum: 1)
        attestedAt = try MobileWorkWireCheck.nullableRFC3339(c, "attestedAt")
        updatedAt = try MobileWorkWireCheck.rfc3339(c, "updatedAt")
        // Enforce exact C1–C4 (classification, basis) authority pairing.
        switch (classification, basis) {
        case (.personal, .ownerAttested), (.company, .companyClaim),
             (.restricted, .companyHost), (.restricted, .managedMac):
            break
        default:
            throw ContractViolation.invalidValue
        }
    }
}

public struct MobileWorkProjectClassifyResponse: Decodable, Equatable, Sendable {
    public let record: MobileWorkProjectClassificationRecord

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["record"])
        record = try c.value("record")
    }

    public static func decode(_ data: Data) throws -> MobileWorkProjectClassifyResponse {
        try NativeAPI.decode(MobileWorkProjectClassifyResponse.self, from: data,
                             forbidden: MobileWorkWireCheck.workRoute17ResponseForbidden)
    }
}

public struct MobileWorkProjectClassificationClearRequest: Decodable, Equatable, Sendable {
    public let deviceServiceId: NativeID
    public let environmentId: NativeID
    public let projectId: String

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["deviceServiceId", "environmentId", "projectId"])
        deviceServiceId = try c.value("deviceServiceId")
        environmentId = try c.value("environmentId")
        projectId = try MobileWorkWireCheck.opaqueID(c, "projectId")
    }

    public static func decode(_ data: Data) throws -> MobileWorkProjectClassificationClearRequest {
        try NativeAPI.decode(MobileWorkProjectClassificationClearRequest.self, from: data,
                             forbidden: MobileWorkWireCheck.workRoute17UnsignedForbidden)
    }
}

public struct MobileWorkProjectClassificationClearResponse: Decodable, Equatable, Sendable {
    public let deviceServiceId: NativeID
    public let environmentId: NativeID
    public let projectId: String
    public let cleared: Bool
    public let generation: Int64

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["deviceServiceId", "environmentId", "projectId", "cleared", "generation"])
        deviceServiceId = try c.value("deviceServiceId")
        environmentId = try c.value("environmentId")
        projectId = try MobileWorkWireCheck.opaqueID(c, "projectId")
        cleared = try c.value("cleared")
        generation = try c.integer("generation", minimum: 1)
    }

    public static func decode(_ data: Data) throws -> MobileWorkProjectClassificationClearResponse {
        try NativeAPI.decode(MobileWorkProjectClassificationClearResponse.self, from: data,
                             forbidden: MobileWorkWireCheck.workRoute17ResponseForbidden)
    }
}

public struct MobileWorkProjectClassificationsReadRequest: Decodable, Equatable, Sendable {
    public let deviceServiceId: NativeID
    public let environmentId: NativeID

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["deviceServiceId", "environmentId"])
        deviceServiceId = try c.value("deviceServiceId")
        environmentId = try c.value("environmentId")
    }

    public static func decode(_ data: Data) throws -> MobileWorkProjectClassificationsReadRequest {
        try NativeAPI.decode(MobileWorkProjectClassificationsReadRequest.self, from: data,
                             forbidden: MobileWorkWireCheck.workRoute17UnsignedForbidden)
    }
}

public struct MobileWorkProjectClassificationsReadResponse: Decodable, Equatable, Sendable {
    public let deviceServiceId: NativeID
    public let generation: Int64
    public let records: [MobileWorkProjectClassificationRecord]

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["deviceServiceId", "generation", "records"])
        deviceServiceId = try c.value("deviceServiceId")
        generation = try c.integer("generation", minimum: 0)
        records = try c.value("records")
    }

    public static func decode(_ data: Data) throws -> MobileWorkProjectClassificationsReadResponse {
        try NativeAPI.decode(MobileWorkProjectClassificationsReadResponse.self, from: data,
                             forbidden: MobileWorkWireCheck.workRoute17ResponseForbidden)
    }
}

// MARK: - `work-route/v1.7` `x-atum-invariants` Validator

/// Evaluates `x-atum-invariants` declarations from `work-route/v1.7/schemas.json`
/// (`difference_bounds` and `eq_sum`) directly against JSON payloads.
public struct MobileWorkSchemaInvariant: Decodable, Equatable, Sendable {
    public enum Op: String, Decodable, Equatable, Sendable {
        case differenceBounds = "difference_bounds"
        case eqSum = "eq_sum"
        case eq
    }

    public let id: String
    public let op: Op
    public let left: String
    public let rightPath: String?
    public let rightTerms: [String]?
    public let min: Int64?
    public let max: Int64?
    public let offset: Int64?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        id = try c.string("id", minimum: 1, maximum: 128)
        op = try c.value("op")
        left = try c.string("left", minimum: 1, maximum: 128)
        if let single = try? c.string("right", minimum: 1, maximum: 128) {
            rightPath = single
            rightTerms = nil
        } else if let terms: [String] = try? c.value("right") {
            rightPath = nil
            rightTerms = terms
        } else {
            throw ContractViolation.invalidValue
        }
        min = c.contains(Field("min")) ? try c.integer("min", minimum: -NativeAPI.maximumInteger) : nil
        max = c.contains(Field("max")) ? try c.integer("max", minimum: -NativeAPI.maximumInteger) : nil
        offset = c.contains(Field("offset")) ? try c.integer("offset", minimum: -NativeAPI.maximumInteger) : nil
    }

    public func satisfied(by jsonObject: [String: Any]) -> Bool {
        guard let leftVal = Self.resolveInt64(left, in: jsonObject) else { return false }
        switch op {
        case .differenceBounds:
            guard let rightPath, let rightVal = Self.resolveInt64(rightPath, in: jsonObject) else { return false }
            let diff = leftVal - rightVal
            if let min, diff < min { return false }
            if let max, diff > max { return false }
            return true
        case .eqSum, .eq:
            guard let rightTerms else { return false }
            var sum: Int64 = offset ?? 0
            for term in rightTerms {
                guard let value = Self.resolveInt64(term, in: jsonObject) else { return false }
                sum += value
            }
            return leftVal == sum
        }
    }

    private static func resolveInt64(_ path: String, in object: [String: Any]) -> Int64? {
        var current: Any = object
        for segment in path.split(separator: ".") {
            guard let dict = current as? [String: Any], let next = dict[String(segment)] else { return nil }
            current = next
        }
        guard let number = current as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              !["d", "f", "c", "B"].contains(String(cString: number.objCType)) else { return nil }
        return number.int64Value
    }
}
