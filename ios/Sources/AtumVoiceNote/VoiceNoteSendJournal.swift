import AtumChat
import CryptoKit
import Foundation

/// REQ-VOICE-RETRY-LOST-ACK-01: the composer voice note's additive
/// correlation marker. The SDK's encrypted `sendRaw` picks its own
/// transaction ID (see `CaptureEventSend`), so a send whose acknowledgement
/// was lost is recognised in server history by this marker instead.
public enum VoiceNoteSendMarker {
    public static let key = "io.atum.voice_note"

    public struct Content: Codable, Equatable, Sendable {
        public let v: Int
        public let id: String

        public init(v: Int = 1, id: String) {
            self.v = v
            self.id = id
        }
    }

    public static func content(for draftID: UUID) -> Content {
        Content(id: draftID.uuidString.lowercased())
    }

    /// Merged into the `m.audio` content (`VoiceNoteMatrixSend.content(extra:)`).
    public static func extra(for draftID: UUID) -> [String: Any] {
        [key: ["v": 1, "id": draftID.uuidString.lowercased()] as [String: Any]]
    }

    public static func matches(msgtype: String?, marker: Content?, id: UUID) -> Bool {
        msgtype == "m.audio" && marker?.v == 1 && marker?.id == id.uuidString.lowercased()
    }

    /// Matches a whole (decrypted or plaintext) `m.room.message` content.
    public static func matches(messageContent data: Data, id: UUID) throws -> Bool {
        struct Message: Decodable {
            let msgtype: String?
            let marker: Content?

            enum CodingKeys: String, CodingKey {
                case msgtype
                case marker = "io.atum.voice_note"
            }

            init(from decoder: Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                msgtype = try? fields.decodeIfPresent(String.self, forKey: .msgtype)
                marker = try? fields.decodeIfPresent(Content.self, forKey: .marker)
            }
        }
        let message = try JSONDecoder().decode(Message.self, from: data)
        return matches(msgtype: message.msgtype, marker: message.marker, id: id)
    }
}

/// One composer draft's delivery, scoped to the account and room it was
/// recorded for. Account B's journal lives under a different directory and
/// is never read for Account A's key.
public struct VoiceNoteSendKey: Hashable, Sendable {
    public let accountID: String
    public let roomID: String
    public let draftID: UUID

    public init(accountID: String, roomID: String, draftID: UUID) {
        self.accountID = accountID
        self.roomID = roomID
        self.draftID = draftID
    }
}

public struct VoiceNoteSendRecord: Codable, Equatable, Sendable {
    /// The encrypted attachment already on the homeserver. A retry reuses it.
    public struct UploadedMedia: Codable, Equatable, Sendable {
        public let url: String
        public let descriptorJSON: Data

        public init(url: String, descriptorJSON: Data) {
            self.url = url
            self.descriptorJSON = descriptorJSON
        }
    }

    public enum Submission: Codable, Equatable, Sendable {
        /// `willSubmit` has not fired: the server cannot hold this event.
        case pending
        /// `willSubmit` fired, so the server may hold it. Never submit again
        /// before history proves it absent.
        case unconfirmed(attemptAt: Date, attempts: Int)
        case posted(eventID: String)
    }

    public private(set) var v = 1
    public let draftID: UUID
    public let accountID: String
    public let roomID: String
    /// SHA-256 of the draft's Ogg bytes: a journal entry never settles a
    /// different recording that happens to share its ID.
    public let digest: String
    public internal(set) var uploadedMedia: UploadedMedia?
    /// The room's latest event before the first submission; reconciliation
    /// scans history back to it.
    public internal(set) var boundary: String?
    public internal(set) var submission: Submission = .pending
    /// Submissions so far, kept when an absent echo returns to `.pending`.
    public internal(set) var submissions = 0
    /// Monotonic: once the room was proven encrypted, never send in clear.
    public internal(set) var requiresEncryption = false
    public internal(set) var updatedAt: Date

