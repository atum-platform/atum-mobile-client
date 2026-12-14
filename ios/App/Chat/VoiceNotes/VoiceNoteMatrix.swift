import AtumChat
import CommonCrypto
import CryptoKit
import Foundation
import MatrixRustSDK
import Security

enum VoiceNoteDestination: Equatable {
    case people
    case assistant(userID: String)
}

enum VoiceNoteMatrixError: Error {
    case unavailable
}

extension LiveMatrixSession {
    /// Reads only the assistant's MSC4133 provider profile and per-assistant
    /// transcription grant, without repeating `requireVoiceNoteAssistantRoom`.
    /// Used by `CaptureDelivery` so room verification and consent lookup run
    /// in parallel instead of serially.
    func voiceNoteTranscriptionConsentOnly(
        room: Room,
        assistantID: String,
        isCurrent: @MainActor () -> Bool
    ) async throws -> VoiceNoteTranscription.Decision {
        let provider = try await voiceNoteProvider(assistantID: assistantID)
        guard isCurrent(), room.membership() == .joined, room.activeMembersCount() == 2 else {
            throw VoiceNoteMatrixError.unavailable
        }
        return try await VoiceNoteTranscription.decide(
            assistantID: assistantID,
            currentProvider: provider,
            confirmed: nil,
            read: { try await room.fetchGlobalAccountDataRaw(eventType: $0) },
            writeGrant: { _ in throw VoiceNoteMatrixError.unavailable }
        )
    }

    /// Session-cached homeserver max media upload size (eliminates a redundant
    /// capability RTT on every queued voice capture upload).
    func maxMediaUploadSize() async throws -> UInt64 {
        if let cachedMaxMediaUploadSize { return cachedMaxMediaUploadSize }
        let limit = try await runtime.client.getMaxMediaUploadSize()
        cachedMaxMediaUploadSize = limit
        return limit
    }

    /// Reads the private-room proof and MSC4133 profile from the homeserver.
    /// Account data and all media/event operations stay inside the SDK.
    func voiceNoteConsent(room: Room, assistantID: String, confirmed: VoiceNoteProvider?,
                          isCurrent: @MainActor () -> Bool) async throws -> VoiceNoteTranscription.Decision {
        try await requireVoiceNoteAssistantRoom(room, assistantID: assistantID)
        let provider = try await voiceNoteProvider(assistantID: assistantID)
        guard isCurrent(), room.membership() == .joined, room.activeMembersCount() == 2 else {
            throw VoiceNoteMatrixError.unavailable
        }
        return try await VoiceNoteTranscription.decide(
            assistantID: assistantID, currentProvider: provider, confirmed: confirmed,
            read: { try await room.fetchGlobalAccountDataRaw(eventType: $0) },
            writeGrant: { type in
                guard isCurrent() else { throw VoiceNoteMatrixError.unavailable }
                try runtime.requireCurrent()
                try Task.checkCancellation()
                try await runtime.client.setAccountData(eventType: type, content: VoiceNoteTranscription.grantJSON)
            }
        )
    }

    func requireVoiceNotePeopleRoom(_ room: Room, knownNonPeople: Set<String>) async throws {
        let members = try await provenMemberUserIDs(of: room)
        guard members.isDisjoint(with: knownNonPeople) else { throw VoiceNoteMatrixError.unavailable }
    }

    /// The SDK membership proof: a synchronized read of joined and invited
    /// members that covers the room's whole active count and includes this
    /// account. Voice notes use it for their people-room check; REL-B2 uses
    /// it before a send, Share or Forward reaches a room whose cached member
    /// list was incomplete. Throws when the read cannot prove the list.
    func provenMemberUserIDs(of room: Room) async throws -> Set<String> {
        let members = try await Self.cachedMembers(from: room, synchronize: true, includeInvited: true)
        try runtime.requireCurrent()
        guard room.membership() == .joined,
              UInt64(members.count) == room.activeMembersCount(),
              members.contains(where: { $0.userID == room.ownUserId() }) else {
            throw VoiceNoteMatrixError.unavailable
        }
        return Set(members.map(\.userID))
    }

