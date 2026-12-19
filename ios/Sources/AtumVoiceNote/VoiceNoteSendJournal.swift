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

    /// Only a submitted note needs to outlive its temporary preview.
    struct Recovery: Codable, Equatable, Sendable {
        let scope: VoiceNoteRecoveryScope
        let protectedGeneration: Int64?
        let bytes: Data
        let duration: Int
        let waveform: [UInt16]
    }
    var recovery: Recovery?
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
    /// Submissions so far, including attempts whose response was lost.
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

public struct VoiceNoteRecoveryScope: Codable, Equatable, Sendable {
    public let installationID: UUID
    public let assistantID: String?

    public init(installationID: UUID, assistantID: String?) {
        self.installationID = installationID
        self.assistantID = assistantID
    }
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

    private func roomDirectory(_ accountID: String, _ roomID: String) -> URL {
        accountDirectory(accountID).appendingPathComponent(Self.digest(Data(roomID.utf8)), isDirectory: true)
    }

    private func url(_ key: VoiceNoteSendKey) -> URL {
        roomDirectory(key.accountID, key.roomID).appendingPathComponent(key.draftID.uuidString.lowercased() + ".json")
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
        let directory = roomDirectory(record.accountID, record.roomID)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: Self.directoryAttributes)
        var excluded = root
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try excluded.setResourceValues(values)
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

    public func removeAll() throws {
        do { try FileManager.default.removeItem(at: root) }
        catch CocoaError.fileNoSuchFile {}
    }

