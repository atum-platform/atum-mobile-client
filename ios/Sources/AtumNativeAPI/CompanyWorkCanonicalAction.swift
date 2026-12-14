import CryptoKit
import Foundation

// Canonical JSON serialization, domain-separated signing preimages, and injectable P-256 P1363
// signing seam for `atum.company-work/1` (§6.1, §6.2, §6.3).
//
// Adopts `PhoneApprovalKeyStore`, `PhoneEnrollment.keyID(spki:)`, and `Data.phoneBase64URL`
// from `PhoneApprovalKeys.swift` so M1b can plug in Secure Enclave keys directly in 5 lines.

public enum CompanyWorkCanonicalError: Error, Equatable, Sendable {
    case nonASCIIValue
    case nonSafeInteger
    case unsupportedValue
    case invalidLifetime
    case invalidKeyPurpose
    case reservedKindNotEnabled(CompanyWorkActionKind)
    case actionUnsupportedOnMobile(CompanyWorkActionKind)
    case invalidReplyText
    case invalidSignatureLength
}

public enum CompanyWorkCanonicalValue: Equatable, Hashable, Sendable {
    case null
    case bool(Bool)
    case integer(Int64)
    case string(String)
    case array([CompanyWorkCanonicalValue])
    case object([String: CompanyWorkCanonicalValue])
}

public enum CompanyWorkCanonicalJSON {
    private static let maxSafeInteger: Int64 = NativeAPI.maximumInteger
    private static let minSafeInteger: Int64 = -NativeAPI.maximumInteger

    /// Deterministic compact JSON: lexicographical ASCII key order, zero whitespace,
    /// no slash escaping, safe integers only, optional strict printable-ASCII enforcement.
    public static func serialize(_ value: CompanyWorkCanonicalValue, requireASCII: Bool = true) throws -> String {
        var out = ""
        try append(value, requireASCII: requireASCII, into: &out)
        return out
    }

    /// Bridges an untyped JSON object (e.g., from frozen contract vectors) into strict canonical JSON.
    public static func serializeJSONObject(_ raw: Any, requireASCII: Bool = true) throws -> String {
        let value = try canonicalValue(from: raw)
        return try serialize(value, requireASCII: requireASCII)
    }

    public static func canonicalValue(from raw: Any) throws -> CompanyWorkCanonicalValue {
        if raw is NSNull {
            return .null
        }
        if let number = raw as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return .bool(number.boolValue)
            }
            let objCType = String(cString: number.objCType)
            guard !["d", "f", "c", "B"].contains(objCType) else {
                throw CompanyWorkCanonicalError.nonSafeInteger
            }
            let intVal = number.int64Value
            guard (minSafeInteger...maxSafeInteger).contains(intVal) else {
                throw CompanyWorkCanonicalError.nonSafeInteger
            }
            return .integer(intVal)
        }
        if let str = raw as? String {
            return .string(str)
        }
        if let arr = raw as? [Any] {
            return .array(try arr.map { try canonicalValue(from: $0) })
        }
        if let dict = raw as? [String: Any] {
            var out: [String: CompanyWorkCanonicalValue] = [:]
            out.reserveCapacity(dict.count)
            for (k, v) in dict {
                out[k] = try canonicalValue(from: v)
            }
            return .object(out)
        }
        throw CompanyWorkCanonicalError.unsupportedValue
    }

    private static func append(_ value: CompanyWorkCanonicalValue,
                               requireASCII: Bool,
                               into out: inout String) throws {
        switch value {
        case .null:
            out.append("null")
        case let .bool(flag):
            out.append(flag ? "true" : "false")
        case let .integer(number):
            guard (minSafeInteger...maxSafeInteger).contains(number) else {
                throw CompanyWorkCanonicalError.nonSafeInteger
            }
            out.append(String(number))
        case let .string(text):
            try appendQuotedString(text, requireASCII: requireASCII, into: &out)
        case let .array(items):
            out.append("[")
            for (index, item) in items.enumerated() {
                if index > 0 { out.append(",") }
                try append(item, requireASCII: requireASCII, into: &out)
            }
            out.append("]")
        case let .object(dict):
            out.append("{")
            let sortedKeys = dict.keys.sorted { lhs, rhs in
                // Exact UTF-8 / ASCII code-point lexicographical order.
                lhs.utf8.lexicographicallyPrecedes(rhs.utf8)
            }
            for (index, key) in sortedKeys.enumerated() {
                if index > 0 { out.append(",") }
                if requireASCII {
                    guard !key.isEmpty, key.utf8.allSatisfy({ (0x20...0x7E).contains($0) }) else {
                        throw CompanyWorkCanonicalError.nonASCIIValue
                    }
                }
                try appendQuotedString(key, requireASCII: requireASCII, into: &out)
                out.append(":")
                if let child = dict[key] {
                    try append(child, requireASCII: requireASCII, into: &out)
                }
            }
            out.append("}")
        }
    }

    private static func appendQuotedString(_ text: String,
                                           requireASCII: Bool,
                                           into out: inout String) throws {
        if requireASCII {
            guard text.utf8.allSatisfy({ (0x20...0x7E).contains($0) }) else {
                throw CompanyWorkCanonicalError.nonASCIIValue
            }
        }
        out.append("\"")
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x22: out.append("\\\"")
            case 0x5C: out.append("\\\\")
            case 0x08: out.append("\\b")
            case 0x0C: out.append("\\f")
            case 0x0A: out.append("\\n")
            case 0x0D: out.append("\\r")
            case 0x09: out.append("\\t")
            case 0x00..<0x20:
                out.append(String(format: "\\u%04x", scalar.value))
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        out.append("\"")
    }
}

