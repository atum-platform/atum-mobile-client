import AtumChat
import Foundation
import MatrixRustSDK

enum VoiceNoteDestination: Equatable {
    case people
    case assistant(userID: String)
}

enum VoiceNoteMatrixError: Error {
    case unavailable
}

extension LiveMatrixSession {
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
                try runtime.requireCurrent()
                try Task.checkCancellation()
                try await runtime.client.setAccountData(eventType: type, content: VoiceNoteTranscription.grantJSON)
            }
        )
    }

    func requireVoiceNotePeopleRoom(_ room: Room, knownNonPeople: Set<String>) async throws {
        let members = try await Self.cachedMembers(from: room, synchronize: true, includeInvited: true)
        try runtime.requireCurrent()
        guard room.membership() == .joined,
              UInt64(members.count) == room.activeMembersCount(),
              members.contains(where: { $0.userID == room.ownUserId() }),
              members.allSatisfy({ !knownNonPeople.contains($0.userID) }) else {
            throw VoiceNoteMatrixError.unavailable
        }
    }

    func voiceNotePeopleEncryption(_ room: Room) async throws -> Bool {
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
        let (data, status) = try await authenticatedHomeserverRequest(path: "/_matrix/client/versions")
        guard status == 200 else { throw VoiceNoteMatrixError.unavailable }
        let versions = try JSONDecoder().decode(Versions.self, from: data)
        let stable = versions.versions.contains("v1.16") || versions.unstable_features?["uk.tcpip.msc4133.stable"] == true
        guard stable || versions.unstable_features?["uk.tcpip.msc4133"] == true else { return nil }
        let prefix = stable ? "/_matrix/client/v3" : "/_matrix/client/unstable/uk.tcpip.msc4133"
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
                && main.wholeMatch(of: /![A-Za-z0-9_=\/+.-]+:[A-Za-z0-9_.:-]+/) != nil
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

struct VoiceNoteSDKUpload {
    let parameters: UploadParameters
    let kind: AttachmentKind

    init(note: OutgoingVoiceNote, provider: VoiceNoteProvider?, encrypted: Bool) throws {
        var extra: [String: String] = [:]
        if let provider { extra[VoiceNoteFormat.providerKey] = provider.rawValue }
        // Desktop's plaintext event declares filename alongside the body. The
        // SDK uses the filename as the body for an attachment without a caption.
        if !encrypted { extra["filename"] = note.filename }
        let extraJSON = extra.isEmpty ? nil : String(decoding: try JSONEncoder().encode(extra), as: UTF8.self)
        parameters = UploadParameters(
            source: .data(bytes: note.bytes, filename: note.filename),
            caption: nil, formattedCaption: nil, mentions: nil, inReplyTo: nil,
            extraContentJson: extraJSON
        )
        // UniFFI truncates the fractional seconds to nanoseconds. Half a
        // nanosecond avoids a rounded-down Double losing a whole wire ms.
        let duration = Double(note.metadata.duration) / 1000 + 0.000_000_000_5
        let info = AudioInfo(duration: duration,
                             size: UInt64(note.bytes.count), mimetype: VoiceNoteFormat.mimeType)
        kind = .voice(audioInfo: info, waveform: note.metadata.sdkWaveform)
    }
}
