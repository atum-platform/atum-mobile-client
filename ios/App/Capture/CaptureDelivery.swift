import AtumChat
import AtumNativeAPI
import Foundation
import Network

/// Bounded exponential backoff with symmetric jitter for transient voice-capture
/// delivery failures (`REQ-VOICE-CAPTURE-STREAMLINE-01` Wave V2a).
enum CaptureBackoffPolicy {
    static let baseDelays: [TimeInterval] = [5, 30, 120, 600]
    static let maxDelay: TimeInterval = 600
    /// ±20% jitter spread around the base schedule.
    static let jitterSpread: Double = 0.2

    /// Computes retry delay for 1-based `attempt`. `jitterUnit` in `0...1`
    /// maps linearly to `(1 - jitterSpread)...(1 + jitterSpread)` (`0.5` is
    /// exact base delay for deterministic tests).
    static func delay(attempt: Int, jitterUnit: Double = 0.5) -> TimeInterval {
        let clampedAttempt = max(1, attempt)
        let base = clampedAttempt <= baseDelays.count ? baseDelays[clampedAttempt - 1] : maxDelay
        let unit = min(1, max(0, jitterUnit))
        let factor = (1 - jitterSpread) + (2 * jitterSpread * unit)
        return base * factor
    }
}

/// Lightweight `NWPathMonitor` adapter that fires `onConnectivityRestored` on
/// `@MainActor` whenever network reachability transitions back to `.satisfied`
/// after being unavailable, so queued voice recordings drain immediately on reconnect.
@MainActor
final class CaptureConnectivityMonitor {
    private let queue = DispatchQueue(label: "com.atum.mobile.capture.connectivity")
    private var monitor: NWPathMonitor?
    private var lastSatisfied: Bool?
    private var onConnectivityRestored: (@MainActor () -> Void)?

    init() {}

    func start(onRestored: @escaping @MainActor () -> Void) {
        stop()
        onConnectivityRestored = onRestored
        let pathMonitor = NWPathMonitor()
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            Task { @MainActor [weak self] in
                self?.recordConnectivity(isSatisfied: satisfied)
            }
        }
        monitor = pathMonitor
        pathMonitor.start(queue: queue)
    }

    func stop() {
        monitor?.pathUpdateHandler = nil
        monitor?.cancel()
        monitor = nil
        lastSatisfied = nil
        onConnectivityRestored = nil
    }

    /// Exposed for unit testing connectivity transitions without hardware radio changes.
    func recordConnectivity(isSatisfied: Bool) {
        let previous = lastSatisfied
        lastSatisfied = isSatisfied
        if isSatisfied, previous == false {
            onConnectivityRestored?()
        }
    }
}

enum CaptureProtectedFiles {
    static func prepare(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700,
                                                             .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var directory = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
    }

    static func write(_ value: some Encodable, at file: URL) throws {
        try writeBytes(JSONEncoder().encode(value), at: file)
    }

    static func writeBytes(_ bytes: Data, at file: URL) throws {
        try bytes.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

struct CaptureEventContent: Codable, Equatable, Sendable {
    static let key = "io.atum.capture"

    private(set) var v = 1
    let id: String
    let recorded_at: String
    let source: CaptureSource
    let tz: String
    let device_id: String

    init(item: CaptureQueue.Item) {
        id = item.id.uuidString.lowercased()
        recorded_at = ISO8601DateFormatter().string(from: item.recordedAt)
        source = item.source
        tz = item.tz
        device_id = item.startDeviceId
    }

    static func filename(recordedAt: Date, timeZoneID: String) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.timeZone = TimeZone(identifier: timeZoneID) ?? TimeZone(secondsFromGMT: 0)
        format.dateFormat = "yyyyMMdd-HHmmss"
        return "capture-" + format.string(from: recordedAt) + ".ogg"
    }
}

/// The descriptor is the commit marker for the pair. A crash before it is
/// written leaves bytes that were never eligible for upload.
enum CapturePreparedFiles {
    static func loadOrPrepare(note: @autoclosure () throws -> OutgoingVoiceNote,
                              files: CaptureQueue.Files) throws -> VoiceNoteMatrixSend.Prepared {
        let descriptorData: Data
        do {
            descriptorData = try Data(contentsOf: files.descriptor)
        } catch CocoaError.fileReadNoSuchFile {
            let prepared = try VoiceNoteMatrixSend.prepare(note())
            try CaptureProtectedFiles.writeBytes(prepared.ciphertext, at: files.encrypted)
            try CaptureProtectedFiles.write(prepared.descriptor, at: files.descriptor)
            return prepared
        }
        let descriptor = try JSONDecoder().decode(VoiceNoteMatrixSend.Descriptor.self, from: descriptorData)
        let bytes = try Data(contentsOf: files.encrypted)
        return try .init(ciphertext: bytes, descriptor: descriptor)
    }
}

@MainActor
final class CaptureDelivery {
    enum Failure: Error {
        case admission, mediaTooLarge, invalidUpload, roomChanged, transcriptionConsentRequired
        /// The assistant publishes no transcription provider yet (or the
        /// homeserver lacks MSC4133). A lookup result, not a proven room
        /// change: delivery retries instead of holding.
        case transcriptionUnavailable
    }

    /// The live roster a held-recording recovery checks against: active
    /// joined cloud assistant rooms (never the cold-launch cache), and
    /// whether roster and room list have settled.
    struct HeldRecoveryRoster: Equatable, Sendable {
        var destinations: [CaptureDestination]
        var settled: Bool
        /// Closed `key=value` tokens saying why (agents read condition, room
        /// list provenance), for the diagnostic log only.
        var why: String = ""
    }

    /// Why a check stopped at `.checking`. Logged on every check; the
    /// stale-data reasons let the caller refresh and look once more.
    enum HeldRecoveryWait: String, Sendable {
        /// Another check or confirmation for this recording is running.
        case busy
        /// Agents read not fresh or the room list not synced yet.
        case rosterUnsettled = "roster_unsettled"
        /// An unconfirmed send needs a sync observed 120 s after it.
        case syncCheckpoint = "sync_checkpoint"
        case reconcileFailed = "reconcile_failed"
        case reconcileIncomplete = "reconcile_incomplete"
        /// The journal changed while the check ran.
        case progressChanged = "progress_changed"
        case roomCheckFailed = "room_check_failed"
        case transcriptionLookup = "transcription_lookup"
        case consentChanged = "consent_changed"
        /// An unconfirmed send with no journal room: it cannot be reconciled.
        case sendRoomMissing = "send_room_missing"

        /// Fresh roster, agents and sync data can clear it.
        var refreshable: Bool {
            switch self {
            case .rosterUnsettled, .syncCheckpoint, .reconcileFailed, .reconcileIncomplete,
                 .roomCheckFailed, .transcriptionLookup: true
            case .busy, .progressChanged, .consentChanged, .sendRoomMissing: false
            }
        }
    }

    /// Brings stale inputs up to date (agents read, synced room list, a
    /// catch-up sync checkpoint) within the caller's own time limit.
    typealias HeldRecoveryRefresh = @MainActor (HeldRecoveryWait) async -> Void

    /// What the owner confirms for a `roomChanged` hold: the assistant and
    /// room it will go to, and the room it was bound to when that changed.
    struct HeldRecoveryProposal: Equatable, Sendable {
        let id: UUID
        let destination: CaptureDestination
        /// Set only when the recording was bound to another room of the same assistant.
        let previousRoomID: String?
        /// Manifest attempts when checked: a retry, delete or second
        /// recovery in between voids this confirmation.
        let attempts: Int
        var verifiedEncrypted = false

        var roomChanged: Bool { previousRoomID != nil }

        /// Same assistant, room and binding; the display name may refresh.
        func confirms(_ other: HeldRecoveryProposal) -> Bool {
            id == other.id && attempts == other.attempts && previousRoomID == other.previousRoomID
                && destination.assistantUserID == other.destination.assistantUserID
                && destination.roomID == other.destination.roomID
        }
    }

    enum HeldRecoveryBlock: Equatable, Sendable {
        /// A transient check: roster still hydrating, a room/consent lookup
        /// failed, or room history is not checkable yet. Try again later.
        case checking
        /// Proven: the intended assistant is no longer an active joined cloud assistant.
        case assistantUnavailable
        /// The intended destination or an earlier send cannot be proven; it stays held.
        case ambiguous
        case aiConsentRequired
        case transcriptionConsentRequired
        /// No longer a `roomChanged` hold (deleted, already recovered, or account changed).
        case notHeld
    }

    enum HeldRecoveryCheck: Equatable, Sendable {
        case confirm(HeldRecoveryProposal)
        /// The original send was found; recorded as delivered without sending again.
        case delivered
        case blocked(HeldRecoveryBlock)
    }

    enum HeldRecoveryResult: Equatable, Sendable {
        /// Released to delivery, pinned to the confirmed assistant and room.
        case queued
        case delivered
        case blocked(HeldRecoveryBlock)
        /// A fresh check found a different destination: the owner must confirm again.
        case changed(HeldRecoveryCheck)
    }

    enum TargetResolution: Equatable, Sendable {
        case resolved(CaptureDestination)
        /// Roster / Matrix sync has not settled yet — wait without holding or burning attempts.
        case pendingHydration
        /// Roster is settled and the target assistant/room is no longer an active joined cloud assistant room.
        case unavailable
    }

    private enum Hold: String {
        case mediaTooLarge, roomChanged, transcriptionConsentRequired
    }

    struct Operations {
        typealias UploadProgressHandler = @MainActor @Sendable (UploadTransferProgress) -> Void

        let ensureRoom: @MainActor () async throws -> String
        let upload: @MainActor (Data, String, UUID, UUID, UploadProgressHandler?) async throws -> String
        let latestEvent: @MainActor (String) async throws -> String?
        let sendCapture: @MainActor (OutgoingVoiceNote, VoiceNoteMatrixSend.Descriptor, String, String,
                                    CaptureEventContent, @MainActor () throws -> Void) async throws -> String
        let sendReceipt: @MainActor (String, String, @MainActor () throws -> Void) async throws -> String
        let reconcile: @MainActor (String, CaptureReconcile.Match, String?) async throws -> CaptureReconcile.Result
        let intake: @MainActor (CaptureIntake) async throws -> CaptureJob
        let status: @MainActor (Int64) async throws -> [CaptureJob]

        init(
            ensureRoom: @escaping @MainActor () async throws -> String,
            upload: @escaping @MainActor (Data, String) async throws -> String,
            latestEvent: @escaping @MainActor (String) async throws -> String?,
            sendCapture: @escaping @MainActor (OutgoingVoiceNote, VoiceNoteMatrixSend.Descriptor, String, String,
                                               CaptureEventContent, @MainActor () throws -> Void) async throws -> String,
            sendReceipt: @escaping @MainActor (String, String, @MainActor () throws -> Void) async throws -> String,
            reconcile: @escaping @MainActor (String, CaptureReconcile.Match, String?) async throws -> CaptureReconcile.Result,
            intake: @escaping @MainActor (CaptureIntake) async throws -> CaptureJob,
            status: @escaping @MainActor (Int64) async throws -> [CaptureJob]
        ) {
            self.ensureRoom = ensureRoom
            self.upload = { bytes, roomID, _, _, _ in try await upload(bytes, roomID) }
            self.latestEvent = latestEvent
            self.sendCapture = sendCapture
            self.sendReceipt = sendReceipt
            self.reconcile = reconcile
            self.intake = intake
            self.status = status
        }

