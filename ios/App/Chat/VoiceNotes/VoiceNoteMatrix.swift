import AtumChat
import AtumVoiceNote
import Foundation
import MatrixRustSDK

typealias VoiceNoteAssistantRoom = AtumVoiceNote.VoiceNoteAssistantRoom

enum VoiceNoteDestination: Equatable {
    case people
    case assistant(userID: String)
}

enum VoiceNoteMatrixError: Error {
    case unavailable
}

extension LiveMatrixSession {
    // A deallocated session's object address may be reused by its successor.
    private static weak var voiceNoteCacheOwner: LiveMatrixSession?
    private static var voiceNoteAssistantRoomCache = VoiceNoteAssistantRoomVerifier.Cache()

    /// Invalidates cached verified assistant-room ownership (e.g. on consent
    /// revocation, target change, sign-out, or before a post-upload key send).
    func invalidateVoiceNoteAssistantRoomCache(roomID: String? = nil) {
        guard Self.voiceNoteCacheOwner === self else { return }
        Self.voiceNoteAssistantRoomCache.invalidate(targetRoomID: roomID)
    }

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
        // Only a read-only consent lookup can use a warm proof. Grant writes,
        // actual turn admission and Apple bridge requests require server state.
        try await requireVoiceNoteAssistantRoom(room, assistantID: assistantID, bypassCache: confirmed != nil)
        guard isCurrent() else { throw VoiceNoteMatrixError.unavailable }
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
    /// device gave since the last sync is seen. Prefers `MatrixRustSDK`'s
    /// native `room.fetchGlobalAccountDataRaw(eventType:)`, with a safe
    /// fallback when the account has 0 synced rooms.
    func serverGlobalAccountData(eventType: String) async throws -> String? {
        try runtime.requireCurrent()
        if let anchor = rooms.first, let anchorRoom = try? room(id: anchor.roomID) {
            let raw = try await anchorRoom.fetchGlobalAccountDataRaw(eventType: eventType)
            try runtime.requireCurrent()
            return raw
        }
        let userID = try runtime.client.userId()
        guard let user = Self.pathSegment(userID), let type = Self.pathSegment(eventType) else {
            throw VoiceNoteMatrixError.unavailable
        }
        let response = try await homeserverRequest(
            path: "/_matrix/client/v3/user/\(user)/account_data/\(type)", timeout: 10
        )
        if response.status == 200 { return String(data: response.body, encoding: .utf8) }
        guard response.status == 404, VoiceNoteMatrixErrorResponse.code(in: response.body) == "M_NOT_FOUND" else {
            throw VoiceNoteMatrixError.unavailable
        }
        return nil
    }

    /// The composer's encrypted attachment upload (`VoiceNoteDeliveryCoordinator`).
    func uploadVoiceNoteMedia(_ ciphertext: Data) async throws -> String {
        try runtime.requireCurrent()
        return try await runtime.client.uploadMedia(
            mimeType: "application/octet-stream", data: ciphertext, progressWatcher: nil
        )
    }

    /// Single-event room history boundary for lost-ack reconciliation (shared by
    /// composer voice notes and voice capture).
    func latestRoomEventID(roomID: String) async throws -> String? {
        try await captureHistory(roomID: roomID, from: nil, limit: 1).chunk.first?.event_id
    }