    /// REL-B2: the account's own global account data, read from the
    /// homeserver rather than the SDK's local store, so an answer another
    /// device gave since the last sync is seen. Nil when the account has no
    /// such record (404 M_NOT_FOUND).
    func serverGlobalAccountData(eventType: String) async throws -> String? {
        let userID = try runtime.client.userId()
        guard let user = Self.pathSegment(userID), let type = Self.pathSegment(eventType) else {
            throw VoiceNoteMatrixError.unavailable
        }
        let (data, status) = try await authenticatedHomeserverRequest(
            path: "/_matrix/client/v3/user/\(user)/account_data/\(type)"
        )
        if status == 200 { return String(data: data, encoding: .utf8) }
        guard status == 404, VoiceNoteMatrixErrorResponse.code(in: data) == "M_NOT_FOUND" else {
            throw VoiceNoteMatrixError.unavailable
        }
        return nil
    }

    func sendVoiceNote(_ note: OutgoingVoiceNote, provider: VoiceNoteProvider?, room: Room,
                       verifiedEncrypted: Bool, isCurrent: @MainActor () -> Bool) async throws -> String {
        try await VoiceNoteMatrixSend.send(
            note, provider: provider, room: room, verifiedEncrypted: verifiedEncrypted,
            isCurrent: isCurrent, readEncryption: { try await self.voiceNoteEncryption(room) },
            upload: { bytes in
                try self.runtime.requireCurrent()
                return try await self.runtime.client.uploadMedia(
                    mimeType: "application/octet-stream", data: bytes, progressWatcher: nil
                )
            }
        )
    }

    func voiceNoteEncryption(_ room: Room) async throws -> Bool {
        guard let roomID = Self.pathSegment(room.id()) else { throw VoiceNoteMatrixError.unavailable }
        let (data, status) = try await authenticatedHomeserverRequest(
            path: "/_matrix/client/v3/rooms/\(roomID)/state/m.room.encryption"
        )
        if status == 200 { return true }
        guard status == 404, VoiceNoteMatrixErrorResponse.code(in: data) == "M_NOT_FOUND" else {
            throw VoiceNoteMatrixError.unavailable
        }
        return false
    }

    private func voiceNoteProvider(assistantID: String) async throws -> VoiceNoteProvider? {
        struct Versions: Decodable {
            let versions: [String]
            let unstable_features: [String: Bool]?
        }
        guard let assistant = Self.pathSegment(assistantID) else { throw VoiceNoteMatrixError.unavailable }
        let prefix: String
        if let cached = cachedMSC4133ProfilePrefix {
            prefix = cached
        } else {
            let (data, status) = try await authenticatedHomeserverRequest(path: "/_matrix/client/versions")
            guard status == 200 else { throw VoiceNoteMatrixError.unavailable }
            let versions = try JSONDecoder().decode(Versions.self, from: data)
            let stable = versions.versions.contains("v1.16") || versions.unstable_features?["uk.tcpip.msc4133.stable"] == true
            guard stable || versions.unstable_features?["uk.tcpip.msc4133"] == true else { return nil }
            prefix = stable ? "/_matrix/client/v3" : "/_matrix/client/unstable/uk.tcpip.msc4133"
            cachedMSC4133ProfilePrefix = prefix
        }
        let (profile, profileStatus) = try await authenticatedHomeserverRequest(path: prefix + "/profile/" + assistant)
        if profileStatus == 404 { return nil }
        guard profileStatus == 200,
              let fields = try JSONSerialization.jsonObject(with: profile) as? [String: Any] else {
            throw VoiceNoteMatrixError.unavailable
        }
        return (fields[VoiceNoteFormat.providerKey] as? String).flatMap(VoiceNoteProvider.init(rawValue:))
    }

    /// Like desktop's turn admission, resolve markers from the server's
    /// joined-room set, including rooms this device has yet to sync.
    @discardableResult
    func requireVoiceNoteAssistantRoom(_ room: Room, assistantID: String) async throws -> Bool {
        let owner = room.ownUserId()
        let target = room.id()
        guard owner != assistantID, room.membership() == .joined, room.activeMembersCount() == 2 else {
            throw VoiceNoteMatrixError.unavailable
        }
        struct JoinedRooms: Decodable { let joined_rooms: [String] }
        let (data, status) = try await authenticatedHomeserverRequest(path: "/_matrix/client/v3/joined_rooms")
        guard status == 200 else { throw VoiceNoteMatrixError.unavailable }
        let joined = Set(try JSONDecoder().decode(JoinedRooms.self, from: data).joined_rooms)
        guard joined.contains(target) else { throw VoiceNoteMatrixError.unavailable }

        let candidates = try await withThrowingTaskGroup(of: VoiceNoteAssistantRoom?.self) { group in
            for id in joined where id != target {
                group.addTask { @Sendable in
                    try await self.readVoiceNoteAssistantCandidate(id, owner: owner, assistant: assistantID)
                }
            }
            var rooms: [VoiceNoteAssistantRoom] = []
            for try await candidate in group {
                if let candidate { rooms.append(candidate) }
            }
            return rooms
        }
        guard let current = try await readVoiceNoteAssistantRoom(target, owner: owner, assistant: assistantID, isTarget: true),
              current.admitsTurn(otherRooms: candidates),
              room.membership() == .joined, room.activeMembersCount() == 2 else {
            throw VoiceNoteMatrixError.unavailable
        }
        return current.encrypted
    }

