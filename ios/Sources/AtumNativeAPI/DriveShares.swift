import AtumChat
import CryptoKit
import Foundation

// `atum.identity-forward/1` on the phone (platform `spec/identity-forward/v1`,
// README §10 "Public mobile"): receive, open, the revoked and unavailable
// states, then send parity. The authority is one platform grant row; the room
// event carries only its ID (`ChatDriveShare`). Every name, state and byte here
// comes from an authenticated read for the signed-in person. Nothing in this
// file is shown unless `/me` advertises `Atum-Identity-Forward: 1`.

// MARK: Wire constants

public enum DriveShareWire {
    /// Advertised on `/me` when the install has the routes on, and sent on
    /// every `/drive-shares` request (§3).
    public static let header = "Atum-Identity-Forward"
    public static let version = "1"
    /// The ingress stream header (§6.2). Its value is the 43-character grant.
    public static let streamGrantHeader = "Atum-Drive-Share-Grant"
    public static let streamGrantLifetimeMilliseconds: Int64 = 120_000
    public static let routeRoot = "/api/matrix/v1/drive-shares"
    static let baseURL = URL(string: "https://api.atumplatform.com/api/matrix/v1/drive-shares")!
    /// The Drive ingress origin (`company-drive-files` serves `serverUrl` from
    /// the same host). The phone streams only from here, never from a URL a
    /// response names: a share response never carries one.
    public static let ingressOrigin = URL(string: "https://drive.atumplatform.com")!

    static let uuid = "[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}"
    static let matrixUser = "@[!-9;-~]{1,255}:[!-~]{1,255}"
    static let roomID = "![!-9;-~]{1,255}:[!-~]{1,255}"
    static let eventID = "[$][!-~]{1,511}"
    static let transaction = "atum-ds-" + uuid
    static let itemID = "[!-~]+"
    static let displayName = "[^/\\\\\\u0000-\\u001f]+"
    static let contentType = "[A-Za-z0-9!#$&^_.+-]{1,64}/[A-Za-z0-9!#$&^_.+-]{1,63}"
    static let streamGrant = "[A-Za-z0-9_-]{43}"
    static let cursor = "[!-~]+"

    /// The statuses a share route answers with a `share.error.response` body
    /// the phone reads itself. 401 stays with the client's refresh path.
    static let refusalStatuses: Set<Int> = [400, 403, 404, 409, 410, 429, 503]

    /// True only for exactly one `Atum-Identity-Forward: 1` response header.
    public static func isAdvertised(_ headers: [String: String]) -> Bool {
        let values = headers.filter { $0.key.caseInsensitiveCompare(header) == .orderedSame }.map(\.value)
        return values.count == 1 && values[0].trimmingCharacters(in: .whitespaces) == version
    }

    /// The deterministic Matrix transaction ID of a prepare (§4.1 step 6).
    public static func transactionID(for requestID: NativeID) -> String { "atum-ds-" + requestID.rawValue }

    /// The routes of §3, by exact shape. Anything else is refused before a
    /// byte is sent.
    public static func isRoute(_ path: String, method: String) -> Bool {
        guard path.hasPrefix(routeRoot) else { return false }
        let tail = path.dropFirst(routeRoot.count)
        if tail == "/prepare" { return method == "POST" }
        let parts = tail.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 2, parts[0].isEmpty, ChatDriveShare.isGrantID(String(parts[1])) else { return false }
        switch parts.count {
        case 2: return method == "GET"
        case 3: return method == "POST" && ["confirm", "open", "revoke"].contains(parts[2])
        default: return false
        }
    }

    static func url(grantID: NativeID, action: String?) -> URL {
        var url = baseURL.appendingPathComponent(grantID.rawValue)
        if let action { url = url.appendingPathComponent(action) }
        return url
    }

    static var prepareURL: URL { baseURL.appendingPathComponent("prepare") }

    /// `GET /atum/drive-shares/{id}/content` on the Drive ingress.
    public static func contentURL(grantID: NativeID) -> URL {
        ingressOrigin.appendingPathComponent("atum/drive-shares/\(grantID.rawValue)/content")
    }

    /// Sorted keys, unescaped slashes: the exact bytes the fixtures carry.
    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    /// The contract's inbound forbidden names (`platform_to_grantor` and
    /// `platform_to_recipient`), plus any key containing "token" or "secret".
    static let inboundForbidden: Set<String> = [
        "principal", "owner", "payer", "spaceId", "storage", "path", "url", "webDavUrl",
        "permissionId", "opencloudUserId", "rawError", "stderr", "providerMessage",
    ]