// MARK: - Canonical Action Preimages (§6.1, §6.2)

public struct CompanyWorkCanonicalEnvelope: Equatable, Hashable, Sendable {
    public let domain: String
    public let utf8: String
    public let bytes: Data
    public let sha256Hex: String

    public init(domain: String, canonicalJSON: String) {
        self.domain = domain
        let full = "\(CompanyWorkContract.signedDomainPrefix)\u{0000}\(domain)\u{0000}\(canonicalJSON)"
        let data = Data(full.utf8)
        self.utf8 = full
        self.bytes = data
        self.sha256Hex = CompanyWorkCanonicalAction.sha256Hex(data)
    }
}

public enum CompanyWorkCanonicalAction {
    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public static func sha256Hex(_ text: String) -> String {
        sha256Hex(Data(text.utf8))
    }

    /// Computes exact SHA-256 hex digest of UTF-8 reply text without normalization (§6.2).
    public static func replyTextDigest(_ text: String) throws -> String {
        let bytes = Data(text.utf8)
        guard !bytes.isEmpty, bytes.count <= CompanyWorkContract.replyTextMaxUTF8Bytes else {
            throw CompanyWorkCanonicalError.invalidReplyText
        }
        return sha256Hex(bytes)
    }

    /// Exact preimage for `POST /api/matrix/v1/companies/{companyId}/work/assertion` (§6.1):
    /// `"atum.company-work.v1\0MintRequest\0" + canonicalJson(body)`.
    public static func mintRequestPreimage(_ body: CompanyWorkMintBody) throws -> CompanyWorkCanonicalEnvelope {
        let value: CompanyWorkCanonicalValue = .object([
            "company": .string(body.company.rawValue),
            "designation": .string(body.designation.rawValue),
            "client": .object([
                "id": .string(body.client.id.rawValue),
                "epoch": .integer(body.client.epoch)
            ]),
            "iat": .integer(body.iat),
            "nonce": .string(body.nonce)
        ])
        let json = try CompanyWorkCanonicalJSON.serialize(value, requireASCII: true)
        return CompanyWorkCanonicalEnvelope(domain: "MintRequest", canonicalJSON: json)
    }