        init(
            ensureRoom: @escaping @MainActor () async throws -> String,
            uploadWithProgress: @escaping @MainActor (Data, String, UUID, UUID, UploadProgressHandler?) async throws -> String,
            latestEvent: @escaping @MainActor (String) async throws -> String?,
            sendCapture: @escaping @MainActor (OutgoingVoiceNote, VoiceNoteMatrixSend.Descriptor, String, String,
                                               CaptureEventContent, @MainActor () throws -> Void) async throws -> String,
            sendReceipt: @escaping @MainActor (String, String, @MainActor () throws -> Void) async throws -> String,
            reconcile: @escaping @MainActor (String, CaptureReconcile.Match, String?) async throws -> CaptureReconcile.Result,
            intake: @escaping @MainActor (CaptureIntake) async throws -> CaptureJob,
            status: @escaping @MainActor (Int64) async throws -> [CaptureJob]
        ) {
            self.ensureRoom = ensureRoom
            self.upload = uploadWithProgress
            self.latestEvent = latestEvent
            self.sendCapture = sendCapture
            self.sendReceipt = sendReceipt
            self.reconcile = reconcile
            self.intake = intake
            self.status = status
        }
    }

    /// Hermes-native direct `m.audio` + MSC4133 transcription delivery into the
    /// owner's chosen cloud assistant Matrix room (no custom intake router).
    struct AssistantDeliveryOperations: Sendable {
        typealias UploadProgressHandler = @MainActor @Sendable (UploadTransferProgress) -> Void

        let resolveTarget: @MainActor (CaptureQueue.Item) async throws -> TargetResolution
        let admitsAIConsent: @MainActor (String) async -> Bool
        let consentRevision: @MainActor () -> UInt64
        let checkTranscriptionConsent: @MainActor (CaptureDestination) async throws -> VoiceNoteTranscription.Decision
        let verifyAssistantRoom: @MainActor (CaptureDestination) async throws -> Bool
        let upload: @MainActor (Data, CaptureDestination, UUID, UUID, UploadProgressHandler?) async throws -> String
        let latestEvent: @MainActor (String) async throws -> String?
        let sendVoiceNote: @MainActor (OutgoingVoiceNote, VoiceNoteMatrixSend.Descriptor, VoiceNoteProvider,
                                       String, CaptureDestination, Bool, CaptureEventContent,
                                       @MainActor () throws -> Void) async throws -> String
        let reconcile: @MainActor (String, CaptureReconcile.Match, String?) async throws -> CaptureReconcile.Result

        init(
            resolveTarget: @escaping @MainActor (CaptureQueue.Item) async throws -> TargetResolution,
            admitsAIConsent: @escaping @MainActor (String) async -> Bool,
            consentRevision: @escaping @MainActor () -> UInt64 = { 0 },
            checkTranscriptionConsent: @escaping @MainActor (CaptureDestination) async throws -> VoiceNoteTranscription.Decision,
            verifyAssistantRoom: @escaping @MainActor (CaptureDestination) async throws -> Bool,
            upload: @escaping @MainActor (Data, CaptureDestination) async throws -> String,
            latestEvent: @escaping @MainActor (String) async throws -> String?,
            sendVoiceNote: @escaping @MainActor (OutgoingVoiceNote, VoiceNoteMatrixSend.Descriptor, VoiceNoteProvider,
                                                 String, CaptureDestination, Bool, CaptureEventContent,
                                                 @MainActor () throws -> Void) async throws -> String,
            reconcile: @escaping @MainActor (String, CaptureReconcile.Match, String?) async throws -> CaptureReconcile.Result
        ) {
            self.resolveTarget = resolveTarget
            self.admitsAIConsent = admitsAIConsent
            self.consentRevision = consentRevision
            self.checkTranscriptionConsent = checkTranscriptionConsent
            self.verifyAssistantRoom = verifyAssistantRoom
            self.upload = { bytes, target, _, _, _ in try await upload(bytes, target) }
            self.latestEvent = latestEvent
            self.sendVoiceNote = sendVoiceNote
            self.reconcile = reconcile
        }

        init(
            resolveTarget: @escaping @MainActor (CaptureQueue.Item) async throws -> TargetResolution,
            admitsAIConsent: @escaping @MainActor (String) async -> Bool,
            consentRevision: @escaping @MainActor () -> UInt64 = { 0 },
            checkTranscriptionConsent: @escaping @MainActor (CaptureDestination) async throws -> VoiceNoteTranscription.Decision,
            verifyAssistantRoom: @escaping @MainActor (CaptureDestination) async throws -> Bool,
            uploadWithProgress: @escaping @MainActor (Data, CaptureDestination, UUID, UUID, UploadProgressHandler?) async throws -> String,
            latestEvent: @escaping @MainActor (String) async throws -> String?,
            sendVoiceNote: @escaping @MainActor (OutgoingVoiceNote, VoiceNoteMatrixSend.Descriptor, VoiceNoteProvider,
                                                 String, CaptureDestination, Bool, CaptureEventContent,
                                                 @MainActor () throws -> Void) async throws -> String,
            reconcile: @escaping @MainActor (String, CaptureReconcile.Match, String?) async throws -> CaptureReconcile.Result
        ) {
            self.resolveTarget = resolveTarget
            self.admitsAIConsent = admitsAIConsent
            self.consentRevision = consentRevision
            self.checkTranscriptionConsent = checkTranscriptionConsent
            self.verifyAssistantRoom = verifyAssistantRoom
            self.upload = uploadWithProgress
            self.latestEvent = latestEvent
            self.sendVoiceNote = sendVoiceNote
            self.reconcile = reconcile
        }
    }

    private struct Progress: Codable, Equatable {
        var roomID: String?
        /// An E2EE proof for this room must survive upload, retry and relaunch.
        /// Older journals have no proof and still require a fresh room check.
        var requiresEncryption: Bool?
        var mxc: String?
        var boundary: String?
        var send = CaptureEventSend()
        var locale: String?
        var nextAttemptAt: Date?
        /// When and how this phone learned the event ID; kept across relaunch
        /// so a replayed pass records the original acknowledgement.
        var acknowledgedAt: Date?
        var acknowledgedVia: CaptureDeliveryEvidence.Acknowledgement?

        mutating func acknowledge(_ via: CaptureDeliveryEvidence.Acknowledgement, at date: Date) {
            guard send.state == .posted, acknowledgedAt == nil else { return }
            acknowledgedAt = date
            acknowledgedVia = via
        }
    }

    private struct ManifestOwner: Decodable {
        let userID: String
        let generation: UUID
        let startDeviceId: String?
        let deviceID: String?
    }

    /// Account-, destination-, and consent-revision-scoped in-memory cache of
    /// proven assistant room & MSC4133 transcription consent preflight state.
    /// Destroyed automatically on account switch / sign-out / session retirement,
    /// and invalidated on consent revocation, destination change, failure, or TTL expiry.
    private struct VerifiedDestinationPreflightCache {
        struct Key: Hashable {
            let ownerUserID: String
            let generation: UUID
            let roomID: String
            let assistantUserID: String
        }

        struct Entry: Equatable {
            let consentRevision: UInt64
            let verifiedAt: Date
            let encrypted: Bool
        }

        static let ttl: TimeInterval = 300

        private var entries: [Key: Entry] = [:]

        func lookup(
            owner: CaptureQueue.Owner,
            target: CaptureDestination,
            consentRevision: UInt64,
            now: Date
        ) -> Entry? {
            let key = Key(
                ownerUserID: owner.account.userID,
                generation: owner.account.generation,
                roomID: target.roomID,
                assistantUserID: target.assistantUserID
            )
            guard let entry = entries[key],
                  entry.consentRevision == consentRevision else {
                return nil
            }
            let age = now.timeIntervalSince(entry.verifiedAt)
            guard age >= 0, age < Self.ttl else { return nil }
            return entry
        }

        mutating func store(
            owner: CaptureQueue.Owner,
            target: CaptureDestination,
            encrypted: Bool,
            consentRevision: UInt64,
            now: Date
        ) {
            let key = Key(
                ownerUserID: owner.account.userID,
                generation: owner.account.generation,
                roomID: target.roomID,
                assistantUserID: target.assistantUserID
            )
            entries[key] = Entry(
                consentRevision: consentRevision,
                verifiedAt: now,
                encrypted: encrypted
            )
        }

        mutating func invalidate(roomID: String? = nil) {
            guard let roomID else {
                entries.removeAll()
                return
            }
            entries = entries.filter { $0.key.roomID != roomID }
        }
    }

    private let queue: CaptureQueue
    private let root: URL
    private let owner: CaptureQueue.Owner
    private let operations: Operations?
    private let assistantOperations: AssistantDeliveryOperations?
    private let isCurrent: NativeDispatchGate
    private let now: @MainActor () -> Date
    private let backoffJitterUnit: @MainActor () -> Double
    private let statusStore: CaptureStatusStore
    private let evidenceStore: CaptureDeliveryEvidenceStore
    private var preflightCache = VerifiedDestinationPreflightCache()
    private var delivering = false
    private var polling = false
    private var postingReceipts = false
    private var statusPollSuspended = false
    private var statusPollBackoffUntil: Date?
    private var statusPollFailureCount = 0
    private var recoveringHeld: Set<UUID> = []
    private var uploadTracker = UploadTransferTracker()

    private(set) var lastIntakeAt: Date?
    /// RD-4 (A7): the single upload attempt currently transferring media bytes, if any.
    private(set) var liveUploadAttempt: CaptureUploadAttempt?
    /// RD-4 (A7): latest validated byte measurement for `liveUploadAttempt`.
    private(set) var liveUploadMeasurement: CaptureUploadMeasurement?
    /// Notifies observers (e.g., `LiveAppModel`) whenever the live upload
    /// attempt or measurement changes or clears.
    var onUploadProgressChanged: (@MainActor (CaptureUploadAttempt?, CaptureUploadMeasurement?) -> Void)?

    init(queue: CaptureQueue, root: URL, owner: CaptureQueue.Owner, operations: Operations,
         isCurrent: @escaping NativeDispatchGate, now: @escaping @MainActor () -> Date = Date.init,
         backoffJitterUnit: @escaping @MainActor () -> Double = { 0.5 }) {
        self.queue = queue
        self.root = root
        self.owner = owner
        self.operations = operations
        self.assistantOperations = nil
        self.isCurrent = isCurrent
        self.now = now
        self.backoffJitterUnit = backoffJitterUnit
        statusStore = CaptureStatusStore(root: root, owner: owner, now: now)
        evidenceStore = CaptureDeliveryEvidenceStore(root: root, userID: owner.account.userID)
    }