    static func rejectForbidden(_ value: Any) throws {
        if let object = value as? [String: Any] {
            for (key, child) in object {
                let lower = key.lowercased()
                guard !inboundForbidden.contains(key), !lower.contains("token"), !lower.contains("secret")
                else { throw ContractViolation.forbiddenField }
                try rejectForbidden(child)
            }
        } else if let array = value as? [Any] {
            for child in array { try rejectForbidden(child) }
        }
    }
}

// MARK: Requests (client → platform)

/// `share.prepare.request`. The phone sends directory and Drive-listing
/// identifiers only, never a principal, owner, path, URL, role or token.
public struct DriveSharePrepareRequest: Codable, Equatable, Sendable {
    public let requestId: NativeID
    public let roomId: String
    public let recipientMatrixUser: String
    public let itemId: String

    public init(requestID: NativeID, roomID: String, recipient: String, itemID: String) throws {
        requestId = requestID
        roomId = try checkedString(roomID, minimum: 4, maximum: 512, pattern: DriveShareWire.roomID)
        recipientMatrixUser = try checkedString(recipient, minimum: 4, maximum: 512, pattern: DriveShareWire.matrixUser)
        itemId = try checkedString(itemID, minimum: 1, maximum: 1_024, pattern: DriveShareWire.itemID)
    }
}

/// `share.confirm.request`: the sent event, by the grantor only.
public struct DriveShareConfirmRequest: Codable, Equatable, Sendable {
    public let grantId: NativeID
    public let roomId: String
    public let eventId: String
    public let matrixTransactionId: String

    public init(grantID: NativeID, roomID: String, eventID: String, transactionID: String) throws {
        grantId = grantID
        roomId = try checkedString(roomID, minimum: 4, maximum: 512, pattern: DriveShareWire.roomID)
        eventId = try checkedString(eventID, minimum: 2, maximum: 512, pattern: DriveShareWire.eventID)
        matrixTransactionId = try checkedString(transactionID, minimum: 44, maximum: 44,
                                                pattern: DriveShareWire.transaction)
    }
}

/// `share.open.request`.
public struct DriveShareOpenRequest: Codable, Equatable, Sendable {
    public let grantId: NativeID
    public init(grantID: NativeID) { grantId = grantID }
}

/// `share.revoke.request`: revoke an active grant or cancel a prepared one.
public struct DriveShareRevokeRequest: Codable, Equatable, Sendable {
    public let grantId: NativeID
    public let requestId: NativeID
    public init(grantID: NativeID, requestID: NativeID) {
        grantId = grantID
        requestId = requestID
    }
}

// MARK: Responses (platform → phone)

public enum DriveShareGrantState: String, Equatable, Sendable, CaseIterable {
    case prepared, active, revoked, cancelled
}

/// `share.prepare.response`. `eventContent` is the exact room event to send
/// (§4.1): the phone never builds it.
public struct DriveSharePrepareResponse: Equatable, Sendable {
    public let state: DriveShareGrantState
    public let grantID: NativeID
    public let requestID: NativeID
    public let revision: Int64
    public let transactionID: String
    /// Canonical JSON of the room event (sorted keys).
    public let eventContent: Data
    public let replayed: Bool

    public static func decode(_ data: Data) throws -> Self {
        let c = try DriveShareObject(data)
        try c.closed(["schemaVersion", "state", "grantId", "requestId", "revision", "kind",
                      "matrixTransactionId", "event", "replayed"])
        try c.schemaVersion()
        let state = try c.grantState("state")
        guard state == .prepared || state == .active else { throw ContractViolation.invalidValue }
        let grantID = try NativeID(try c.string("grantId", 36, 36, DriveShareWire.uuid))
        let requestID = try NativeID(try c.string("requestId", 36, 36, DriveShareWire.uuid))
        let revision = try c.integer("revision", minimum: 1)
        guard try c.string("kind", 1, 16, nil) == ChatDriveShare.Kind.file.rawValue else {
            throw ContractViolation.invalidValue
        }
        let transaction = try c.string("matrixTransactionId", 44, 44, DriveShareWire.transaction)
        guard let event = c.object["event"] as? [String: Any],
              let marker = ChatDriveShare.parse(content: event) else { throw ContractViolation.invalidValue }
        // Invariants `prepare.event_names_the_grant` and `…_kind`, and §4.1
        // step 6: the transaction is the request's own.
        guard marker.grantID == grantID.rawValue, marker.kind == .file,
              transaction == DriveShareWire.transactionID(for: requestID) else { throw ContractViolation.invariant }
        let canonical = try JSONSerialization.data(withJSONObject: event, options: [.sortedKeys, .withoutEscapingSlashes])
        return Self(state: state, grantID: grantID, requestID: requestID, revision: revision,
                    transactionID: transaction, eventContent: canonical, replayed: try c.bool("replayed"))
    }
}

