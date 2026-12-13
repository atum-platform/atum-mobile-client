import CryptoKit
import Foundation

// MARK: - Signed-Bytes Domains & Canonical JSON

public enum MobileWorkSignedDomain: String, CaseIterable, Sendable {
    case registerPhone = "RegisterPhone"
    case mintRequest = "MintRequest"
    case hostStatement = "HostStatement"
    case projectAttestation = "ProjectAttestation"
    case reply = "Reply"
    case answer = "Answer"
    case decision = "Decision"
}

public enum MobileWorkCryptoFailure: Error, Equatable, Sendable {
    case invalidBase64URL
    case invalidPublicKey
    case invalidSignature
    case invalidUUID
    case invalidEvidence
    case evidenceDigestMismatch
    case evidenceRequiredForAllowOnce
    case invalidReplyLength
    case invalidAnswer(String)
    case answerUnsupported
    case invalidAssertion(MobileWorkAssertionRejection)
}

public enum MobileWorkAssertionRejection: String, Equatable, Sendable {
    case malformedToken = "malformed_token"
    case invalidHeader = "invalid_header"
    case unknownKey = "unknown_key"
    case invalidSignature = "invalid_signature"
    case invalidClaims = "invalid_claims"
    case wrongPurpose = "wrong_purpose"
    case wrongOwner = "wrong_owner"
    case wrongPhoneKey = "wrong_phone_key"
    case wrongPhoneEpoch = "wrong_phone_epoch"
    case wrongMac = "wrong_mac"
    case wrongMacEpoch = "wrong_mac_epoch"
    case wrongMacRoute = "wrong_mac_route"
    case wrongEnvironment = "wrong_environment"
    case wrongGrantGen = "wrong_grant_gen"
    case wrongClsGen = "wrong_cls_gen"
    case wrongIssuer = "wrong_issuer"
    case expired = "expired"
    case notYetValid = "not_yet_valid"
}

public enum MobileWorkCrypto {
    public static let domainPrefix = "atum.work-phone.v1"

    /// Strict unpadded base64url decoding matching `PhoneEnrollment.decodeBase64URL`.
    public static func decodeBase64URL(_ value: String) throws -> Data {
        do { return try PhoneEnrollment.decodeBase64URL(value) }
        catch { throw MobileWorkCryptoFailure.invalidBase64URL }
    }

    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Reuses `PhoneEnrollment.keyID(spki:)` (`base64url(SHA-256(spki))`).
    public static func keyID(spki: Data) -> String {
        PhoneEnrollment.keyID(spki: spki)
    }