    private func readVoiceNoteAssistantCandidate(_ id: String, owner: String,
                                                assistant: String) async throws -> VoiceNoteAssistantRoom? {
        // The create event is immutable. Unknown rooms still need a server read.
        if let cached = try runtime.client.getRoom(roomId: id),
           let create = try? await cached.stateEvents(eventType: .roomCreate).first(where: { $0.stateKey.isEmpty }),
           let fields = (try? JSONSerialization.jsonObject(with: Data(create.contentJson.utf8))) as? [String: Any],
           fields["type"] as? String != "io.atum.assistant" {
            return nil
        }
        return try await readVoiceNoteAssistantRoom(id, owner: owner, assistant: assistant, isTarget: false)
    }

    private func readVoiceNoteAssistantRoom(_ id: String, owner: String, assistant: String,
                                           isTarget: Bool) async throws -> VoiceNoteAssistantRoom? {
        guard let path = Self.pathSegment(id) else { throw VoiceNoteMatrixError.unavailable }
        let (data, status) = try await authenticatedHomeserverRequest(path: "/_matrix/client/v3/rooms/\(path)/state")
        if !isTarget, status == 403 || status == 404,
           ["M_FORBIDDEN", "M_NOT_FOUND"].contains(VoiceNoteMatrixErrorResponse.code(in: data) ?? "") {
            return nil
        }
        guard status == 200 else { throw VoiceNoteMatrixError.unavailable }
        return try VoiceNoteAssistantRoom(roomID: id, owner: owner, assistant: assistant,
                                          state: data, allowAssistantInvite: !isTarget)
    }
}

private struct VoiceNoteMatrixErrorResponse: Decodable {
    let errcode: String

    static func code(in data: Data) -> String? {
        (try? JSONDecoder().decode(Self.self, from: data))?.errcode
    }
}

struct VoiceNoteAssistantRoom: Sendable {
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

    let roomID: String
    let encrypted: Bool
    private let marker: Marker?

