import AtumChat
import CommonCrypto
import CryptoKit
import Foundation
import Security

public enum VoiceNoteMatrixCoreError: Error, Equatable, Sendable {
    case unavailable
}

public enum VoiceNoteMediaUploadError: Error, Equatable, Sendable {
    case mediaTooLarge
    case invalidUpload
}

/// Shared Matrix encrypted attachment v2 (AES-256-CTR + SHA-256 + base64url JWK),
/// `m.audio` event content builder, and upload response/MXC validators shared by
/// composer voice notes (`VoiceNoteMatrixSend`) and voice capture (`CaptureDelivery`).
public enum VoiceNoteEncryptedAttachment {
    public struct Prepared: Sendable {
        public let ciphertext: Data
        public let descriptor: Descriptor

        public init(ciphertext: Data, descriptor: Descriptor) throws {
            guard ciphertext.count == descriptor.bytes,
                  Descriptor.digest(ciphertext) == descriptor.sha256 else {
                throw VoiceNoteMatrixCoreError.unavailable
            }
            self.ciphertext = ciphertext
            self.descriptor = descriptor
        }
    }

    public struct Descriptor: Codable, Equatable, Sendable {
        public struct Key: Codable, Equatable, Sendable {
            public var kty: String
            public var alg: String
            public let k: String
            public var key_ops: [String]
            public var ext: Bool

            public init(kty: String = "oct", alg: String = "A256CTR", k: String,
                        key_ops: [String] = ["encrypt", "decrypt"], ext: Bool = true) {
                self.kty = kty
                self.alg = alg
                self.k = k
                self.key_ops = key_ops
                self.ext = ext
            }
        }

        public let key: Key
        public let iv: String
        public let sha256: String
        public let bytes: Int

        public init(key: Key, iv: String, sha256: String, bytes: Int) {
            self.key = key
            self.iv = iv
            self.sha256 = sha256
            self.bytes = bytes
        }

        public static func digest(_ ciphertext: Data) -> String {
            base64Unpadded(Data(SHA256.hash(data: ciphertext)))
        }
    }

    /// Encrypts plaintext Ogg/Opus bytes with a unique 256-bit AES-CTR key and
    /// 64-bit random nonce + 64-bit zero counter per Matrix encrypted attachment v2.
    public static func prepare(_ note: OutgoingVoiceNote) throws -> Prepared {
        let plaintext = note.bytes
        var random = [UInt8](repeating: 0, count: 40)
        guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else {
            throw VoiceNoteMatrixCoreError.unavailable
        }
        let key = Data(random.prefix(32))
        let iv = Data(random.suffix(8)) + Data(repeating: 0, count: 8)
        var cryptor: CCCryptorRef?
        let created = key.withUnsafeBytes { keyBytes in
            iv.withUnsafeBytes { ivBytes in
                CCCryptorCreateWithMode(CCOperation(kCCEncrypt), CCMode(kCCModeCTR),
                                        CCAlgorithm(kCCAlgorithmAES), CCPadding(ccNoPadding),
                                        ivBytes.baseAddress, keyBytes.baseAddress, keyBytes.count,
                                        nil, 0, 0, CCModeOptions(kCCModeOptionCTR_BE), &cryptor)
            }
        }
        guard created == kCCSuccess, let cryptor else { throw VoiceNoteMatrixCoreError.unavailable }
        defer { CCCryptorRelease(cryptor) }

        var ciphertext = Data(count: plaintext.count)
        var written = 0
        let status = ciphertext.withUnsafeMutableBytes { output in
            plaintext.withUnsafeBytes { input in
                CCCryptorUpdate(cryptor, input.baseAddress, input.count, output.baseAddress, output.count, &written)
            }
        }
        guard status == kCCSuccess, written == plaintext.count else { throw VoiceNoteMatrixCoreError.unavailable }

        let encodedKey = base64Unpadded(key)
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
        let descriptor = Descriptor(key: .init(k: encodedKey), iv: base64Unpadded(iv),
                                    sha256: Descriptor.digest(ciphertext), bytes: ciphertext.count)
        return try Prepared(ciphertext: ciphertext, descriptor: descriptor)
    }