    /// Exact preimage for `Reply` action ticket (§6.2).
    public static func replyPreimage(_ action: CompanyWorkReplyAction) throws -> CompanyWorkCanonicalEnvelope {
        guard action.exp == action.iat + CompanyWorkContract.ticketLifetimeSeconds else {
            throw CompanyWorkCanonicalError.invalidLifetime
        }
        guard action.client.keyPurpose == .identity else {
            throw CompanyWorkCanonicalError.invalidKeyPurpose
        }
        let value: CompanyWorkCanonicalValue = .object([
            "actionId": .string(action.actionId.rawValue),
            "cgen": .integer(action.cgen),
            "client": .object([
                "epoch": .integer(action.client.epoch),
                "id": .string(action.client.id.rawValue),
                "jkt": .string(action.client.jkt),
                "keyPurpose": .string(action.client.keyPurpose.rawValue)
            ]),
            "company": .string(action.company.rawValue),
            "designation": .object([
                "agen": .integer(action.designation.agen),
                "epoch": .integer(action.designation.epoch),
                "id": .string(action.designation.id.rawValue)
            ]),
            "env": .string(action.env.rawValue),
            "exp": .integer(action.exp),
            "host": .object([
                "epoch": .integer(action.host.epoch),
                "id": .string(action.host.id.rawValue),
                "link": .integer(action.host.link)
            ]),
            "iat": .integer(action.iat),
            "inc": .integer(action.inc),
            "messageId": .string(action.messageId.rawValue),
            "textSha256": .string(action.textSha256),
            "thread": .string(action.thread)
        ])
        let json = try CompanyWorkCanonicalJSON.serialize(value, requireASCII: true)
        return CompanyWorkCanonicalEnvelope(domain: CompanyWorkActionKind.reply.rawValue, canonicalJSON: json)
    }

    /// Exact preimage for `Deny` action ticket (§6.2).
    public static func denyPreimage(_ action: CompanyWorkDenyAction) throws -> CompanyWorkCanonicalEnvelope {
        guard action.exp == action.iat + CompanyWorkContract.ticketLifetimeSeconds else {
            throw CompanyWorkCanonicalError.invalidLifetime
        }
        guard action.client.keyPurpose == .identity else {
            throw CompanyWorkCanonicalError.invalidKeyPurpose
        }
        let value: CompanyWorkCanonicalValue = .object([
            "actionId": .string(action.actionId.rawValue),
            "cause": action.cause.map { .string($0.rawValue) } ?? .null,
            "cgen": .integer(action.cgen),
            "client": .object([
                "epoch": .integer(action.client.epoch),
                "id": .string(action.client.id.rawValue),
                "jkt": .string(action.client.jkt),
                "keyPurpose": .string(action.client.keyPurpose.rawValue)
            ]),
            "company": .string(action.company.rawValue),
            "designation": .object([
                "agen": .integer(action.designation.agen),
                "epoch": .integer(action.designation.epoch),
                "id": .string(action.designation.id.rawValue)
            ]),
            "env": .string(action.env.rawValue),
            "evidenceSha256": action.evidenceSha256.map { .string($0) } ?? .null,
            "exp": .integer(action.exp),
            "host": .object([
                "epoch": .integer(action.host.epoch),
                "id": .string(action.host.id.rawValue),
                "link": .integer(action.host.link)
            ]),
            "iat": .integer(action.iat),
            "inc": .integer(action.inc),
            "request": .string(action.request),
            "thread": .string(action.thread)
        ])
        let json = try CompanyWorkCanonicalJSON.serialize(value, requireASCII: true)
        return CompanyWorkCanonicalEnvelope(domain: CompanyWorkActionKind.deny.rawValue, canonicalJSON: json)
    }

    /// Rejects reserved (`AllowOnce`, `Answer`) and non-M1 (`Stop`) action kinds client-side
    /// before signing or transmitting any network request.
    public static func requireMobileM1Enabled(_ kind: CompanyWorkActionKind) throws {
        switch kind {
        case .reply, .deny:
            return
        case .allowOnce, .answer:
            throw CompanyWorkCanonicalError.reservedKindNotEnabled(kind)
        case .stop:
            throw CompanyWorkCanonicalError.actionUnsupportedOnMobile(kind)
        }
    }