    init(key: VoiceNoteSendKey, digest: String, now: Date) {
        draftID = key.draftID
        accountID = key.accountID
        roomID = key.roomID
        self.digest = digest
        updatedAt = now
    }

    var key: VoiceNoteSendKey { .init(accountID: accountID, roomID: roomID, draftID: draftID) }
}

/// Crash-safe, account-scoped composer voice-send journal: one atomic,
/// protected JSON file per `(accountID, roomID, draftID)`.
public final class VoiceNoteSendJournal: Sendable {
    public static let retention: TimeInterval = 7 * 24 * 60 * 60
    private let root: URL

    public init(directory: URL = VoiceNoteSendJournal.defaultDirectory) {
        root = directory
    }

    public static var defaultDirectory: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Atum/VoiceNoteSends", isDirectory: true)
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func accountDirectory(_ accountID: String) -> URL {
        root.appendingPathComponent(Self.digest(Data(accountID.utf8)), isDirectory: true)
    }

    private func roomDirectory(_ key: VoiceNoteSendKey) -> URL {
        accountDirectory(key.accountID).appendingPathComponent(Self.digest(Data(key.roomID.utf8)), isDirectory: true)
    }

    private func url(_ key: VoiceNoteSendKey) -> URL {
        roomDirectory(key).appendingPathComponent(key.draftID.uuidString.lowercased() + ".json")
    }

    public func record(_ key: VoiceNoteSendKey) throws -> VoiceNoteSendRecord? {
        let data: Data
        do { data = try Data(contentsOf: url(key)) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        let record = try JSONDecoder().decode(VoiceNoteSendRecord.self, from: data)
        guard record.key == key else { throw VoiceNoteDeliveryError.invalidState }
        return record
    }

    func save(_ record: VoiceNoteSendRecord) throws {
        let directory = roomDirectory(record.key)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: Self.directoryAttributes)
        var excluded = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? excluded.setResourceValues(values)
        try JSONEncoder().encode(record).write(to: url(record.key), options: Self.writeOptions)
    }

    public func remove(_ key: VoiceNoteSendKey) throws {
        do { try FileManager.default.removeItem(at: url(key)) }
        catch CocoaError.fileNoSuchFile {}
    }

    /// Sign-out and account deletion drop everything this account kept.
    public func removeAccount(_ accountID: String) throws {
        do { try FileManager.default.removeItem(at: accountDirectory(accountID)) }
        catch CocoaError.fileNoSuchFile {}
    }

