import AtumNativeAPI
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

    /// Reads the retired `io.atum.capture_room` pointer from the SDK's synced
    /// global account data cache (zero network cost).
    func cachedCaptureRoomAccountDataID() async -> String? {
        guard (try? runtime.requireCurrent()) != nil else { return nil }
        let raw = try? await runtime.client.accountData(eventType: CaptureRoom.marker)
        return RetiredCaptureRoomClassifier.roomID(fromAccountDataJSON: raw)
    }

    /// Checks whether the SDK's local room state cache already holds the
    /// `io.atum.capture_room` marker state event (zero network cost).
    nonisolated static func hasCaptureRoomMarker(from room: Room) async -> Bool {
        guard let events = try? await room.stateEvents(
            eventType: stateEventTypeFromString(s: CaptureRoom.marker)
        ) else { return false }
        return events.contains {
            $0.stateKey.isEmpty && RetiredCaptureRoomClassifier.isCaptureRoomStateContent($0.contentJson)
        }
    }

    /// Authoritatively checks whether a room carries the `io.atum.capture_room`
    /// state event, checking the local SDK state store before issuing a single
    /// lightweight homeserver state lookup.
    func probeCaptureRoomMarker(roomID: String) async -> RetiredCaptureRoomClassifier.ProbeResult {
        do {
            if let room = try? room(id: roomID), await Self.hasCaptureRoomMarker(from: room) {
                return .captureRoom
            }
            let path = try captureRoomPath(roomID) + "/state/" + CaptureRoom.marker
            let (data, status) = try await authenticatedHomeserverRequest(path: path, timeout: 5)
            return RetiredCaptureRoomClassifier.classifyStateResponse(status: status, body: data)
        } catch {
            return .unavailable
        }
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

/// Authoritative classification for retired v1.0.7 `"Voice capture"`
/// (`io.atum.capture_room`) rooms so they never appear in Home, search,
/// unread badges, or widgets.
enum RetiredCaptureRoomClassifier {
    enum ProbeResult: Equatable, Sendable {
        case captureRoom
        case ordinaryRoom
        case unavailable
    }

    private struct MarkerContent: Decodable {
        let v: Int?
    }

    private struct PointerContent: Decodable {
        let roomId: String?
    }

    private struct PointerEnvelope: Decodable {
        let type: String?
        let content: PointerContent?
    }

    private struct MatrixError: Decodable {
        let errcode: String?
    }

    /// True when an `io.atum.capture_room` room state event content JSON
    /// carries a valid version marker (`{"v": 1}` or newer).
    nonisolated static func isCaptureRoomStateContent(_ contentJSON: String) -> Bool {
        guard let data = contentJSON.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(MarkerContent.self, from: data),
              let version = decoded.v else { return false }
        return version >= 1
    }

    /// Classifies `GET /_matrix/client/v3/rooms/{roomId}/state/io.atum.capture_room`.
    nonisolated static func classifyStateResponse(status: Int?, body: Data) -> ProbeResult {
        if status == 200 {
            let content = String(decoding: body, as: UTF8.self)
            return isCaptureRoomStateContent(content) ? .captureRoom : .ordinaryRoom
        }
        if status == 404,
           (try? JSONDecoder().decode(MatrixError.self, from: body))?.errcode == "M_NOT_FOUND" {
            return .ordinaryRoom
        }
        return .unavailable
    }

    /// Extracts a validated Matrix room ID from Matrix global account data
    /// `io.atum.capture_room` (supporting both bare content JSON and the SDK's
    /// full account-data event envelope).
    nonisolated static func roomID(fromAccountDataJSON json: String?) -> String? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        if let bare = try? JSONDecoder().decode(PointerContent.self, from: data),
           let id = bare.roomId, CaptureRoom.isRoomID(id) {
            return id
        }
        if let envelope = try? JSONDecoder().decode(PointerEnvelope.self, from: data),
           envelope.type == CaptureRoom.marker,
           let id = envelope.content?.roomId, CaptureRoom.isRoomID(id) {
            return id
        }
        return nil
    }

    /// True only for solo encrypted untyped rooms that can legally be a
    /// retired `io.atum.capture_room`. Multi-member human DMs, groups,
    /// agent DMs, app-bot rooms, Team Space rooms, and unencrypted rooms
    /// fail this guard and can never be hidden as capture rooms.
    static func satisfiesCaptureRoomInvariants(_ room: LiveMatrixRoomRow) -> Bool {
        room.memberCount <= 1
            && room.isEncrypted == true
            && room.roomType == nil
            && !MobileRoomTypePolicy.isHiddenFromChats(room.roomType)
            && !TeamSpaceRoomType.isClaimed(room.roomType)
    }

    /// True only for solo encrypted untyped rooms that could be a retired
    /// `io.atum.capture_room` whose custom state was omitted by sliding sync.
    /// Never probes human DMs, groups, agent DMs, app-bot rooms, or Team Space rooms.
    static func shouldProbeState(for room: LiveMatrixRoomRow) -> Bool {
        !room.isCaptureRoom && satisfiesCaptureRoomInvariants(room)
    }
}