    func voiceNoteEncryption(_ room: Room) async throws -> Bool {
        try runtime.requireCurrent()
        guard let encrypted = await SDKTimelineSource.encryption(of: room) else {
            throw VoiceNoteMatrixError.unavailable
        }
        return encrypted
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
            let response = try await homeserverRequest(path: "/_matrix/client/versions", timeout: 10)
            guard response.status == 200 else { throw VoiceNoteMatrixError.unavailable }
            let versions = try JSONDecoder().decode(Versions.self, from: response.body)
            let stable = versions.versions.contains("v1.16") || versions.unstable_features?["uk.tcpip.msc4133.stable"] == true
            guard stable || versions.unstable_features?["uk.tcpip.msc4133"] == true else { return nil }
            prefix = stable ? "/_matrix/client/v3" : "/_matrix/client/unstable/uk.tcpip.msc4133"
            cachedMSC4133ProfilePrefix = prefix
        }
        let profile = try await homeserverRequest(path: prefix + "/profile/" + assistant, timeout: 10)
        if profile.status == 404 { return nil }
        guard profile.status == 200,
              let fields = try JSONSerialization.jsonObject(with: profile.body) as? [String: Any] else {
            throw VoiceNoteMatrixError.unavailable
        }
        return (fields[VoiceNoteFormat.providerKey] as? String).flatMap(VoiceNoteProvider.init(rawValue:))
    }

    /// Like desktop's turn admission, resolve markers from the server's
    /// joined-room set (including rooms this device has yet to sync), while
    /// avoiding an N+1 `/state` HTTP storm via local SDK state filtering,
    /// fail-fast target verification, bounded concurrency (4), and
    /// session/publication-scoped ownership caching.
    @discardableResult
    func requireVoiceNoteAssistantRoom(
        _ room: Room,
        assistantID: String,
        bypassCache: Bool = true
    ) async throws -> Bool {
        try runtime.requireCurrent()
        if Self.voiceNoteCacheOwner !== self {
            Self.voiceNoteAssistantRoomCache = VoiceNoteAssistantRoomVerifier.Cache()
            Self.voiceNoteCacheOwner = self
        }
        let owner = room.ownUserId()
        let target = room.id()
        let sessionID = UInt64(bitPattern: Int64(Int(bitPattern: ObjectIdentifier(self))))
        let rowsByID = Dictionary(rooms.map { ($0.roomID, $0) }, uniquingKeysWith: { first, _ in first })

        do {
            return try await VoiceNoteAssistantRoomVerifier.verify(
                targetRoomID: target,
                owner: owner,
                assistantID: assistantID,
                currentScope: {
                    .init(
                        sessionID: sessionID,
                        sessionEpoch: self.sessionEpoch,
                        accountUserID: self.runtime.ticket.session.userID,
                        roomPublication: self.roomPublication
                    )
                },
                localCachedEncryption: { SDKTimelineSource.cachedEncryption(of: room) },
                bypassCache: bypassCache,
                cache: Self.voiceNoteAssistantRoomCache,
                isTargetStillJoinedWithTwoMembers: {
                    (try? self.runtime.requireCurrent()) != nil && room.membership() == .joined && room.activeMembersCount() == 2
                },
                fetchJoinedRooms: {
                    struct JoinedRooms: Decodable { let joined_rooms: [String] }
                    let response = try await self.homeserverRequest(
                        path: "/_matrix/client/v3/joined_rooms", timeout: 10
                    )
                    guard response.status == 200 else { throw VoiceNoteMatrixError.unavailable }
                    return Set(try JSONDecoder().decode(JoinedRooms.self, from: response.body).joined_rooms)
                },
                inspectLocalRoom: { id in
                    await self.localVoiceNoteAssistantRoomHint(
                        roomID: id,
                        row: rowsByID[id],
                        owner: owner,
                        assistant: assistantID
                    )
                },
                fetchRoomState: { id, isTarget in
                    try await self.fetchVoiceNoteRoomState(id, isTarget: isTarget)
                }
            )
        } catch VoiceNoteMatrixCoreError.unavailable {
            throw VoiceNoteMatrixError.unavailable
        }
    }

    private func localVoiceNoteAssistantRoomHint(
        roomID: String,
        row: LiveMatrixRoomRow?,
        owner: String,
        assistant: String
    ) async -> VoiceNoteAssistantRoomVerifier.LocalRoomHint {
        // A nil display type can mean malformed or oversized create content.
        // Only an explicit non-assistant type is conclusive at the roster layer.
        if let row, row.hasCreateState, let type = row.roomType, type != "io.atum.assistant" {
            return .excluded
        }
        guard let cached = try? runtime.client.getRoom(roomId: roomID) else { return .unknown }
        var hasCreateState = row?.hasCreateState == true && row?.roomType != nil
        if !hasCreateState,
           let create = try? await cached.stateEvents(eventType: .roomCreate).first(where: { $0.stateKey.isEmpty }),
           let fields = (try? JSONSerialization.jsonObject(with: Data(create.contentJson.utf8))) as? [String: Any] {
            guard fields["type"] as? String == "io.atum.assistant" else { return .excluded }
            hasCreateState = true
        }
        let keys = (try? await cached.stateEvents(eventType: .roomMember))?.map(\.stateKey) ?? []
        return VoiceNoteAssistantRoomVerifier.localHint(
            roomType: hasCreateState ? "io.atum.assistant" : nil, hasCreateState: hasCreateState,
            memberStateKeys: keys, owner: owner, assistant: assistant
        )
    }

    private func fetchVoiceNoteRoomState(_ id: String, isTarget: Bool) async throws -> Data? {
        guard let path = Self.pathSegment(id) else { throw VoiceNoteMatrixError.unavailable }
        let response = try await homeserverRequest(path: "/_matrix/client/v3/rooms/\(path)/state", timeout: 10)
        if !isTarget, response.status == 403 || response.status == 404,
           ["M_FORBIDDEN", "M_NOT_FOUND"].contains(VoiceNoteMatrixErrorResponse.code(in: response.body) ?? "") {
            return nil
        }
        guard response.status == 200 else { throw VoiceNoteMatrixError.unavailable }
        return response.body
    }
}

