import AtumChat
import AtumNativeAPI
import AtumVoiceNote
import CryptoKit
import Foundation

/// A cloud assistant destination that can receive Hermes-native voice captures.
struct CaptureDestination: Codable, Identifiable, Equatable, Sendable {
    let assistantUserID: String
    let roomID: String
    let name: String
    let isPrimary: Bool

    var id: String { assistantUserID }
}

/// Minimal room metadata needed to resolve active cloud assistant destinations.
struct CaptureDestinationRoomCandidate: Equatable, Sendable {
    let roomID: String
    let roomType: String?
    let memberCount: UInt64
    let memberUserIDs: [String]
    let latestSenderID: String?
    let latestTimestamp: UInt64?
    let isPersonalOrUnknown: Bool
    let isExcluded: Bool
}

extension CaptureDestination {
    /// Resolves active cloud assistants that have a joined personal
    /// `io.atum.assistant` room, ordered with primary (`isDefault == true`)
    /// first followed by remaining active cloud assistants in roster order.
    static func resolve(
        agents: [AgentsResponse.Agent],
        rooms: [CaptureDestinationRoomCandidate]
    ) -> [CaptureDestination] {
        let eligibleRooms = rooms.filter { room in
            room.roomType == "io.atum.assistant"
                && room.isPersonalOrUnknown
                && !room.isExcluded
                && room.memberCount <= 2
        }
        var primary: [CaptureDestination] = []
        var others: [CaptureDestination] = []
        for agent in agents {
            guard agent.status == .active,
                  agent.answering == .cloud,
                  let userID = agent.matrixUser?.rawValue else { continue }
            let matching = eligibleRooms.filter { room in
                MobileAgentRoomPolicy.candidateUserIDs(
                    memberCount: room.memberCount,
                    heroes: room.memberUserIDs,
                    latestSenderID: room.latestSenderID
                ).contains(userID)
            }
            guard let chosen = matching.max(by: { lhs, rhs in
                let lts = lhs.latestTimestamp ?? 0
                let rts = rhs.latestTimestamp ?? 0
                if lts != rts { return lts < rts }
                return lhs.roomID > rhs.roomID
            }) else { continue }
            let destination = CaptureDestination(
                assistantUserID: userID,
                roomID: chosen.roomID,
                name: agent.displayName,
                isPrimary: agent.isDefault
            )
            if agent.isDefault {
                primary.append(destination)
            } else {
                others.append(destination)
            }
        }
        return primary + others
    }
}

/// The app process is the only writer. Intents that record run in that process.
@MainActor
final class CaptureQueue {
    struct Owner: Equatable, Sendable {
        let account: ShareAccount
        let deviceID: String
    }

    enum State: String, Codable, Sendable {
        case recording, encoding, queued, uploading, sent, intakeAccepted, unrecoverable, discarded

        var isDeliveryState: Bool {
            switch self {
            case .queued, .uploading, .sent, .intakeAccepted: true
            case .recording, .encoding, .unrecoverable, .discarded: false
            }
        }
    }

    enum RecoveryOutcome: Equatable, Sendable {
        case queued
        case tooShort
        case failed
    }

    /// Captures shorter than one second are discarded cleanly as too short.
    static let minimumDurationMilliseconds = 1_000

    struct Item: Codable, Identifiable, Sendable {
        private(set) var v = 2
        let id: UUID
        let userID: String
        let generation: UUID
        let startDeviceId: String
        let recordedAt: Date
        let tz: String
        let source: CaptureSource
        var state: State = .recording
        var attempts = 0
        var lastError: String?
        var eventID: String?
        var mxc: String?
        var receiptPosted = false
        fileprivate(set) var terminalReceiptAt: Date?
        private(set) var durationMs: Int?
        private(set) var waveform: [UInt16]?
        private(set) var recovered = false
        private(set) var recoveredAt: Date?
        var unrecoverableAt: Date?
        var targetAssistantUserID: String? = nil
        var targetRoomID: String? = nil

        var owner: Owner {
            Owner(account: ShareAccount(userID: userID, generation: generation), deviceID: startDeviceId)
        }

