import Foundation
import MatrixRustSDK

@MainActor
final class CaptureRoom {
    nonisolated static let marker = "io.atum.capture_room"

    struct Operations {
        let read: @MainActor () async throws -> String?
        let isJoined: @MainActor (String) async throws -> Bool
        let create: @MainActor () async throws -> String
        let write: @MainActor (String) async throws -> Void
        let leave: @MainActor (String) async throws -> Void
        let register: @MainActor (String) async throws -> Void
    }

    private struct Pointer: Codable { let roomId: String }
    private let operations: Operations
    private var ensuring: Task<String, Error>?
    private var candidate: String?

    init(operations: Operations) {
        self.operations = operations
    }

    convenience init(matrix: LiveMatrixSession, intake: CaptureIntakeClient) {
        self.init(operations: Operations(
            read: {
                guard let json = try await matrix.serverGlobalAccountData(eventType: Self.marker) else { return nil }
                return try JSONDecoder().decode(Pointer.self, from: Data(json.utf8)).roomId
            },
            isJoined: { try await matrix.captureJoinedRooms().contains($0) },
            create: { try await matrix.createCaptureRoom() },
            write: { roomID in
                try matrix.runtime.requireCurrent()
                let data = try JSONEncoder().encode(Pointer(roomId: roomID))
                try await matrix.runtime.client.setAccountData(eventType: Self.marker,
                                                               content: String(decoding: data, as: UTF8.self))
            },
            leave: { roomID in
                let path = try matrix.captureRoomPath(roomID)
                let (_, status) = try await matrix.authenticatedHomeserverRequest(
                    path: path + "/leave", method: "POST", body: Data("{}".utf8)
                )
                guard status == 200 else { throw CaptureRoomFailure.unavailable }
            },
            register: { try await intake.register(roomID: $0) }
        ))
    }

    func ensure() async throws -> String {
        if let ensuring { return try await ensuring.value }
        let task = Task { try await resolve() }
        ensuring = task
        defer { ensuring = nil }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func resolve() async throws -> String {
        if let existing = try await joinedPointer() {
            try await adopt(existing)
            return existing
        }

        let created: String
        if let candidate {
            created = candidate
        } else {
            created = try await operations.create()
            candidate = created
        }
        // Check both before and after publishing to narrow the cross-device
        // race. Matrix account data has no compare-and-swap operation.
        if let winner = try await joinedPointer() {
            try await adopt(winner)
            return winner
        }
        try await operations.write(created)
        guard let winner = try await joinedPointer() else { throw CaptureRoomFailure.unavailable }
        try await adopt(winner)
        return winner
    }

    private func joinedPointer() async throws -> String? {
        guard let id = try await operations.read(), Self.isRoomID(id),
              try await operations.isJoined(id) else { return nil }
        return id
    }

    private func adopt(_ winner: String) async throws {
        if let candidate, candidate != winner {
            try await operations.leave(candidate)
        }
        candidate = nil
        try await operations.register(winner)
    }

    nonisolated static func isRoomID(_ value: String) -> Bool {
        isMatrixID(value, sigil: 33)
    }

    nonisolated static func isMatrixID(_ value: String, sigil: UInt8) -> Bool {
        (2...1024).contains(value.utf8.count) && value.utf8.first == sigil
            && value.utf8.allSatisfy { (33...126).contains($0) }
    }
}

enum CaptureRoomFailure: Error { case unavailable, notPrivate }

extension LiveMatrixSession {
    func captureJoinedRooms() async throws -> Set<String> {
        struct Joined: Decodable { let joined_rooms: [String] }
        let (data, status) = try await authenticatedHomeserverRequest(path: "/_matrix/client/v3/joined_rooms")
        guard status == 200 else { throw CaptureRoomFailure.unavailable }
        return Set(try JSONDecoder().decode(Joined.self, from: data).joined_rooms)
    }

    func captureRoomPath(_ id: String) throws -> String {
        guard CaptureRoom.isRoomID(id), let segment = Self.pathSegment(id) else {
            throw CaptureRoomFailure.unavailable
        }
        return "/_matrix/client/v3/rooms/" + segment
    }

