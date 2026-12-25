#if DEBUG
import AtumNativeAPI
import CryptoKit
import Foundation
import Security

/// Phone approvals for the scripted Settings screens: the DEBUG in-memory
/// registry and software keys (never in a Release build), in a fresh folder
/// per launch.
@MainActor
enum ScriptedPhoneApprovals {
    static let owner = "@an:atum.invalid"

    static func make(_ scenario: S6ScriptedScenario) async -> PhoneApprovalSettingsModel? {
        let server = PhoneApprovalScriptedServer(owner: owner,
                                                 mode: scenario == .approvalsLegacy ? .legacyMacOnly : .phoneRegistry)
        let vault = PhoneApprovalSoftwareKeyVault()
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("scripted-phone-approvals-\(UUID().uuidString)", isDirectory: true)
        guard let registrations = try? PhoneApprovalRegistrationStore(file: folder.appendingPathComponent("registrations.json")),
              let revocations = try? PhoneRevocationQueue(file: folder.appendingPathComponent("revocations.json"))
        else { return nil }
        let lifecycle = PhoneApprovalLifecycle(server: server, vault: vault, registrations: registrations,
                                               revocations: revocations, retryDelays: [])
        let authentication: PhoneApprovalAuthentication = switch scenario {
        case .approvalsNoPasscode: .noPasscode
        case .approvalsPasscodeOnly: .passcodeOnly
        default: .faceID
        }
        let identity = PhoneApprovalMatrixIdentity(userID: owner, deviceID: "SCRIPTEDPHONE",
                                                   fingerprint: String(repeating: "f", count: 43))
        let facts = PhoneApprovalDeviceFacts(displayName: "iPhone", osVersion: "26.0", authentication: authentication)
        if scenario == .approvalsOn || scenario == .approvalsKeyMissing {
            _ = try? await lifecycle.setUp(owner: owner, identity: identity,
                                           device: PhoneApprovalDeviceFacts(displayName: "iPhone", osVersion: "26.0",
                                                                            authentication: .faceID),
                                           reason: "scripted")
        }
        if scenario == .approvalsKeyMissing { vault.loseAllKeys() }
        if scenario == .approvalsCancel { vault.script([.cancel]) }
        await server.set(enrollDelay: .milliseconds(1_500))
        let model = PhoneApprovalSettingsModel(owner: owner, lifecycle: lifecycle,
                                               identity: { identity }, device: { facts })
        await model.refresh()
        if scenario == .approvalsOffline { await server.set(offline: true) }
        return model
    }
}