    init(queue: CaptureQueue, root: URL, owner: CaptureQueue.Owner, assistantOperations: AssistantDeliveryOperations,
         isCurrent: @escaping NativeDispatchGate, now: @escaping @MainActor () -> Date = Date.init,
         backoffJitterUnit: @escaping @MainActor () -> Double = { 0.5 }) {
        self.queue = queue
        self.root = root
        self.owner = owner
        self.operations = nil
        self.assistantOperations = assistantOperations
        self.isCurrent = isCurrent
        self.now = now
        self.backoffJitterUnit = backoffJitterUnit
        statusStore = CaptureStatusStore(root: root, owner: owner, now: now)
        evidenceStore = CaptureDeliveryEvidenceStore(root: root, userID: owner.account.userID)
    }

    /// Invalidates cached verified destination/consent preflight metadata
    /// (e.g. on consent revocation, destination change, or sign-out).
    func invalidatePreflightCache(roomID: String? = nil) {
        preflightCache.invalidate(roomID: roomID)
    }

    /// Normalizes any non-held owned clips stranded in `.uploading` (e.g. after
    /// background suspension, network drop, or app restart) back to `.queued`
    /// so no recording ever appears stuck in `.sending`.
    @discardableResult
    func recoverStuckUploads() -> Int {
        guard isCurrent(), let items = try? ownedItems() else { return 0 }
        var recovered = 0
        for item in items where item.state == .uploading && !item.isHeld {
            if liveUploadAttempt?.recordingID == item.id { continue }
            if (try? queue.updateDelivery(id: item.id, owner: item.owner) { $0.state = .queued }) != nil {
                recovered += 1
            }
        }
        return recovered
    }

    /// Prepares the outbox for immediate drain on connectivity recovery:
    /// clears stranded `.uploading` states and transient offline backoff timers
    /// while preserving all durable holds and unconfirmed-send reconcile gates.
    @discardableResult
    func prepareForConnectivityRecovery() -> Int {
        guard isCurrent() else { return 0 }
        _ = recoverStuckUploads()
        guard let items = try? ownedItems() else { return 0 }
        var cleared = 0
        for item in items where Self.isRetryable(item) {
            guard let file = try? progressURL(item),
                  FileManager.default.fileExists(atPath: file.path),
                  var progress = try? readProgress(file),
                  progress.send.state != .unconfirmed,
                  progress.nextAttemptAt != nil else { continue }
            progress.nextAttemptAt = nil
            if (try? CaptureProtectedFiles.write(progress, at: file)) != nil {
                cleared += 1
            }
        }
        return cleared
    }

    convenience init(
        queue: CaptureQueue,
        root: URL,
        owner: CaptureQueue.Owner,
        matrix: LiveMatrixSession,
        resolveTarget: @escaping @MainActor (CaptureQueue.Item) async throws -> TargetResolution,
        admitsAIConsent: @escaping @MainActor (String) async -> Bool,
        consentRevision: @escaping @MainActor () -> UInt64 = { 0 },
        /// Every transcription consent answer delivery observes, so the
        /// app's local readiness cache follows the server: `.allowed` marks
        /// the assistant ready for that provider, `.required`/`.unavailable`
        /// drop a stale mark (REQ-CAPTURE-DELIVERY-01).
        onTranscriptionConsentDecision: @escaping @MainActor (CaptureDestination,
                                                              VoiceNoteTranscription.Decision) -> Void = { _, _ in },
        isCurrent: @escaping NativeDispatchGate
    ) {
        self.init(
            queue: queue,
            root: root,
            owner: owner,
            assistantOperations: AssistantDeliveryOperations(
                resolveTarget: resolveTarget,
                admitsAIConsent: admitsAIConsent,
                consentRevision: consentRevision,
                checkTranscriptionConsent: { target in
                    let room = try matrix.room(id: target.roomID)
                    let decision = try await matrix.voiceNoteTranscriptionConsentOnly(
                        room: room,
                        assistantID: target.assistantUserID,
                        isCurrent: isCurrent
                    )
                    if isCurrent() { onTranscriptionConsentDecision(target, decision) }
                    return decision
                },
                verifyAssistantRoom: { target in
                    let room = try matrix.room(id: target.roomID)
                    return try await matrix.requireVoiceNoteAssistantRoom(room, assistantID: target.assistantUserID)
                },
                uploadWithProgress: { bytes, target, recordingID, attemptID, onProgress in
                    let rev = consentRevision()
                    guard isCurrent(), await admitsAIConsent(target.roomID), consentRevision() == rev else {
                        throw Failure.admission
                    }
                    let limit = try await matrix.maxMediaUploadSize()
                    guard UInt64(bytes.count) <= limit else { throw Failure.mediaTooLarge }
                    try matrix.runtime.requireCurrent()
                    guard isCurrent(), consentRevision() == rev,
                          await admitsAIConsent(target.roomID),
                          consentRevision() == rev else {
                        throw Failure.admission
                    }
                    let request = try matrix.captureHomeserverRequest(path: "/_matrix/media/v3/upload", timeout: 180)
                    guard isCurrent(), consentRevision() == rev else { throw Failure.admission }
                    let url = try await Self.uploadMedia(
                        bytes,
                        request: request,
                        recordingID: recordingID,
                        attemptID: attemptID,
                        onProgress: onProgress
                    )
                    guard Self.isLocalMedia(url, userID: owner.account.userID) else { throw Failure.invalidUpload }
                    return url
                },
                latestEvent: { roomID in
                    try await matrix.captureHistory(roomID: roomID, from: nil, limit: 1).chunk.first?.event_id
                },
                sendVoiceNote: { note, descriptor, provider, url, target, verifiedEncrypted, marker, willSubmit in
                    let room = try matrix.room(id: target.roomID)
                    let extra = try JSONSerialization.jsonObject(with: JSONEncoder().encode(marker))
                    return try await VoiceNoteMatrixSend.send(
                        prepared: descriptor,
                        metadata: note.metadata,
                        filename: note.filename,
                        provider: provider,
                        url: url,
                        extra: [CaptureEventContent.key: extra],
                        room: room,
                        verifiedEncrypted: verifiedEncrypted,
                        isCurrent: isCurrent,
                        readEncryption: {
                            guard room.activeMembersCount() == 2 else { throw Failure.roomChanged }
                            return verifiedEncrypted
                        },
                        willSubmit: willSubmit
                    )
                },
                reconcile: { roomID, match, boundary in
                    try await matrix.captureReconcile(roomID: roomID, sender: owner.account.userID,
                                                      match: match, boundary: boundary)
                }
            ),
            isCurrent: isCurrent,
            backoffJitterUnit: { Double.random(in: 0...1) }
        )
    }

    convenience init(queue: CaptureQueue, root: URL, owner: CaptureQueue.Owner, matrix: LiveMatrixSession,
                     room: CaptureRoom, intake: CaptureIntakeClient, isCurrent: @escaping NativeDispatchGate) {
        self.init(queue: queue, root: root, owner: owner, operations: Operations(
            ensureRoom: { try await room.ensure() },
            uploadWithProgress: { bytes, roomID, recordingID, attemptID, onProgress in
                guard try await matrix.requirePrivateCaptureRoom(matrix.room(id: roomID)) else {
                    throw CaptureRoomFailure.notPrivate
                }
                let client = matrix.runtime.client
                let limit = try await client.getMaxMediaUploadSize()
                guard UInt64(bytes.count) <= limit else { throw Failure.mediaTooLarge }
                try matrix.runtime.requireCurrent()
                guard isCurrent() else { throw Failure.admission }
                let request = try matrix.captureHomeserverRequest(path: "/_matrix/media/v3/upload", timeout: 180)
                let url = try await Self.uploadMedia(
                    bytes,
                    request: request,
                    recordingID: recordingID,
                    attemptID: attemptID,
                    onProgress: onProgress
                )
                guard Self.isLocalMedia(url, userID: owner.account.userID) else { throw Failure.invalidUpload }
                return url
            },
            latestEvent: { roomID in
                try await matrix.captureHistory(roomID: roomID, from: nil, limit: 1).chunk.first?.event_id
            },
            sendCapture: { note, descriptor, url, roomID, marker, willSubmit in
                let room = try matrix.room(id: roomID)
                let extra = try JSONSerialization.jsonObject(with: JSONEncoder().encode(marker))
                return try await VoiceNoteMatrixSend.send(
                    prepared: descriptor, metadata: note.metadata, filename: note.filename, url: url,
                    extra: [CaptureEventContent.key: extra], room: room, verifiedEncrypted: true,
                    isCurrent: isCurrent, readEncryption: { try await matrix.requirePrivateCaptureRoom(room) },
                    willSubmit: willSubmit
                )
            },
            sendReceipt: { message, roomID, willSubmit in
                let room = try matrix.room(id: roomID)
                return try await VoiceNoteMatrixSend.sendMessage(
                    message, room: room, verifiedEncrypted: true, isCurrent: isCurrent,
                    readEncryption: { try await matrix.requirePrivateCaptureRoom(room) }, willSubmit: willSubmit
                )
            },
            reconcile: { roomID, match, boundary in
                try await matrix.captureReconcile(roomID: roomID, sender: owner.account.userID,
                                                  match: match, boundary: boundary)
            },
            intake: { try await intake.intake($0) },
            status: { try await intake.status(since: $0) }
        ), isCurrent: isCurrent)
    }

    func jobs() throws -> [CaptureJob] {
        try requireCurrent()
        return try statusStore.records().map(\.job).sorted { $0.statusRevision > $1.statusRevision }
    }

    func recordDecision(_ job: CaptureJob) throws {
        try requireCurrent()
        try statusStore.persist(job)
        resumeStatusPolling()
    }

    func resumeStatusPolling() {
        statusPollSuspended = false
        statusPollBackoffUntil = nil
        statusPollFailureCount = 0
    }

    func deleteStatusHistory() throws {
        try statusStore.delete()
    }

    /// Network acknowledgements recorded for this account, newest first.
    func deliveryEvidence() throws -> [CaptureDeliveryEvidence] {
        try requireCurrent()
        try evidenceStore.pruneExpired(now: now())
        return try evidenceStore.records().sorted { $0.acknowledgedAt > $1.acknowledgedAt }
    }

    /// Captures whose last send left no confirmed event yet: the request
    /// may or may not have reached the homeserver, so status says "checking".
    func unconfirmedSends() throws -> Set<UUID> {
        try requireCurrent()
        var result = Set<UUID>()
        for item in try ownedItems() where [.queued, .uploading, .sent].contains(item.state) {
            if (try? readProgress(progressURL(item)))?.send.state == .unconfirmed { result.insert(item.id) }
        }
        return result
    }