    /// Vector-verification preimage builder for any `CompanyWorkActionKind` (including reserved
    /// kinds for golden-byte verification against `canonical-actions.vectors.json`).
    public static func vectorPreimage(kind: CompanyWorkActionKind,
                                      payloadJSON: [String: Any]) throws -> CompanyWorkCanonicalEnvelope {
        guard let iat = (payloadJSON["iat"] as? NSNumber)?.int64Value,
              let exp = (payloadJSON["exp"] as? NSNumber)?.int64Value,
              exp == iat + CompanyWorkContract.ticketLifetimeSeconds else {
            throw CompanyWorkCanonicalError.invalidLifetime
        }
        guard let client = payloadJSON["client"] as? [String: Any],
              let purposeRaw = client["keyPurpose"] as? String,
              purposeRaw == kind.requiredKeyPurpose.rawValue else {
            throw CompanyWorkCanonicalError.invalidKeyPurpose
        }
        let json = try CompanyWorkCanonicalJSON.serializeJSONObject(payloadJSON, requireASCII: true)
        return CompanyWorkCanonicalEnvelope(domain: kind.rawValue, canonicalJSON: json)
    }
}

// MARK: - Injectable P-256 P1363 Signer Seam & Verification

public struct CompanyWorkClientIdentity: Equatable, Hashable, Sendable {
    public let deviceID: NativeID
    public let enrollmentEpoch: Int64
    public let identityKeyID: String

    public init(deviceID: NativeID, enrollmentEpoch: Int64, identityKeyID: String) throws {
        guard enrollmentEpoch >= 1, enrollmentEpoch <= NativeAPI.maximumInteger else {
            throw ContractViolation.invalidValue
        }
        self.deviceID = deviceID
        self.enrollmentEpoch = enrollmentEpoch
        self.identityKeyID = try CompanyWorkWire.checkedKeyID(identityKeyID)
    }
}

/// Injectable signing seam for `atum.company-work/1` (`MintRequest`, `Reply`, `Deny`).
/// Returns raw 64-byte IEEE P1363 P-256 signatures encoded as 86-character unpadded base64url.
public protocol CompanyWorkSigner: Sendable {
    func clientIdentity() async throws -> CompanyWorkClientIdentity
    func signIdentity(preimage: Data, reason: String) async throws -> String
}

/// Ready-made adapter bridging RD-7's `PhoneApprovalKeyStore` (`PhoneApprovalKeys.swift`)
/// into `CompanyWorkSigner` without duplicating Secure Enclave key custody.
public final class PhoneApprovalCompanyWorkSigner: CompanyWorkSigner, @unchecked Sendable {
    private let deviceID: NativeID
    private let enrollmentEpoch: Int64
    private let keyStore: any PhoneApprovalKeyStore

    public init(deviceID: NativeID, enrollmentEpoch: Int64, keyStore: any PhoneApprovalKeyStore) throws {
        guard enrollmentEpoch >= 1, enrollmentEpoch <= NativeAPI.maximumInteger else {
            throw ContractViolation.invalidValue
        }
        self.deviceID = deviceID
        self.enrollmentEpoch = enrollmentEpoch
        self.keyStore = keyStore
    }

    public func clientIdentity() async throws -> CompanyWorkClientIdentity {
        let spki = try keyStore.publicKey(.identity)
        let keyID = PhoneEnrollment.keyID(spki: spki)
        return try CompanyWorkClientIdentity(
            deviceID: deviceID,
            enrollmentEpoch: enrollmentEpoch,
            identityKeyID: keyID
        )
    }

    public func signIdentity(preimage: Data, reason: String) async throws -> String {
        try Task.checkCancellation()
        let rawSignature: Data
        if let asyncKeyStore = keyStore as? any AsyncCancellablePhoneApprovalKeyStore {
            rawSignature = try await asyncKeyStore.signAsync(
                preimage,
                role: .identity,
                reason: reason,
                cancellation: PhoneApprovalCancellationHandle()
            )
        } else {
            rawSignature = try keyStore.sign(preimage, role: .identity, reason: reason)
        }
        try Task.checkCancellation()
        guard rawSignature.count == 64 else {
            throw CompanyWorkCanonicalError.invalidSignatureLength
        }
        return rawSignature.phoneBase64URL
    }
}