    /// Encodes a JSON object with recursively sorted keys, compact UTF-8, and unescaped slashes.
    public static func sortedKeyJSON(_ object: Any) throws -> Data {
        guard JSONSerialization.isValidJSONObject(object) else {
            throw MobileWorkCryptoFailure.invalidEvidence
        }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// Builds exact UTF-8 signed bytes: `"atum.work-phone.v1\0<Domain>\0" + sortedKeyJSON(payload)`.
    public static func signedBytes(domain: MobileWorkSignedDomain, payloadObject: Any) throws -> Data {
        let header = Data("\(domainPrefix)\0\(domain.rawValue)\0".utf8)
        return header + (try sortedKeyJSON(payloadObject))
    }

    public static func signedBytes<T: Encodable>(domain: MobileWorkSignedDomain, payload: T) throws -> Data {
        let encoded = try JSONEncoder().encode(payload)
        let object = try JSONSerialization.jsonObject(with: encoded)
        return try signedBytes(domain: domain, payloadObject: object)
    }

    // MARK: - P-256 Verification (DER SPKI + IEEE P1363 raw 64-byte signature)

    public static func verifyP256(signatureB64u: String, over message: Data, spkiB64u: String) throws -> Bool {
        let spki = try decodeBase64URL(spkiB64u)
        let sig = try decodeBase64URL(signatureB64u)
        guard sig.count == 64 else { return false }
        let publicKey: P256.Signing.PublicKey
        do { publicKey = try P256.Signing.PublicKey(derRepresentation: spki) }
        catch { throw MobileWorkCryptoFailure.invalidPublicKey }
        guard publicKey.derRepresentation == spki else { throw MobileWorkCryptoFailure.invalidPublicKey }
        let ecdsa: P256.Signing.ECDSASignature
        do { ecdsa = try P256.Signing.ECDSASignature(rawRepresentation: sig) }
        catch { return false }
        return publicKey.isValidSignature(ecdsa, for: message)
    }

    // MARK: - Ed25519 Verification (SPKI DER / PEM / JWK `x`)

    private static let ed25519SPKIPrefix = Data([
        0x30, 0x2a, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x03, 0x21, 0x00,
    ])

    public static func ed25519PublicKey(spki: Data) throws -> Curve25519.Signing.PublicKey {
        guard spki.count == 44, spki.prefix(12) == ed25519SPKIPrefix else {
            throw MobileWorkCryptoFailure.invalidPublicKey
        }
        do { return try Curve25519.Signing.PublicKey(rawRepresentation: spki.dropFirst(12)) }
        catch { throw MobileWorkCryptoFailure.invalidPublicKey }
    }

    public static func ed25519PublicKey(pem: String) throws -> Curve25519.Signing.PublicKey {
        let lines = pem
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard lines.first == "-----BEGIN PUBLIC KEY-----",
              lines.last == "-----END PUBLIC KEY-----",
              lines.count >= 3 else {
            throw MobileWorkCryptoFailure.invalidPublicKey
        }
        let body = lines.dropFirst().dropLast().joined()
        guard let der = Data(base64Encoded: body) else {
            throw MobileWorkCryptoFailure.invalidPublicKey
        }
        return try ed25519PublicKey(spki: der)
    }

    /// Verifies `HostStatement.environmentSig` (Ed25519 over `SHA-256(signedBytes)`).
    public static func verifyHostStatementEnvironmentSig(
        signatureB64u: String,
        overSignedBytes signedBytes: Data,
        environmentKeyPem: String
    ) throws -> Bool {
        let sig = try decodeBase64URL(signatureB64u)
        guard sig.count == 64 else { return false }
        let key = try ed25519PublicKey(pem: environmentKeyPem)
        let digest = Data(SHA256.hash(data: signedBytes))
        return key.isValidSignature(sig, for: digest)
    }

    // MARK: - Pairing Code (`uint32_be(SHA-256(...)[0..4]) mod 1_000_000`)

    public static func formatPairingCode(uint32Be: UInt32) -> String {
        let mod = uint32Be % MobileWorkContract.pairingCodeModulus
        return String(format: "%06u", mod)
    }

    public static func pairingCode(
        phoneIdentitySPKI: Data,
        phoneApprovalSPKI: Data,
        macIdentitySPKI: Data,
        deviceServiceID: NativeID,
        enrollmentEpoch: UInt32
    ) throws -> (code: String, digestHex: String, uint32Be: UInt32) {
        guard let uuid = UUID(uuidString: deviceServiceID.rawValue) else {
            throw MobileWorkCryptoFailure.invalidUUID
        }
        let uuidBytes = withUnsafeBytes(of: uuid.uuid) { Data($0) }
        var epochBE = enrollmentEpoch.bigEndian
        let epochBytes = withUnsafeBytes(of: &epochBE) { Data($0) }
        var preimage = Data("\(domainPrefix)\0PairingCode\0".utf8)
        preimage.append(phoneIdentitySPKI)
        preimage.append(phoneApprovalSPKI)
        preimage.append(macIdentitySPKI)
        preimage.append(uuidBytes)
        preimage.append(epochBytes)
        let digest = Data(SHA256.hash(data: preimage))
        let u32: UInt32 = (UInt32(digest[0]) << 24)
            | (UInt32(digest[1]) << 16)
            | (UInt32(digest[2]) << 8)
            | UInt32(digest[3])
        return (formatPairingCode(uint32Be: u32), sha256Hex(preimage), u32)
    }

    public static func pairingCode(
        phoneIdentitySPKIB64u: String,
        phoneApprovalSPKIB64u: String,
        macIdentitySPKIB64u: String,
        deviceServiceID: NativeID,
        enrollmentEpoch: UInt32
    ) throws -> (code: String, digestHex: String, uint32Be: UInt32) {
        try pairingCode(
            phoneIdentitySPKI: try decodeBase64URL(phoneIdentitySPKIB64u),
            phoneApprovalSPKI: try decodeBase64URL(phoneApprovalSPKIB64u),
            macIdentitySPKI: try decodeBase64URL(macIdentitySPKIB64u),
            deviceServiceID: deviceServiceID,
            enrollmentEpoch: enrollmentEpoch
        )
    }

    // MARK: - Phone Signing Helpers (Reusing `PhoneApprovalKeyStore`)

    public static func signRegistration(
        phoneID: NativeID,
        displayName: String,
        epoch: Int64,
        issuedAtMs: Int64,
        keys: PhoneApprovalKeyStore,
        rotatingFrom previous: PhoneApprovalKeyStore? = nil,
        reason: String
    ) throws -> MobileWorkPhoneRegisterRequest {
        let identityKey = try keys.publicKey(.identity).phoneBase64URL
        let approvalKey = try keys.publicKey(.approval).phoneBase64URL
        let previousKid: String?
        if let previous {
            previousKid = keyID(spki: try previous.publicKey(.approval))
        } else {
            previousKid = nil
        }
        let body = MobileWorkPhoneRegisterBody(
            phoneId: phoneID,
            displayName: displayName,
            identityKey: identityKey,
            approvalKey: approvalKey,
            epoch: epoch,
            issuedAt: issuedAtMs,
            previousApprovalKid: previousKid
        )
        let bytes = try signedBytes(domain: .registerPhone, payload: body)
        let idSig = try keys.sign(bytes, role: .identity, reason: reason).phoneBase64URL
        let appSig = try keys.sign(bytes, role: .approval, reason: reason).phoneBase64URL
        let prevSig = try previous?.sign(bytes, role: .approval, reason: reason).phoneBase64URL
        return MobileWorkPhoneRegisterRequest(
            body: body,
            sigs: MobileWorkPhoneRegisterSignatures(identity: idSig, approval: appSig, previousApproval: prevSig)
        )
    }

    public static func signMintRequest(
        phoneID: NativeID,
        deviceServiceID: NativeID,
        purpose: MobileWorkPurpose,
        iat: Int64,
        nonce: String,
        keys: PhoneApprovalKeyStore,
        reason: String = ""
    ) throws -> MobileWorkMintRequest {
        let payload: [String: Any] = [
            "deviceServiceId": deviceServiceID.rawValue,
            "iat": iat,
            "nonce": nonce,
            "phoneId": phoneID.rawValue,
            "purpose": purpose.rawValue,
        ]
        let bytes = try signedBytes(domain: .mintRequest, payloadObject: payload)
        let sig = try keys.sign(bytes, role: .identity, reason: reason).phoneBase64URL
        return MobileWorkMintRequest(deviceServiceId: deviceServiceID, purpose: purpose, iat: iat, nonce: nonce, sig: sig)
    }

    public static func signReply(
        owner: NativeID,
        mac: MobileWorkMacRef,
        env: NativeID,
        phone: MobileWorkPhoneRef,
        thread: String,
        messageID: NativeID,
        text: String,
        iat: Int64,
        keys: PhoneApprovalKeyStore,
        reason: String = ""
    ) throws -> MobileWorkReplyRequest {
        let utf8 = Data(text.utf8)
        guard !utf8.isEmpty, utf8.count <= MobileWorkContract.replyTextMaxUTF8Bytes else {
            throw MobileWorkCryptoFailure.invalidReplyLength
        }
        let envelope = MobileWorkReplyEnvelope(
            owner: owner, mac: mac, env: env, phone: phone,
            thread: thread, messageId: messageID, textSha256: sha256Hex(utf8), iat: iat
        )
        let bytes = try signedBytes(domain: .reply, payload: envelope)
        let sig = try keys.sign(bytes, role: .identity, reason: reason).phoneBase64URL
        return MobileWorkReplyRequest(envelope: envelope, sig: sig, text: text)
    }

    /// Signs an answer request and returns both the typed request and exact wire JSON bytes
    /// whose `answers` member matches `envelope.answersSha256` byte-for-byte.
    public static func signAnswer(
        owner: NativeID,
        mac: MobileWorkMacRef,
        env: NativeID,
        phone: MobileWorkPhoneRef,
        thread: String,
        requestID: String,
        answers: [String: MobileWorkQuestionAnswerValue],
        keyOrder: [String]? = nil,
        iat: Int64,
        keys: PhoneApprovalKeyStore,
        reason: String = ""
    ) throws -> (request: MobileWorkAnswerRequest, rawAnswersJSON: Data, wireBody: Data) {
        guard (1...16).contains(answers.count) else {
            throw MobileWorkCryptoFailure.invalidAnswer("empty_or_oversize")
        }
        let rawAnswers = try MobileWorkAnswerBuilder.encodeCanonicalAnswersJSON(answers, keyOrder: keyOrder)
        let envelope = MobileWorkAnswerEnvelope(
            owner: owner, mac: mac, env: env, phone: phone,
            thread: thread, request: requestID,
            answersSha256: sha256Hex(rawAnswers), iat: iat
        )
        let bytes = try signedBytes(domain: .answer, payload: envelope)
        let sig = try keys.sign(bytes, role: .identity, reason: reason).phoneBase64URL
        let envelopeJSON = try sortedKeyJSON(try JSONSerialization.jsonObject(with: JSONEncoder().encode(envelope)))
        var wire = Data("{\"envelope\":".utf8)
        wire.append(envelopeJSON)
        wire.append(Data(",\"sig\":".utf8))
        wire.append(Data(MobileWorkJSONEscaping.quote(sig).utf8))
        wire.append(Data(",\"answers\":".utf8))
        wire.append(rawAnswers)
        wire.append(Data("}".utf8))
        let typed = MobileWorkAnswerRequest(envelope: envelope, sig: sig, answers: answers)
        return (typed, rawAnswers, wire)
    }

    /// Signs a decision request using the **approval key** (user presence) for `allow_once`
    /// and the **identity key** for `deny` (including `prompt_cancelled`).
    public static func signDecision(
        owner: NativeID,
        mac: MobileWorkMacRef,
        env: NativeID,
        phone: MobileWorkPhoneRef,
        thread: String,
        requestID: String,
        challenge: String,
        evidenceSha256: String?,
        decision: MobileWorkDecision,
        cause: MobileWorkDecisionCause?,
        iat: Int64,
        exp: Int64,
        keys: PhoneApprovalKeyStore,
        userPresenceReason: String
    ) throws -> MobileWorkDecisionRequest {
        if decision == .allowOnce {
            guard evidenceSha256 != nil else { throw MobileWorkCryptoFailure.evidenceRequiredForAllowOnce }
            guard cause != .promptCancelled else { throw MobileWorkCryptoFailure.invalidSignature }
        }
        guard exp > iat, exp - iat <= MobileWorkContract.challengeTTLSeconds else {
            throw MobileWorkCryptoFailure.invalidSignature
        }
        let envelope = MobileWorkDecisionEnvelope(
            owner: owner, mac: mac, env: env, phone: phone,
            thread: thread, request: requestID, challenge: challenge,
            evidenceSha256: evidenceSha256, decision: decision, cause: cause,
            iat: iat, exp: exp
        )
        let bytes = try signedBytes(domain: .decision, payload: envelope)
        let role: PhoneKeyRole = (decision == .allowOnce) ? .approval : .identity
        let sig = try keys.sign(bytes, role: role, reason: userPresenceReason).phoneBase64URL
        return MobileWorkDecisionRequest(envelope: envelope, sig: sig)
    }

    /// Asynchronously signs a decision request, running prompt-backed approval signing off
    /// the main actor with a cancellable `PhoneApprovalCancellationHandle` so background/offline
    /// invalidation can immediately cancel an active system prompt.
    public static func signDecisionAsync(
        owner: NativeID,
        mac: MobileWorkMacRef,
        env: NativeID,
        phone: MobileWorkPhoneRef,
        thread: String,
        requestID: String,
        challenge: String,
        evidenceSha256: String?,
        decision: MobileWorkDecision,
        cause: MobileWorkDecisionCause?,
        iat: Int64,
        exp: Int64,
        keys: any AsyncCancellablePhoneApprovalKeyStore,
        userPresenceReason: String,
        cancellation: PhoneApprovalCancellationHandle = PhoneApprovalCancellationHandle()
    ) async throws -> MobileWorkDecisionRequest {
        if decision == .allowOnce {
            guard evidenceSha256 != nil else { throw MobileWorkCryptoFailure.evidenceRequiredForAllowOnce }
            guard cause != .promptCancelled else { throw MobileWorkCryptoFailure.invalidSignature }
        }
        guard exp > iat, exp - iat <= MobileWorkContract.challengeTTLSeconds else {
            throw MobileWorkCryptoFailure.invalidSignature
        }
        let envelope = MobileWorkDecisionEnvelope(
            owner: owner, mac: mac, env: env, phone: phone,
            thread: thread, request: requestID, challenge: challenge,
            evidenceSha256: evidenceSha256, decision: decision, cause: cause,
            iat: iat, exp: exp
        )
        let bytes = try signedBytes(domain: .decision, payload: envelope)
        let role: PhoneKeyRole = (decision == .allowOnce) ? .approval : .identity
        let sigData = try await keys.signAsync(
            bytes, role: role, reason: userPresenceReason, cancellation: cancellation
        )
        return MobileWorkDecisionRequest(envelope: envelope, sig: sigData.phoneBase64URL)
    }
}

/// Bridges legacy synchronous `PhoneApprovalKeyStore` conformances into `AsyncCancellablePhoneApprovalKeyStore`
/// while still running prompt-backed `.approval` signing off the main actor.
final class LegacyAsyncPhoneKeyStoreAdapter: AsyncCancellablePhoneApprovalKeyStore, @unchecked Sendable {
    private let wrapped: any PhoneApprovalKeyStore
    init(_ wrapped: any PhoneApprovalKeyStore) { self.wrapped = wrapped }