/// Persists positively confirmed retired `io.atum.capture_room` room IDs per
/// installation in `UserDefaults`, keyed by `WidgetSnapshot.generation(for:)`,
/// so offline cold launches immediately hide confirmed retired rooms from
/// cached `ChatListSnapshot` rows, live rows, badges, and widgets.
enum RetiredCaptureRoomStore {
    private static let keyPrefix = "capture.retiredRooms."

    static func key(for generation: UUID) -> String {
        keyPrefix + WidgetSnapshot.generation(for: generation)
    }

    static func load(for generation: UUID, defaults: UserDefaults = .standard) -> Set<String> {
        guard let raw = defaults.stringArray(forKey: key(for: generation)) else { return [] }
        return Set(raw.filter(CaptureRoom.isRoomID))
    }

    static func save(_ roomIDs: Set<String>, for generation: UUID, defaults: UserDefaults = .standard) {
        let valid = roomIDs.filter(CaptureRoom.isRoomID).sorted()
        if valid.isEmpty {
            defaults.removeObject(forKey: key(for: generation))
        } else {
            defaults.set(valid, forKey: key(for: generation))
        }
    }

    @discardableResult
    static func record(_ roomIDs: Set<String>, for generation: UUID, defaults: UserDefaults = .standard) -> Set<String> {
        let valid = roomIDs.filter(CaptureRoom.isRoomID)
        guard !valid.isEmpty else { return load(for: generation, defaults: defaults) }
        let merged = load(for: generation, defaults: defaults).union(valid)
        save(merged, for: generation, defaults: defaults)
        return merged
    }

    static func clear(generation: UUID, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key(for: generation))
    }

    static func clearAll(defaults: UserDefaults = .standard) {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(keyPrefix) {
            defaults.removeObject(forKey: key)
        }
    }
}

/// Per-session in-memory cache of `io.atum.capture_room` classifications,
/// keyed by Matrix `roomID`, preventing N+1 network fetches across roster ticks.
///
/// Account-data and registration pointers are treated strictly as high-priority
/// probe hints, never as unverified grounds to hide a room. Only positively
/// confirmed capture rooms (from SDK room state, an authoritative `.captureRoom`
/// probe, or previously confirmed `RetiredCaptureRoomStore` entries) appear in
/// `retiredRoomIDs`.
struct RetiredCaptureRoomCache: Equatable, Sendable {
    static let defaultMaxBatchSize = 5
    static let defaultRetryCooldown: Duration = .seconds(60)

    private(set) var classifications: [String: Bool] = [:]
    private(set) var inFlight: Set<String> = []
    private(set) var retryAfter: [String: ContinuousClock.Instant] = [:]
    private(set) var accountDataRoomID: String?
    private(set) var cachedRegistrationRoomID: String?
    private(set) var sessionEpoch: UInt64?

    let maxBatchSize: Int
    let retryCooldown: Duration

    init(
        maxBatchSize: Int = defaultMaxBatchSize,
        retryCooldown: Duration = defaultRetryCooldown
    ) {
        self.maxBatchSize = max(1, maxBatchSize)
        self.retryCooldown = retryCooldown
    }

    /// Only positively confirmed retired capture room IDs.
    var retiredRoomIDs: Set<String> {
        var result = Set<String>()
        for (roomID, isCapture) in classifications where isCapture {
            result.insert(roomID)
        }
        return result
    }

    @discardableResult
    mutating func setCachedRegistrationRoomID(_ roomID: String?) -> Bool {
        let next = roomID.flatMap { CaptureRoom.isRoomID($0) ? $0 : nil }
        guard next != cachedRegistrationRoomID else { return false }
        cachedRegistrationRoomID = next
        if let next { retryAfter.removeValue(forKey: next) }
        return true
    }

    /// Updates the `io.atum.capture_room` account-data probe hint.
    /// Does not hide the room until positively verified, and drops stale
    /// unverified hints when the pointer changes or is cleared.
    @discardableResult
    mutating func recordAccountDataRoomID(_ roomID: String?) -> Bool {
        let next = roomID.flatMap { CaptureRoom.isRoomID($0) ? $0 : nil }
        guard next != accountDataRoomID else { return false }
        accountDataRoomID = next
        if let next { retryAfter.removeValue(forKey: next) }
        return true
    }