    /// Entries whose draft is gone (a relaunch discards temporary previews).
    public func pruneExpired(now: Date) {
        let manager = FileManager.default
        guard let files = manager.enumerator(at: root, includingPropertiesForKeys: nil) else { return }
        for case let file as URL in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let record = try? JSONDecoder().decode(VoiceNoteSendRecord.self, from: data) else {
                try? manager.removeItem(at: file)
                continue
            }
            if now.timeIntervalSince(record.updatedAt) >= Self.retention { try? manager.removeItem(at: file) }
        }
    }

    private static var directoryAttributes: [FileAttributeKey: Any] {
        #if os(iOS)
        [.posixPermissions: 0o700, .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        #else
        [.posixPermissions: 0o700]
        #endif
    }

    private static var writeOptions: Data.WritingOptions {
        #if os(iOS)
        [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        [.atomic]
        #endif
    }
}

public enum VoiceNoteDeliveryAdmission: Equatable, Sendable {
    case admitted(provider: VoiceNoteProvider?, verifiedEncrypted: Bool)
    case transcriptionRequired(VoiceNoteProvider)
    case transcriptionUnavailable
}

public enum VoiceNoteReconcileResult: Equatable, Sendable {
    case found(String), absent, incomplete
}

public enum VoiceNoteDeliveryOutcome: Equatable, Sendable {
    /// `sendRaw` returned this event.
    case sent(eventID: String)
    /// A lost acknowledgement: history proved the earlier submission landed.
    case reconciled(eventID: String)
    /// An earlier call already recorded the event.
    case alreadySent(eventID: String)
    case transcriptionRequired(VoiceNoteProvider)
    case transcriptionUnavailable

    public var eventID: String? {
        switch self {
        case let .sent(id), let .reconciled(id), let .alreadySent(id): id
        case .transcriptionRequired, .transcriptionUnavailable: nil
        }
    }

    public var sendResult: VoiceNoteSendResult {
        switch self {
        case .sent, .reconciled, .alreadySent: .sent
        case let .transcriptionRequired(provider): .transcriptionRequired(provider)
        case .transcriptionUnavailable: .transcriptionUnavailable
        }
    }
}

public enum VoiceNoteDeliveryError: Error, Equatable, Sendable {
    /// The journal entry belongs to different bytes, account or room.
    case invalidState
    /// History could not prove whether the submission landed; retry later.
    case unresolved
    /// The submission budget is spent and history shows nothing.
    case attemptsExhausted
    /// The room was proven encrypted earlier and is not now.
    case encryptionDowngrade
}

/// The thin seam to Matrix. Each send builds one, so its closures can carry
/// that send's consent, room and account fences.
public struct VoiceNoteDeliveryOperations {
    public struct PreparedUpload: Sendable {
        public let ciphertext: Data
        public let descriptorJSON: Data

        public init(ciphertext: Data, descriptorJSON: Data) {
            self.ciphertext = ciphertext
            self.descriptorJSON = descriptorJSON
        }
    }

    public typealias Submit = @MainActor (
        _ media: VoiceNoteSendRecord.UploadedMedia, _ provider: VoiceNoteProvider?, _ verifiedEncrypted: Bool,
        _ extra: [String: Any], _ willSubmit: @MainActor @Sendable () throws -> Void
    ) async throws -> String

    /// Consent, AI consent, protected memory and room admission. Runs first
    /// on every call, including a retry that only reconciles.
    let admit: @MainActor () async throws -> VoiceNoteDeliveryAdmission
    let prepare: @MainActor () throws -> PreparedUpload
    let upload: @MainActor (Data) async throws -> String
    let latestEvent: @MainActor () async throws -> String?
    let reconcile: @MainActor (_ boundary: String?, _ draftID: UUID) async throws -> VoiceNoteReconcileResult
    /// Must call `willSubmit` immediately before `sendRaw`.
    let submit: Submit

    public init(admit: @escaping @MainActor () async throws -> VoiceNoteDeliveryAdmission,
                prepare: @escaping @MainActor () throws -> PreparedUpload,
                upload: @escaping @MainActor (Data) async throws -> String,
                latestEvent: @escaping @MainActor () async throws -> String?,
                reconcile: @escaping @MainActor (_ boundary: String?, _ draftID: UUID) async throws -> VoiceNoteReconcileResult,
                submit: @escaping Submit) {
        self.admit = admit
        self.prepare = prepare
        self.upload = upload
        self.latestEvent = latestEvent
        self.reconcile = reconcile
        self.submit = submit
    }
}

/// Composer voice-send recovery: a retry after `willSubmit` reconciles server
/// history before it may submit again, so a lost acknowledgement yields one
/// event and one agent turn.
@MainActor
public struct VoiceNoteDeliveryCoordinator {
    public static let maximumSubmissions = 2
    private let journal: VoiceNoteSendJournal
    private let now: @MainActor @Sendable () -> Date

    public init(journal: VoiceNoteSendJournal, now: @escaping @MainActor @Sendable () -> Date = { Date() }) {
        self.journal = journal
        self.now = now
    }

    public func deliver(_ draft: VoiceNoteDraft, key: VoiceNoteSendKey,
                        operations: VoiceNoteDeliveryOperations) async throws -> VoiceNoteDeliveryOutcome {
        guard key.draftID == draft.id else { throw VoiceNoteDeliveryError.invalidState }
        let digest = VoiceNoteSendJournal.digest(draft.bytes)
        guard try journal.record(key).map({ $0.digest == digest }) ?? true else {
            throw VoiceNoteDeliveryError.invalidState
        }

        // Never cached across retries: a revoked grant stops even a reconcile.
        let provider: VoiceNoteProvider?
        let verifiedEncrypted: Bool
        switch try await operations.admit() {
        case let .transcriptionRequired(value): return .transcriptionRequired(value)
        case .transcriptionUnavailable: return .transcriptionUnavailable
        case let .admitted(value, encrypted):
            provider = value
            verifiedEncrypted = encrypted
        }
        try Task.checkCancellation()

        var record = try journal.record(key) ?? VoiceNoteSendRecord(key: key, digest: digest, now: now())
        guard record.digest == digest else { throw VoiceNoteDeliveryError.invalidState }
        switch record.submission {
        case let .posted(eventID):
            try? journal.remove(key)
            return .alreadySent(eventID: eventID)
        case .unconfirmed:
            switch try await operations.reconcile(record.boundary, key.draftID) {
            case let .found(eventID):
                settle(&record, eventID: eventID)
                return .reconciled(eventID: eventID)
            case .incomplete:
                throw VoiceNoteDeliveryError.unresolved
            case .absent:
                guard record.submissions < Self.maximumSubmissions else {
                    throw VoiceNoteDeliveryError.attemptsExhausted
                }
                record.submission = .pending
                try write(&record)
            }
        case .pending:
            break
        }

        guard !record.requiresEncryption || verifiedEncrypted else { throw VoiceNoteDeliveryError.encryptionDowngrade }
        // Retain an upgrade even when this send fails.
        if verifiedEncrypted, !record.requiresEncryption {
            record.requiresEncryption = true
            try write(&record)
        }
        if record.boundary == nil {
            record.boundary = try await operations.latestEvent()
            try write(&record)
        }
        if record.uploadedMedia == nil {
            let prepared = try operations.prepare()
            let url = try await operations.upload(prepared.ciphertext)
            record.uploadedMedia = .init(url: url, descriptorJSON: prepared.descriptorJSON)
            try write(&record)
        }
        guard let media = record.uploadedMedia else { throw VoiceNoteDeliveryError.invalidState }

        let expected = record
        let journal = journal, now = now
        let eventID = try await operations.submit(media, provider, verifiedEncrypted,
                                                  VoiceNoteSendMarker.extra(for: key.draftID)) {
            // Persist ambiguity before sendRaw: a lost response, cancellation
            // or process death all leave `.unconfirmed` on disk.
            guard var current = try journal.record(key), current == expected,
                  current.submissions < Self.maximumSubmissions else {
                throw VoiceNoteDeliveryError.invalidState
            }
            current.submissions += 1
            current.submission = .unconfirmed(attemptAt: now(), attempts: current.submissions)
            current.updatedAt = now()
            try journal.save(current)
        }
        // sendRaw returned the event: that is the delivery, whatever the file says.
        if var submitted = try? journal.record(key) {
            settle(&submitted, eventID: eventID)
        } else {
            try? journal.remove(key)
        }
        return .sent(eventID: eventID)
    }

    /// Explicit discard of a draft: its journal entry goes with it.
    public func discard(_ key: VoiceNoteSendKey) {
        try? journal.remove(key)
    }

    private func write(_ record: inout VoiceNoteSendRecord) throws {
        record.updatedAt = now()
        try journal.save(record)
    }

    /// The entry is finished; keep `.posted` only if removal fails.
    private func settle(_ record: inout VoiceNoteSendRecord, eventID: String) {
        record.submission = .posted(eventID: eventID)
        do { try journal.remove(record.key) } catch { try? write(&record) }
    }
}