    func create(_ role: PhoneKeyRole) throws { try wrapped.create(role) }
    func publicKey(_ role: PhoneKeyRole) throws -> Data { try wrapped.publicKey(role) }
    func sign(_ bytes: Data, role: PhoneKeyRole, reason: String) throws -> Data {
        try wrapped.sign(bytes, role: role, reason: reason)
    }
    func remove(_ role: PhoneKeyRole) throws { try wrapped.remove(role) }

    func signAsync(
        _ bytes: Data,
        role: PhoneKeyRole,
        reason: String,
        cancellation: PhoneApprovalCancellationHandle
    ) async throws -> Data {
        if role == .approval {
            return try await withTaskCancellationHandler {
                try await Task.detached(priority: .userInitiated) {
                    if cancellation.isCancelled { throw PhoneApprovalFailure.cancelled }
                    let raw = try self.wrapped.sign(bytes, role: role, reason: reason)
                    if cancellation.isCancelled { throw PhoneApprovalFailure.cancelled }
                    return raw
                }.value
            } onCancel: {
                cancellation.cancel()
            }
        }
        if cancellation.isCancelled { throw PhoneApprovalFailure.cancelled }
        return try wrapped.sign(bytes, role: role, reason: reason)
    }
}

// MARK: - Assertion Conformance Verifier (`atum-work-phone+jwt`)

public struct MobileWorkAssertionExpectation: Equatable, Sendable {
    public let issuer: String
    public let owner: NativeID
    public let purpose: MobileWorkPurpose
    public let mac: MobileWorkMacRef
    public let env: NativeID
    public let phone: MobileWorkPhoneRef
    public let phoneIdentityKeyID: String
    public let grantGen: Int64
    public let clsGen: Int64