    /// Rebuild the preview from the submitted bytes, never from a new recording.
    public func recover(accountID: String, roomID: String, scope: VoiceNoteRecoveryScope,
                        now: Date = Date()) throws -> (draft: VoiceNoteDraft, protectedGeneration: Int64?)? {
        let directory = roomDirectory(accountID, roomID)
        let files: [URL]
        do { files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        var latest: VoiceNoteSendRecord?
        for file in files where file.pathExtension == "json" {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                  let entry = try record(.init(accountID: accountID, roomID: roomID, draftID: id)),
                  case .unconfirmed = entry.submission, entry.recovery?.scope == scope,
                  now.timeIntervalSince(entry.updatedAt) < Self.retention,
                  entry.updatedAt > (latest?.updatedAt ?? .distantPast) else { continue }
            latest = entry
        }
        guard let latest, let saved = latest.recovery else { return nil }
        guard Self.digest(saved.bytes) == latest.digest,
              let metadata = VoiceNoteMetadata(duration: saved.duration, waveform: saved.waveform)
        else { throw VoiceNoteDeliveryError.invalidState }
        let ogg = try VoiceNoteFile(extension: "ogg")
        try saved.bytes.write(to: ogg.url, options: Self.writeOptions)
        let preview = try VoiceNoteAudio.playbackFile(ogg: ogg.url)
        return (VoiceNoteDraft(id: latest.draftID, preview: preview, bytes: saved.bytes, metadata: metadata),
                saved.protectedGeneration)
    }

    /// A locked phone can make a protected entry temporarily unreadable.
    public func pruneExpired(now: Date) {
        let manager = FileManager.default
        guard let files = manager.enumerator(at: root, includingPropertiesForKeys: nil) else { return }
        for case let file as URL in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let record = try? JSONDecoder().decode(VoiceNoteSendRecord.self, from: data) else { continue }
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
        [.atomic, .completeFileProtection]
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
        _ extra: [String: Any], _ observeEncryption: @MainActor @Sendable (_ encrypted: Bool) throws -> Void,
        _ willSubmit: @MainActor @Sendable () throws -> Void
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
    let isCurrent: @MainActor () -> Bool
    let recoveryScope: VoiceNoteRecoveryScope
    let protectedGeneration: @MainActor () -> Int64?

    public init(admit: @escaping @MainActor () async throws -> VoiceNoteDeliveryAdmission,
                prepare: @escaping @MainActor () throws -> PreparedUpload,
                upload: @escaping @MainActor (Data) async throws -> String,
                latestEvent: @escaping @MainActor () async throws -> String?,
                reconcile: @escaping @MainActor (_ boundary: String?, _ draftID: UUID) async throws -> VoiceNoteReconcileResult,
                isCurrent: @escaping @MainActor () -> Bool,
                recoveryScope: VoiceNoteRecoveryScope,
                protectedGeneration: @escaping @MainActor () -> Int64?,
                submit: @escaping Submit) {
        self.isCurrent = isCurrent
        self.recoveryScope = recoveryScope
        self.protectedGeneration = protectedGeneration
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
    // Same settling interval as CaptureEventSend. Positive echoes are safe immediately.
    public static let absenceDelay: TimeInterval = 120
    private static var inFlight = Set<VoiceNoteSendKey>()
    private let journal: VoiceNoteSendJournal
    private let now: @MainActor @Sendable () -> Date

    public init(journal: VoiceNoteSendJournal, now: @escaping @MainActor @Sendable () -> Date = { Date() }) {
        self.journal = journal
        self.now = now
    }

    public func deliver(_ draft: VoiceNoteDraft, key: VoiceNoteSendKey,
                        operations: VoiceNoteDeliveryOperations) async throws -> VoiceNoteDeliveryOutcome {
        func checkCurrent() throws {
            try Task.checkCancellation()
            guard operations.isCurrent() else { throw VoiceNoteDeliveryError.invalidState }
        }
        try checkCurrent()
        guard key.draftID == draft.id, Self.inFlight.insert(key).inserted else {
            throw VoiceNoteDeliveryError.invalidState
        }
        defer { Self.inFlight.remove(key) }
        let digest = VoiceNoteSendJournal.digest(draft.bytes)
        let original = try journal.record(key)
        if let original {
            guard original.digest == digest, original.v == 1,
                  original.recovery == nil || original.recovery?.scope == operations.recoveryScope
            else { throw VoiceNoteDeliveryError.invalidState }
        }

        let admission = try await operations.admit()
        try checkCurrent()
        let provider: VoiceNoteProvider?
        let verifiedEncrypted: Bool
        switch admission {
        case let .transcriptionRequired(value): return .transcriptionRequired(value)
        case .transcriptionUnavailable: return .transcriptionUnavailable
        case let .admitted(value, encrypted):
            provider = value
            verifiedEncrypted = encrypted
        }
        guard try journal.record(key) == original else { throw VoiceNoteDeliveryError.invalidState }
        var record = original ?? VoiceNoteSendRecord(key: key, digest: digest, now: now())
        if verifiedEncrypted && !record.requiresEncryption {
            record.requiresEncryption = true
            try write(&record)
        }
        switch record.submission {
        case let .posted(eventID):
            try? journal.remove(key)
            return .alreadySent(eventID: eventID)
        case let .unconfirmed(attemptAt, attempts):
            guard attempts == record.submissions, attempts > 0, record.uploadedMedia != nil else {
                throw VoiceNoteDeliveryError.invalidState
            }
            let scanStarted = now()
            let result = try await operations.reconcile(record.boundary, key.draftID)
            try checkCurrent()
            guard try journal.record(key) == record else { throw VoiceNoteDeliveryError.invalidState }
            switch result {
            case let .found(eventID):
                settle(&record, eventID: eventID)
                return .reconciled(eventID: eventID)
            case .incomplete:
                throw VoiceNoteDeliveryError.unresolved
            case .absent:
                guard attempts < Self.maximumSubmissions else { throw VoiceNoteDeliveryError.attemptsExhausted }
                guard scanStarted.timeIntervalSince(attemptAt) >= Self.absenceDelay else {
                    throw VoiceNoteDeliveryError.unresolved
                }
                // Stay unconfirmed until the next willSubmit. A failed final
                // check must not exempt the next tap from reconciliation.
            }
        case .pending:
            guard record.submissions == 0 else { throw VoiceNoteDeliveryError.invalidState }
        }

        guard !record.requiresEncryption || verifiedEncrypted else { throw VoiceNoteDeliveryError.encryptionDowngrade }
        if record.submissions == 0 && record.boundary == nil {
            let before = try journal.record(key)
            let boundary = try await operations.latestEvent()
            try checkCurrent()
            guard try journal.record(key) == before else { throw VoiceNoteDeliveryError.invalidState }
            record.boundary = boundary
            try write(&record)
        }
        if record.uploadedMedia == nil {
            let prepared = try operations.prepare()
            let url = try await operations.upload(prepared.ciphertext)
            try checkCurrent()
            guard try journal.record(key) == record, url.hasPrefix("mxc://") else {
                throw VoiceNoteDeliveryError.invalidState
            }
            record.uploadedMedia = .init(url: url, descriptorJSON: prepared.descriptorJSON)
            try write(&record)
        }
        guard let media = record.uploadedMedia else { throw VoiceNoteDeliveryError.invalidState }

        let observeEncryption: @MainActor @Sendable (Bool) throws -> Void = { encrypted in
            try checkCurrent()
            guard !record.requiresEncryption || encrypted else { throw VoiceNoteDeliveryError.encryptionDowngrade }
            // Keep a late upgrade even if the SDK cache disagrees and prevents submission.
            if encrypted && !record.requiresEncryption {
                guard try journal.record(key) == record else { throw VoiceNoteDeliveryError.invalidState }
                record.requiresEncryption = true
                try write(&record)
            }
        }
        let eventID = try await operations.submit(media, provider, verifiedEncrypted,
                                                  VoiceNoteSendMarker.extra(for: key.draftID), observeEncryption) {
            try checkCurrent()
            guard var current = try journal.record(key), current == record,
                  current.submissions < Self.maximumSubmissions else {
                throw VoiceNoteDeliveryError.invalidState
            }
            current.recovery = .init(scope: operations.recoveryScope, protectedGeneration: operations.protectedGeneration(),
                                     bytes: draft.bytes, duration: draft.metadata.duration, waveform: draft.metadata.waveform)
            current.submissions += 1
            current.submission = .unconfirmed(attemptAt: now(), attempts: current.submissions)
            current.updatedAt = now()
            try journal.save(current)
        }
        try checkCurrent()
        guard var submitted = try journal.record(key), submitted.digest == digest,
              case .unconfirmed = submitted.submission, submitted.submissions == record.submissions + 1
        else { throw VoiceNoteDeliveryError.invalidState }
        settle(&submitted, eventID: eventID)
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
        record.recovery = nil
        record.submission = .posted(eventID: eventID)
        do { try journal.remove(record.key) } catch { try? write(&record) }
    }
}