    /// Hermes-native direct delivery: sends queued recordings as `m.audio` +
    /// MSC4133 transcription voice notes straight into the chosen cloud
    /// assistant's verified Matrix room.
    ///
    /// `ignoreBackoff` is only for the owner's explicit "Try now": it skips
    /// the journal's retry deadline and nothing else. The unconfirmed-send
    /// reconcile gate, account, room, encryption, AI consent, transcription
    /// consent and hold checks all still apply, so it can never send twice.
    ///
    /// Returns this pass's own retryable item failures (see
    /// `lastPassFailures`), or nil when no pass ran (one already running, or
    /// no assistant delivery). Throws on a pass-level failure.
    @discardableResult
    func deliverToAssistant(syncObservedAt: Date?, ignoreBackoff: Bool = false) async throws -> [UUID: String]? {
        guard !delivering, let assistantOperations else { return nil }
        delivering = true
        defer { delivering = false }
        try? evidenceStore.pruneExpired(now: now())
        _ = recoverStuckUploads()
        let items = try ownedItems()
        deliveredInPass = []
        lastPassFailures = [:]
        var failures: [UUID: String] = [:]
        logDeliveryPass(items, syncObservedAt: syncObservedAt)
        for item in items where Self.isRetryable(item) {
            try requireCurrent()
            let deferral = deliveryDeferral(item, syncObservedAt: syncObservedAt, ignoreBackoff: ignoreBackoff)
            do {
                try await deliver(item, using: assistantOperations, syncObservedAt: syncObservedAt,
                                  ignoreBackoff: ignoreBackoff)
                // Logged from what this pass did: no queue re-scan that could
                // throw after the item was removed and abort the pass.
                if deliveredInPass.contains(item.id) {
                    logDeliveryItem("item_delivered", code: nil)
                } else {
                    logDeliveryItem("item_waiting", code: deferral ?? "deferred")
                }
            } catch Failure.admission {
                preflightCache.invalidate()
                try requireCurrent()
                logDeliveryItem("item_waiting", code: "admission")
            } catch {
                try requireCurrent()
                let token = try recordFailure(item, error: error)
                if Hold(rawValue: token) == nil {
                    failures[item.id] = token
                    lastPassFailures[item.id] = token
                }
                logDeliveryItem("item_failed", code: Self.snakeCase(token))
            }
        }
        return failures
    }

    /// Recordings the last assistant pass tried and failed with a retryable
    /// error (manifest token, e.g. `transcriptionUnavailable`). Holds are not
    /// failures here: the page shows them as held rows with their own action.
    /// The next pass clears it, so "Try now" never reads it: it takes its own
    /// pass's result from `deliverToAssistant` via `CaptureManualPasses`.
    private(set) var lastPassFailures: [UUID: String] = [:]

    /// Why `deliver` would return early without sending, for the log only.
    private func deliveryDeferral(_ item: CaptureQueue.Item, syncObservedAt: Date?,
                                  ignoreBackoff: Bool) -> String? {
        guard let progress = try? readProgress(progressURL(item)) else { return nil }
        if !ignoreBackoff, let retry = progress.nextAttemptAt, retry > now() { return "backoff" }
        if progress.send.state == .unconfirmed, !progress.send.canReconcile(syncObservedAt: syncObservedAt) {
            return "sync_checkpoint"
        }
        return nil
    }

    private var lastDeliverySummary: (text: String, at: Date)?
    /// Recordings this delivery pass finished (`finishAssistantDelivery`).
    private var deliveredInPass: Set<UUID> = []

    /// One line per pass when anything is queued or held: counts by state and
    /// hold reason. Repeats of the same summary are logged at most every 10 min.
    private func logDeliveryPass(_ items: [CaptureQueue.Item], syncObservedAt: Date?) {
        let open = items.filter { [.queued, .uploading, .sent].contains($0.state) }
        guard !open.isEmpty else { return }
        func count(_ predicate: (CaptureQueue.Item) -> Bool) -> String { String(min(open.filter(predicate).count, 99)) }
        let summary = [
            "retryable=" + count(Self.isRetryable),
            "held_room_changed=" + count { $0.lastError == Hold.roomChanged.rawValue },
            "held_consent=" + count { $0.lastError == Hold.transcriptionConsentRequired.rawValue },
            "held_too_large=" + count { $0.lastError == Hold.mediaTooLarge.rawValue },
            "sync=" + (syncObservedAt.map { Self.ageBucket(now().timeIntervalSince($0)) } ?? "none")
        ].joined(separator: " ")
        if let last = lastDeliverySummary, last.text == summary, now().timeIntervalSince(last.at) < 600 { return }
        lastDeliverySummary = (summary, now())
        LiveFlowLog.capture(.delivery, outcome: "pass_started", detail: summary)
    }

    /// Manifest tokens are camelCase; breadcrumbs keep only lower-case tokens.
    nonisolated static func snakeCase(_ token: String) -> String {
        token.reduce(into: "") { out, character in
            if character.isUppercase { out += "_" + character.lowercased() } else { out.append(character) }
        }
    }

    private func logDeliveryItem(_ outcome: String, code: String?) {
        LiveFlowLog.capture(.delivery, outcome: outcome, code: code)
    }

    /// I1 runs this on foreground, enqueue, and BGProcessingTask. The same
    /// instance coalesces overlapping entry points and fences account changes.
    func deliver(consentVersion: Int, locale: String, syncObservedAt: Date?) async throws {
        guard !delivering, consentVersion == 1, let operations else { return }
        try evidenceStore.pruneExpired(now: now())
        delivering = true
        defer { delivering = false }
        for item in try ownedItems() where Self.isRetryable(item) {
            try requireCurrent()
            do {
                try await deliver(item, using: operations, locale: locale, syncObservedAt: syncObservedAt)
            } catch {
                try requireCurrent()
                try recordFailure(item, error: error)
            }
        }
    }

    func nextDeliveryRetry() throws -> Date? {
        try requireCurrent()
        return try ownedItems().filter(Self.isRetryable)
            .compactMap { item -> Date? in
                let progress = try readProgress(progressURL(item))
                guard progress.send.state != .unconfirmed else { return nil }
                return progress.nextAttemptAt
            }.min()
    }

    /// A foreground/BG batch may contain jobs from other phones. Preserve all
    /// jobs for status UI, and the store creates pending receipts only for ours.
    func pollStatus() async throws {
        guard !polling, !statusPollSuspended, let operations else { return }
        if let until = statusPollBackoffUntil, now() < until { return }
        polling = true
        defer { polling = false }
        do {
            while true {
                try requireCurrent()
                let jobs = try await operations.status(statusStore.cursor)
                try requireCurrent()
                try statusStore.persistPage(jobs)
                resumeStatusPolling()
                if jobs.count < 50 { return }
            }
        } catch {
            if Self.isStatusPollRefusal(error) {
                statusPollSuspended = true
                statusPollBackoffUntil = nil
                statusPollFailureCount = 0
            } else if !(error is CancellationError) && !(error is NativeDispatchBlocked) {
                statusPollFailureCount = min(statusPollFailureCount + 1, 6)
                let delay = min(TimeInterval(120), TimeInterval(1 << statusPollFailureCount) * 2)
                statusPollBackoffUntil = now().addingTimeInterval(delay)
            }
            throw error
        }
    }

    func nextStatusPollDelay() throws -> TimeInterval? {
        guard !statusPollSuspended else { return nil }
        let base: TimeInterval?
        if try jobs().contains(where: { $0.command?.state == .queued }) {
            base = 2
        } else if let lastIntakeAt, now().timeIntervalSince(lastIntakeAt) < 120 {
            base = 10
        } else {
            base = nil
        }
        guard let base else { return nil }
        if let until = statusPollBackoffUntil {
            return max(base, max(0, until.timeIntervalSince(now())))
        }
        return base
    }

    private static func isStatusPollRefusal(_ error: any Error) -> Bool {
        if let failure = error as? CaptureIntakeClient.Failure {
            return failure.status == 401 || failure.status == 403 || failure.status == 404
        }
        if case .authenticationRefused? = error as? NativeDomainClientFailure {
            return true
        }
        return false
    }

    func postReceipts(syncObservedAt: Date?, body: @MainActor (CaptureStatusStore.Receipt) -> String = { $0.localizedBody() }) async throws {
        guard !postingReceipts, let operations else { return }
        postingReceipts = true
        defer { postingReceipts = false }
        try requireCurrent()
        var firstFailure: (any Error)?
        for record in try statusStore.records() where record.job.postingDeviceId == owner.deviceID {
            try requireCurrent()
            do {
                try await post(record, using: operations, syncObservedAt: syncObservedAt, body: body)
            } catch {
                try requireCurrent()
                if firstFailure == nil { firstFailure = error }
            }
        }
        do { try statusStore.pruneExpired() }
        catch { if firstFailure == nil { firstFailure = error } }
        if let firstFailure { throw firstFailure }
    }

    private func verifyDestination(_ target: CaptureDestination, using ops: AssistantDeliveryOperations,
                                   revision: UInt64) async throws -> (provider: VoiceNoteProvider, verifiedEncrypted: Bool) {
        async let decision = ops.checkTranscriptionConsent(target)
        async let room = ops.verifyAssistantRoom(target)
        let provider: VoiceNoteProvider
        let consent = try await decision
        try requireCurrent()
        guard ops.consentRevision() == revision else { throw Failure.admission }
        switch consent {
        case let .allowed(value): provider = value
        case .required: throw Failure.transcriptionConsentRequired
        case .unavailable: throw Failure.transcriptionUnavailable
        }
        // `verifyAssistantRoom` throws when the room is invalid or no longer admits
        // assistant turns; its Boolean result indicates E2EE (`true`) vs a valid
        // unencrypted S2 cloud assistant room (`false`).
        let verifiedEncrypted = try await room
        try requireCurrent()
        guard ops.consentRevision() == revision else { throw Failure.admission }
        return (provider, verifiedEncrypted)
    }