/// `share.confirm.response`: always `active`.
public struct DriveShareConfirmResponse: Equatable, Sendable {
    public let grantID: NativeID
    public let revision: Int64
    public let replayed: Bool

    public static func decode(_ data: Data) throws -> Self {
        let c = try DriveShareObject(data)
        try c.closed(["schemaVersion", "state", "grantId", "revision", "replayed"])
        try c.schemaVersion()
        guard try c.grantState("state") == .active else { throw ContractViolation.invalidValue }
        return Self(grantID: try NativeID(try c.string("grantId", 36, 36, DriveShareWire.uuid)),
                    revision: try c.integer("revision", minimum: 1), replayed: try c.bool("replayed"))
    }
}

/// `share.open.response`: what the recipient may show, and one 120-second
/// stream grant. Never a URL, space, path, owner or provider text.
public struct DriveShareOpenResponse: Equatable, Sendable {
    public let grantID: NativeID
    public let revision: Int64
    public let name: String
    public let size: Int64
    public let contentType: String?
    /// The stream credential. Held in memory for the download only; never
    /// persisted, logged or shown.
    public let streamGrant: String
    public let issuedAtMilliseconds: Int64
    public let expiresAtMilliseconds: Int64

    public static func decode(_ data: Data) throws -> Self {
        let c = try DriveShareObject(data)
        try c.closed(["schemaVersion", "state", "grantId", "revision", "item", "streamGrant"])
        try c.schemaVersion()
        guard try c.string("state", 1, 16, nil) == "ready" else { throw ContractViolation.invalidValue }
        let item = try c.child("item")
        try item.closed(["kind", "name", "size", "contentType"])
        guard try item.string("kind", 1, 16, nil) == ChatDriveShare.Kind.file.rawValue else {
            throw ContractViolation.invalidValue
        }
        let grant = try c.child("streamGrant")
        try grant.closed(["value", "issuedAtMs", "expiresAtMs"])
        let issued = try grant.integer("issuedAtMs", minimum: 0)
        let expires = try grant.integer("expiresAtMs", minimum: 0)
        // Invariant `open.stream_grant_is_short_lived`.
        guard expires <= issued + DriveShareWire.streamGrantLifetimeMilliseconds, expires > issued else {
            throw ContractViolation.invariant
        }
        return Self(grantID: try NativeID(try c.string("grantId", 36, 36, DriveShareWire.uuid)),
                    revision: try c.integer("revision", minimum: 1),
                    name: try item.string("name", 1, 255, DriveShareWire.displayName),
                    size: try item.integer("size", minimum: 0),
                    contentType: try item.optionalString("contentType", 3, 128, DriveShareWire.contentType),
                    streamGrant: try grant.string("value", 43, 43, DriveShareWire.streamGrant),
                    issuedAtMilliseconds: issued, expiresAtMilliseconds: expires)
    }
}

/// `share.revoke.response`: `revoked` (was active) or `cancelled` (was prepared).
public struct DriveShareRevokeResponse: Equatable, Sendable {
    public let state: DriveShareGrantState
    public let grantID: NativeID
    public let revision: Int64
    public let replayed: Bool

    public static func decode(_ data: Data) throws -> Self {
        let c = try DriveShareObject(data)
        try c.closed(["schemaVersion", "state", "grantId", "revision", "replayed"])
        try c.schemaVersion()
        let state = try c.grantState("state")
        guard state == .revoked || state == .cancelled else { throw ContractViolation.invalidValue }
        return Self(state: state, grantID: try NativeID(try c.string("grantId", 36, 36, DriveShareWire.uuid)),
                    revision: try c.integer("revision", minimum: 1), replayed: try c.bool("replayed"))
    }
}

/// `share.receipt`, viewer-filtered. The card's name and state come from here.
public struct DriveShareReceipt: Equatable, Sendable {
    public enum Role: String, Equatable, Sendable { case grantor, recipient }

    public let grantID: NativeID
    public let role: Role
    public let state: DriveShareGrantState
    public let revision: Int64
    public let counterpartMatrixUser: String
    public let name: String?
    public let createdAtMilliseconds: Int64
    public let activatedAtMilliseconds: Int64?
    public let endedAtMilliseconds: Int64?

    public static func decode(_ data: Data) throws -> Self {
        try Self(try DriveShareObject(data))
    }