    public init(issuer: String, owner: NativeID, purpose: MobileWorkPurpose, mac: MobileWorkMacRef,
                env: NativeID, phone: MobileWorkPhoneRef, phoneIdentityKeyID: String,
                grantGen: Int64, clsGen: Int64) {
        self.issuer = issuer
        self.owner = owner
        self.purpose = purpose
        self.mac = mac
        self.env = env
        self.phone = phone
        self.phoneIdentityKeyID = phoneIdentityKeyID
        self.grantGen = grantGen
        self.clsGen = clsGen
    }
}

public enum MobileWorkAssertionVerifier {
    /// Verifies compact EdDSA JWT signature against `jwks`, decodes header & claims strictly,
    /// and validates clock bounds (with optional expectation check).
    public static func verify(
        jwt: String,
        jwks: MobileWorkJWKSResponse,
        nowSeconds: Int64,
        expectation: MobileWorkAssertionExpectation? = nil
    ) throws -> MobileWorkAssertionClaims {
        let parts = jwt.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3,
              let headerData = try? MobileWorkCrypto.decodeBase64URL(parts[0]),
              let claimsData = try? MobileWorkCrypto.decodeBase64URL(parts[1]),
              let sigData = try? MobileWorkCrypto.decodeBase64URL(parts[2]),
              sigData.count == 64 else {
            throw MobileWorkCryptoFailure.invalidAssertion(.malformedToken)
        }
        let header: MobileWorkAssertionHeader
        do { header = try MobileWorkAssertionHeader.decode(headerData) }
        catch { throw MobileWorkCryptoFailure.invalidAssertion(.invalidHeader) }

        let matching = jwks.keys.filter { $0.kid == header.kid }
        guard matching.count == 1,
              let rawPub = try? MobileWorkCrypto.decodeBase64URL(matching[0].x),
              let pubKey = try? Curve25519.Signing.PublicKey(rawRepresentation: rawPub) else {
            throw MobileWorkCryptoFailure.invalidAssertion(.unknownKey)
        }
        let signingInput = Data((parts[0] + "." + parts[1]).utf8)
        guard pubKey.isValidSignature(sigData, for: signingInput) else {
            throw MobileWorkCryptoFailure.invalidAssertion(.invalidSignature)
        }

        let claims: MobileWorkAssertionClaims
        do { claims = try MobileWorkAssertionClaims.decode(claimsData) }
        catch { throw MobileWorkCryptoFailure.invalidAssertion(.invalidClaims) }

        try validate(header: header, claims: claims, nowSeconds: nowSeconds, expectation: expectation)
        return claims
    }