    private func deliver(_ item: CaptureQueue.Item, using assistantOps: AssistantDeliveryOperations,
                         syncObservedAt: Date?, ignoreBackoff: Bool = false) async throws {
        let files = try queue.files(id: item.id, owner: item.owner)
        let file = files.directory.appendingPathComponent("delivery.json")
        var progress = try readProgress(file)
        if !ignoreBackoff, let retry = progress.nextAttemptAt, retry > now() { return }
        if progress.send.state == .unconfirmed, !progress.send.canReconcile(syncObservedAt: syncObservedAt) { return }
        guard let metadata = item.voiceMetadata else { throw CaptureQueue.Failure.invalidState }

        let target: CaptureDestination
        switch try await assistantOps.resolveTarget(item) {
        case .pendingHydration:
            preflightCache.invalidate(roomID: item.targetRoomID)
            return
        case .unavailable:
            throw Failure.roomChanged
        case let .resolved(resolved):
            target = resolved
        }
        try requireCurrent()
        guard item.targetAssistantUserID == nil || item.targetAssistantUserID == target.assistantUserID,
              item.targetRoomID == nil || item.targetRoomID == target.roomID,
              progress.roomID == nil || progress.roomID == target.roomID else { throw Failure.roomChanged }

        // Enforce the exact same AI provider & per-assistant transcription
        // consent proofs as composer voice notes, fenced on the locally observed
        // consent revision at every upload and send boundary.
        let consentRev = assistantOps.consentRevision()
        guard await assistantOps.admitsAIConsent(target.roomID) else {
            preflightCache.invalidate(roomID: target.roomID)
            return
        }
        try requireCurrent()
        guard assistantOps.consentRevision() == consentRev else {
            preflightCache.invalidate()
            return
        }

        // A warm proof may only expedite the opaque ciphertext upload.
        // The key-bearing message always requires fresh proofs after upload.
        let cached = preflightCache.lookup(owner: owner, target: target, consentRevision: consentRev, now: now())
        progress.roomID = target.roomID
        if cached?.encrypted == true, progress.requiresEncryption != true {
            progress.requiresEncryption = true
            // A forced preflight can fail and evict the cache before the normal journal write.
            if ignoreBackoff && progress.mxc == nil { try CaptureProtectedFiles.write(progress, at: file) }
        }
        if progress.mxc == nil, ignoreBackoff || cached == nil {
            let proof = try await verifyDestination(target, using: assistantOps, revision: consentRev)
            guard progress.requiresEncryption != true || proof.verifiedEncrypted else {
                throw VoiceNoteMatrixError.unavailable
            }
            progress.requiresEncryption = proof.verifiedEncrypted
        }
        progress.nextAttemptAt = nil
        try CaptureProtectedFiles.write(progress, at: file)

        let filename = CaptureEventContent.filename(recordedAt: item.recordedAt, timeZoneID: item.tz)
        let note = try Self.note(files: files, metadata: metadata, filename: filename)
        let prepared = try CapturePreparedFiles.loadOrPrepare(note: note, files: files)
        if progress.mxc == nil {
            guard assistantOps.consentRevision() == consentRev,
                  await assistantOps.admitsAIConsent(target.roomID) else {
                preflightCache.invalidate()
                return
            }
            try requireCurrent()
            guard assistantOps.consentRevision() == consentRev else {
                preflightCache.invalidate()
                return
            }
            try queue.updateDelivery(id: item.id, owner: item.owner) { $0.state = .uploading }
            defer {
                if isCurrent(), queue.item(id: item.id, owner: item.owner)?.state == .uploading {
                    _ = try? queue.updateDelivery(id: item.id, owner: item.owner) { $0.state = .queued }
                }
            }
            let attempt = CaptureUploadAttempt(recordingID: item.id, attempt: item.attempts + 1)
            let attemptID = beginLiveUpload(attempt)
            defer { endLiveUpload(attemptID: attemptID) }
            // Overlap E2EE ciphertext upload with the reconcile boundary lookup so
            // both complete in 1 parallel RTT instead of 2 serial RTTs.
            let shouldPrefetchBoundary = progress.send.state == .pending && progress.boundary == nil
            let fetchLatestEvent = assistantOps.latestEvent
            async let boundaryPrefetch: String? = shouldPrefetchBoundary
                ? try await fetchLatestEvent(target.roomID)
                : nil
            let url = try await assistantOps.upload(prepared.ciphertext, target, item.id, attemptID) { [weak self] progress in
                self?.recordLiveUploadProgress(progress, attempt: attempt, attemptID: attemptID)
            }
            endLiveUpload(attemptID: attemptID)
            try requireCurrent()
            progress.mxc = url
            // Keep the MXC even when the concurrent history read fails.
            try CaptureProtectedFiles.write(progress, at: file)
            let prefetchedBoundary = try await boundaryPrefetch
            try requireCurrent()
            if let prefetchedBoundary, progress.boundary == nil {
                progress.boundary = prefetchedBoundary
                try CaptureProtectedFiles.write(progress, at: file)
            }
        }
        guard let url = progress.mxc else { throw CaptureQueue.Failure.invalidState }

        if progress.send.state == .unconfirmed {
            let result = try await assistantOps.reconcile(target.roomID, .capture(item.id), progress.boundary)
            try requireCurrent()
            try progress.send.reconcile(result)
            progress.acknowledge(.historyCheck, at: now())
            try CaptureProtectedFiles.write(progress, at: file)
        }
        if progress.send.state == .pending {
            // A grant, membership or selected assistant can change during upload.
            guard assistantOps.consentRevision() == consentRev,
                  await assistantOps.admitsAIConsent(target.roomID) else {
                preflightCache.invalidate()
                return
            }
            try requireCurrent()
            guard assistantOps.consentRevision() == consentRev else {
                preflightCache.invalidate()
                return
            }

            let beforeProof = progress
            if progress.boundary == nil {
                progress.boundary = try await assistantOps.latestEvent(target.roomID)
                try requireCurrent()
                guard assistantOps.consentRevision() == consentRev else {
                    preflightCache.invalidate()
                    return
                }
            }
            let (provider, verifiedEncrypted) = try await verifyDestination(target, using: assistantOps, revision: consentRev)
            guard progress.requiresEncryption != true || verifiedEncrypted else {
                throw VoiceNoteMatrixError.unavailable
            }
            // Retain an upgrade even if the SDK hasn't synced it and rejects this send.
            if verifiedEncrypted { progress.requiresEncryption = true }
            if progress != beforeProof {
                guard try readProgress(file) == beforeProof else { throw Failure.admission }
                try CaptureProtectedFiles.write(progress, at: file)
            }
            switch try await assistantOps.resolveTarget(item) {
            case .pendingHydration: throw Failure.admission
            case .unavailable: throw Failure.roomChanged
            case let .resolved(current):
                guard current.roomID == target.roomID,
                      current.assistantUserID == target.assistantUserID else { throw Failure.roomChanged }
            }
            try requireCurrent()
            guard assistantOps.consentRevision() == consentRev else { throw Failure.admission }
            preflightCache.store(owner: owner, target: target, encrypted: verifiedEncrypted,
                                 consentRevision: consentRev, now: now())
            let transactionID = CaptureEventSend.transactionID(for: item.id)
            let eventID = try await assistantOps.sendVoiceNote(
                note, prepared.descriptor, provider, url, target, verifiedEncrypted,
                CaptureEventContent(item: item)
            ) {
                try self.requireCurrent()
                guard assistantOps.consentRevision() == consentRev else { throw Failure.admission }
                guard let current = self.queue.item(id: item.id, owner: item.owner),
                      Self.isRetryable(current), current.targetRoomID == item.targetRoomID,
                      current.targetAssistantUserID == item.targetAssistantUserID else { throw Failure.roomChanged }
                guard try self.readProgress(file) == progress else { throw Failure.admission }
                try progress.send.submitting(at: self.now(), transactionID: transactionID)
                try CaptureProtectedFiles.write(progress, at: file)
            }
            try requireCurrent()
            try progress.send.posted(eventID)
            progress.acknowledge(.sendResponse, at: now())
            try CaptureProtectedFiles.write(progress, at: file)
        }
        guard progress.send.eventID != nil else { return }
        try finishAssistantDelivery(item, progress: progress, file: file,
                                    assistantUserID: target.assistantUserID, roomID: target.roomID)
    }

    /// Direct delivery has no capture job: persist the ACK before the queue drops the media.
    private func finishAssistantDelivery(_ item: CaptureQueue.Item, progress: Progress, file: URL,
                                         assistantUserID: String?, roomID: String) throws {
        guard let eventID = progress.send.eventID else { throw CaptureQueue.Failure.invalidState }
        try recordEvidence(item, route: .assistant, assistantUserID: assistantUserID,
                           roomID: roomID, eventID: eventID, progress: progress)
        try queue.updateDelivery(id: item.id, owner: item.owner) {
            $0.state = .intakeAccepted
            $0.eventID = eventID
            if let url = progress.mxc { $0.mxc = url }
            $0.receiptPosted = true
            $0.lastError = nil
        }
        try queue.removeAfterReceipt(id: item.id, owner: item.owner)
        deliveredInPass.insert(item.id)
        do { try FileManager.default.removeItem(at: file) }
        catch CocoaError.fileNoSuchFile {}
        lastIntakeAt = now()
    }

    // MARK: Owner-confirmed recovery of `roomChanged` holds

    /// Checks a held `roomChanged` recording against today's live roster
    /// without sending anything. The intended assistant is the recording's
    /// own target, or the assistant of the room it was bound to; a recording
    /// that never chose either was made for the primary assistant. Another
    /// assistant is never proposed. A room change of that same assistant is
    /// proposed only when the journal proves no earlier send is outstanding
    /// (an unconfirmed send is reconciled in its original room first, and a
    /// send found there is recorded as delivered, never sent twice).
    func checkHeldRecovery(id: UUID, roster: @MainActor () -> HeldRecoveryRoster,
                           syncObservedAt: Date?) async throws -> HeldRecoveryCheck {
        try await checkHeldRecovery(id: id, roster: roster, syncObservedAt: { syncObservedAt }, refresh: nil)
    }

    /// As above; when the first look stops at `.checking` for stale data,
    /// `refresh` brings it up to date and the check looks once more, so a
    /// tap ends in a destination to confirm, a delivery, or a specific
    /// reason. Nothing is ever sent from a check.
    func checkHeldRecovery(id: UUID, roster: @MainActor () -> HeldRecoveryRoster,
                           syncObservedAt: @MainActor () -> Date?,
                           refresh: HeldRecoveryRefresh?) async throws -> HeldRecoveryCheck {
        guard let assistantOps = assistantOperations else { return .blocked(.notHeld) }
        try requireCurrent()
        LiveFlowLog.capture(.heldCheck, outcome: "started")
        guard !recoveringHeld.contains(id) else {
            LiveFlowLog.capture(.heldCheck, outcome: "blocked_checking", code: HeldRecoveryWait.busy.rawValue)
            return .blocked(.checking)
        }
        recoveringHeld.insert(id)
        defer { recoveringHeld.remove(id) }
        let evaluation = try await evaluateWithRefresh(.heldCheck, id: id, using: assistantOps, roster: roster,
                                                       syncObservedAt: syncObservedAt, refresh: refresh)
        LiveFlowLog.capture(.heldCheck, outcome: Self.outcomeCode(evaluation.check), code: evaluation.wait?.rawValue)
        return evaluation.check
    }

    /// Releases a held `roomChanged` recording only for the destination the
    /// owner saw. Every gate is checked again first; any difference returns
    /// `.changed` for a new confirmation instead of retargeting. The release
    /// pins the confirmed assistant and room on the manifest and journal, so
    /// a later room change holds it again rather than sending elsewhere.
    func confirmHeldRecovery(_ proposal: HeldRecoveryProposal, roster: @MainActor () -> HeldRecoveryRoster,
                             syncObservedAt: Date?) async throws -> HeldRecoveryResult {
        try await confirmHeldRecovery(proposal, roster: roster, syncObservedAt: { syncObservedAt }, refresh: nil)
    }

    func confirmHeldRecovery(_ proposal: HeldRecoveryProposal, roster: @MainActor () -> HeldRecoveryRoster,
                             syncObservedAt: @MainActor () -> Date?,
                             refresh: HeldRecoveryRefresh?) async throws -> HeldRecoveryResult {
        guard let assistantOps = assistantOperations else { return .blocked(.notHeld) }
        try requireCurrent()
        LiveFlowLog.capture(.heldConfirm, outcome: "started")
        // A second tap, or a check still running for this row, never doubles up.
        guard !recoveringHeld.contains(proposal.id) else {
            LiveFlowLog.capture(.heldConfirm, outcome: "blocked_checking", code: HeldRecoveryWait.busy.rawValue)
            return .blocked(.checking)
        }
        recoveringHeld.insert(proposal.id)
        defer { recoveringHeld.remove(proposal.id) }
        let evaluation = try await evaluateWithRefresh(.heldConfirm, id: proposal.id, using: assistantOps,
                                                       roster: roster, syncObservedAt: syncObservedAt,
                                                       refresh: refresh)
        let result = try releaseConfirmedHold(proposal, evaluation: evaluation, using: assistantOps)
        LiveFlowLog.capture(.heldConfirm, outcome: Self.outcomeCode(result), code: evaluation.wait?.rawValue)
        return result
    }