/// DEBUG-only in-memory registry double for scripted Settings screens and app tests
/// (`Scripted*.swift` is excluded from Release builds).
actor PhoneApprovalScriptedServer: PhoneApprovalServer {
    enum Mode: Sendable { case phoneRegistry, legacyMacOnly, closed }
    let owner: String
    var mode: Mode
    var offline = false
    var enrollDelay: Duration = .zero
    let controllerKeys = [String(repeating: "c", count: 43)]
    private var records: [UUID: PhoneRegistryRecord] = [:]
    private var approvalKeys: [UUID: Data] = [:]
    private var requests: [UUID: Data] = [:]
    private var clock = Int64(Date().timeIntervalSince1970 * 1_000)

    init(owner: String, mode: Mode = .phoneRegistry) {
        self.owner = owner
        self.mode = mode
    }

    func set(offline: Bool) { self.offline = offline }
    func set(enrollDelay: Duration) { self.enrollDelay = enrollDelay }

    private func reachable() throws {
        if offline { throw NativeDomainClientFailure.transportUnavailable }
        if mode == .closed { throw Self.error(503, nil) }
    }

    func supportsPhoneRegistry() async throws -> Bool { try reachable(); return mode == .phoneRegistry }
    func controllerKeyIDs() async throws -> [String] { try reachable(); return controllerKeys }

    func registrations() async throws -> [PhoneRegistryRecord] {
        try reachable()
        let all = records.values.sorted { $0.createdAt < $1.createdAt }
        return mode == .phoneRegistry ? all : all.filter { $0.platform == .macos }
    }

    func revoke(_ id: UUID) async throws -> PhoneRegistryRecord {
        try reachable()
        guard let record = records[id] else { throw Self.error(404, "not_found") }
        clock += 1
        guard var reply = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any]
        else { throw Self.error(400, "invalid") }
        reply["state"] = PhoneRegistryRecord.State.revoked.rawValue
        reply["revokeSeq"] = record.revokeSeq + 1
        reply["revokedAt"] = clock
        let revoked = try Self.decodeReply(reply)
        records[id] = revoked
        return revoked
    }

    func enroll(_ request: Data) async throws -> PhoneRegistryRecord {
        if enrollDelay > .zero { try? await Task.sleep(for: enrollDelay) }
        try reachable()
        guard mode == .phoneRegistry else { throw Self.error(400, "invalid") }
        guard let envelope = try JSONSerialization.jsonObject(with: request) as? [String: Any],
              let bodyObject = envelope["body"] as? [String: Any],
              let sigs = envelope["sigs"] as? [String: String],
              let identityKey = bodyObject["identityKey"] as? String,
              let approvalKey = bodyObject["approvalKey"] as? String,
              let idText = bodyObject["deviceServiceId"] as? String, let id = UUID(uuidString: idText),
              let epoch = (bodyObject["enrollmentEpoch"] as? NSNumber)?.int64Value,
              let matrix = bodyObject["matrix"] as? [String: String],
              let controllers = bodyObject["controllerKeys"] as? [String] else { throw Self.error(400, "invalid") }
        let body = try JSONSerialization.data(withJSONObject: bodyObject, options: [.sortedKeys, .withoutEscapingSlashes])
        let bytes = try PhoneEnrollment.canonicalBytes(body: body)
        let identitySPKI = try PhoneEnrollment.decodeBase64URL(identityKey)
        let approvalSPKI = try PhoneEnrollment.decodeBase64URL(approvalKey)
        guard Self.verify(identitySPKI, bytes, sigs["identity"]), Self.verify(approvalSPKI, bytes, sigs["approval"]) else {
            throw Self.error(400, "bad_signature")
        }
        guard matrix["userId"] == owner else { throw Self.error(403, "wrong_owner") }
        guard Set(controllers).isSubset(of: controllerKeys) else { throw Self.error(400, "unknown_controller_key") }
        let approvalKid = PhoneEnrollment.keyID(spki: approvalSPKI)
        let stored = records[id]
        if let stored, requests[id] == request { return stored }
        clock += 1
        var reply: [String: Any] = [
            "deviceServiceId": id.uuidString, "displayName": bodyObject["displayName"] as? String ?? "",
            "platform": PhoneRegistryRecord.Platform.ios.rawValue,
            "identityKeyId": PhoneEnrollment.keyID(spki: identitySPKI), "approvalKeyId": approvalKid,
            "matrix": ["deviceId": matrix["deviceId"] ?? "", "fingerprint": matrix["fingerprint"] ?? ""],
            "enrollmentEpoch": epoch, "scopes": [String](), "pinnedControllerKeys": controllers,
            "state": PhoneRegistryRecord.State.active.rawValue,
            "revokeSeq": stored?.revokeSeq ?? 0, "createdAt": stored?.createdAt ?? clock
        ]
        if epoch > 1 { reply["rotatedAt"] = clock }
        let record = try Self.decodeReply(reply)
        records[id] = record
        approvalKeys[id] = approvalSPKI
        requests[id] = request
        return record
    }

    // Use the same public wire decoder as the app, keeping fixture construction out of the SDK.
    private static func decodeReply(_ reply: [String: Any]) throws -> PhoneRegistryRecord {
        try JSONDecoder().decode(PhoneRegistryRecord.self, from: JSONSerialization.data(withJSONObject: reply))
    }

    private static func verify(_ spki: Data, _ bytes: Data, _ signature: String?) -> Bool {
        guard let signature, let raw = try? PhoneEnrollment.decodeBase64URL(signature),
              let key = try? P256.Signing.PublicKey(derRepresentation: spki),
              let proof = try? P256.Signing.ECDSASignature(rawRepresentation: raw) else { return false }
        return key.isValidSignature(proof, for: bytes)
    }

    private static func error(_ status: Int, _ reason: String?) -> PhoneRegistryError {
        let reasonJSON = reason.map { ",\"details\":{\"reason\":\"\($0)\"}" } ?? ""
        return try! JSONDecoder().decode(PhoneRegistryError.self, from: Data("{\"error\":\"matrix_\(status)\"\(reasonJSON)}".utf8))
    }
}