    init(_ c: DriveShareObject) throws {
        try c.closed(["schemaVersion", "grantId", "role", "state", "revision", "kind", "counterpartMatrixUser",
                      "createdAtMs", "name", "activatedAtMs", "endedAtMs"])
        try c.schemaVersion()
        grantID = try NativeID(try c.string("grantId", 36, 36, DriveShareWire.uuid))
        guard let role = Role(rawValue: try c.string("role", 1, 16, nil)) else { throw ContractViolation.invalidValue }
        self.role = role
        state = try c.grantState("state")
        revision = try c.integer("revision", minimum: 1)
        guard try c.string("kind", 1, 16, nil) == ChatDriveShare.Kind.file.rawValue else {
            throw ContractViolation.invalidValue
        }
        counterpartMatrixUser = try c.string("counterpartMatrixUser", 4, 512, DriveShareWire.matrixUser)
        name = try c.optionalString("name", 1, 255, DriveShareWire.displayName)
        createdAtMilliseconds = try c.integer("createdAtMs", minimum: 0)
        activatedAtMilliseconds = try c.optionalInteger("activatedAtMs")
        endedAtMilliseconds = try c.optionalInteger("endedAtMs")
    }
}

/// `share.list.response`.
public struct DriveShareList: Equatable, Sendable {
    public let items: [DriveShareReceipt]
    public let nextCursor: String?

    public static func decode(_ data: Data) throws -> Self {
        let c = try DriveShareObject(data)
        try c.closed(["schemaVersion", "items", "nextCursor"])
        try c.schemaVersion()
        guard let raw = c.object["items"] as? [Any], raw.count <= 100 else { throw ContractViolation.invalidValue }
        let items = try raw.map { value -> DriveShareReceipt in
            guard let object = value as? [String: Any] else { throw ContractViolation.invalidValue }
            return try DriveShareReceipt(DriveShareObject(object: object))
        }
        guard c.object.keys.contains("nextCursor") else { throw ContractViolation.missingField }
        let cursor: String? = c.object["nextCursor"] is NSNull ? nil
            : try c.string("nextCursor", 1, 512, DriveShareWire.cursor)
        return Self(items: items, nextCursor: cursor)
    }
}

// MARK: Refusals

/// `share.error.response` (§8). A refusal never names whether another person
/// is blocked or whose grant it is; the phone reads the status first.
public struct DriveShareRefusal: Error, Equatable, Sendable {
    public enum Reason: String, Equatable, Sendable, CaseIterable {
        case recipientUnavailable = "recipient_unavailable", roomNotDirect = "room_not_direct"
        case itemNotOwned = "item_not_owned", itemUnavailable = "item_unavailable"
        case grantExists = "grant_exists", deliveryUnconfirmed = "delivery_unconfirmed"
        case shareUnavailable = "share_unavailable", shareRevoked = "share_revoked"
        case grantStateConflict = "grant_state_conflict", streamGrantExpired = "stream_grant_expired"
        case revisionStale = "revision_stale", rateLimited = "rate_limited"
        case providerUnavailable = "provider_unavailable"
    }

    public let status: Int
    /// Absent when the body carried none or one this build does not know.
    public let reason: Reason?
    public let grantID: NativeID?
    public let retryAfterSeconds: Int?

    public init(status: Int, reason: Reason?, grantID: NativeID? = nil, retryAfterSeconds: Int? = nil) {
        self.status = status
        self.reason = reason
        self.grantID = grantID
        self.retryAfterSeconds = retryAfterSeconds
    }

    /// Worth trying again later with the same request (rate limit, provider
    /// down). Everything else is a definitive answer.
    public var isTransient: Bool {
        status == 429 || status == 503 || reason == .rateLimited || reason == .providerUnavailable
    }

    /// The envelope, checked against the HTTP status. An unreadable body
    /// keeps the status alone, which a client must still handle (§8).
    public static func decode(status: Int, body: Data) -> Self {
        guard let c = try? DriveShareObject(body),
              (try? c.closed(["schemaVersion", "error", "reason", "grantId", "retryAfterSeconds"])) != nil,
              (try? c.schemaVersion()) != nil,
              let error = try? c.string("error", 10, 10, "matrix_[0-9]{3}"),
              error == "matrix_\(status)"
        else { return Self(status: status, reason: nil) }
        let reason = (try? c.optionalString("reason", 1, 64, "[a-z_]+")).flatMap { $0 }.flatMap(Reason.init(rawValue:))
        let grant = (try? c.optionalString("grantId", 36, 36, DriveShareWire.uuid)).flatMap { $0 }
            .flatMap { try? NativeID($0) }
        let retry = (try? c.optionalInteger("retryAfterSeconds")).flatMap { $0 }
            .flatMap { (1...86_400).contains($0) ? Int($0) : nil }
        return Self(status: status, reason: reason, grantID: grant, retryAfterSeconds: retry)
    }
}