        var isHeld: Bool {
            switch state {
            case .unrecoverable: true
            case .queued, .uploading, .sent:
                lastError == "mediaTooLarge"
                    || lastError == "roomChanged"
                    || lastError == "transcriptionConsentRequired"
            default: false
            }
        }

        var voiceMetadata: VoiceNoteMetadata? {
            guard let durationMs, let waveform else { return nil }
            return VoiceNoteMetadata(duration: durationMs, waveform: waveform,
                                     maximumMilliseconds: VoiceCaptureFormat.maximumMilliseconds)
        }

        fileprivate mutating func queue(_ metadata: VoiceNoteMetadata, recoveredAt: Date?) {
            durationMs = metadata.duration
            waveform = metadata.waveform
            recovered = recoveredAt != nil
            self.recoveredAt = recoveredAt
            state = .queued
            lastError = nil
        }
    }

    struct Files: Sendable {
        let directory: URL
        var caf: URL { directory.appendingPathComponent("capture.caf") }
        var ogg: URL { directory.appendingPathComponent("capture.ogg") }
        var encrypted: URL { directory.appendingPathComponent("capture.enc") }
        var descriptor: URL { directory.appendingPathComponent("descriptor.json") }
        fileprivate var metadata: URL { directory.appendingPathComponent("meta.json") }
    }

    enum Failure: Error {
        case unavailable, invalidState, accountChanged
    }

    private static let retention: TimeInterval = 7 * 24 * 60 * 60
    let root: URL
    private let now: () -> Date
    private let removeItem: (URL) throws -> Void
    private let writeMetadata: (Data, URL) throws -> Void
    private let fm = FileManager.default
    private var live: Set<UUID> = []
    private var recovering: Set<UUID> = []

    init(root: URL, now: @escaping () -> Date = Date.init,
         removeItem: @escaping (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) },
         writeMetadata: @escaping (Data, URL) throws -> Void = {
             try $0.write(to: $1, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
         }) {
        self.root = root
        self.now = now
        self.removeItem = removeItem
        self.writeMetadata = writeMetadata
    }

    convenience init() throws {
        guard let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.atum.mobile.shared")
        else { throw Failure.unavailable }
        self.init(root: group.appendingPathComponent("CaptureQueue", isDirectory: true))
    }

    func begin(id: UUID, owner: Owner, recordedAt: Date, timeZone: TimeZone, source: CaptureSource,
               targetAssistantUserID: String? = nil, targetRoomID: String? = nil) throws -> URL {
        let paths = files(id)
        guard !owner.account.userID.isEmpty, !owner.deviceID.isEmpty,
              !fm.fileExists(atPath: paths.directory.path) else { throw Failure.invalidState }
        try prepareDirectory(root, intermediates: true)
        try prepareDirectory(paths.directory, intermediates: false)
        let item = Item(id: id, userID: owner.account.userID, generation: owner.account.generation,
                        startDeviceId: owner.deviceID, recordedAt: recordedAt, tz: timeZone.identifier, source: source,
                        targetAssistantUserID: targetAssistantUserID, targetRoomID: targetRoomID)
        try write(item)
        live.insert(id)
        return paths.caf
    }

    /// Persists the chosen cloud assistant target atomically on disk while a
    /// capture is active or queued before delivery starts.
    func setTarget(id: UUID, owner: Owner, assistantUserID: String, roomID: String) throws {
        guard !assistantUserID.isEmpty, !roomID.isEmpty else { throw Failure.invalidState }
        var item = try ownedItem(id, owner: owner)
        guard item.state == .recording || item.state == .encoding || item.state == .queued else {
            throw Failure.invalidState
        }
        item.targetAssistantUserID = assistantUserID
        item.targetRoomID = roomID
        try write(item)
    }

    func markEncoding(_ id: UUID) throws {
        guard live.contains(id) else { throw Failure.invalidState }
        var item = try read(id)
        guard item.state == .recording else { throw Failure.invalidState }
        item.state = .encoding
        try write(item)
    }

    func enqueue(_ id: UUID, metadata: VoiceNoteMetadata) throws {
        guard live.contains(id) else { throw Failure.invalidState }
        try commitEncoding(id, metadata: metadata, recoveredAt: nil)
        live.remove(id)
    }