    private func releaseConfirmedHold(_ proposal: HeldRecoveryProposal, evaluation: Evaluation,
                                      using assistantOps: AssistantDeliveryOperations) throws -> HeldRecoveryResult {
        switch evaluation.check {
        case .delivered: return .delivered
        case let .blocked(block): return .blocked(block)
        case let .confirm(fresh):
            guard fresh.confirms(proposal), let snapshot = evaluation.snapshot else {
                return .changed(evaluation.check)
            }
            guard !proposal.verifiedEncrypted || fresh.verifiedEncrypted else { return .blocked(.checking) }
            // No suspension from here: the final reads and both writes are one main-actor step.
            try requireCurrent()
            guard assistantOps.consentRevision() == snapshot.consentRevision else { return .blocked(.checking) }
            guard let item = try ownedItems().first(where: { $0.id == proposal.id }),
                  Self.isRecoverableHold(item), item.attempts == proposal.attempts else {
                return .blocked(.notHeld)
            }
            let file = try progressURL(item)
            var progress = try readProgress(file)
            guard progress == snapshot.progress else { return .blocked(.checking) }
            progress.roomID = fresh.destination.roomID
            progress.requiresEncryption = fresh.verifiedEncrypted
            progress.nextAttemptAt = nil
            if fresh.roomChanged { progress.boundary = nil }
            // Commit the manifest first. On interruption the original journal
            // still fences delivery to its old room and retains its scan boundary.
            try queue.releaseRoomChangedHold(id: item.id, owner: item.owner, expectedAttempts: proposal.attempts,
                                             assistantUserID: fresh.destination.assistantUserID,
                                             roomID: fresh.destination.roomID)
            try CaptureProtectedFiles.write(progress, at: file)
            return .queued
        }
    }

    /// One look; when it stops at `.checking` for stale data and a refresh
    /// is available, refresh and look exactly once more.
    private func evaluateWithRefresh(_ stage: LiveFlowLog.CaptureStage, id: UUID,
                                     using assistantOps: AssistantDeliveryOperations,
                                     roster: @MainActor () -> HeldRecoveryRoster,
                                     syncObservedAt: @MainActor () -> Date?,
                                     refresh: HeldRecoveryRefresh?) async throws -> Evaluation {
        var evaluation = try await evaluateHeldRecovery(id: id, using: assistantOps, roster: roster(),
                                                        syncObservedAt: syncObservedAt())
        LiveFlowLog.capture(stage, outcome: "pass1_" + Self.outcomeCode(evaluation.check),
                            code: evaluation.wait?.rawValue, detail: evaluation.trace)
        guard case .blocked(.checking) = evaluation.check, let wait = evaluation.wait, wait.refreshable,
              let refresh else { return evaluation }
        await refresh(wait)
        try requireCurrent()
        evaluation = try await evaluateHeldRecovery(id: id, using: assistantOps, roster: roster(),
                                                    syncObservedAt: syncObservedAt())
        LiveFlowLog.capture(stage, outcome: "pass2_" + Self.outcomeCode(evaluation.check),
                            code: evaluation.wait?.rawValue, detail: evaluation.trace)
        return evaluation
    }

    private nonisolated static func outcomeCode(_ check: HeldRecoveryCheck) -> String {
        switch check {
        case .confirm: "confirm"
        case .delivered: "delivered"
        case let .blocked(block): "blocked_" + blockCode(block)
        }
    }

    private nonisolated static func outcomeCode(_ result: HeldRecoveryResult) -> String {
        switch result {
        case .queued: "queued"
        case .delivered: "delivered"
        case let .blocked(block): "blocked_" + blockCode(block)
        case let .changed(check): "changed_" + outcomeCode(check)
        }
    }

    private nonisolated static func blockCode(_ block: HeldRecoveryBlock) -> String {
        switch block {
        case .checking: "checking"
        case .assistantUnavailable: "assistant_unavailable"
        case .ambiguous: "ambiguous"
        case .aiConsentRequired: "ai_consent"
        case .transcriptionConsentRequired: "transcription_consent"
        case .notHeld: "not_held"
        }
    }

    /// A coarse age for logs: never a timestamp.
    nonisolated static func ageBucket(_ seconds: TimeInterval) -> String {
        switch seconds {
        case ..<0: "future"
        case ..<120: "lt2m"
        case ..<600: "lt10m"
        case ..<3600: "lt1h"
        case ..<86_400: "lt1d"
        default: "gt1d"
        }
    }

    /// True while a check or confirmation for `id` is running; Delete waits for it.
    func isRecoveringHeld(_ id: UUID) -> Bool { recoveringHeld.contains(id) }

    private struct RecoverySnapshot {
        let progress: Progress
        let consentRevision: UInt64
    }

    /// One look at a held recording. `wait` names why a `.checking` result
    /// stopped; `trace` is the closed-token log detail for that look.
    private struct Evaluation {
        var check: HeldRecoveryCheck
        var snapshot: RecoverySnapshot?
        var wait: HeldRecoveryWait?
        var trace: String
    }

    private func evaluateHeldRecovery(id: UUID, using assistantOps: AssistantDeliveryOperations,
                                      roster live: HeldRecoveryRoster,
                                      syncObservedAt: Date?) async throws -> Evaluation {
        var trace = ["settled=" + (live.settled ? "1" : "0"),
                     "assistants=" + String(min(live.destinations.count, 9))]
        if !live.why.isEmpty { trace.append(live.why) }
        trace.append("sync=" + (syncObservedAt.map { Self.ageBucket(now().timeIntervalSince($0)) } ?? "none"))
        func result(_ check: HeldRecoveryCheck, _ snapshot: RecoverySnapshot? = nil) -> Evaluation {
            Evaluation(check: check, snapshot: snapshot, wait: nil, trace: trace.joined(separator: " "))
        }
        func checking(_ wait: HeldRecoveryWait) -> Evaluation {
            Evaluation(check: .blocked(.checking), snapshot: nil, wait: wait, trace: trace.joined(separator: " "))
        }

        guard let item = try ownedItems().first(where: { $0.id == id }), Self.isRecoverableHold(item) else {
            return result(.blocked(.notHeld))
        }
        let files = try queue.files(id: item.id, owner: item.owner)
        let file = try progressURL(item)
        var progress = try readProgress(file)
        let originalRoom = progress.roomID ?? item.targetRoomID
        trace.append("send=" + progress.send.state.rawValue)
        trace.append("send_attempts=" + String(progress.send.attempts))
        if let attemptAt = progress.send.attemptAt {
            trace.append("attempt_age=" + Self.ageBucket(now().timeIntervalSince(attemptAt)))
        }
        trace.append("target=" + (item.targetAssistantUserID != nil ? "pinned" : originalRoom != nil ? "room" : "primary"))

        func assistant(inRoom roomID: String?) -> String? {
            guard let roomID else { return nil }
            return live.destinations.first(where: { $0.roomID == roomID })?.assistantUserID
        }

        // A send already on record is finished truthfully, never sent again.
        if progress.send.state == .posted {
            guard let roomID = progress.roomID else { return result(.blocked(.ambiguous)) }
            try finishAssistantDelivery(item, progress: progress, file: file,
                                        assistantUserID: item.targetAssistantUserID ?? assistant(inRoom: roomID),
                                        roomID: roomID)
            return result(.delivered)
        }
        guard FileManager.default.fileExists(atPath: files.ogg.path), item.voiceMetadata != nil else {
            trace.append("audio=missing")
            return result(.blocked(.ambiguous))
        }

        let intended: String
        if let target = item.targetAssistantUserID {
            intended = target
        } else if let originalRoom {
            guard let found = assistant(inRoom: originalRoom) else {
                trace.append("journal_room=unresolved")
                return live.settled ? result(.blocked(.ambiguous)) : checking(.rosterUnsettled)
            }
            intended = found
        } else {
            guard let primary = live.destinations.first(where: \.isPrimary) ?? live.destinations.first else {
                return live.settled ? result(.blocked(.assistantUnavailable)) : checking(.rosterUnsettled)
            }
            intended = primary.assistantUserID
        }
        guard let destination = live.destinations.first(where: { $0.assistantUserID == intended }) else {
            trace.append("assistant=absent")
            return live.settled ? result(.blocked(.assistantUnavailable)) : checking(.rosterUnsettled)
        }
        let previousRoomID = originalRoom.flatMap { $0 == destination.roomID ? nil : $0 }
        trace.append("room_changed=" + (previousRoomID != nil ? "1" : "0"))

        // The original room is the only place an earlier attempt could have landed.
        if previousRoomID != nil || progress.send.state == .unconfirmed {
            if progress.send.state == .unconfirmed {
                guard let room = progress.roomID else {
                    trace.append("send_room=missing")
                    return checking(.sendRoomMissing)
                }
                guard progress.send.canReconcile(syncObservedAt: syncObservedAt) else {
                    return checking(.syncCheckpoint)
                }
                let reconciled: CaptureReconcile.Result
                do { reconciled = try await assistantOps.reconcile(room, .capture(item.id), progress.boundary) }
                catch {
                    try requireCurrent()
                    trace.append("reconcile=error")
                    return checking(.reconcileFailed)
                }
                try requireCurrent()
                trace.append("reconcile=" + Self.reconcileCode(reconciled))
                guard try readProgress(file) == progress else { return checking(.progressChanged) }
                try progress.send.reconcile(reconciled)
                progress.acknowledge(.historyCheck, at: now())
                try CaptureProtectedFiles.write(progress, at: file)
                if progress.send.state == .posted {
                    try finishAssistantDelivery(item, progress: progress, file: file,
                                                assistantUserID: item.targetAssistantUserID ?? assistant(inRoom: room),
                                                roomID: room)
                    return result(.delivered)
                }
                guard progress.send.state == .pending else {
                    return reconciled == .incomplete ? checking(.reconcileIncomplete) : result(.blocked(.ambiguous))
                }
            } else if progress.send.attempts > 0 {
                // An earlier attempt was found absent once; check its room again before binding another.
                guard let room = progress.roomID else { return result(.blocked(.ambiguous)) }
                let reconciled: CaptureReconcile.Result
                do { reconciled = try await assistantOps.reconcile(room, .capture(item.id), progress.boundary) }
                catch {
                    try requireCurrent()
                    trace.append("reconcile=error")
                    return checking(.reconcileFailed)
                }
                try requireCurrent()
                trace.append("reconcile=" + Self.reconcileCode(reconciled))
                switch reconciled {
                case .absent: break
                case .incomplete: return checking(.reconcileIncomplete)
                case .found: return result(.blocked(.ambiguous))
                }
            }
        }

        // Fresh proofs for the destination the owner will see: joined room and both consents.
        // `verifyAssistantRoom` returns `false` for valid unencrypted S2 cloud assistant rooms
        // and throws when the room itself is unavailable or invalid.
        let consentRevision = assistantOps.consentRevision()
        let verifiedEncrypted: Bool
        do { verifiedEncrypted = try await assistantOps.verifyAssistantRoom(destination) }
        catch { try requireCurrent(); return checking(.roomCheckFailed) }
        try requireCurrent()
        guard previousRoomID != nil || progress.requiresEncryption != true || verifiedEncrypted else {
            return checking(.roomCheckFailed)
        }
        guard await assistantOps.admitsAIConsent(destination.roomID) else {
            try requireCurrent()
            return result(.blocked(.aiConsentRequired))
        }
        try requireCurrent()
        let decision: VoiceNoteTranscription.Decision
        do { decision = try await assistantOps.checkTranscriptionConsent(destination) }
        catch { try requireCurrent(); return checking(.transcriptionLookup) }
        try requireCurrent()
        switch decision {
        case .allowed: break
        case .required: return result(.blocked(.transcriptionConsentRequired))
        case .unavailable: return checking(.transcriptionLookup)
        }
        guard assistantOps.consentRevision() == consentRevision else { return checking(.consentChanged) }
        guard let current = try ownedItems().first(where: { $0.id == id }),
              Self.isRecoverableHold(current), current.attempts == item.attempts else {
            return checking(.progressChanged)
        }
        let proposal = HeldRecoveryProposal(id: item.id, destination: destination, previousRoomID: previousRoomID,
                                            attempts: item.attempts, verifiedEncrypted: verifiedEncrypted)
        return result(.confirm(proposal), RecoverySnapshot(progress: progress, consentRevision: consentRevision))
    }