public enum DriveShareFailure: Error, Equatable, Sendable {
    case refused(DriveShareRefusal)
    /// A response the contract does not allow, or a download that did not add up.
    case invalidResponse
    /// Transport, refresh or custody trouble: nothing definitive was learned.
    case unavailable
    case cancelled
}

// MARK: Card state

/// What one share card shows (§9, README "states: active / revoked /
/// unavailable"). Built from the authenticated receipt or its refusal only.
public enum DriveShareCardState: Equatable, Sendable {
    case loading
    /// Recipient: the file can be opened. Grantor: access is live.
    case active(name: String?, role: DriveShareReceipt.Role)
    /// Grantor only: prepared, delivery not confirmed yet.
    case pending(name: String?)
    /// "Access was removed".
    case revoked(name: String?)
    /// Not yours, not active yet, cancelled, never existed, or the file is
    /// gone: one answer on purpose (§6.1).
    case unavailable
    /// A transient failure; the card offers to try again.
    case failed

    public static func from(_ receipt: DriveShareReceipt) -> Self {
        switch (receipt.state, receipt.role) {
        case (.active, let role): .active(name: receipt.name, role: role)
        case (.prepared, .grantor): .pending(name: receipt.name)
        case (.prepared, .recipient): .unavailable
        case (.revoked, _): .revoked(name: receipt.name)
        case (.cancelled, _): .unavailable
        }
    }

    public static func from(_ failure: Error) -> Self {
        guard case let .refused(refusal)? = failure as? DriveShareFailure else { return .failed }
        if refusal.reason == .shareRevoked || refusal.status == 410 { return .revoked(name: nil) }
        if refusal.isTransient { return .failed }
        switch refusal.status {
        case 403, 404: return .unavailable
        default: return refusal.reason == .shareUnavailable || refusal.reason == .itemUnavailable ? .unavailable : .failed
        }
    }

    /// The grantor may stop sharing a live or prepared grant.
    public var allowsStopSharing: Bool {
        switch self {
        case .active(_, .grantor), .pending: true
        default: false
        }
    }

    /// Only the named recipient opens, and only an active grant.
    public var allowsOpen: Bool {
        if case .active(_, .recipient) = self { return true }
        return false
    }

    public var name: String? {
        switch self {
        case let .active(name, _), let .pending(name), let .revoked(name): name
        case .loading, .unavailable, .failed: nil
        }
    }
}

// MARK: Durable outbox (§4.2, §4.6)

/// One share in flight, kept until confirm succeeds so a restart resends the
/// same event with the same transaction ID and confirms it, never a second
/// grant or a second event. Holds identifiers only: no name, no grant value.
public struct DriveShareOutboxEntry: Codable, Equatable, Sendable {
    public let requestID: String
    public let roomID: String
    public let recipient: String
    public let itemID: String
    public var grantID: String?
    public var transactionID: String?
    public var eventContent: Data?
    public var eventID: String?

    public init(requestID: NativeID, roomID: String, recipient: String, itemID: String) {
        self.requestID = requestID.rawValue
        self.roomID = roomID
        self.recipient = recipient
        self.itemID = itemID
    }
}

/// Account-scoped, in the app's own defaults, like `AccountBetaFeatures`.
@MainActor
public final class DriveShareOutbox {
    private let defaults: UserDefaults
    private var key: String?
    public private(set) var entries = [DriveShareOutboxEntry]()

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func beginAccountScope(_ matrixUserID: String) {
        let digest = SHA256.hash(data: Data(matrixUserID.utf8)).map { String(format: "%02x", $0) }.joined()
        let next = "atum.live.driveShareOutbox.v1." + digest
        guard key != next else { return }
        key = next
        entries = defaults.data(forKey: next)
            .flatMap { try? JSONDecoder().decode([DriveShareOutboxEntry].self, from: $0) } ?? []
    }

    public func endAccountScope() {
        key = nil
        entries = []
    }

    public func entry(itemID: String, roomID: String) -> DriveShareOutboxEntry? {
        entries.first { $0.itemID == itemID && $0.roomID == roomID }
    }

    public func upsert(_ entry: DriveShareOutboxEntry) {
        if let index = entries.firstIndex(where: { $0.requestID == entry.requestID }) {
            entries[index] = entry
        } else {
            entries.append(entry)
        }
        save()
    }