    /// Durably marks a live capture as discarded before deleting its directory so
    /// a failed deletion can never be resurrected or sent on a later launch. If
    /// writing the tombstone fails (e.g. a full disk), falls back to deleting the
    /// directory directly and only throws when both fail.
    func discardLive(_ id: UUID) throws {
        guard live.contains(id) else { throw Failure.invalidState }
        do {
            try writeDiscardTombstone(id)
        } catch {
            // Tombstone write failed (e.g. ENOSPC): deleting the directory can
            // still succeed and erase the recording cleanly.
            try removeDirectory(id)
            live.remove(id)
            return
        }
        live.remove(id)
        try removeDirectory(id)
    }

    /// True iff `id` cannot be recovered on relaunch because either its
    /// directory is gone or its persisted manifest carries `.discarded`.
    func isDurablyDiscarded(_ id: UUID) -> Bool {
        let paths = files(id)
        if !fm.fileExists(atPath: paths.directory.path) { return true }
        return (try? read(id).state == .discarded) == true
    }

    /// Gives a failed live encode one local retry without reporting a crash recovery.
    func retryEncoding(_ id: UUID) async -> RecoveryOutcome {
        guard live.remove(id) != nil else { return .failed }
        return await recoverRecording(id, afterRelaunch: false)
    }

    func recover() async throws {
        for snapshot in try allStoredItems() {
            guard let item = try? read(snapshot.id) else { continue }
            switch item.state {
            case .discarded:
                try? removeDirectory(item.id)
            case .unrecoverable:
                if let since = item.unrecoverableAt, now().timeIntervalSince(since) >= Self.retention {
                    try removeDirectory(item.id)
                }
            case .intakeAccepted:
                if let since = item.terminalReceiptAt, now().timeIntervalSince(since) >= Self.retention {
                    try removeDirectory(item.id)
                } else {
                    try removeAcceptedMedia(item.id)
                }
            default:
                _ = await recoverRecording(item.id, afterRelaunch: true)
            }
        }
    }

    /// True only when a non-discarded capture exists in the queue for this owner
    /// (queued/delivering or held as unrecoverable).
    func hasStoredItem(id: UUID, owner: Owner) -> Bool {
        guard let item = try? ownedItem(id, owner: owner) else { return false }
        return item.state.isDeliveryState || item.state == .unrecoverable
    }

    /// True when any non-discarded capture manifest (including `.recording` or
    /// `.encoding` left on disk after a failed discard) still exists for this owner.
    func hasRetainedItem(id: UUID, owner: Owner) -> Bool {
        guard let item = try? ownedItem(id, owner: owner) else { return false }
        return item.state != .discarded
    }

    /// True only when a non-discarded capture is queued or delivering for this owner.
    func hasDeliveryItem(id: UUID, owner: Owner) -> Bool {
        guard let item = try? ownedItem(id, owner: owner) else { return false }
        return item.state.isDeliveryState
    }

    /// The non-discarded capture for this owner, if any.
    func item(id: UUID, owner: Owner) -> Item? {
        try? ownedItem(id, owner: owner)
    }

    func items(owner: Owner) throws -> [Item] {
        try allItems().filter { $0.owner == owner }
    }

    func items(accountUserID: String) throws -> [Item] {
        try allItems().filter { $0.userID == accountUserID }
    }

    func files(id: UUID, owner: Owner) throws -> Files {
        _ = try ownedItem(id, owner: owner)
        return files(id)
    }

    /// Delivery updates use the latest on-disk item and never change its owner or recording metadata.
    @discardableResult
    func updateDelivery(id: UUID, owner: Owner, _ update: (inout Item) -> Void) throws -> Item {
        var item = try ownedItem(id, owner: owner)
        guard item.state.isDeliveryState else { throw Failure.invalidState }
        let previous = item
        update(&item)
        guard item.id == previous.id, item.owner == previous.owner, item.state.isDeliveryState,
              previous.state != .intakeAccepted || item.state == .intakeAccepted,
              item.recordedAt == previous.recordedAt, item.tz == previous.tz,
              item.source == previous.source,
              item.voiceMetadata == previous.voiceMetadata, item.recoveredAt == previous.recoveredAt else {
            throw Failure.invalidState
        }
        try write(item)
        if item.state == .intakeAccepted { try removeAcceptedMedia(id) }
        return item
    }