private struct VoiceNoteMatrixErrorResponse: Decodable {
    let errcode: String

    static func code(in data: Data) -> String? {
        (try? JSONDecoder().decode(Self.self, from: data))?.errcode
    }
}

enum VoiceNoteMatrixSend {
    /// REQ-APPLE-INTEGRATIONS-01: told each raw send's room and event ID so a
    /// voice-only owner turn gets its `io.atum.origin` hint (raw sends skip
    /// the client send queue). Nil unless the Apple bridge runs.
    @MainActor static var onRawSendCompleted: (@MainActor (_ roomID: String, _ eventID: String) -> Void)?

    typealias Prepared = VoiceNoteEncryptedAttachment.Prepared
    typealias Descriptor = VoiceNoteEncryptedAttachment.Descriptor

    static func prepare(_ note: OutgoingVoiceNote) throws -> Prepared {
        do {
            return try VoiceNoteEncryptedAttachment.prepare(note)
        } catch {
            throw VoiceNoteMatrixError.unavailable
        }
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
        if isCurrent() { onRawSendCompleted?(room.id(), eventID) }
        return eventID
    }

    static func content(prepared: Descriptor, metadata: VoiceNoteMetadata, filename: String,
                        provider: VoiceNoteProvider? = nil, url: String, extra: [String: Any] = [:]) throws -> String {
        try VoiceNoteEncryptedAttachment.messageContent(
            prepared: prepared,
            metadata: metadata,
            filename: filename,
            provider: provider,
            url: url,
            extra: extra
        )
    }
}