    private nonisolated static func reconcileCode(_ result: CaptureReconcile.Result) -> String {
        switch result {
        case .found: "found"
        case .absent: "absent"
        case .incomplete: "incomplete"
        }
    }

    private nonisolated static func isRecoverableHold(_ item: CaptureQueue.Item) -> Bool {
        [.queued, .uploading, .sent].contains(item.state) && item.lastError == Hold.roomChanged.rawValue
    }

    private func deliver(_ item: CaptureQueue.Item, using operations: Operations,
                         locale: String, syncObservedAt: Date?) async throws {
        let files = try queue.files(id: item.id, owner: item.owner)
        let file = files.directory.appendingPathComponent("delivery.json")
        var progress = try readProgress(file)
        if let retry = progress.nextAttemptAt, retry > now() { return }
        if progress.send.state == .unconfirmed, !progress.send.canReconcile(syncObservedAt: syncObservedAt) { return }
        guard let metadata = item.voiceMetadata else { throw CaptureQueue.Failure.invalidState }

        let roomID = try await operations.ensureRoom()
        try requireCurrent()
        guard progress.roomID == nil || progress.roomID == roomID else { throw Failure.roomChanged }
        progress.nextAttemptAt = nil
        progress.roomID = roomID
        if progress.locale == nil { progress.locale = locale }
        try CaptureProtectedFiles.write(progress, at: file)

        let filename = CaptureEventContent.filename(recordedAt: item.recordedAt, timeZoneID: item.tz)
        let note = try Self.note(files: files, metadata: metadata, filename: filename)
        let prepared = try CapturePreparedFiles.loadOrPrepare(note: note, files: files)
        if progress.mxc == nil {
            try queue.updateDelivery(id: item.id, owner: item.owner) { $0.state = .uploading }
            let attempt = CaptureUploadAttempt(recordingID: item.id, attempt: item.attempts + 1)
            let attemptID = beginLiveUpload(attempt)
            defer { endLiveUpload(attemptID: attemptID) }
            let url = try await operations.upload(prepared.ciphertext, roomID, item.id, attemptID) { [weak self] progress in
                self?.recordLiveUploadProgress(progress, attempt: attempt, attemptID: attemptID)
            }
            endLiveUpload(attemptID: attemptID)
            try requireCurrent()
            progress.mxc = url
            try CaptureProtectedFiles.write(progress, at: file)
        }
        guard let url = progress.mxc, let locale = progress.locale else { throw CaptureQueue.Failure.invalidState }

        if progress.send.state == .unconfirmed {
            let result = try await operations.reconcile(roomID, .capture(item.id), progress.boundary)
            try requireCurrent()
            try progress.send.reconcile(result)
            progress.acknowledge(.historyCheck, at: now())
            try CaptureProtectedFiles.write(progress, at: file)
        }
        if progress.send.state == .pending {
            progress.boundary = try await operations.latestEvent(roomID)
            try requireCurrent()
            let eventID = try await operations.sendCapture(note, prepared.descriptor, url, roomID,
                                                           CaptureEventContent(item: item)) {
                try self.requireCurrent()
                try progress.send.submitting(at: self.now())
                try CaptureProtectedFiles.write(progress, at: file)
            }
            try requireCurrent()
            try progress.send.posted(eventID)
            progress.acknowledge(.sendResponse, at: now())
            try CaptureProtectedFiles.write(progress, at: file)
        }
        guard let eventID = progress.send.eventID else { return }
        try recordEvidence(item, route: .intake, assistantUserID: nil, roomID: roomID, eventID: eventID,
                           progress: progress)
        try queue.updateDelivery(id: item.id, owner: item.owner) {
            $0.state = .sent
            $0.eventID = eventID
            $0.mxc = url
        }
        let marker = CaptureEventContent(item: item)
        let request = CaptureIntake(captureId: marker.id, roomId: roomID, eventId: eventID, startDeviceId: marker.device_id,
                                    media: .init(mxc: url, descriptor: prepared.descriptor), durationMs: metadata.duration,
                                    recordedAt: marker.recorded_at, tz: marker.tz, source: marker.source,
                                    locale: locale, routingConsent: 1)
        let job: CaptureJob
        do { job = try await operations.intake(request) }
        catch let error as CaptureIntakeClient.Failure where error.status == 413 { throw Failure.mediaTooLarge }
        try requireCurrent()
        try statusStore.persist(job)
        try queue.updateDelivery(id: item.id, owner: item.owner) {
            $0.state = .intakeAccepted
            $0.lastError = nil
        }
        do { try FileManager.default.removeItem(at: file) }
        catch CocoaError.fileNoSuchFile {}
        lastIntakeAt = now()
        resumeStatusPolling()
    }

    private func post(_ snapshot: CaptureStatusStore.Record, using operations: Operations,
                      syncObservedAt: Date?,
                      body: @MainActor (CaptureStatusStore.Receipt) -> String) async throws {
        let job = snapshot.job
        guard let id = job.captureID else { throw NativeDomainClientFailure.invalidResponse }
        for receipt in snapshot.receipts where receipt.send.state != .posted {
            var send = receipt.send
            if send.state == .unconfirmed {
                guard send.canReconcile(syncObservedAt: syncObservedAt) else { continue }
                let result = try await operations.reconcile(job.roomId, .receipt(id, revision: receipt.content.revision), job.eventId)
                try saveReceipt(send: &send, result: result, id: id, revision: receipt.content.revision)
            }
            if send.state == .pending {
                let message = try receipt.content.message(body: body(receipt), replyTo: job.eventId)
                let eventID = try await operations.sendReceipt(message, job.roomId) {
                    try self.requireCurrent()
                    try send.submitting(at: self.now())
                    try self.saveReceipt(send, id: id, revision: receipt.content.revision)
                }
                try saveReceipt(send: &send, result: .found(eventID), id: id, revision: receipt.content.revision)
            }
        }
        try requireCurrent()
        guard let record = try statusStore.record(id),
              let item = try ownedItems().first(where: { $0.id == id && $0.state == .intakeAccepted }),
              record.receipts.contains(where: { $0.terminal && $0.send.state == .posted })
                || (record.job.command?.state == .replyPublished
                    && record.receipts.contains(where: { $0.code == "R3" && $0.send.state == .posted }))
        else { return }
        try queue.updateDelivery(id: item.id, owner: item.owner) { $0.receiptPosted = true }
        try queue.removeAfterReceipt(id: item.id, owner: item.owner)
    }

    private func recordEvidence(_ item: CaptureQueue.Item, route: CaptureDeliveryEvidence.Route,
                                assistantUserID: String?, roomID: String, eventID: String,
                                progress: Progress) throws {
        try requireCurrent()
        try evidenceStore.persist(CaptureDeliveryEvidence(
            captureID: item.id, recordedAt: item.recordedAt, tz: item.tz, source: item.source, route: route,
            assistantUserID: assistantUserID, roomID: roomID, eventID: eventID,
            submittedAt: progress.send.attemptAt,
            acknowledgedAt: progress.acknowledgedAt ?? now(),
            acknowledgement: progress.acknowledgedVia ?? .sendResponse,
            recovered: item.recoveredAt != nil
        ))
    }

    private func saveReceipt(send: inout CaptureEventSend, result: CaptureReconcile.Result,
                             id: UUID, revision: Int64) throws {
        try send.reconcile(result)
        try saveReceipt(send, id: id, revision: revision)
    }

    private func saveReceipt(_ send: CaptureEventSend, id: UUID, revision: Int64) throws {
        try requireCurrent()
        guard var record = try statusStore.record(id),
              let index = record.receipts.firstIndex(where: { $0.content.revision == revision }) else {
            throw CaptureQueue.Failure.invalidState
        }
        record.receipts[index].send = send
        try statusStore.save(record)
    }

    private func requireCurrent() throws {
        try Task.checkCancellation()
        guard isCurrent() else { throw Failure.admission }
    }

    private nonisolated static func isRetryable(_ item: CaptureQueue.Item) -> Bool {
        [.queued, .uploading, .sent].contains(item.state) && item.lastError.flatMap(Hold.init(rawValue:)) == nil
    }

    /// Returns the token recorded on the manifest.
    @discardableResult
    private func recordFailure(_ item: CaptureQueue.Item, error: any Error) throws -> String {
        let hold: Hold?
        switch error {
        case Failure.mediaTooLarge: hold = .mediaTooLarge
        case Failure.roomChanged: hold = .roomChanged
        case Failure.transcriptionConsentRequired: hold = .transcriptionConsentRequired
        default: hold = nil
        }
        var token = error is CaptureIntakeClient.Failure ? "intakeRefused" : "deliveryFailed"
        if case Failure.transcriptionUnavailable = error { token = "transcriptionUnavailable" }
        if let hold { token = hold.rawValue }
        let current = try queue.updateDelivery(id: item.id, owner: item.owner) {
            $0.attempts += 1
            $0.lastError = token
            // Never strand a transiently failed assistant upload in `.uploading`.
            if hold == nil, assistantOperations != nil, $0.state == .uploading {
                $0.state = .queued
            }
        }
        if assistantOperations != nil {
            if hold == .roomChanged || hold == .transcriptionConsentRequired {
                preflightCache.invalidate()
            } else {
                preflightCache.invalidate(roomID: item.targetRoomID)
            }
        }
        // The manifest is the durable hold. A stale journal date cannot make it
        // eligible, and it must not delay the send once the owner releases the
        // hold (e.g. confirms transcription consent after "Try now" reached it).
        if let hold {
            let file = try progressURL(item)
            if FileManager.default.fileExists(atPath: file.path) {
                var progress = try readProgress(file)
                if progress.nextAttemptAt != nil {
                    progress.nextAttemptAt = nil
                    try CaptureProtectedFiles.write(progress, at: file)
                }
            }
            return hold.rawValue
        }
        if current.state == .intakeAccepted { return token }
        let file = try progressURL(item)
        var progress = try readProgress(file)
        if assistantOperations != nil {
            let delay = CaptureBackoffPolicy.delay(attempt: current.attempts, jitterUnit: backoffJitterUnit())
            progress.nextAttemptAt = now().addingTimeInterval(delay)
        } else {
            let delays = CaptureBackoffPolicy.baseDelays
            progress.nextAttemptAt = current.attempts <= delays.count ? now().addingTimeInterval(delays[current.attempts - 1]) : nil
        }
        try CaptureProtectedFiles.write(progress, at: file)
        return token
    }