/// DEBUG-only software P-256 vault standing in for Secure Enclave in scripted UI and app tests.
final class PhoneApprovalSoftwareKeyVault: PhoneApprovalKeyVault, @unchecked Sendable {
    enum Prompt: Sendable { case match, cancel, fail }
    private let lock = NSLock()
    private var keys: [String: P256.Signing.PrivateKey] = [:]
    private var prompts: [Prompt] = []
    private var deletesFail = false

    func script(_ next: [Prompt]) { lock.withLock { prompts = next } }
    func loseAllKeys() { lock.withLock { keys.removeAll() } }
    var keyCount: Int { lock.withLock { keys.count } }
    var failDeletes: Bool {
        get { lock.withLock { deletesFail } }
        set { lock.withLock { deletesFail = newValue } }
    }

    func wipe(owner: String) -> Bool {
        let prefix = PhoneKeyNamespace.ownerPrefix(owner)
        return lock.withLock {
            guard !deletesFail else { return keys.keys.allSatisfy { !$0.hasPrefix(prefix) } }
            keys = keys.filter { !$0.key.hasPrefix(prefix) }
            return true
        }
    }

    func store(for namespace: PhoneKeyNamespace) -> PhoneApprovalKeyStore { Store(vault: self, namespace: namespace.value) }
    func keysExist(for namespace: PhoneKeyNamespace) -> Bool {
        lock.withLock { keys[namespace.value + ".identity"] != nil && keys[namespace.value + ".approval"] != nil }
    }

    fileprivate func create(_ tag: String) throws {
        try lock.withLock {
            guard keys[tag] == nil else { throw PhoneApprovalFailure.keychain(errSecDuplicateItem) }
            keys[tag] = P256.Signing.PrivateKey()
        }
    }
    fileprivate func key(_ tag: String) throws -> P256.Signing.PrivateKey {
        try lock.withLock {
            guard let key = keys[tag] else { throw PhoneApprovalFailure.setupRequired }
            return key
        }
    }
    fileprivate func nextPrompt() -> Prompt { lock.withLock { prompts.isEmpty ? .match : prompts.removeFirst() } }
    fileprivate func remove(_ tag: String) throws {
        try lock.withLock {
            if deletesFail && keys[tag] != nil { throw PhoneApprovalFailure.keychain(errSecInteractionNotAllowed) }
            _ = keys.removeValue(forKey: tag)
        }
    }

    private final class Store: PhoneApprovalKeyStore {
        let vault: PhoneApprovalSoftwareKeyVault
        let namespace: String
        init(vault: PhoneApprovalSoftwareKeyVault, namespace: String) { self.vault = vault; self.namespace = namespace }
        func create(_ role: PhoneKeyRole) throws { try vault.create(namespace + "." + role.rawValue) }
        func publicKey(_ role: PhoneKeyRole) throws -> Data {
            try vault.key(namespace + "." + role.rawValue).publicKey.derRepresentation
        }
        func sign(_ bytes: Data, role: PhoneKeyRole, reason: String) throws -> Data {
            let key = try vault.key(namespace + "." + role.rawValue)
            if role == .approval {
                switch vault.nextPrompt() {
                case .match: break
                case .cancel: throw PhoneApprovalFailure.cancelled
                case .fail: throw PhoneApprovalFailure.authenticationFailed
                }
            }
            return try key.signature(for: bytes).rawRepresentation
        }
        func remove(_ role: PhoneKeyRole) throws { try vault.remove(namespace + "." + role.rawValue) }
    }
}
#endif