extension LiveConversationStore {
    /// REQ-VOICE-RETRY-LOST-ACK-01: sends through the account- and room-scoped
    /// crash-safe journal with `CaptureReconcile` echo check and REL-B2 AI consent dispatch fence.
    func sendVoiceNote(_ draft: VoiceNoteDraft, journal: VoiceNoteSendJournal, room: Room,
                       matrix: LiveMatrixSession,
                       recoveryScope: VoiceNoteRecoveryScope,
                       protectedGeneration: @escaping @MainActor () -> Int64?,
                       admit: @escaping @MainActor (@escaping @MainActor () -> Bool) async throws -> VoiceNoteDeliveryAdmission,
                       isCurrent: @escaping @MainActor () -> Bool) async throws -> VoiceNoteSendResult {
        guard allowsVoiceNoteComposer, let activeController = activeVoiceNoteController,
              roomIsCurrent?() == true, isCurrent(),
              let note = draft.outgoing(filename: "Voice note.ogg")
        else { throw VoiceNoteMatrixError.unavailable }
        let opened = timelineGeneration, epoch = matrix.sessionEpoch
        let current: @MainActor () -> Bool = { [weak self, weak activeController] in
            guard let self, let activeController else { return false }
            return self.allowsVoiceNoteComposer && self.activeVoiceNoteController === activeController
                && self.timelineGeneration == opened
                && matrix.sessionEpoch == epoch && matrix.runtime.ticket.session.userID == self.ownUserID
                && room.id() == self.roomID && room.ownUserId() == self.ownUserID && room.membership() == .joined
                && (self.kind != .assistant || room.activeMembersCount() == 2)
                && self.roomIsCurrent?() == true && isCurrent()
        }
        let roomID = roomID, sender = ownUserID
        let key = VoiceNoteSendKey(accountID: sender, roomID: roomID, draftID: draft.id)
        let outcome = try await VoiceNoteDeliveryCoordinator(journal: journal).deliver(draft, key: key, operations: .init(
            admit: { [weak self] in
                let admission = try await admit(current)
                guard current() else { throw VoiceNoteMatrixError.unavailable }
                guard case .admitted = admission else { return admission }
                // REL-B2: a voice note meets the same dispatch fence as text.
                guard let self else { throw VoiceNoteMatrixError.unavailable }
                guard await self.admitsQueuedDispatch() else {
                    throw VoiceNoteMatrixError.unavailable
                }
                guard current() else { throw VoiceNoteMatrixError.unavailable }
                return admission
            },
            prepare: {
                let prepared = try VoiceNoteMatrixSend.prepare(note)
                return .init(ciphertext: prepared.ciphertext, descriptorJSON: try JSONEncoder().encode(prepared.descriptor))
            },
            upload: { bytes in
                guard current() else { throw VoiceNoteMatrixError.unavailable }
                return try await matrix.uploadVoiceNoteMedia(bytes)
            },
            latestEvent: {
                guard current() else { throw VoiceNoteMatrixError.unavailable }
                return try await matrix.captureHistory(roomID: roomID, from: nil, limit: 1).chunk.first?.event_id
            },
            reconcile: { boundary, id in
                guard current() else { throw VoiceNoteMatrixError.unavailable }
                switch try await matrix.captureReconcile(roomID: roomID, sender: sender, match: .voiceNote(id),
                                                         boundary: boundary, isCurrent: current) {
                case let .found(eventID): return .found(eventID)
                case .absent: return .absent
                case .incomplete: return .incomplete
                }
            },
            isCurrent: current, recoveryScope: recoveryScope, protectedGeneration: protectedGeneration,
            submit: { media, provider, verifiedEncrypted, extra, observeEncryption, willSubmit in
                let descriptor = try JSONDecoder().decode(VoiceNoteMatrixSend.Descriptor.self, from: media.descriptorJSON)
                return try await VoiceNoteMatrixSend.send(
                    prepared: descriptor, metadata: note.metadata, filename: note.filename, provider: provider,
                    url: media.url, extra: extra, room: room, verifiedEncrypted: verifiedEncrypted,
                    isCurrent: current, readEncryption: {
                        let finalEncryption = try await matrix.voiceNoteEncryption(room)
                        try observeEncryption(finalEncryption)
                        return finalEncryption
                    },
                    willSubmit: willSubmit
                )
            }
        ))
        guard let eventID = outcome.eventID else { return outcome.sendResult }
        guard current() else { return .sent }
        if case .reconciled = outcome { VoiceNoteMatrixSend.onRawSendCompleted?(roomID, eventID) }
        didCompleteRawVoiceNoteSend(eventID: eventID)
        return .sent
    }
}