    private func progressURL(_ item: CaptureQueue.Item) throws -> URL {
        try queue.files(id: item.id, owner: item.owner).directory.appendingPathComponent("delivery.json")
    }

    private func readProgress(_ file: URL) throws -> Progress {
        do { return try JSONDecoder().decode(Progress.self, from: Data(contentsOf: file)) }
        catch CocoaError.fileReadNoSuchFile { return Progress() }
    }

    private func ownedItems() throws -> [CaptureQueue.Item] {
        // The C1 queue uses the original device and generation as its write
        // capability. Same-account rebinds keep that capability for the file,
        // while every outbound operation uses today's live bound session.
        let directories: [URL]
        do { directories = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) }
        catch CocoaError.fileReadNoSuchFile { return [] }
        var owners = [owner]
        for directory in directories where UUID(uuidString: directory.lastPathComponent) != nil {
            let file = directory.appendingPathComponent("meta.json")
            guard let attributes = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  attributes.isRegularFile == true, attributes.isSymbolicLink != true, (attributes.fileSize ?? .max) <= 64 * 1024,
                  let bytes = try? Data(contentsOf: file),
                  let manifest = try? JSONDecoder().decode(ManifestOwner.self, from: bytes),
                  manifest.userID == owner.account.userID, let deviceID = manifest.startDeviceId ?? manifest.deviceID
            else { continue }
            let found = CaptureQueue.Owner(account: ShareAccount(userID: manifest.userID, generation: manifest.generation),
                                           deviceID: deviceID)
            if !owners.contains(found) { owners.append(found) }
        }
        return try owners.flatMap { try queue.items(owner: $0) }.sorted { $0.recordedAt < $1.recordedAt }
    }

    private static func note(files: CaptureQueue.Files, metadata: VoiceNoteMetadata, filename: String) throws -> OutgoingVoiceNote {
        let data = try Data(contentsOf: files.ogg)
        guard data.count <= 16 * 1024 * 1024, let note = OutgoingVoiceNote(bytes: data, metadata: metadata, filename: filename)
        else { throw Failure.mediaTooLarge }
        return note
    }

    func resetLiveUploadProgress() {
        guard liveUploadAttempt != nil || liveUploadMeasurement != nil || uploadTracker.activeAttemptID != nil else {
            return
        }
        uploadTracker.reset()
        liveUploadAttempt = nil
        liveUploadMeasurement = nil
        onUploadProgressChanged?(nil, nil)
    }

    private func beginLiveUpload(_ attempt: CaptureUploadAttempt) -> UUID {
        let attemptID = uploadTracker.begin(recordingID: attempt.recordingID, attemptNumber: attempt.attempt)
        liveUploadAttempt = attempt
        liveUploadMeasurement = nil
        onUploadProgressChanged?(liveUploadAttempt, liveUploadMeasurement)
        return attemptID
    }

    private func recordLiveUploadProgress(_ progress: UploadTransferProgress,
                                          attempt: CaptureUploadAttempt,
                                          attemptID: UUID) {
        guard uploadTracker.record(progress), liveUploadAttempt == attempt else { return }
        let clampedSent = min(max(progress.bytesSent, 0), progress.totalBytes)
        let measurement = CaptureUploadMeasurement(
            attempt: attempt,
            sentBytes: clampedSent,
            totalBytes: progress.totalBytes
        )
        guard measurement.fraction != nil else { return }
        liveUploadMeasurement = measurement
        onUploadProgressChanged?(liveUploadAttempt, liveUploadMeasurement)
    }

    private func endLiveUpload(attemptID: UUID) {
        guard uploadTracker.activeAttemptID == attemptID else { return }
        uploadTracker.finish(attemptID: attemptID)
        liveUploadAttempt = nil
        liveUploadMeasurement = nil
        onUploadProgressChanged?(nil, nil)
    }

    // The SDK's Swift error omits a typed HTTP status for non-Matrix responses,
    // including a reverse proxy's 413. Keep the response status at this boundary.
    static func uploadMedia(
        _ bytes: Data,
        request: URLRequest,
        transport: @MainActor (URLRequest) async throws -> (Data, Int) = {
            try await CaptureIntakeClient.perform($0, resourceTimeout: 300)
        }
    ) async throws -> String {
        struct Uploaded: Decodable { let content_uri: String }
        var request = request
        request.httpMethod = "POST"
        request.httpBody = bytes
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (data, status) = try await transport(request)
        if status == 413 { throw Failure.mediaTooLarge }
        guard status == 200 else { throw Failure.invalidUpload }
        return try JSONDecoder().decode(Uploaded.self, from: data).content_uri
    }

    static func uploadMedia(
        _ bytes: Data,
        request: URLRequest,
        recordingID: UUID,
        attemptID: UUID,
        onProgress: (@MainActor @Sendable (UploadTransferProgress) -> Void)?,
        transport: (@MainActor (URLRequest) async throws -> (Data, Int))? = nil
    ) async throws -> String {
        struct Uploaded: Decodable { let content_uri: String }
        var request = request
        request.httpMethod = "POST"
        request.httpBody = bytes
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let totalExpected = Int64(bytes.count)
        let rawProgress: (@Sendable (Int64, Int64) -> Void)?
        if let onProgress {
            rawProgress = { @Sendable sent, expected in
                let total = expected > 0 ? expected : totalExpected
                let progress = UploadTransferProgress(
                    recordingID: recordingID,
                    attemptID: attemptID,
                    bytesSent: sent,
                    totalBytes: total
                )
                Task { @MainActor in
                    onProgress(progress)
                }
            }
        } else {
            rawProgress = nil
        }
        let (data, status): (Data, Int)
        if let transport {
            (data, status) = try await transport(request)
        } else {
            (data, status) = try await CaptureIntakeClient.perform(
                request,
                resourceTimeout: 300,
                onProgress: rawProgress
            )
        }
        if status == 413 { throw Failure.mediaTooLarge }
        guard status == 200 else { throw Failure.invalidUpload }
        return try JSONDecoder().decode(Uploaded.self, from: data).content_uri
    }

    private static func isLocalMedia(_ value: String, userID: String) -> Bool {
        guard let separator = userID.firstIndex(of: ":"), value.hasPrefix("mxc://") else { return false }
        let parts = value.dropFirst("mxc://".count).split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts[0] == userID[userID.index(after: separator)...]
            && parts[1].wholeMatch(of: #/[a-zA-Z0-9_-]+/#) != nil
    }
}

/// REQ-CAPTURE-DELIVERY-01: pairs each owner "Try now" with the one delivery
/// pass that served it, so the page reports that pass's own result. Capture
/// work runs passes one at a time and coalesces wakes; a later automatic pass
/// (which keeps the retry deadline and clears `lastPassFailures`) can never
/// overwrite or hide a failed manual pass, and a "Try now" that arrives while
/// an automatic pass is running is answered by the manual pass that follows.
///
/// Only the retry deadline is skipped for a manual pass (`ignoreBackoff`);
/// every other delivery gate is `CaptureDelivery`'s and still applies.
///
/// Each capture session owns its own ledger, so work retired with one
/// session can never serve, consume or fail a later session's taps. When a
/// session's delivery worker stops (normally, cancelled, expired or retired)
/// it calls `finish()`: a tap still waiting is answered as failed, never left
/// for a later automatic wake to run past the retry deadline.
@MainActor
final class CaptureManualPasses {
    enum Outcome: Equatable, Sendable {
        /// The pass ran and no item failed (holds are shown on their own rows).
        case completed
        /// The pass ran and these items failed again (manifest tokens).
        case itemsFailed([UUID: String])
        /// The pass itself failed or did not run (session, transport, account).
        case passFailed

        /// `failures` nil means no pass ran.
        init(passSucceeded: Bool, failures: [UUID: String]?) {
            guard passSucceeded, let failures else {
                self = .passFailed
                return
            }
            self = failures.isEmpty ? .completed : .itemsFailed(failures)
        }

        /// Throws unless the pass ran and nothing failed.
        func check() throws {
            switch self {
            case .completed: return
            case .itemsFailed: throw Failure.itemsFailed
            case .passFailed: throw Failure.passFailed
            }
        }
    }

    enum Failure: Error, Equatable {
        case itemsFailed
        case passFailed
    }

    /// The last ticket handed out, and the last one a started pass covers.
    private var requested: UInt64 = 0
    private var served: UInt64 = 0
    /// Finished manual passes by the highest ticket each covered.
    private var outcomes: [(ticket: UInt64, outcome: Outcome)] = []

    /// A "Try now" is waiting for a pass that has not started yet.
    var isPending: Bool { requested > served }

    /// Registers one "Try now"; the next pass to start serves it.
    func request() -> UInt64 {
        requested += 1
        return requested
    }

    /// Runs one pass. It is a manual pass (`ignoreBackoff == true`) only when
    /// a "Try now" registered before it started; its outcome is kept for
    /// every ticket it covers.
    @discardableResult
    func run(_ pass: @MainActor (_ ignoreBackoff: Bool) async -> Outcome) async -> Outcome {
        let covers = requested
        let manual = covers > served
        served = covers
        let outcome = await pass(manual)
        if manual {
            outcomes.append((covers, outcome))
            if outcomes.count > 8 { outcomes.removeFirst(outcomes.count - 8) }
        }
        return outcome
    }

    /// One delivery worker: runs passes while `again()` reports another wake
    /// and the task is not cancelled, then `finish()`es however it stopped.
    func serve(_ pass: @MainActor (_ ignoreBackoff: Bool) async -> Outcome,
               again: @MainActor () -> Bool) async {
        defer { finish() }
        repeat {
            await run(pass)
        } while !Task.isCancelled && again()
    }

    /// The outcome of the manual pass that served `ticket`; nil while it has
    /// not finished. A tap no pass started for reads `.passFailed` once the
    /// worker or session finished.
    func outcome(for ticket: UInt64) -> Outcome? {
        outcomes.first { $0.ticket >= ticket }?.outcome
    }

    /// The worker serving this ledger stopped, or its session ended: every
    /// tap no pass started for fails, and no later pass treats it as manual.
    func finish() {
        guard requested > served else { return }
        let covers = requested
        served = covers
        outcomes.append((covers, .passFailed))
        if outcomes.count > 8 { outcomes.removeFirst(outcomes.count - 8) }
    }
}