    /// Called after posting a terminal receipt. Keep its metadata for reconciliation.
    func removeAfterReceipt(id: UUID, owner: Owner) throws {
        var item = try ownedItem(id, owner: owner)
        guard item.state == .intakeAccepted, item.receiptPosted else { throw Failure.invalidState }
        if item.terminalReceiptAt == nil {
            item.terminalReceiptAt = now()
            try write(item)
        }
        try removeAcceptedMedia(id)
    }

    private func removeAcceptedMedia(_ id: UUID) throws {
        let paths = files(id)
        for url in [paths.caf, paths.ogg, paths.encrypted, paths.descriptor] {
            do { try fm.removeItem(at: url) }
            catch CocoaError.fileNoSuchFile {}
        }
    }

    /// Owner-confirmed recovery of a `roomChanged` hold: pins the confirmed
    /// assistant and room and returns the recording to delivery. Refuses
    /// anything but the exact hold that was checked, with its audio intact.
    func releaseRoomChangedHold(id: UUID, owner: Owner, expectedAttempts: Int,
                                assistantUserID: String, roomID: String) throws {
        guard !assistantUserID.isEmpty, !roomID.isEmpty else { throw Failure.invalidState }
        var item = try ownedItem(id, owner: owner)
        let audio = try? files(id).ogg.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard [.queued, .uploading, .sent].contains(item.state), item.lastError == "roomChanged",
              item.attempts == expectedAttempts, item.voiceMetadata != nil,
              audio?.isRegularFile == true, (audio?.fileSize ?? 0) > 0 else {
            throw Failure.invalidState
        }
        item.lastError = nil
        item.targetAssistantUserID = assistantUserID
        item.targetRoomID = roomID
        try write(item)
    }

    func deleteUnrecoverable(id: UUID, owner: Owner) throws {
        guard try ownedItem(id, owner: owner).state == .unrecoverable else { throw Failure.invalidState }
        try fm.removeItem(at: files(id).directory)
    }