    func createCaptureRoom() async throws -> String {
        struct Created: Decodable { let room_id: String }
        // The SDK's CreateRoomParameters has no initial state field. Create
        // the marker with encryption and membership policy in one Matrix write.
        let body: [String: Any] = [
            "name": String(localized: "capture.room.name", defaultValue: "Voice capture", table: "CaptureLocalizable"),
            "topic": String(localized: "capture.room.topic", defaultValue: "Your voice captures", table: "CaptureLocalizable"),
            "preset": "private_chat",
            "visibility": "private",
            "invite": [String](),
            "initial_state": [
                ["type": "m.room.encryption", "state_key": "", "content": ["algorithm": "m.megolm.v1.aes-sha2"]],
                ["type": "m.room.join_rules", "state_key": "", "content": ["join_rule": "invite"]],
                ["type": "m.room.history_visibility", "state_key": "", "content": ["history_visibility": "joined"]],
                ["type": CaptureRoom.marker, "state_key": "", "content": ["v": 1]]
            ] as [[String: Any]]
        ]
        let (data, status) = try await authenticatedHomeserverRequest(
            path: "/_matrix/client/v3/createRoom", method: "POST", body: JSONSerialization.data(withJSONObject: body)
        )
        guard status == 200 else { throw CaptureRoomFailure.unavailable }
        let room = try JSONDecoder().decode(Created.self, from: data).room_id
        guard CaptureRoom.isRoomID(room) else { throw CaptureRoomFailure.unavailable }
        return room
    }

    func requirePrivateCaptureRoom(_ room: Room) async throws -> Bool {
        let path = try captureRoomPath(room.id())
        let (data, status) = try await authenticatedHomeserverRequest(path: path + "/state")
        guard status == 200 else { throw CaptureRoomFailure.unavailable }
        guard try CaptureRoomProof.isValid(data, owner: runtime.client.userId()),
              room.membership() == .joined, room.activeMembersCount() == 1 else { throw CaptureRoomFailure.notPrivate }
        return true
    }

    /// Build requests only for the authenticated Matrix session's HTTPS homeserver.
    func captureHomeserverRequest(path: String, query: [URLQueryItem] = [], timeout: TimeInterval = 10) throws -> URLRequest {
        try Task.checkCancellation()
        try runtime.requireCurrent()
        let session = try runtime.client.session()
        guard var url = URLComponents(string: session.homeserverUrl), url.scheme == "https",
              url.host?.isEmpty == false, url.user == nil, url.password == nil, url.fragment == nil, url.query == nil
        else { throw CaptureRoomFailure.unavailable }
        let base = url.percentEncodedPath.hasSuffix("/") ? String(url.percentEncodedPath.dropLast()) : url.percentEncodedPath
        url.percentEncodedPath = base + path
        if !query.isEmpty {
            url.queryItems = query
            url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let target = url.url else { throw CaptureRoomFailure.unavailable }
        var request = URLRequest(url: target, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpShouldHandleCookies = false
        request.setValue("Bearer " + session.accessToken, forHTTPHeaderField: "Authorization")
        return request
    }
}

enum CaptureRoomProof {
    private struct StateEvent: Decodable {
        let type: String
        let state_key: String
        let content: Content
    }

    private struct Content: Decodable {
        let algorithm: String?
        let join_rule: String?
        let membership: String?
        let v: Int?

        private enum CodingKeys: String, CodingKey { case algorithm, join_rule, membership, v }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            algorithm = try? fields.decode(String.self, forKey: .algorithm)
            join_rule = try? fields.decode(String.self, forKey: .join_rule)
            membership = try? fields.decode(String.self, forKey: .membership)
            v = try? fields.decode(Int.self, forKey: .v)
        }
    }

    static func isValid(_ data: Data, owner: String) throws -> Bool {
        let events = try JSONDecoder().decode([StateEvent].self, from: data)
        func state(_ type: String) -> Content? {
            events.first { $0.type == type && $0.state_key.isEmpty }?.content
        }
        let members = events.filter { $0.type == "m.room.member" }
        let joined = members.filter { $0.content.membership == "join" }
        return state(CaptureRoom.marker)?.v == 1
            && state("m.room.encryption")?.algorithm == "m.megolm.v1.aes-sha2"
            && state("m.room.join_rules")?.join_rule == "invite"
            && joined.map(\.state_key) == [owner]
            && members.allSatisfy { $0.content.membership != nil }
            && !members.contains { ["invite", "knock"].contains($0.content.membership ?? "") }
            && !events.contains { $0.type == "m.room.third_party_invite" }
    }
}