    /// Builds the `m.room.message` (`m.audio`) encrypted voice-note JSON payload.
    /// Existing core keys always win over colliding keys in `extra`.
    public static func messageContent(prepared: Descriptor, metadata: VoiceNoteMetadata, filename: String,
                                      provider: VoiceNoteProvider? = nil, url: String,
                                      extra: [String: Any] = [:]) throws -> String {
        var content: [String: Any] = [
            "msgtype": "m.audio",
            "body": filename,
            "filename": filename,
            "info": ["duration": metadata.duration, "size": prepared.bytes, "mimetype": VoiceNoteFormat.mimeType],
            "org.matrix.msc3245.voice": [String: String](),
            "org.matrix.msc1767.audio": ["duration": metadata.duration, "waveform": metadata.waveform],
            "file": [
                "url": url, "v": "v2", "iv": prepared.iv,
                "key": try JSONSerialization.jsonObject(with: JSONEncoder().encode(prepared.key)),
                "hashes": ["sha256": prepared.sha256]
            ]
        ]
        if let provider { content[VoiceNoteFormat.providerKey] = provider.rawValue }
        content.merge(extra) { existing, _ in existing }
        return String(decoding: try JSONSerialization.data(withJSONObject: content), as: UTF8.self)
    }

    /// Parses a `/_matrix/media/v3/upload` HTTP response, preserving HTTP 413
    /// (including non-JSON reverse-proxy bodies) as `.mediaTooLarge`.
    public static func decodeUploadResponse(_ data: Data, status: Int) throws -> String {
        struct Uploaded: Decodable { let content_uri: String }
        if status == 413 { throw VoiceNoteMediaUploadError.mediaTooLarge }
        guard status == 200 else { throw VoiceNoteMediaUploadError.invalidUpload }
        return try JSONDecoder().decode(Uploaded.self, from: data).content_uri
    }

    /// Validates that `mxcURL` points to the owner's own homeserver with a safe media ID.
    public static func isLocalMedia(_ mxcURL: String, userID: String) -> Bool {
        guard let separator = userID.firstIndex(of: ":"), mxcURL.hasPrefix("mxc://") else { return false }
        let parts = mxcURL.dropFirst("mxc://".count).split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts[0] == userID[userID.index(after: separator)...]
            && parts[1].wholeMatch(of: #/[a-zA-Z0-9_-]+/#) != nil
    }

    fileprivate static func base64Unpadded(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "=", with: "")
    }
}

/// Verified private 2-member `io.atum.assistant` room state and desktop-parity
/// `io.atum.conversation` turn-admission rules.
public struct VoiceNoteAssistantRoom: Sendable {
    private struct StateEvent: Decodable {
        let type: String
        let state_key: String
        let sender: String?
        let content: Content

        struct Content: Decodable {
            let type: String?
            let membership: String?
            let history_visibility: String?
            let algorithm: String?
            let marker: Marker?

            private enum CodingKeys: String, CodingKey { case type, membership, history_visibility, algorithm }

            init(from decoder: Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                type = try? fields.decode(String.self, forKey: .type)
                membership = try? fields.decode(String.self, forKey: .membership)
                history_visibility = try? fields.decode(String.self, forKey: .history_visibility)
                algorithm = try? fields.decode(String.self, forKey: .algorithm)
                marker = try? Marker(from: decoder)
            }
        }
    }

    private struct Marker: Decodable, Sendable {
        enum Role: String, Decodable, Sendable { case main, earlier }
        let v: Int
        let role: Role
        let main: String
        let at: Int64

        func isValid(for roomID: String) -> Bool {
            v == 1 && (0...9_007_199_254_740_991).contains(at)
                && main.utf8.count <= 255
                && main.wholeMatch(of: #/![A-Za-z0-9_=\/+.-]+:[A-Za-z0-9_.:-]+/#) != nil
                && (role == .earlier || main == roomID)
        }
    }

    public let roomID: String
    public let encrypted: Bool
    private let marker: Marker?

    /// False when this room's own marker explicitly marks it as `.earlier`
    /// (superseded), enabling fail-fast rejection without scanning candidates.
    public var canAdmitTurn: Bool { marker?.role != .earlier }