    func deleteHeld(id: UUID, owner: Owner) throws {
        guard try ownedItem(id, owner: owner).isHeld else { throw Failure.invalidState }
        // C2's delivery journal lives alongside the recording. Status records
        // for this capture may exist on several local device scopes.
        let status = statusDirectory(userID: owner.account.userID)
        let devices: [URL]
        do {
            devices = try fm.contentsOfDirectory(at: status, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        } catch CocoaError.fileReadNoSuchFile {
            devices = []
        }
        for device in devices {
            let attributes = try device.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard attributes.isDirectory == true, attributes.isSymbolicLink != true else { continue }
            do { try fm.removeItem(at: device.appendingPathComponent(id.uuidString.lowercased() + ".json")) }
            catch CocoaError.fileNoSuchFile {}
        }
        try fm.removeItem(at: files(id).directory)
    }

    private func statusDirectory(userID: String) -> URL {
        CaptureStatusStore.accountDirectory(root: root, userID: userID)
    }

    func deleteAccount(userID: String) throws {
        for item in try allStoredItems() where item.userID == userID {
            try removeDirectory(item.id)
            live.remove(item.id)
        }
        do { try removeItem(statusDirectory(userID: userID)) }
        catch CocoaError.fileNoSuchFile {}
    }

    private func recoverRecording(_ id: UUID, afterRelaunch: Bool) async -> RecoveryOutcome {
        guard !live.contains(id), !recovering.contains(id), var item = try? read(id),
              item.state == .recording || item.state == .encoding else { return .failed }
        recovering.insert(id)
        defer { recovering.remove(id) }
        let paths = files(id)
        item.state = .encoding
        do {
            try write(item)
            let metadata = try await Task.detached(priority: .utility) {
                try VoiceNoteAudio.finishStreaming(source: paths.caf,
                                                   maximumMilliseconds: VoiceCaptureFormat.maximumMilliseconds,
                                                   output: paths.ogg)
            }.value
            guard metadata.duration >= Self.minimumDurationMilliseconds else {
                throw VoiceNoteAudioError.tooShort
            }
            try commitEncoding(id, metadata: metadata, recoveredAt: afterRelaunch ? now() : nil)
            return .queued
        } catch VoiceNoteAudioError.tooShort {
            try? writeDiscardTombstone(id)
            try? removeDirectory(id)
            return .tooShort
        } catch {
            guard var current = try? read(id), current.state == .encoding else { return .failed }
            switch error {
            case VoiceNoteAudioError.invalidAudio,
                 CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile:
                current.state = .unrecoverable
                current.unrecoverableAt = now()
                current.lastError = "unrecoverable"
            default:
                // A protected or full filesystem can become available on a later launch.
                current.lastError = "encodingFailed"
            }
            try? write(current)
            return .failed
        }
    }

    private func writeDiscardTombstone(_ id: UUID) throws {
        var item: Item
        do {
            item = try read(id)
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
            return
        }
        if item.state != .discarded {
            item.state = .discarded
            try write(item)
        }
    }

    private func removeDirectory(_ id: UUID) throws {
        do { try removeItem(files(id).directory) }
        catch CocoaError.fileNoSuchFile {}
    }

    private func commitEncoding(_ id: UUID, metadata: VoiceNoteMetadata, recoveredAt: Date?) throws {
        var item = try read(id)
        guard item.state == .recording || item.state == .encoding else { throw Failure.invalidState }
        let values = try files(id).ogg.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0 else { throw Failure.invalidState }
        item.queue(metadata, recoveredAt: recoveredAt)
        try write(item)
    }

    private func ownedItem(_ id: UUID, owner: Owner) throws -> Item {
        let item = try read(id)
        guard item.state != .discarded else { throw Failure.invalidState }
        guard item.owner == owner else { throw Failure.accountChanged }
        return item
    }

    private func files(_ id: UUID) -> Files {
        Files(directory: root.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true))
    }

    private func read(_ id: UUID) throws -> Item {
        let paths = files(id)
        let directory = try paths.directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        let meta = try paths.metadata.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard directory.isDirectory == true, directory.isSymbolicLink != true,
              meta.isRegularFile == true, meta.isSymbolicLink != true, (meta.fileSize ?? .max) <= 64 * 1024 else {
            throw Failure.invalidState
        }
        let data = try Data(contentsOf: paths.metadata)
        let decoder = JSONDecoder()
        struct Version: Decodable { let v: Int }
        let version = try decoder.decode(Version.self, from: data).v
        let item: Item
        if version == 1, var legacy = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
            legacy["startDeviceId"] = legacy.removeValue(forKey: "deviceID")
            legacy["v"] = 2
            item = try decoder.decode(Item.self, from: JSONSerialization.data(withJSONObject: legacy))
        } else {
            item = try decoder.decode(Item.self, from: data)
        }
        guard item.v == 2, item.id == id else { throw Failure.invalidState }
        return item
    }

    private func write(_ item: Item) throws {
        let url = files(item.id).metadata
        let data = try JSONEncoder().encode(item)
        try writeMetadata(data, url)
    }

    private func allItems() throws -> [Item] {
        try allStoredItems().filter { $0.state != .discarded }
    }

    private func allStoredItems() throws -> [Item] {
        let directories: [URL]
        do {
            directories = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
        return directories.compactMap { directory in
            guard let id = UUID(uuidString: directory.lastPathComponent),
                  files(id).directory.lastPathComponent == directory.lastPathComponent else { return nil }
            return try? read(id)
        }.sorted { $0.recordedAt < $1.recordedAt }
    }

    private func prepareDirectory(_ directory: URL, intermediates: Bool) throws {
        let attributes: [FileAttributeKey: Any] = [
            .posixPermissions: 0o700,
            .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication
        ]
        try fm.createDirectory(at: directory, withIntermediateDirectories: intermediates, attributes: attributes)
        var url = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }
}
