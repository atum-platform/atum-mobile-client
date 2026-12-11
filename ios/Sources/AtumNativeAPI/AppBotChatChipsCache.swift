import Foundation

// Bot API 1.3 composer chips: the on-device cache that lets a chat show its
// last chips the moment it opens, and the Matrix signal that asks for a new
// read. App-agnostic like the rest of the chips module: nothing here names
// an app; a room is matched by its declared app bot's user ID only.

// MARK: - Chips signal (`io.atum.chat_chips`)

/// The platform's "chips changed" nudge (contract agreed with Platform,
/// 2026-12-11): the room's declared app bot sends a timeline event of type
/// `io.atum.chat_chips` with content `{"revision": <positive int>}`, no body
/// and no msgtype, only in unencrypted rooms. It carries no chips itself;
/// the phone answers it with one coalesced Shell read
/// (`AppBotChatChipsController.noteSignal`).
///
/// The SDK never turns it into a row: every FFI timeline runs
/// `default_event_filter`, which drops custom message-like events, and the
/// unread counter and latest-event preview skip custom types too (see the
/// session log 2026-12-11). The app observes it with
/// `Room.subscribeToMessageLikeEvents` instead.
public enum AppBotChatChipsSignal {
    public static let eventType = "io.atum.chat_chips"
    static let maximumContentBytes = 1_024

    /// The revision this event announces, or nil when the phone must ignore
    /// it: another sender than the room's confirmed app bot, an encrypted
    /// event or room, a body or msgtype (then it is a message, not a
    /// signal), or no positive integer `revision`. Other additive keys are
    /// tolerated.
    public static func revision(sender: String, botUserID: String?, eventIsEncrypted: Bool,
                                roomIsEncrypted: Bool?, contentJSON: String) -> Int64? {
        guard let botUserID, !botUserID.isEmpty, sender == botUserID,
              !eventIsEncrypted, roomIsEncrypted != true,
              contentJSON.utf8.count <= maximumContentBytes,
              let content = try? NativeAPI.decode(Content.self, from: Data(contentJSON.utf8)) else { return nil }
        return content.revision
    }

    struct Content: Decodable {
        let revision: Int64
        init(from decoder: Decoder) throws {
            let c = try decoder.openFields()
            guard !c.contains(Field("body")), !c.contains(Field("msgtype")) else {
                throw ContractViolation.invalidValue
            }
            revision = try c.integer("revision", minimum: 1)
        }
    }
}

/// The open chat's chip signals, held per sender from the moment the room's
/// subscription starts (before its timeline or any chips read), so a signal
/// that lands before the room is verified is not lost: once the chips
/// lifecycle knows the app's bot and has verified the room, it reads that
/// bot's highest revision here and replays it (`noteSignal`). Only the
/// highest revision per sender is kept, for at most `maximumSenders`.
public struct AppBotChatChipsSignalLedger: Equatable, Sendable {
    public static let maximumSenders = 8
    public private(set) var revisions = [String: Int64]()

    public init() {}

    /// Records one `io.atum.chat_chips` event; true when it raised that
    /// sender's revision. My own events never count; the content and
    /// encryption rules are `AppBotChatChipsSignal.revision`'s.
    @discardableResult
    public mutating func record(sender: String, ownUserID: String, eventIsEncrypted: Bool, roomIsEncrypted: Bool?,
                                contentJSON: String) -> Bool {
        guard !sender.isEmpty, sender != ownUserID,
              let revision = AppBotChatChipsSignal.revision(
                  sender: sender, botUserID: sender, eventIsEncrypted: eventIsEncrypted,
                  roomIsEncrypted: roomIsEncrypted, contentJSON: contentJSON),
              revision > (revisions[sender] ?? 0),
              revisions[sender] != nil || revisions.count < Self.maximumSenders else { return false }
        revisions[sender] = revision
        return true
    }

    /// The highest revision the room's declared app bot announced.
    public func revision(from botUserID: String) -> Int64? {
        botUserID.isEmpty ? nil : revisions[botUserID]
    }
}

// MARK: - On-device cache

/// One room's last chips read, with the facts that let it render before the
/// live checks finish: the app bot the room was verified with, and that the
/// room was not encrypted then (only verified, plain rooms are ever written).
public struct AppBotChatChipsCacheEntry: Codable, Equatable, Sendable {
    public let slug: String
    public let roomID: String
    public let botUserID: String
    public let roomWasUnencrypted: Bool
    /// Epoch milliseconds.
    public let savedAtMs: Int64
    public let response: AppBotChatChipsResponse

    public init(slug: String, roomID: String, botUserID: String, savedAtMs: Int64,
                response: AppBotChatChipsResponse) {
        self.slug = slug
        self.roomID = roomID
        self.botUserID = botUserID
        roomWasUnencrypted = true
        self.savedAtMs = savedAtMs
        self.response = response
    }

    enum CodingKeys: String, CodingKey {
        case slug, roomID = "room_id", botUserID = "bot_user_id", roomWasUnencrypted = "room_was_unencrypted"
        case savedAtMs = "saved_at_ms", response
    }

