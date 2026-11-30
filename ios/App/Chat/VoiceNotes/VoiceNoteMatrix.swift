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

    /// Match desktop's private participant check, including users who left.
    /// The SDK's joined/invited member iterator cannot prove that history.
    private func requireVoiceNoteAssistantRoom(_ room: Room, assistantID: String) async throws {
        struct StateEvent: Decodable {
            struct Content: Decodable {
                let type: String?
                let membership: String?
                let history_visibility: String?
                let algorithm: String?
                let role: String?
            }
            let type: String
            let state_key: String
            let sender: String?
            let content: Content
        }

        let owner = room.ownUserId()
        guard owner != assistantID, let roomID = Self.pathSegment(room.id()),
              room.membership() == .joined, room.activeMembersCount() == 2 else {
            throw VoiceNoteMatrixError.unavailable
        }
        let (data, status) = try await authenticatedHomeserverRequest(path: "/_matrix/client/v3/rooms/\(roomID)/state")
        guard status == 200 else { throw VoiceNoteMatrixError.unavailable }
        let state = try JSONDecoder().decode([StateEvent].self, from: data)
        let members = state.filter { $0.type == "m.room.member" }
        let type = state.first { $0.type == "m.room.create" && $0.state_key.isEmpty }?.content.type
        let history = state.first { $0.type == "m.room.history_visibility" && $0.state_key.isEmpty }?
            .content.history_visibility
        let encryption = state.first { $0.type == "m.room.encryption" && $0.state_key.isEmpty }
        let earlier = state.contains {
            $0.type == "io.atum.conversation" && $0.state_key.isEmpty
                && $0.sender == owner && $0.content.role == "earlier"
        }

        let isPrivate = if let encryption {
            encryption.content.algorithm == "m.megolm.v1.aes-sha2" && history == "joined"
        } else {
            history == "invited" || history == "joined"
        }
        let companyPrivate = state.contains { $0.type == "io.atum.company_private_cos" && $0.state_key.isEmpty }
        guard type == "io.atum.assistant", isPrivate, !earlier, !companyPrivate, members.count == 2,
              Set(members.map(\.state_key)) == [owner, assistantID],
              members.allSatisfy({ $0.content.membership == "join" }),
              room.membership() == .joined, room.activeMembersCount() == 2 else {
            throw VoiceNoteMatrixError.unavailable
        }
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