    public func remove(requestID: String) {
        entries.removeAll { $0.requestID == requestID }
        save()
    }

    private func save() {
        guard let key else { return }
        if entries.isEmpty { defaults.removeObject(forKey: key) }
        else if let data = try? JSONEncoder().encode(entries) { defaults.set(data, forKey: key) }
    }
}

// MARK: Send: prepare → send the returned event → confirm

public enum DriveShareSendOutcome: Equatable, Sendable {
    /// Active: the recipient can open it.
    case shared(grantID: NativeID)
    /// An active or prepared grant already covers this file and person (§4.1
    /// step 5). Nothing was sent.
    case alreadyShared(grantID: NativeID?)
    /// A definitive refusal; the entry is gone.
    case refused(DriveShareRefusal.Reason?)
    /// Kept in the outbox: the next attempt or launch resumes it with the
    /// same request and transaction IDs.
    case retryLater
}

/// The three writes of §4.1–§4.3, injected so the flow is tested against the
/// contract fixtures without a network.
public struct DriveShareSendSteps {
    public var prepare: @MainActor (DriveSharePrepareRequest) async throws -> DriveSharePrepareResponse
    /// Sends the exact event content into the room with the given Matrix
    /// transaction ID and returns the event ID.
    public var sendEvent: @MainActor (_ roomID: String, _ transactionID: String, _ content: Data) async throws -> String
    public var confirm: @MainActor (DriveShareConfirmRequest) async throws -> DriveShareConfirmResponse

    public init(prepare: @escaping @MainActor (DriveSharePrepareRequest) async throws -> DriveSharePrepareResponse,
                sendEvent: @escaping @MainActor (String, String, Data) async throws -> String,
                confirm: @escaping @MainActor (DriveShareConfirmRequest) async throws -> DriveShareConfirmResponse) {
        self.prepare = prepare
        self.sendEvent = sendEvent
        self.confirm = confirm
    }
}

@MainActor
public final class DriveShareSender {
    private let outbox: DriveShareOutbox
    private let steps: DriveShareSendSteps
    private let newRequestID: () -> NativeID
    private var running = Set<String>()

    public init(outbox: DriveShareOutbox, steps: DriveShareSendSteps,
                newRequestID: @escaping () -> NativeID = { try! NativeID(UUID().uuidString.lowercased()) }) {
        self.outbox = outbox
        self.steps = steps
        self.newRequestID = newRequestID
    }

    /// One "Share access" tap. A share already in the outbox for this file and
    /// room keeps its request ID, so a repeat tap is the same request.
    public func share(itemID: String, roomID: String, recipient: String) async -> DriveShareSendOutcome {
        let entry = outbox.entry(itemID: itemID, roomID: roomID)
            ?? DriveShareOutboxEntry(requestID: newRequestID(), roomID: roomID, recipient: recipient, itemID: itemID)
        guard (try? DriveSharePrepareRequest(requestID: NativeID(entry.requestID), roomID: entry.roomID,
                                             recipient: entry.recipient, itemID: entry.itemID)) != nil
        else { return .refused(nil) }
        outbox.upsert(entry)
        return await run(entry)
    }

    /// Resume every share a previous run left in flight (launch, sign-in).
    public func resume() async {
        for entry in outbox.entries { _ = await run(entry) }
    }