/// Active, verified phone-approval credentials resolved on demand for Company Work
/// (`MintRequest`, `Reply`, `Deny` — strictly `.identity` key only; Gate G-ACP holds
/// `AllowOnce` and `.approval` keys are never used here).
public struct CompanyWorkPhoneApprovalCredentials: @unchecked Sendable {
    public let deviceID: NativeID
    public let enrollmentEpoch: Int64
    public let keyStore: any PhoneApprovalKeyStore

    public init(deviceID: NativeID, enrollmentEpoch: Int64, keyStore: any PhoneApprovalKeyStore) {
        self.deviceID = deviceID
        self.enrollmentEpoch = enrollmentEpoch
        self.keyStore = keyStore
    }
}

/// Fail-closed live signer bridge for `CompanyWorkStore`. Resolves the current
/// account's verified phone-approval registration and Secure Enclave key store
/// on demand so account switches, sign-out, Space switches to Personal, or phone
/// approval revocation immediately stop signing with zero cached credentials.
public final class CompanyWorkLiveSigner: CompanyWorkSigner, @unchecked Sendable {
    public typealias CredentialsProvider = @MainActor @Sendable () async -> CompanyWorkPhoneApprovalCredentials?

    @MainActor public var credentialsProvider: CredentialsProvider

    public init(credentialsProvider: @escaping CredentialsProvider = { nil }) {
        self.credentialsProvider = credentialsProvider
    }

    private func currentSigner() async throws -> PhoneApprovalCompanyWorkSigner {
        try Task.checkCancellation()
        let credentials = await MainActor.run { credentialsProvider }
        guard let resolved = await credentials() else {
            throw CompanyWorkClientError.signerUnavailable
        }
        try Task.checkCancellation()
        if let secureEnclave = resolved.keyStore as? SecureEnclavePhoneKeyStore,
           !secureEnclave.exists(.identity) {
            throw CompanyWorkClientError.signerUnavailable
        }
        return try PhoneApprovalCompanyWorkSigner(
            deviceID: resolved.deviceID,
            enrollmentEpoch: resolved.enrollmentEpoch,
            keyStore: resolved.keyStore
        )
    }

    public func clientIdentity() async throws -> CompanyWorkClientIdentity {
        try await currentSigner().clientIdentity()
    }

    public func signIdentity(preimage: Data, reason: String) async throws -> String {
        try await currentSigner().signIdentity(preimage: preimage, reason: reason)
    }
}

/// Pure P-256 P1363 signature verification helper for contract and seam tests.
public enum CompanyWorkP256Verifier {
    public static func verify(signatureBase64URL: String,
                              preimage: Data,
                              spkiDERBase64URL: String) throws -> Bool {
        let spkiData = try CompanyWorkWire.decodeBase64URL(spkiDERBase64URL)
        let publicKey = try P256.Signing.PublicKey(derRepresentation: spkiData)
        return try verify(signatureBase64URL: signatureBase64URL, preimage: preimage, publicKey: publicKey)
    }

    public static func verify(signatureBase64URL: String,
                              preimage: Data,
                              jwk: CompanyWorkECP256JWK) throws -> Bool {
        let x = try CompanyWorkWire.decodeBase64URL(jwk.x)
        let y = try CompanyWorkWire.decodeBase64URL(jwk.y)
        guard x.count == 32, y.count == 32 else { throw ContractViolation.invalidValue }
        var x963 = Data([0x04])
        x963.append(x)
        x963.append(y)
        let publicKey = try P256.Signing.PublicKey(x963Representation: x963)
        return try verify(signatureBase64URL: signatureBase64URL, preimage: preimage, publicKey: publicKey)
    }

    public static func verify(signatureBase64URL: String,
                              preimage: Data,
                              publicKey: P256.Signing.PublicKey) throws -> Bool {
        let raw = try CompanyWorkWire.decodeBase64URL(signatureBase64URL)
        guard raw.count == 64 else { throw CompanyWorkCanonicalError.invalidSignatureLength }
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: raw)
        return publicKey.isValidSignature(signature, for: preimage)
    }
}
