import Foundation

// MARK: - Chips signal (`io.atum.chat_chips`)

public enum AppBotChatChipsSignal {
    public static let eventType = "io.atum.chat_chips"
    static let maximumContentBytes = 1_024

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

public struct AppBotChatChipsSignalLedger: Equatable, Sendable {
    public static let maximumSenders = 8
    public private(set) var revisions = [String: Int64]()

    public init() {}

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

    public func revision(from botUserID: String) -> Int64? {
        botUserID.isEmpty ? nil : revisions[botUserID]
    }
}

// MARK: - On-device cache

public struct AppBotChatChipsCacheEntry: Codable, Equatable, Sendable {
    public let slug: String
    public let roomID: String
    public let botUserID: String
    public let roomWasUnencrypted: Bool
    public let savedAtMs: Int64
    public let response: AppBotChatChipsResponse

    public init(slug: String, roomID: String, botUserID: String, savedAtMs: Int64,
                response: AppBotChatChipsResponse) {
        self.slug = slug; self.roomID = roomID; self.botUserID = botUserID
        roomWasUnencrypted = true; self.savedAtMs = savedAtMs; self.response = response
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

public struct AppBotChatChipsDiskCache: Sendable {
    public static let maximumRooms = 24
    static let schemaVersion = 1
    static let maximumBytes = 256 * 1_024
    static let maximumAgeMs: Int64 = 30 * 24 * 60 * 60 * 1_000

    public let directory: URL

    public init(directory: URL? = nil) {
        self.directory = directory
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
                .appendingPathComponent("atum-chat-chips", isDirectory: true)
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("atum-chat-chips", isDirectory: true)
    }

    public static func isAccountKey(_ value: String) -> Bool {
        value.range(of: "\\A[A-Za-z0-9-]{1,64}\\z", options: .regularExpression) != nil
    }

    func fileURL(accountKey: String) -> URL {
        directory.appendingPathComponent(accountKey + ".v1.json", isDirectory: false)
    }

    public func retainOnly(accountKey: String?) {
        let keep = accountKey.flatMap { Self.isAccountKey($0) ? fileURL(accountKey: $0).lastPathComponent : nil }
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for file in files where file.lastPathComponent != keep { try? FileManager.default.removeItem(at: file) }
    }

    public func load(accountKey: String, nowMs: Int64) -> [AppBotChatChipsCacheEntry] {
        guard Self.isAccountKey(accountKey) else { return [] }
        let url = fileURL(accountKey: accountKey)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return [] }
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.intValue <= Self.maximumBytes else {
            clear(accountKey: accountKey); return []
        }
        guard let data = try? Data(contentsOf: url) else { return [] }
        guard let file = try? NativeAPI.decode(File.self, from: data),
              file.schemaVersion == Self.schemaVersion, file.accountKey == accountKey else {
            clear(accountKey: accountKey); return []
        }
        return Self.trimmed(file.rooms, nowMs: nowMs)
    }

    public func save(accountKey: String, entries: [AppBotChatChipsCacheEntry], nowMs: Int64) {
        guard Self.isAccountKey(accountKey) else { return }
        let rooms = Self.trimmed(entries, nowMs: nowMs)
        guard !rooms.isEmpty else { clear(accountKey: accountKey); return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(File(schemaVersion: Self.schemaVersion, accountKey: accountKey, rooms: rooms)),
              data.count <= Self.maximumBytes else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            #if os(iOS)
            var folder = directory, resources = URLResourceValues()
            resources.isExcludedFromBackup = true
            try? folder.setResourceValues(resources)
            try data.write(to: fileURL(accountKey: accountKey),
                           options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try data.write(to: fileURL(accountKey: accountKey), options: .atomic)
            #endif
        } catch {}
    }

    public func clear(accountKey: String) {
        guard Self.isAccountKey(accountKey) else { return }
        try? FileManager.default.removeItem(at: fileURL(accountKey: accountKey))
    }

    static func trimmed(_ entries: [AppBotChatChipsCacheEntry], nowMs: Int64) -> [AppBotChatChipsCacheEntry] {
        var seen = Set<String>(), out = [AppBotChatChipsCacheEntry]()
        for entry in entries.sorted(by: { $0.savedAtMs > $1.savedAtMs }) where entry.isWellFormed {
            guard entry.savedAtMs <= nowMs + 60_000, nowMs - entry.savedAtMs <= maximumAgeMs,
                  seen.insert(entry.slug + "\u{0}" + entry.roomID).inserted else { continue }
            let live = entry.response.chips.filter { $0.expiresAt > nowMs && $0.kind != .url }
            out.append(.init(slug: entry.slug, roomID: entry.roomID, botUserID: entry.botUserID, savedAtMs: entry.savedAtMs,
                             response: .init(revision: entry.response.revision, cleared: entry.response.cleared, chips: live)))
            if out.count == maximumRooms { break }
        }
        return out
    }

    struct File: Codable {
        let schemaVersion: Int
        let accountKey: String
        let rooms: [AppBotChatChipsCacheEntry]
        enum CodingKeys: String, CodingKey { case schemaVersion = "schema_version", accountKey = "account_key", rooms }
    }
}
