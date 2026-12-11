import AtumChat
import AtumNativeAPI
import Foundation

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
        let ensureRoom: @MainActor () async throws -> String
        let upload: @MainActor (Data, String) async throws -> String
        let latestEvent: @MainActor (String) async throws -> String?
        let sendCapture: @MainActor (OutgoingVoiceNote, VoiceNoteMatrixSend.Descriptor, String, String,
                                    CaptureEventContent, @MainActor () throws -> Void) async throws -> String
        let sendReceipt: @MainActor (String, String, @MainActor () throws -> Void) async throws -> String
        let reconcile: @MainActor (String, CaptureReconcile.Match, String?) async throws -> CaptureReconcile.Result
        let intake: @MainActor (CaptureIntake) async throws -> CaptureJob
        let status: @MainActor (Int64) async throws -> [CaptureJob]
    }

    /// Hermes-native direct `m.audio` + MSC4133 transcription delivery into the
    /// owner's chosen cloud assistant Matrix room (no custom intake router).
    struct AssistantDeliveryOperations {
        let resolveTarget: @MainActor (CaptureQueue.Item) async throws -> TargetResolution
        let admitsAIConsent: @MainActor (String) async -> Bool
        let consentRevision: @MainActor () -> UInt64
        let checkTranscriptionConsent: @MainActor (CaptureDestination) async throws -> VoiceNoteTranscription.Decision
        let verifyAssistantRoom: @MainActor (CaptureDestination) async throws -> Bool
        let upload: @MainActor (Data, CaptureDestination) async throws -> String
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
            self.upload = upload
            self.latestEvent = latestEvent
            self.sendVoiceNote = sendVoiceNote
            self.reconcile = reconcile
        }
    }

    private struct Progress: Codable {
        var roomID: String?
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

    private let queue: CaptureQueue
    private let root: URL
    private let owner: CaptureQueue.Owner
    private let operations: Operations?
    private let assistantOperations: AssistantDeliveryOperations?
    private let isCurrent: NativeDispatchGate
    private let now: @MainActor () -> Date
    private let statusStore: CaptureStatusStore
    private let evidenceStore: CaptureDeliveryEvidenceStore
    private var delivering = false
    private var polling = false
    private var postingReceipts = false
    private var statusPollSuspended = false
    private var statusPollBackoffUntil: Date?
    private var statusPollFailureCount = 0

    private(set) var lastIntakeAt: Date?

    init(queue: CaptureQueue, root: URL, owner: CaptureQueue.Owner, operations: Operations,
         isCurrent: @escaping NativeDispatchGate, now: @escaping @MainActor () -> Date = Date.init) {
        self.queue = queue
        self.root = root
        self.owner = owner
        self.operations = operations
        self.assistantOperations = nil
        self.isCurrent = isCurrent
        self.now = now
        statusStore = CaptureStatusStore(root: root, owner: owner, now: now)
        evidenceStore = CaptureDeliveryEvidenceStore(root: root, userID: owner.account.userID)
    }

    init(queue: CaptureQueue, root: URL, owner: CaptureQueue.Owner, assistantOperations: AssistantDeliveryOperations,
         isCurrent: @escaping NativeDispatchGate, now: @escaping @MainActor () -> Date = Date.init) {
        self.queue = queue
        self.root = root
        self.owner = owner
        self.operations = nil
        self.assistantOperations = assistantOperations
        self.isCurrent = isCurrent
        self.now = now
        statusStore = CaptureStatusStore(root: root, owner: owner, now: now)
        evidenceStore = CaptureDeliveryEvidenceStore(root: root, userID: owner.account.userID)
    }

    convenience init(
        queue: CaptureQueue,
        root: URL,
        owner: CaptureQueue.Owner,
        matrix: LiveMatrixSession,
        resolveTarget: @escaping @MainActor (CaptureQueue.Item) async throws -> TargetResolution,
        admitsAIConsent: @escaping @MainActor (String) async -> Bool,
        consentRevision: @escaping @MainActor () -> UInt64 = { 0 },
        onTranscriptionConsentAllowed: @escaping @MainActor (CaptureDestination) -> Void = { _ in },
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
                    let decision = try await matrix.voiceNoteConsent(
                        room: room,
                        assistantID: target.assistantUserID,
                        confirmed: nil,
                        isCurrent: isCurrent
                    )
                    if case .allowed = decision, isCurrent() {
                        onTranscriptionConsentAllowed(target)
                    }
                    return decision
                },
                verifyAssistantRoom: { target in
                    let room = try matrix.room(id: target.roomID)
                    return try await matrix.requireVoiceNoteAssistantRoom(room, assistantID: target.assistantUserID)
                },
                upload: { bytes, target in
                    let rev = consentRevision()
                    guard isCurrent(), await admitsAIConsent(target.roomID), consentRevision() == rev else {
                        throw Failure.admission
                    }
                    let room = try matrix.room(id: target.roomID)
                    _ = try await matrix.requireVoiceNoteAssistantRoom(room, assistantID: target.assistantUserID)
                    let client = matrix.runtime.client
                    let limit = try await client.getMaxMediaUploadSize()
                    guard UInt64(bytes.count) <= limit else { throw Failure.mediaTooLarge }
                    try matrix.runtime.requireCurrent()
                    guard isCurrent(), consentRevision() == rev,
                          await admitsAIConsent(target.roomID),
                          consentRevision() == rev else {
                        throw Failure.admission
                    }
                    let request = try matrix.captureHomeserverRequest(path: "/_matrix/media/v3/upload", timeout: 180)
                    guard isCurrent(), consentRevision() == rev else { throw Failure.admission }
                    let url = try await Self.uploadMedia(bytes, request: request)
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
                            try await matrix.requireVoiceNoteAssistantRoom(room, assistantID: target.assistantUserID)
                        },
                        willSubmit: willSubmit
                    )
                },
                reconcile: { roomID, match, boundary in
                    try await matrix.captureReconcile(roomID: roomID, sender: owner.account.userID,
                                                      match: match, boundary: boundary)
                }
            ),
            isCurrent: isCurrent
        )
    }

    convenience init(queue: CaptureQueue, root: URL, owner: CaptureQueue.Owner, matrix: LiveMatrixSession,
                     room: CaptureRoom, intake: CaptureIntakeClient, isCurrent: @escaping NativeDispatchGate) {
        self.init(queue: queue, root: root, owner: owner, operations: Operations(
            ensureRoom: { try await room.ensure() },
            upload: { bytes, roomID in
                guard try await matrix.requirePrivateCaptureRoom(matrix.room(id: roomID)) else {
                    throw CaptureRoomFailure.notPrivate
                }
                let client = matrix.runtime.client
                let limit = try await client.getMaxMediaUploadSize()
                guard UInt64(bytes.count) <= limit else { throw Failure.mediaTooLarge }
                try matrix.runtime.requireCurrent()
                guard isCurrent() else { throw Failure.admission }
                let request = try matrix.captureHomeserverRequest(path: "/_matrix/media/v3/upload", timeout: 180)
                let url = try await Self.uploadMedia(bytes, request: request)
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
    func deliverToAssistant(syncObservedAt: Date?) async throws {
        guard !delivering, let assistantOperations else { return }
        delivering = true
        defer { delivering = false }
        try? evidenceStore.pruneExpired(now: now())
        for item in try ownedItems() where Self.isRetryable(item) {
            try requireCurrent()
            do {
                try await deliver(item, using: assistantOperations, syncObservedAt: syncObservedAt)
            } catch Failure.admission {
                try requireCurrent()
            } catch {
                try requireCurrent()
                try recordFailure(item, error: error)
            }
        }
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

    private func deliver(_ item: CaptureQueue.Item, using assistantOps: AssistantDeliveryOperations,
                         syncObservedAt: Date?) async throws {
        let files = try queue.files(id: item.id, owner: item.owner)
        let file = files.directory.appendingPathComponent("delivery.json")
        var progress = try readProgress(file)
        if let retry = progress.nextAttemptAt, retry > now() { return }
        if progress.send.state == .unconfirmed, !progress.send.canReconcile(syncObservedAt: syncObservedAt) { return }
        guard let metadata = item.voiceMetadata else { throw CaptureQueue.Failure.invalidState }

        let target: CaptureDestination
        switch try await assistantOps.resolveTarget(item) {
        case .pendingHydration:
            return
        case .unavailable:
            throw Failure.roomChanged
        case let .resolved(resolved):
            target = resolved
        }
        try requireCurrent()
        guard progress.roomID == nil || progress.roomID == target.roomID else { throw Failure.roomChanged }

        // Enforce the exact same AI provider & per-assistant transcription
        // consent proofs as composer voice notes, fenced on the locally observed
        // consent revision at every upload and send boundary.
        let consentRev = assistantOps.consentRevision()
        guard await assistantOps.admitsAIConsent(target.roomID) else { return }
        try requireCurrent()
        guard assistantOps.consentRevision() == consentRev else { return }

        var provider: VoiceNoteProvider
        switch try await assistantOps.checkTranscriptionConsent(target) {
        case let .allowed(value):
            provider = value
        case .required:
            throw Failure.transcriptionConsentRequired
        case .unavailable:
            throw Failure.roomChanged
        }
        try requireCurrent()
        guard assistantOps.consentRevision() == consentRev else { return }

        let verifiedEncrypted = try await assistantOps.verifyAssistantRoom(target)
        try requireCurrent()
        guard assistantOps.consentRevision() == consentRev else { return }
        progress.nextAttemptAt = nil
        progress.roomID = target.roomID
        try CaptureProtectedFiles.write(progress, at: file)

        let filename = CaptureEventContent.filename(recordedAt: item.recordedAt, timeZoneID: item.tz)
        let note = try Self.note(files: files, metadata: metadata, filename: filename)
        let prepared = try CapturePreparedFiles.loadOrPrepare(note: note, files: files)
        if progress.mxc == nil {
            guard assistantOps.consentRevision() == consentRev,
                  await assistantOps.admitsAIConsent(target.roomID) else { return }
            try requireCurrent()
            guard assistantOps.consentRevision() == consentRev else { return }
            try queue.updateDelivery(id: item.id, owner: item.owner) { $0.state = .uploading }
            let url = try await assistantOps.upload(prepared.ciphertext, target)
            try requireCurrent()
            progress.mxc = url
            try CaptureProtectedFiles.write(progress, at: file)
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
            // Re-verify both consents right before submission so a withdrawal
            // during upload or room verification can never release the send.
            guard assistantOps.consentRevision() == consentRev,
                  await assistantOps.admitsAIConsent(target.roomID) else { return }
            try requireCurrent()
            guard assistantOps.consentRevision() == consentRev else { return }
            switch try await assistantOps.checkTranscriptionConsent(target) {
            case let .allowed(confirmedProvider):
                provider = confirmedProvider
            case .required:
                throw Failure.transcriptionConsentRequired
            case .unavailable:
                throw Failure.roomChanged
            }
            try requireCurrent()
            guard assistantOps.consentRevision() == consentRev else { return }

            progress.boundary = try await assistantOps.latestEvent(target.roomID)
            try requireCurrent()
            guard assistantOps.consentRevision() == consentRev else { return }
            let eventID = try await assistantOps.sendVoiceNote(
                note, prepared.descriptor, provider, url, target, verifiedEncrypted,
                CaptureEventContent(item: item)
            ) {
                try self.requireCurrent()
                guard assistantOps.consentRevision() == consentRev else { throw Failure.admission }
                try progress.send.submitting(at: self.now())
                try CaptureProtectedFiles.write(progress, at: file)
            }
            try requireCurrent()
            try progress.send.posted(eventID)
            progress.acknowledge(.sendResponse, at: now())
            try CaptureProtectedFiles.write(progress, at: file)
        }
        guard let eventID = progress.send.eventID else { return }
        // Direct delivery has no capture job: persist the ACK before the queue drops the media.
        try recordEvidence(item, route: .assistant, assistantUserID: target.assistantUserID,
                           roomID: target.roomID, eventID: eventID, progress: progress)
        try queue.updateDelivery(id: item.id, owner: item.owner) {
            $0.state = .intakeAccepted
            $0.eventID = eventID
            $0.mxc = url
            $0.receiptPosted = true
            $0.lastError = nil
        }
        try queue.removeAfterReceipt(id: item.id, owner: item.owner)
        do { try FileManager.default.removeItem(at: file) }
        catch CocoaError.fileNoSuchFile {}
        lastIntakeAt = now()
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
            let url = try await operations.upload(prepared.ciphertext, roomID)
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

    private func recordFailure(_ item: CaptureQueue.Item, error: any Error) throws {
        let hold: Hold?
        switch error {
        case Failure.mediaTooLarge: hold = .mediaTooLarge
        case Failure.roomChanged: hold = .roomChanged
        case Failure.transcriptionConsentRequired: hold = .transcriptionConsentRequired
        default: hold = nil
        }
        let current = try queue.updateDelivery(id: item.id, owner: item.owner) {
            $0.attempts += 1
            $0.lastError = hold?.rawValue ?? (error is CaptureIntakeClient.Failure ? "intakeRefused" : "deliveryFailed")
        }
        // The manifest is the durable hold. A stale journal date cannot make it eligible.
        if hold != nil || current.state == .intakeAccepted { return }
        let delays: [TimeInterval] = [5, 30, 120, 600]
        let file = try progressURL(item)
        var progress = try readProgress(file)
        progress.nextAttemptAt = current.attempts <= delays.count ? now().addingTimeInterval(delays[current.attempts - 1]) : nil
        try CaptureProtectedFiles.write(progress, at: file)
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

    // The SDK's Swift error omits a typed HTTP status for non-Matrix responses,
    // including a reverse proxy's 413. Keep the response status at this boundary.
    static func uploadMedia(_ bytes: Data, request: URLRequest,
                            transport: @MainActor (URLRequest) async throws -> (Data, Int) = {
                                try await CaptureIntakeClient.perform($0, resourceTimeout: 300)
                            }) async throws -> String {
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

    private static func isLocalMedia(_ value: String, userID: String) -> Bool {
        guard let separator = userID.firstIndex(of: ":"), value.hasPrefix("mxc://") else { return false }
        let parts = value.dropFirst("mxc://".count).split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts[0] == userID[userID.index(after: separator)...]
            && parts[1].wholeMatch(of: #/[a-zA-Z0-9_-]+/#) != nil
    }
}