    private func run(_ start: DriveShareOutboxEntry) async -> DriveShareSendOutcome {
        guard running.insert(start.requestID).inserted else { return .retryLater }
        defer { running.remove(start.requestID) }
        var entry = start
        do {
            let requestID = try NativeID(entry.requestID)
            if entry.grantID == nil {
                let request = try DriveSharePrepareRequest(requestID: requestID, roomID: entry.roomID,
                                                           recipient: entry.recipient, itemID: entry.itemID)
                let prepared = try await steps.prepare(request)
                guard prepared.requestID == requestID else { throw DriveShareFailure.invalidResponse }
                if prepared.state == .active {
                    // A replay of a share this phone already confirmed.
                    outbox.remove(requestID: entry.requestID)
                    return .shared(grantID: prepared.grantID)
                }
                entry.grantID = prepared.grantID.rawValue
                entry.transactionID = prepared.transactionID
                entry.eventContent = prepared.eventContent
                outbox.upsert(entry)
            }
            guard let grant = entry.grantID, let transaction = entry.transactionID, let content = entry.eventContent
            else { throw DriveShareFailure.invalidResponse }
            if entry.eventID == nil {
                // Same transaction ID → same event ID (§4.2): a lost reply is
                // recovered by sending again, never by a second event.
                entry.eventID = try await steps.sendEvent(entry.roomID, transaction, content)
                outbox.upsert(entry)
            }
            guard let eventID = entry.eventID else { throw DriveShareFailure.invalidResponse }
            let confirmed = try await steps.confirm(try DriveShareConfirmRequest(
                grantID: NativeID(grant), roomID: entry.roomID, eventID: eventID, transactionID: transaction))
            guard confirmed.grantID.rawValue == grant else { throw DriveShareFailure.invalidResponse }
            outbox.remove(requestID: entry.requestID)
            return .shared(grantID: confirmed.grantID)
        } catch let DriveShareFailure.refused(refusal) {
            switch refusal.reason {
            case .grantExists?:
                outbox.remove(requestID: entry.requestID)
                return .alreadyShared(grantID: refusal.grantID)
            case .deliveryUnconfirmed?:
                // §8: retry with the same transaction ID. Forget the event ID
                // so the next attempt resends (and gets the same event back).
                entry.eventID = nil
                outbox.upsert(entry)
                return .retryLater
            default:
                if refusal.isTransient { return .retryLater }
                outbox.remove(requestID: entry.requestID)
                return .refused(refusal.reason)
            }
        } catch DriveShareFailure.invalidResponse {
            outbox.remove(requestID: entry.requestID)
            return .refused(nil)
        } catch {
            // Transport or cancellation: ambiguous, so kept for a resume.
            return .retryLater
        }
    }
}

// MARK: Open: a ranged download inside the 120-second grant

/// One ranged read of the ingress.
public struct DriveShareRangeAnswer: Sendable {
    public let status: Int
    public let headers: [String: String]
    public let body: Data
    public init(status: Int, headers: [String: String], body: Data) {
        self.status = status
        self.headers = headers
        self.body = body
    }
}

/// §6.2–§6.3: open, then read the file range by range so a revoke between two
/// ranges stops the next one. An expired or stale stream grant opens again
/// (which says why if the share has ended); every byte goes to `destination`
/// and the size must add up.
@MainActor
public struct DriveShareDownload {
    public var open: @MainActor () async throws -> DriveShareOpenResponse
    public var fetch: @MainActor (_ streamGrant: String, _ range: Range<Int64>) async throws -> DriveShareRangeAnswer
    public var now: @MainActor () -> Date
    public var chunk: Int64
    /// Fresh opens allowed in a row without progress.
    public var reopenLimit: Int

    public init(open: @escaping @MainActor () async throws -> DriveShareOpenResponse,
                fetch: @escaping @MainActor (String, Range<Int64>) async throws -> DriveShareRangeAnswer,
                now: @escaping @MainActor () -> Date = Date.init, chunk: Int64 = 1 << 20, reopenLimit: Int = 3) {
        self.open = open
        self.fetch = fetch
        self.now = now
        self.chunk = chunk
        self.reopenLimit = reopenLimit
    }

    /// Writes the file to `destination` (replaced) and returns the open
    /// answer that named it. On any failure the partial file is removed.
    public func run(to destination: URL) async throws -> DriveShareOpenResponse {
        let manager = FileManager.default
        try? manager.removeItem(at: destination)
        guard manager.createFile(atPath: destination.path, contents: nil) else { throw DriveShareFailure.unavailable }
        do {
            let opened = try await download(to: destination)
            return opened
        } catch {
            try? manager.removeItem(at: destination)
            throw error
        }
    }