    /// Validates decoded header and claims against clock skew (30 s) and expected binding.
    public static func validate(
        header: MobileWorkAssertionHeader,
        claims: MobileWorkAssertionClaims,
        nowSeconds: Int64,
        expectation: MobileWorkAssertionExpectation?
    ) throws {
        guard header.alg == "EdDSA", header.typ == MobileWorkContract.assertionType else {
            throw MobileWorkCryptoFailure.invalidAssertion(.invalidHeader)
        }
        let skew = MobileWorkContract.clockSkewToleranceSeconds
        if nowSeconds > claims.exp + skew {
            throw MobileWorkCryptoFailure.invalidAssertion(.expired)
        }
        if nowSeconds + skew < claims.iat {
            throw MobileWorkCryptoFailure.invalidAssertion(.notYetValid)
        }
        guard let exp = expectation else { return }
        if claims.iss != exp.issuer { throw MobileWorkCryptoFailure.invalidAssertion(.wrongIssuer) }
        if claims.sub != exp.owner { throw MobileWorkCryptoFailure.invalidAssertion(.wrongOwner) }
        if claims.purpose != exp.purpose { throw MobileWorkCryptoFailure.invalidAssertion(.wrongPurpose) }
        if claims.mac.id != exp.mac.id { throw MobileWorkCryptoFailure.invalidAssertion(.wrongMac) }
        if claims.mac.epoch != exp.mac.epoch { throw MobileWorkCryptoFailure.invalidAssertion(.wrongMacEpoch) }
        if claims.mac.route != exp.mac.route { throw MobileWorkCryptoFailure.invalidAssertion(.wrongMacRoute) }
        if claims.env != exp.env { throw MobileWorkCryptoFailure.invalidAssertion(.wrongEnvironment) }
        if claims.phone.id != exp.phone.id { throw MobileWorkCryptoFailure.invalidAssertion(.wrongPhoneKey) }
        if claims.phone.epoch != exp.phone.epoch { throw MobileWorkCryptoFailure.invalidAssertion(.wrongPhoneEpoch) }
        if claims.cnf.jkt != exp.phoneIdentityKeyID { throw MobileWorkCryptoFailure.invalidAssertion(.wrongPhoneKey) }
        if claims.grantGen != exp.grantGen { throw MobileWorkCryptoFailure.invalidAssertion(.wrongGrantGen) }
        if claims.clsGen != exp.clsGen { throw MobileWorkCryptoFailure.invalidAssertion(.wrongClsGen) }
    }
}

// MARK: - Exact Approval Evidence (`work-phone/v1` §6.6)

public struct MobileWorkApprovalEvidence: Equatable, Sendable {
    public enum Provider: String, Decodable, Equatable, Sendable { case codex, claude }
    public enum Form: String, Decodable, Equatable, Sendable { case line, argv }