    var isWellFormed: Bool {
        !slug.isEmpty && slug.utf8.count <= 128 && AppBotChatChipsContract.isRoomID(roomID)
            && !botUserID.isEmpty && botUserID.utf8.count <= 255 && roomWasUnencrypted
    }
}

/// The chips cache: one small JSON file per account (its installation key)
/// in the app's Caches directory, excluded from backup. It holds no secret,
/// only what the strip showed. A corrupt, foreign or oversized file is
/// simply absent. Expired chips are dropped on read and write; at most
/// `maximumRooms` rooms are kept (least recently saved go first).
public struct AppBotChatChipsDiskCache: Sendable {
    public static let maximumRooms = 24
    static let schemaVersion = 1
    static let maximumBytes = 256 * 1_024
    /// A room not read for this long is forgotten.
    static let maximumAgeMs: Int64 = 30 * 24 * 60 * 60 * 1_000

    public let directory: URL

    public init(directory: URL? = nil) {
        let base = directory
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
                .appendingPathComponent("atum-chat-chips", isDirectory: true)
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("atum-chat-chips", isDirectory: true)
        self.directory = base
    }

    /// Account keys are opaque local identifiers (an installation UUID).
    public static func isAccountKey(_ value: String) -> Bool {
        value.range(of: "\\A[A-Za-z0-9-]{1,64}\\z", options: .regularExpression) != nil
    }

    func fileURL(accountKey: String) -> URL {
        directory.appendingPathComponent(accountKey + ".v1.json", isDirectory: false)
    }

    /// Keep only this account's file; nil (signed out) removes every file.
    public func retainOnly(accountKey: String?) {
        let keep = accountKey.flatMap { Self.isAccountKey($0) ? fileURL(accountKey: $0).lastPathComponent : nil }
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        else { return }
        for file in files where file.lastPathComponent != keep {
            try? FileManager.default.removeItem(at: file)
        }
    }

    public func load(accountKey: String, nowMs: Int64) -> [AppBotChatChipsCacheEntry] {
        guard Self.isAccountKey(accountKey) else { return [] }
        let url = fileURL(accountKey: accountKey)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return [] }
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.intValue <= Self.maximumBytes else {
            clear(accountKey: accountKey)
            return []
        }
        // Protected data may be locked (a background launch): try later.
        guard let data = try? Data(contentsOf: url) else { return [] }
        guard let file = try? NativeAPI.decode(File.self, from: data),
              file.schemaVersion == Self.schemaVersion, file.accountKey == accountKey else {
            clear(accountKey: accountKey)
            return []
        }
        return Self.trimmed(file.rooms, nowMs: nowMs)
    }

    public func save(accountKey: String, entries: [AppBotChatChipsCacheEntry], nowMs: Int64) {
        guard Self.isAccountKey(accountKey) else { return }
        let rooms = Self.trimmed(entries, nowMs: nowMs)
        guard !rooms.isEmpty else {
            clear(accountKey: accountKey)
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(File(schemaVersion: Self.schemaVersion, accountKey: accountKey,
                                                  rooms: rooms)),
              data.count <= Self.maximumBytes else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            #if os(iOS)
            var folder = directory
            var resources = URLResourceValues()
            resources.isExcludedFromBackup = true
            try? folder.setResourceValues(resources)
            try data.write(to: fileURL(accountKey: accountKey),
                           options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try data.write(to: fileURL(accountKey: accountKey), options: .atomic)
            #endif
        } catch {
            // A cache: a failed write only means the next open reads first.
        }
    }

    public func clear(accountKey: String) {
        guard Self.isAccountKey(accountKey) else { return }
        try? FileManager.default.removeItem(at: fileURL(accountKey: accountKey))
    }

    /// Well-formed, unexpired, one entry per room (the newest), newest first,
    /// at most `maximumRooms`.
    static func trimmed(_ entries: [AppBotChatChipsCacheEntry], nowMs: Int64) -> [AppBotChatChipsCacheEntry] {
        var seen = Set<String>()
        var out = [AppBotChatChipsCacheEntry]()
        for entry in entries.sorted(by: { $0.savedAtMs > $1.savedAtMs }) where entry.isWellFormed {
            guard entry.savedAtMs <= nowMs + 60_000, nowMs - entry.savedAtMs <= maximumAgeMs,
                  seen.insert(entry.slug + "\u{0}" + entry.roomID).inserted else { continue }
            let live = entry.response.chips.filter { $0.expiresAt > nowMs && $0.kind != .url }
            out.append(AppBotChatChipsCacheEntry(
                slug: entry.slug, roomID: entry.roomID, botUserID: entry.botUserID, savedAtMs: entry.savedAtMs,
                response: AppBotChatChipsResponse(revision: entry.response.revision,
                                                  cleared: entry.response.cleared, chips: live)))
            if out.count == maximumRooms { break }
        }
        return out
    }

    struct File: Codable {
        let schemaVersion: Int
        let accountKey: String
        let rooms: [AppBotChatChipsCacheEntry]

        enum CodingKeys: String, CodingKey {
            case schemaVersion = "schema_version", accountKey = "account_key", rooms
        }
    }
}