    private func download(to destination: URL) async throws -> DriveShareOpenResponse {
        var opened = try await open()
        let first = opened
        let size = opened.size
        guard size <= NativeAPI.maximumInteger else { throw DriveShareFailure.invalidResponse }
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }
        var offset: Int64 = 0
        var reopens = 0
        while offset < size {
            try Task.checkCancellation()
            // Reopen a little before the grant lapses rather than burn a range.
            if Int64(now().timeIntervalSince1970 * 1000) >= opened.expiresAtMilliseconds - 5_000 {
                opened = try await reopen(after: first, count: &reopens)
            }
            let range = offset..<min(offset + chunk, size)
            let answer = try await fetch(opened.streamGrant, range)
            switch answer.status {
            case 206:
                guard let served = Self.contentRange(answer.headers),
                      served == (range.lowerBound, range.upperBound - 1, size),
                      Int64(answer.body.count) == Int64(range.count) else { throw DriveShareFailure.invalidResponse }
                try handle.write(contentsOf: answer.body)
                offset = range.upperBound
                reopens = 0
            case 200:
                guard offset == 0, Int64(answer.body.count) == size else { throw DriveShareFailure.invalidResponse }
                try handle.write(contentsOf: answer.body)
                offset = size
            case 403:
                let refusal = DriveShareRefusal.decode(status: 403, body: answer.body)
                switch refusal.reason {
                case .streamGrantExpired?, .revisionStale?:
                    // The next open says why when the share has ended.
                    opened = try await reopen(after: first, count: &reopens)
                case .shareRevoked?:
                    throw DriveShareFailure.refused(DriveShareRefusal(status: 410, reason: .shareRevoked))
                default:
                    throw DriveShareFailure.refused(refusal)
                }
            default:
                throw DriveShareFailure.refused(DriveShareRefusal.decode(status: answer.status, body: answer.body))
            }
        }
        try handle.synchronize()
        let written = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?
            .int64Value
        guard written == size else { throw DriveShareFailure.invalidResponse }
        return first
    }

    private func reopen(after first: DriveShareOpenResponse, count: inout Int) async throws -> DriveShareOpenResponse {
        count += 1
        guard count <= reopenLimit else { throw DriveShareFailure.unavailable }
        let next = try await open()
        // The file changed under the share: start over rather than splice.
        guard next.grantID == first.grantID, next.size == first.size else { throw DriveShareFailure.invalidResponse }
        return next
    }

    /// `bytes a-b/size`, or nil.
    static func contentRange(_ headers: [String: String]) -> (Int64, Int64, Int64)? {
        let values = headers.filter { $0.key.caseInsensitiveCompare("Content-Range") == .orderedSame }.map(\.value)
        guard values.count == 1, values[0].hasPrefix("bytes ") else { return nil }
        let spec = values[0].dropFirst("bytes ".count)
        let halves = spec.split(separator: "/", omittingEmptySubsequences: false)
        guard halves.count == 2, let total = Int64(halves[1]) else { return nil }
        let bounds = halves[0].split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2, let start = Int64(bounds[0]), let end = Int64(bounds[1]), start <= end else {
            return nil
        }
        return (start, end, total)
    }
}

// MARK: Strict JSON reading

/// A closed JSON object reader for this contract: exact keys, integer tokens
/// only (never `1.0` or `true`), bounded strings, forbidden names refused at
/// every depth before anything is read.
struct DriveShareObject {
    let object: [String: Any]

    init(_ data: Data) throws {
        guard data.count <= 262_144,
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw ContractViolation.invalidValue }
        try DriveShareWire.rejectForbidden(object)
        self.object = object
    }

    init(object: [String: Any]) throws {
        try DriveShareWire.rejectForbidden(object)
        self.object = object
    }

    func closed(_ keys: Set<String>) throws {
        guard Set(object.keys).isSubset(of: keys) else { throw ContractViolation.unknownField }
    }

    func schemaVersion() throws {
        guard try integer("schemaVersion", minimum: 1) == 1 else { throw ContractViolation.invalidValue }
    }

    func child(_ key: String) throws -> DriveShareObject {
        guard let value = object[key] as? [String: Any] else { throw ContractViolation.missingField }
        return try DriveShareObject(object: value)
    }

    func string(_ key: String, _ minimum: Int, _ maximum: Int, _ pattern: String?) throws -> String {
        guard let value = object[key] as? String else { throw ContractViolation.missingField }
        return try checkedString(value, minimum: minimum, maximum: maximum, pattern: pattern)
    }

    func optionalString(_ key: String, _ minimum: Int, _ maximum: Int, _ pattern: String?) throws -> String? {
        guard object.keys.contains(key) else { return nil }
        return try string(key, minimum, maximum, pattern)
    }

    func integer(_ key: String, minimum: Int64) throws -> Int64 {
        guard let number = object[key] as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              !["d", "f"].contains(String(cString: number.objCType)) else { throw ContractViolation.invalidValue }
        let value = number.int64Value
        guard (minimum...NativeAPI.maximumInteger).contains(value) else { throw ContractViolation.invalidValue }
        return value
    }

    func optionalInteger(_ key: String) throws -> Int64? {
        guard object.keys.contains(key) else { return nil }
        return try integer(key, minimum: 0)
    }

    func bool(_ key: String) throws -> Bool {
        guard let number = object[key] as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
            throw ContractViolation.invalidValue
        }
        return number.boolValue
    }

    func grantState(_ key: String) throws -> DriveShareGrantState {
        guard let state = DriveShareGrantState(rawValue: try string(key, 1, 16, nil)) else {
            throw ContractViolation.invalidValue
        }
        return state
    }
}