    public let version: Int
    public let request: String
    public let provider: Provider
    public let form: Form
    public let line: String?
    public let argv: [String]?
    public let cwd: String?
    public let timeoutMs: Int64?
    public let background: Bool?
    public let reason: String?
    public let canonicalBytes: Data
    public let sha256: String

    /// Decodes wire evidence (`canonicalB64` + `sha256`), verifies exact SHA-256 over the decoded bytes,
    /// ensures valid UTF-8, and parses fields without trimming or Unicode normalization.
    public static func decodeAndVerify(wire: MobileWorkEvidenceWire) throws -> MobileWorkApprovalEvidence {
        let decoded = try MobileWorkCrypto.decodeBase64URL(wire.canonicalB64)
        let actualSha = MobileWorkCrypto.sha256Hex(decoded)
        guard actualSha == wire.sha256 else {
            throw MobileWorkCryptoFailure.evidenceDigestMismatch
        }
        guard String(data: decoded, encoding: .utf8) != nil else {
            throw MobileWorkCryptoFailure.invalidEvidence
        }
        let parsed: RawEvidence
        do { parsed = try NativeAPI.decode(RawEvidence.self, from: decoded) }
        catch { throw MobileWorkCryptoFailure.invalidEvidence }
        guard parsed.v == 1 else { throw MobileWorkCryptoFailure.invalidEvidence }
        switch parsed.form {
        case .line:
            guard let line = parsed.line, !line.isEmpty, parsed.argv == nil else {
                throw MobileWorkCryptoFailure.invalidEvidence
            }
        case .argv:
            guard let argv = parsed.argv, !argv.isEmpty, parsed.line == nil else {
                throw MobileWorkCryptoFailure.invalidEvidence
            }
        }
        let rebuilt = buildCanonicalUTF8(
            request: parsed.request, provider: parsed.provider, form: parsed.form,
            line: parsed.line, argv: parsed.argv, cwd: parsed.cwd,
            timeoutMs: parsed.timeoutMs, background: parsed.background, reason: parsed.reason
        )
        guard rebuilt == decoded else {
            throw MobileWorkCryptoFailure.invalidEvidence
        }
        return MobileWorkApprovalEvidence(
            version: parsed.v,
            request: parsed.request,
            provider: parsed.provider,
            form: parsed.form,
            line: parsed.line,
            argv: parsed.argv,
            cwd: parsed.cwd,
            timeoutMs: parsed.timeoutMs,
            background: parsed.background,
            reason: parsed.reason,
            canonicalBytes: decoded,
            sha256: actualSha
        )
    }

    public enum ProvenCallbackInput: Equatable, Sendable {
        case codexModern(request: String, kind: String?, command: String?, cwd: String?,
                         reason: String?, hasNetworkApprovalContext: Bool)
        case codexLegacy(request: String, command: [String], cwd: String?, reason: String?)
        case claudeTool(request: String, toolName: String, cwd: String?, toolInputKeys: Set<String>,
                        command: String?, description: String?, timeoutMs: Int64?, runInBackground: Bool?)
    }