    /// The full state includes departed members, which the SDK's joined and
    /// invited member iterator cannot rule out.
    init?(roomID: String, owner: String, assistant: String, state data: Data,
          allowAssistantInvite: Bool = false) throws {
        let state = try JSONDecoder().decode([StateEvent].self, from: data)
        let members = state.filter { $0.type == "m.room.member" }
        func event(_ type: String) -> StateEvent? {
            state.first { $0.type == type && $0.state_key.isEmpty }
        }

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

    func admitsTurn(otherRooms: [Self]) -> Bool {
        guard marker?.role != .earlier else { return false }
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

enum VoiceNoteMatrixSend {
    /// REQ-APPLE-INTEGRATIONS-01: told each raw send's room and event ID so a
    /// voice-only owner turn gets its `io.atum.origin` hint (raw sends skip
    /// the client send queue). Nil unless the Apple bridge runs.
    @MainActor static var onRawSendCompleted: (@MainActor (_ roomID: String, _ eventID: String) -> Void)?

    struct Prepared: Sendable {
        let ciphertext: Data
        let descriptor: Descriptor

        init(ciphertext: Data, descriptor: Descriptor) throws {
            guard ciphertext.count == descriptor.bytes,
                  Descriptor.digest(ciphertext) == descriptor.sha256 else { throw VoiceNoteMatrixError.unavailable }
            self.ciphertext = ciphertext
            self.descriptor = descriptor
        }
    }

    struct Descriptor: Codable, Equatable, Sendable {
        struct Key: Codable, Equatable, Sendable {
            var kty = "oct"
            var alg = "A256CTR"
            let k: String
            var key_ops = ["encrypt", "decrypt"]
            var ext = true
        }

        let key: Key
        let iv: String
        let sha256: String
        let bytes: Int

        fileprivate static func digest(_ ciphertext: Data) -> String {
            VoiceNoteEncryptedMedia.base64(Data(SHA256.hash(data: ciphertext)))
        }
    }

    static func prepare(_ note: OutgoingVoiceNote) throws -> Prepared {
        let media = try VoiceNoteEncryptedMedia(note.bytes)
        return try Prepared(ciphertext: media.ciphertext, descriptor: media.descriptor)
    }

    @MainActor
    @discardableResult
    static func send(_ note: OutgoingVoiceNote, provider: VoiceNoteProvider?, room: Room,
                     verifiedEncrypted: Bool, isCurrent: @MainActor () -> Bool,
                     readEncryption: @MainActor () async throws -> Bool,
                     upload: @MainActor (Data) async throws -> String) async throws -> String {
        guard isCurrent(), room.membership() == .joined else { throw VoiceNoteMatrixError.unavailable }
        try Task.checkCancellation()
        let prepared = try prepare(note)
        let url = try await upload(prepared.ciphertext)
        return try await send(prepared: prepared.descriptor, metadata: note.metadata, filename: note.filename,
                           provider: provider, url: url, room: room, verifiedEncrypted: verifiedEncrypted,
                           isCurrent: isCurrent, readEncryption: readEncryption)
    }

    @MainActor
    static func send(prepared: Descriptor, metadata: VoiceNoteMetadata, filename: String,
                     provider: VoiceNoteProvider? = nil, url: String, extra: [String: Any] = [:],
                     room: Room, verifiedEncrypted: Bool, isCurrent: @MainActor () -> Bool,
                     readEncryption: @MainActor () async throws -> Bool,
                     willSubmit: @MainActor () throws -> Void = {}) async throws -> String {
        let json = try content(prepared: prepared, metadata: metadata, filename: filename,
                               provider: provider, url: url, extra: extra)
        return try await sendMessage(json, room: room, verifiedEncrypted: verifiedEncrypted, isCurrent: isCurrent,
                                     readEncryption: readEncryption, willSubmit: willSubmit)
    }

    @MainActor
    static func sendMessage(_ content: String, room: Room, verifiedEncrypted: Bool,
                            isCurrent: @MainActor () -> Bool, readEncryption: @MainActor () async throws -> Bool,
                            willSubmit: @MainActor () throws -> Void) async throws -> String {
        let encrypted = try await readEncryption()
        guard isCurrent(), room.membership() == .joined,
              !verifiedEncrypted || encrypted,
              SDKTimelineSource.cachedEncryption(of: room) == encrypted else {
            throw VoiceNoteMatrixError.unavailable
        }
        try Task.checkCancellation()
        // Persist ambiguous state before submission so termination cannot erase it.
        try willSubmit()
        let eventID = try await room.sendRaw(eventType: "m.room.message", content: content)
        onRawSendCompleted?(room.id(), eventID)
        return eventID
    }

    static func content(prepared: Descriptor, metadata: VoiceNoteMetadata, filename: String,
                        provider: VoiceNoteProvider? = nil, url: String, extra: [String: Any] = [:]) throws -> String {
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
}

/// Matrix encrypted attachment v2. The AES-CTR key is unique to each
/// upload, and the IV starts with a random 64-bit nonce and a zero counter.
private struct VoiceNoteEncryptedMedia {
    let ciphertext: Data
    private let key: Data
    private let iv: Data

    init(_ plaintext: Data) throws {
        var random = [UInt8](repeating: 0, count: 40)
        guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else {
            throw VoiceNoteMatrixError.unavailable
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
        guard created == kCCSuccess, let cryptor else { throw VoiceNoteMatrixError.unavailable }
        defer { CCCryptorRelease(cryptor) }

        var ciphertext = Data(count: plaintext.count)
        var written = 0
        let status = ciphertext.withUnsafeMutableBytes { output in
            plaintext.withUnsafeBytes { input in
                CCCryptorUpdate(cryptor, input.baseAddress, input.count, output.baseAddress, output.count, &written)
            }
        }
        guard status == kCCSuccess, written == plaintext.count else { throw VoiceNoteMatrixError.unavailable }
        self.ciphertext = ciphertext
        self.key = key
        self.iv = iv
    }

    var descriptor: VoiceNoteMatrixSend.Descriptor {
        let encodedKey = Self.base64(key)
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
        return .init(key: .init(k: encodedKey), iv: Self.base64(iv),
                     sha256: VoiceNoteMatrixSend.Descriptor.digest(ciphertext), bytes: ciphertext.count)
    }

    fileprivate static func base64(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "=", with: "")
    }
}