    /// Full state includes departed members, which the SDK's joined and invited
    /// member iterator cannot rule out.
    public init?(roomID: String, owner: String, assistant: String, state data: Data,
                 allowAssistantInvite: Bool = false) throws {
        let state = try JSONDecoder().decode([StateEvent].self, from: data)
        let members = state.filter { $0.type == "m.room.member" }
        func event(_ type: String) -> StateEvent? { state.first { $0.type == type && $0.state_key.isEmpty } }

        let history = event("m.room.history_visibility")?.content.history_visibility
        let encryption = event("m.room.encryption")
        let privateHistory = if let encryption {
            encryption.content.algorithm == "m.megolm.v1.aes-sha2" && history == "joined"
        } else {
            history == "invited" || history == "joined"
        }
        let assistantMembership = members.first { $0.state_key == assistant }?.content.membership
        guard owner != assistant, event("m.room.create")?.content.type == "io.atum.assistant", privateHistory,
              event("io.atum.company_private_cos") == nil, members.count == 2,
              members.contains(where: { $0.state_key == owner && $0.content.membership == "join" }),
              assistantMembership == "join" || (allowAssistantInvite && assistantMembership == "invite") else {
            return nil
        }
        self.roomID = roomID
        encrypted = encryption != nil
        if let event = event("io.atum.conversation"), event.sender == owner,
           let marker = event.content.marker, marker.isValid(for: roomID) {
            self.marker = marker
        } else {
            self.marker = nil
        }
    }

    public func admitsTurn(otherRooms: [Self]) -> Bool {
        guard canAdmitTurn else { return false }
        for other in otherRooms {
            guard let contender = other.marker, contender.role == .main else { continue }
            guard let marker, marker.at > contender.at
                    || (marker.at == contender.at && roomID < other.roomID) else {
                return false
            }
        }
        return true
    }
}

/// Verify the target first, then check possible competitors with bounded
/// concurrency. Only a read-only preflight may reuse a cached proof.
public enum VoiceNoteAssistantRoomVerifier {
    public static let maxConcurrentStateFetches = 4
    public static let defaultCacheTTL: TimeInterval = 30

    public enum LocalRoomHint: Equatable, Sendable {
        case unknown, excluded, candidate
    }

    public struct CacheScope: Equatable, Sendable {
        public let sessionID: UInt64
        public let sessionEpoch: UInt64
        public let accountUserID: String
        public let roomPublication: UInt64

        public init(sessionID: UInt64, sessionEpoch: UInt64, accountUserID: String, roomPublication: UInt64) {
            self.sessionID = sessionID
            self.sessionEpoch = sessionEpoch
            self.accountUserID = accountUserID
            self.roomPublication = roomPublication
        }
    }

    @MainActor
    public final class Cache {
        private struct Entry {
            let scope: CacheScope
            let assistantID: String
            let targetRoomID: String
            let encrypted: Bool
            let verifiedAt: Date
        }

        // Matrix encryption is irreversible. Evicting a short-lived admission
        // must not forget a previous encrypted proof for the same room.
        fileprivate var encryptedRooms: Set<String> = []
        private var entry: Entry?
        fileprivate var pending: [String: UUID] = [:]
        private let ttl: TimeInterval
        private let now: @MainActor () -> Date

        public init(ttl: TimeInterval = VoiceNoteAssistantRoomVerifier.defaultCacheTTL,
                    now: @escaping @MainActor () -> Date = Date.init) {
            self.ttl = max(0, ttl)
            self.now = now
        }

        fileprivate func lookup(scope: CacheScope, assistantID: String, targetRoomID: String,
                                localCachedEncryption: Bool?) -> Bool? {
            guard let entry, entry.scope == scope, entry.assistantID == assistantID,
                  entry.targetRoomID == targetRoomID, localCachedEncryption == entry.encrypted else { return nil }
            let age = now().timeIntervalSince(entry.verifiedAt)
            return age >= 0 && age < ttl ? entry.encrypted : nil
        }

        fileprivate func store(scope: CacheScope, assistantID: String, targetRoomID: String, encrypted: Bool) {
            entry = Entry(scope: scope, assistantID: assistantID, targetRoomID: targetRoomID,
                          encrypted: encrypted, verifiedAt: now())
        }

        /// A pending request must not repopulate the cache after invalidation
        /// or overwrite a newer proof (including a newer failed verification).
        public func invalidate(targetRoomID: String? = nil) {
            if let targetRoomID { pending[targetRoomID] = nil } else { pending.removeAll() }
            if targetRoomID == nil || entry?.targetRoomID == targetRoomID { entry = nil }
        }
    }

    /// Only use decoded create state and actual member event keys. Counts,
    /// roster samples and heroes are summaries, not membership history.
    public static func localHint(roomType: String?, hasCreateState: Bool,
                                 memberStateKeys: [String], owner: String, assistant: String) -> LocalRoomHint {
        if hasCreateState, roomType != "io.atum.assistant" { return .excluded }
        if memberStateKeys.contains(where: { !$0.isEmpty && $0 != owner && $0 != assistant }) { return .excluded }
        return hasCreateState ? .candidate : .unknown
    }