    /// Canonicalizes one of the three proven command callbacks; returns `nil` for unproven (Deny-only) callbacks.
    public static func canonicalize(_ input: ProvenCallbackInput) -> MobileWorkApprovalEvidence? {
        let allowedClaudeKeys: Set<String> = ["command", "description", "timeout", "run_in_background"]
        let req: String
        let provider: Provider
        let form: Form
        let line: String?
        let argv: [String]?
        let cwd: String?
        let timeoutMs: Int64?
        let background: Bool?
        let reason: String?

        switch input {
        case let .codexModern(request, kind, command, rawCwd, rawReason, hasNetwork):
            guard !hasNetwork, (kind == nil || kind == "command"),
                  let cmd = command, !cmd.isEmpty else { return nil }
            req = request; provider = .codex; form = .line
            line = cmd; argv = nil; cwd = rawCwd; timeoutMs = nil; background = nil; reason = rawReason
        case let .codexLegacy(request, command, rawCwd, rawReason):
            guard !command.isEmpty else { return nil }
            req = request; provider = .codex; form = .argv
            line = nil; argv = command; cwd = rawCwd; timeoutMs = nil; background = nil; reason = rawReason
        case let .claudeTool(request, toolName, rawCwd, keys, command, description, timeout, bg):
            guard toolName == "bash", keys.isSubset(of: allowedClaudeKeys),
                  let cmd = command, !cmd.isEmpty else { return nil }
            req = request; provider = .claude; form = .line
            line = cmd; argv = nil; cwd = rawCwd; timeoutMs = timeout; background = bg; reason = description
        }

        let bytes = buildCanonicalUTF8(
            request: req, provider: provider, form: form, line: line, argv: argv,
            cwd: cwd, timeoutMs: timeoutMs, background: background, reason: reason
        )
        return MobileWorkApprovalEvidence(
            version: 1, request: req, provider: provider, form: form,
            line: line, argv: argv, cwd: cwd, timeoutMs: timeoutMs,
            background: background, reason: reason,
            canonicalBytes: bytes, sha256: MobileWorkCrypto.sha256Hex(bytes)
        )
    }

    /// Fixed-order, compact, un-normalized canonical JSON bytes matching §6.6.
    static func buildCanonicalUTF8(
        request: String, provider: Provider, form: Form,
        line: String?, argv: [String]?, cwd: String?,
        timeoutMs: Int64?, background: Bool?, reason: String?
    ) -> Data {
        func optString(_ value: String?) -> String {
            value.map(MobileWorkJSONEscaping.quote) ?? "null"
        }
        func optArray(_ value: [String]?) -> String {
            guard let value else { return "null" }
            return "[" + value.map(MobileWorkJSONEscaping.quote).joined(separator: ",") + "]"
        }
        func optInt(_ value: Int64?) -> String {
            value.map(String.init) ?? "null"
        }
        func optBool(_ value: Bool?) -> String {
            guard let value else { return "null" }
            return value ? "true" : "false"
        }
        let json = "{"
            + "\"v\":1,"
            + "\"request\":\(MobileWorkJSONEscaping.quote(request)),"
            + "\"provider\":\(MobileWorkJSONEscaping.quote(provider.rawValue)),"
            + "\"form\":\(MobileWorkJSONEscaping.quote(form.rawValue)),"
            + "\"line\":\(optString(line)),"
            + "\"argv\":\(optArray(argv)),"
            + "\"cwd\":\(optString(cwd)),"
            + "\"timeoutMs\":\(optInt(timeoutMs)),"
            + "\"background\":\(optBool(background)),"
            + "\"reason\":\(optString(reason))"
            + "}"
        return Data(json.utf8)
    }

    private struct RawEvidence: Decodable {
        let v: Int
        let request: String
        let provider: Provider
        let form: Form
        let line: String?
        let argv: [String]?
        let cwd: String?
        let timeoutMs: Int64?
        let background: Bool?
        let reason: String?

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Field.self)
            try c.closed(["v", "request", "provider", "form", "line", "argv", "cwd", "timeoutMs", "background", "reason"])
            let rawV = try c.integer("v", minimum: 1)
            guard let intV = Int(exactly: rawV) else { throw ContractViolation.invalidValue }
            v = intV
            request = try MobileWorkWireCheck.opaqueID(c, "request")
            provider = try c.value("provider")
            form = try c.value("form")
            line = try c.nullable("line")
            argv = try c.nullable("argv")
            cwd = try c.nullable("cwd")
            timeoutMs = try c.nullableInteger("timeoutMs", minimum: 0)
            background = try c.nullable("background")
            reason = try c.nullable("reason")
        }
    }
}

// MARK: - Question Answer Builder & Exact-Byte Serialization (`A-9`, `D-8`)

public struct MobileWorkQuestionSpec: Equatable, Sendable {
    public struct Option: Equatable, Sendable {
        public let label: String
        public let value: String?

        public init(label: String, value: String? = nil) {
            self.label = label
            self.value = value
        }
    }

    public let id: String
    public let multiSelect: Bool
    public let required: Bool
    public let allowCustomAnswer: Bool?
    public let options: [Option]

    public var effectiveAllowCustom: Bool { allowCustomAnswer != false }

    public init(id: String, multiSelect: Bool, required: Bool, allowCustomAnswer: Bool? = nil, options: [Option]) {
        self.id = id
        self.multiSelect = multiSelect
        self.required = required
        self.allowCustomAnswer = allowCustomAnswer
        self.options = options
    }
}