    /// Hydrates previously confirmed retired capture room IDs loaded from
    /// `RetiredCaptureRoomStore` synchronously on cold launch.
    @discardableResult
    mutating func absorbPersistedConfirmed(_ roomIDs: Set<String>) -> Bool {
        var changed = false
        for roomID in roomIDs where CaptureRoom.isRoomID(roomID) {
            if classifications[roomID] != true {
                classifications[roomID] = true
                inFlight.remove(roomID)
                retryAfter.removeValue(forKey: roomID)
                changed = true
            }
        }
        return changed
    }

    /// Absorbs rooms already proven by the SDK's local room state cache.
    /// Returns the set of room IDs newly confirmed as retired capture rooms.
    @discardableResult
    mutating func absorbKnownMarkers(from rooms: [LiveMatrixRoomRow]) -> Set<String> {
        var newlyConfirmed = Set<String>()
        for room in rooms where room.isCaptureRoom {
            if classifications[room.roomID] != true {
                classifications[room.roomID] = true
                inFlight.remove(room.roomID)
                retryAfter.removeValue(forKey: room.roomID)
                newlyConfirmed.insert(room.roomID)
            }
        }
        return newlyConfirmed
    }

    /// Clears abandoned in-flight claims and transient retry cooldowns when
    /// the Matrix session epoch advances, while keeping confirmed results.
    @discardableResult
    mutating func syncSessionEpoch(_ epoch: UInt64) -> Bool {
        guard sessionEpoch != epoch else { return false }
        sessionEpoch = epoch
        inFlight.removeAll()
        retryAfter.removeAll()
        return true
    }

    mutating func clearInFlight() {
        inFlight.removeAll()
    }

    mutating func clearRetryCooldowns() {
        retryAfter.removeAll()
    }

    /// Returns up to `maxBatchSize` candidate room IDs needing an authoritative
    /// state check and marks them in-flight so concurrent roster ticks never
    /// double-fetch. Account-data and registration pointer hints are prioritized
    /// first while still requiring solo encrypted untyped capture invariants.
    mutating func claimRoomsToProbe(
        from rooms: [LiveMatrixRoomRow],
        now: ContinuousClock.Instant = ContinuousClock.now
    ) -> [String] {
        let remainingCapacity = maxBatchSize - inFlight.count
        guard remainingCapacity > 0 else { return [] }

        let hints = Set([accountDataRoomID, cachedRegistrationRoomID].compactMap { $0 })
        var prioritized = [String]()
        var ordinary = [String]()
        var seen = Set<String>()

        for room in rooms where RetiredCaptureRoomClassifier.shouldProbeState(for: room) {
            let roomID = room.roomID
            guard seen.insert(roomID).inserted,
                  classifications[roomID] == nil,
                  !inFlight.contains(roomID) else { continue }
            if let deadline = retryAfter[roomID], now < deadline {
                continue
            }
            if hints.contains(roomID) {
                prioritized.append(roomID)
            } else {
                ordinary.append(roomID)
            }
        }

        let claimed = Array((prioritized + ordinary).prefix(remainingCapacity))
        for roomID in claimed {
            retryAfter.removeValue(forKey: roomID)
            inFlight.insert(roomID)
        }
        return claimed
    }

    /// Records a completed probe result. `.unavailable` records a bounded
    /// per-room retry cooldown so transient failures do not hammer the
    /// homeserver on every roster tick, while still retrying after cooldown
    /// or reconnect.
    @discardableResult
    mutating func finishProbe(
        roomID: String,
        result: RetiredCaptureRoomClassifier.ProbeResult,
        now: ContinuousClock.Instant = ContinuousClock.now
    ) -> Bool {
        inFlight.remove(roomID)
        switch result {
        case .captureRoom:
            retryAfter.removeValue(forKey: roomID)
            let changed = classifications[roomID] != true
            classifications[roomID] = true
            return changed
        case .ordinaryRoom:
            retryAfter.removeValue(forKey: roomID)
            classifications[roomID] = false
            return false
        case .unavailable:
            retryAfter[roomID] = now.advanced(by: retryCooldown)
            return false
        }
    }

    mutating func reset() {
        classifications.removeAll()
        inFlight.removeAll()
        retryAfter.removeAll()
        accountDataRoomID = nil
        cachedRegistrationRoomID = nil
        sessionEpoch = nil
    }
}