    @MainActor
    public static func verify(
        targetRoomID: String,
        owner: String,
        assistantID: String,
        currentScope: @MainActor () -> CacheScope,
        localCachedEncryption: @MainActor () -> Bool?,
        bypassCache: Bool = true,
        cache: Cache? = nil,
        maxConcurrency: Int = maxConcurrentStateFetches,
        isTargetStillJoinedWithTwoMembers: @MainActor () -> Bool,
        fetchJoinedRooms: @MainActor () async throws -> Set<String>,
        inspectLocalRoom: @MainActor (_ roomID: String) async -> LocalRoomHint,
        fetchRoomState: @Sendable @escaping (_ roomID: String, _ isTarget: Bool) async throws -> Data?
    ) async throws -> Bool {
        try Task.checkCancellation()
        let initialScope = currentScope()
        guard owner == initialScope.accountUserID, owner != assistantID, isTargetStillJoinedWithTwoMembers() else {
            cache?.invalidate(targetRoomID: targetRoomID)
            throw VoiceNoteMatrixCoreError.unavailable
        }
        let initialEncryption = localCachedEncryption()
        if initialEncryption == true { cache?.encryptedRooms.insert(targetRoomID) }
        if !bypassCache, let cache,
           let cachedEncrypted = cache.lookup(scope: initialScope, assistantID: assistantID,
                                              targetRoomID: targetRoomID,
                                              localCachedEncryption: initialEncryption),
           cachedEncrypted || !cache.encryptedRooms.contains(targetRoomID) {
            return cachedEncrypted
        }

        cache?.invalidate(targetRoomID: targetRoomID)
        let request = UUID()
        cache?.pending[targetRoomID] = request
        defer {
            if cache?.pending[targetRoomID] == request { cache?.pending[targetRoomID] = nil }
        }
        let joined = try await fetchJoinedRooms()
        guard joined.contains(targetRoomID),
              let targetData = try await fetchRoomState(targetRoomID, true),
              let current = try VoiceNoteAssistantRoom(roomID: targetRoomID, owner: owner,
                                                       assistant: assistantID, state: targetData,
                                                       allowAssistantInvite: false),
              current.canAdmitTurn else {
            throw VoiceNoteMatrixCoreError.unavailable
        }

        if current.encrypted { cache?.encryptedRooms.insert(targetRoomID) }
        var remoteCandidates: [String] = []
        for roomID in joined where roomID != targetRoomID {
            try Task.checkCancellation()
            if await inspectLocalRoom(roomID) != .excluded {
                remoteCandidates.append(roomID)
            }
        }

        let candidates = try await boundedThrowingMap(remoteCandidates, limit: maxConcurrency) { roomID in
            guard let data = try await fetchRoomState(roomID, false) else { return nil as VoiceNoteAssistantRoom? }
            return try VoiceNoteAssistantRoom(roomID: roomID, owner: owner, assistant: assistantID,
                                              state: data, allowAssistantInvite: true)
        }.compactMap { $0 }

        try Task.checkCancellation()
        guard cache == nil || cache?.pending[targetRoomID] == request,
              currentScope() == initialScope, isTargetStillJoinedWithTwoMembers(),
              current.admitsTurn(otherRooms: candidates) else {
            throw VoiceNoteMatrixCoreError.unavailable
        }
        let local = localCachedEncryption()
        if local == true { cache?.encryptedRooms.insert(targetRoomID) }
        guard current.encrypted || (initialEncryption != true && local != true &&
            cache?.encryptedRooms.contains(targetRoomID) != true) else {
            throw VoiceNoteMatrixCoreError.unavailable
        }
        if let cache, local == current.encrypted {
            cache.store(scope: initialScope, assistantID: assistantID,
                        targetRoomID: targetRoomID, encrypted: current.encrypted)
        }
        return current.encrypted
    }

    private static func boundedThrowingMap<Input: Sendable, Output: Sendable>(
        _ inputs: [Input], limit: Int,
        _ transform: @escaping @Sendable (Input) async throws -> Output
    ) async throws -> [Output] {
        let cap = max(1, limit)
        return try await withThrowingTaskGroup(of: Output.self) { group in
            var remaining = inputs.makeIterator()
            var results = [Output]()
            // Candidate order is immaterial. Refill a slot only when its read finishes.
            for _ in 0..<min(cap, inputs.count) {
                if let input = remaining.next() { group.addTask { try await transform(input) } }
            }
            while let result = try await group.next() {
                try Task.checkCancellation()
                results.append(result)
                if let input = remaining.next() { group.addTask { try await transform(input) } }
            }
            return results
        }
    }
}