public struct MobileWorkAnswerDraft: Equatable, Sendable {
    public let selectedOptionValues: [String]
    public let customAnswer: String

    public init(selectedOptionValues: [String], customAnswer: String) {
        self.selectedOptionValues = selectedOptionValues
        self.customAnswer = customAnswer
    }
}

public enum MobileWorkAnswerBuilder {
    /// Deterministic compact JSON serializer for `answers` preserving explicit key order
    /// (or sorted keys when `keyOrder` is nil) so `answersSha256` matches the wire body byte-for-byte.
    public static func encodeCanonicalAnswersJSON(
        _ answers: [String: MobileWorkQuestionAnswerValue],
        keyOrder: [String]? = nil
    ) throws -> Data {
        let keys: [String]
        if let keyOrder {
            guard Set(keyOrder) == Set(answers.keys), keyOrder.count == answers.count else {
                throw MobileWorkCryptoFailure.invalidAnswer("key_order_mismatch")
            }
            keys = keyOrder
        } else {
            keys = answers.keys.sorted()
        }
        var parts: [String] = []
        parts.reserveCapacity(keys.count)
        for key in keys {
            guard let value = answers[key] else { continue }
            let encodedVal: String
            switch value {
            case let .selected(indices):
                encodedVal = "{\"selected\":[\(indices.map(String.init).joined(separator: ","))]}"
            case let .custom(text):
                encodedVal = "{\"custom\":\(MobileWorkJSONEscaping.quote(text))}"
            case .skipped:
                encodedVal = "{\"skipped\":true}"
            }
            parts.append("\(MobileWorkJSONEscaping.quote(key)):\(encodedVal)")
        }
        return Data(("{" + parts.joined(separator: ",") + "}").utf8)
    }

    /// Validates `answers` against question specs & live capability, returning native drafts
    /// preserving selection tap order and `option.value ?? option.label` (`A-9`, `D-8`).
    public static func buildDrafts(
        questions: [MobileWorkQuestionSpec],
        answers: [String: MobileWorkQuestionAnswerValue],
        phoneAnswerable: Bool = true,
        responseCapability: String = "live"
    ) throws -> [String: MobileWorkAnswerDraft] {
        guard phoneAnswerable, responseCapability == "live" else {
            throw MobileWorkCryptoFailure.answerUnsupported
        }
        let specByID = Dictionary(uniqueKeysWithValues: questions.map { ($0.id, $0) })
        var drafts: [String: MobileWorkAnswerDraft] = [:]
        for (questionID, answer) in answers {
            guard let spec = specByID[questionID] else {
                throw MobileWorkCryptoFailure.invalidAnswer("unknown_question")
            }
            switch answer {
            case let .selected(indices):
                guard !indices.isEmpty, Set(indices).count == indices.count else {
                    throw MobileWorkCryptoFailure.invalidAnswer("duplicate_or_empty_selection")
                }
                if !spec.multiSelect, indices.count > 1 {
                    throw MobileWorkCryptoFailure.invalidAnswer("single_select_multiple")
                }
                var values: [String] = []
                values.reserveCapacity(indices.count)
                for idx in indices {
                    guard spec.options.indices.contains(idx) else {
                        throw MobileWorkCryptoFailure.invalidAnswer("index_out_of_range")
                    }
                    let option = spec.options[idx]
                    values.append(option.value ?? option.label)
                }
                drafts[questionID] = MobileWorkAnswerDraft(selectedOptionValues: values, customAnswer: "")
            case let .custom(text):
                guard spec.effectiveAllowCustom, !text.isEmpty else {
                    throw MobileWorkCryptoFailure.invalidAnswer("custom_disallowed")
                }
                drafts[questionID] = MobileWorkAnswerDraft(selectedOptionValues: [], customAnswer: text)
            case .skipped:
                guard !spec.required, spec.options.isEmpty else {
                    throw MobileWorkCryptoFailure.invalidAnswer("skip_disallowed")
                }
                drafts[questionID] = MobileWorkAnswerDraft(selectedOptionValues: [], customAnswer: "")
            }
        }
        for spec in questions where spec.required {
            guard drafts[spec.id] != nil else {
                throw MobileWorkCryptoFailure.invalidAnswer("missing_required_answer")
            }
        }
        return drafts
    }
}

enum MobileWorkJSONEscaping {
    /// RFC 8259 string quoting without escaping `/` and without Unicode normalization.
    static func quote(_ value: String) -> String {
        var out = "\""
        out.reserveCapacity(value.utf8.count + 2)
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0x08: out += "\\b"
            case 0x0C: out += "\\f"
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x09: out += "\\t"
            case 0x00...0x1F:
                out += String(format: "\\u%04x", scalar.value)
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
        return out
    }
}
