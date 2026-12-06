import AtumChat
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct WidgetWriteTicket: Sendable, Equatable {
    public let generation: String
    public let epoch: UInt64
    public let observedAt: Date

    fileprivate init(generation: String, epoch: UInt64, observedAt: Date) {
        self.generation = generation
        self.epoch = epoch
        self.observedAt = observedAt
    }
}

/// App Group storage shared by the publisher, widget providers and widget intents.
public struct WidgetSnapshotStore: Sendable {
    public enum Failure: Error, Equatable, Sendable {
        case superseded, invalidSnapshot, invalidFace, storageUnavailable
    }

    private static let maximumCountsBytes = 16 * 1_024
    private static let maximumIdentityBytes = 256 * 1_024
    private static let maximumFaceBytes = 64 * 1_024
    private static let facePixels = 168
    private static let signedOut = "signed-out"

    // Keep the store's commit identifier beside the model keys in each JSON file.
    private struct Envelope<Value: Codable>: Codable {
        private enum CodingKeys: String, CodingKey { case commitID }

        let value: Value
        let commitID: UUID?

        init(_ value: Value, commitID: UUID) {
            self.value = value
            self.commitID = commitID
        }

        init(from decoder: Decoder) throws {
            value = try Value(from: decoder)
            commitID = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(UUID.self, forKey: .commitID)
        }

        func encode(to encoder: Encoder) throws {
            try value.encode(to: encoder)
            var fields = encoder.container(keyedBy: CodingKeys.self)
            try fields.encodeIfPresent(commitID, forKey: .commitID)
        }
    }

    private let root: URL
    private var lockFolder: URL { root.deletingLastPathComponent().appendingPathComponent("AtumWidgetsLock", isDirectory: true) }
    private var currentFile: URL { root.appendingPathComponent("current") }
    private var epochFile: URL { lockFolder.appendingPathComponent("epoch") }
    private var staging: URL { root.appendingPathComponent("staging", isDirectory: true) }

    public init() throws {
        #if os(iOS)
        guard let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.com.atum.mobile.shared") else {
            throw Failure.storageUnavailable
        }
        self.init(root: group.appendingPathComponent("AtumWidgets", isDirectory: true))
        #else
        throw Failure.storageUnavailable
        #endif
    }

    /// `root` replaces the `AtumWidgets` payload directory. Its parent contains the stable lock directory.
    public init(root: URL) { self.root = root }

    public static func faceFileName(identity: String) -> String {
        NotificationSharedStore.faceFileName(identity: "widget-face-v1" + identity)
    }

    public func readCounts() -> WidgetSnapshot.Counts? {
        readSnapshot(includeIdentity: false)?.counts
    }

    /// Providers opt into identity only on surfaces that display it. Both files are
    /// resolved using a single active generation. Only a matching commit can supply identity.
    public func readSnapshot(includeIdentity: Bool = true) -> WidgetSnapshot.Read? {
        guard let generation = activeGeneration(),
              let envelope = readCounts(for: generation) else { return nil }
        let counts = envelope.value
        guard counts.schemaVersion == WidgetSnapshot.schemaVersion, counts.state == .signedIn,
              counts.generation == generation, counts.appIconCount >= 0,
              counts.marks.count <= WidgetSnapshot.maximumChats,
              counts.marks.keys.allSatisfy(WidgetRoute.isRoomKey),
              counts.atumRoomKey.map(WidgetRoute.isRoomKey) ?? true else { return nil }
        let identity = includeIdentity && envelope.commitID != nil ? readIdentity(for: generation) : nil
        guard activeGeneration() == generation else { return nil }
        return (counts, identity?.commitID == envelope.commitID ? identity?.value : nil)
    }

    public func readIdentity() -> WidgetSnapshot.Identity? {
        guard let generation = activeGeneration(),
              let identity = readIdentity(for: generation), identity.commitID != nil,
              activeGeneration() == generation else { return nil }
        return identity.value
    }

    private func readCounts(for generation: String) -> Envelope<WidgetSnapshot.Counts>? {
        guard let data = try? read(folder(for: generation).appendingPathComponent("counts.json"), Self.maximumCountsBytes)
        else { return nil }
        return try? JSONDecoder().decode(Envelope<WidgetSnapshot.Counts>.self, from: data)
    }

    private func readIdentity(for generation: String) -> Envelope<WidgetSnapshot.Identity>? {
        guard let data = try? read(folder(for: generation).appendingPathComponent("identity.json"), Self.maximumIdentityBytes),
              let envelope = try? JSONDecoder().decode(Envelope<WidgetSnapshot.Identity>.self, from: data),
              envelope.value.schemaVersion == WidgetSnapshot.schemaVersion, envelope.value.generation == generation,
              Self.validChats(envelope.value.chats, generation: generation) else { return nil }
        return envelope
    }

    /// Pass the identity snapshot's generation when resolving a face from a previously read chat.
    public func faceURL(_ name: String) -> URL? {
        guard let generation = activeGeneration() else { return nil }
        return faceURL(name, generation: generation)
    }

    public func faceURL(_ name: String, generation: String) -> URL? {
        guard Self.validFaceName(name), activeGeneration() == generation else { return nil }
        let file = folder(for: generation).appendingPathComponent("faces", isDirectory: true).appendingPathComponent(name)
        guard let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              info.isRegularFile == true, let size = info.fileSize,
              (1...Self.maximumFaceBytes).contains(size), activeGeneration() == generation else { return nil }
        return file
    }

    /// Capture at authoritative observation, before debouncing or rendering any faces.
    public func ticket(for generation: String, observedAt: Date = Date()) throws -> WidgetWriteTicket {
        guard WidgetSnapshot.isGeneration(generation) else { throw Failure.invalidSnapshot }
        return try locked {
            WidgetWriteTicket(generation: generation, epoch: try epoch(), observedAt: observedAt)
        }
    }

    /// Publishes one bounded snapshot. Faces supplied here replace cached bytes for the same name.
    @discardableResult
    public func commit(_ counts: WidgetSnapshot.Counts, _ identity: WidgetSnapshot.Identity,
                       faces: [String: Data], ticket: WidgetWriteTicket) throws -> Bool {
        try locked {
            let current = try currentMarker()
            guard try epoch() == ticket.epoch,
                  current == nil || current == Self.signedOut || current == ticket.generation,
                  ticket.generation == counts.generation, ticket.generation == identity.generation else {
                throw Failure.superseded
            }
            guard counts.state == .signedIn, counts.appIconCount >= 0,
                  counts.schemaVersion == WidgetSnapshot.schemaVersion,
                  identity.schemaVersion == WidgetSnapshot.schemaVersion else { throw Failure.invalidSnapshot }

            var boundedIdentity = identity
            boundedIdentity.chats = identity.chats.prefix(WidgetSnapshot.maximumChats).map { chat in
                var bounded = chat
                bounded.name = WidgetSnapshot.boundedName(chat.name)
                return bounded
            }
            guard Self.validChats(boundedIdentity.chats, generation: ticket.generation) else { throw Failure.invalidSnapshot }

            let keptKeys = Set(boundedIdentity.chats.map(\.id))
            let faceNames = Set(boundedIdentity.chats.compactMap(\.faceFile))
            var boundedCounts = counts
            boundedCounts.observedAt = ticket.observedAt
            boundedCounts.marks = counts.marks.filter { keptKeys.contains($0.key) }
            if let key = counts.atumRoomKey, !keptKeys.contains(key) { boundedCounts.atumRoomKey = nil }

            let suppliedFaces = faces.filter { faceNames.contains($0.key) }
            guard suppliedFaces.values.allSatisfy(Self.validPNG) else { throw Failure.invalidFace }

            let destination = folder(for: ticket.generation)
            let active = current == ticket.generation
            try removeIfPresent(staging)
            if active, let previous = readCounts(for: ticket.generation), let commitID = previous.commitID,
               previous.value == boundedCounts, let previousIdentity = readIdentity(for: ticket.generation),
               previousIdentity.commitID == commitID, previousIdentity.value == boundedIdentity,
               facesUnchanged(suppliedFaces, in: destination) { return false }

            let commitID = UUID()
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let countsData = try encoder.encode(Envelope(boundedCounts, commitID: commitID))
            let identityData = try encoder.encode(Envelope(boundedIdentity, commitID: commitID))
            guard countsData.count <= Self.maximumCountsBytes, identityData.count <= Self.maximumIdentityBytes else {
                throw CocoaError(.fileWriteOutOfSpace)
            }

            try prepare(root)
            try prepare(staging)
            defer { try? removeIfPresent(staging) }
            try write(countsData, to: staging.appendingPathComponent("counts.json"))
            try write(identityData, to: staging.appendingPathComponent("identity.json"), identity: true)
            try stageFaces(faceNames, supplied: suppliedFaces, previous: active ? destination : nil)

            // Keep both JSON files and their faces on the same side of a failed write or process exit.
            if FileManager.default.fileExists(atPath: destination.path) {
                guard renamex_np(staging.path, destination.path, UInt32(RENAME_SWAP)) == 0 else { throw posixError() }
            } else {
                try FileManager.default.moveItem(at: staging, to: destination)
            }
            if !active { try write(Data("\(ticket.generation)\n".utf8), to: currentFile) }
            return true
        }
    }

    /// Call on normal and resumed sign-out. The lock and epoch survive payload removal.
    public func signOut() throws {
        try locked {
            let previousEpoch = try epoch()
            guard previousEpoch < UInt64.max else { throw Failure.storageUnavailable }
            try write(Data("\(previousEpoch + 1)\n".utf8), to: epochFile)
            try prepare(root)
            try write(Data("\(Self.signedOut)\n".utf8), to: currentFile)
            for item in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                where item.lastPathComponent != currentFile.lastPathComponent {
                try removeIfPresent(item)
            }
        }
    }

    private func folder(for generation: String) -> URL { root.appendingPathComponent(generation, isDirectory: true) }

    private func activeGeneration() -> String? {
        guard let value = try? currentMarker(), WidgetSnapshot.isGeneration(value) else { return nil }
        return value
    }

    private func currentMarker() throws -> String? {
        guard let bytes = try read(currentFile, 65) else { return nil }
        guard let value = Self.line(bytes), value == Self.signedOut || WidgetSnapshot.isGeneration(value) else {
            throw Failure.invalidSnapshot
        }
        return value
    }

    private func epoch() throws -> UInt64 {
        guard let bytes = try read(epochFile, 21) else {
            // A missing epoch beside an existing marker cannot safely revive epoch-zero tickets.
            guard try currentMarker() == nil else { throw Failure.storageUnavailable }
            try write(Data("0\n".utf8), to: epochFile)
            return 0
        }
        guard let value = Self.line(bytes), let epoch = UInt64(value), String(epoch) == value else {
            throw Failure.storageUnavailable
        }
        return epoch
    }

    private static func line(_ bytes: Data) -> String? {
        guard let value = String(data: bytes, encoding: .utf8) else { return nil }
        return value.hasSuffix("\n") ? String(value.dropLast()) : value
    }

    private static func validFaceName(_ name: String) -> Bool {
        name.utf8.count == 68 && CommunicationNotificationPolicy.validFaceFile(name) != nil
    }

    private static func validChats(_ chats: [WidgetSnapshot.Identity.Chat], generation: String) -> Bool {
        guard chats.count <= WidgetSnapshot.maximumChats, Set(chats.map(\.id)).count == chats.count else { return false }
        return chats.allSatisfy { chat in
            chat.roomID.first == "!" && chat.roomID.utf8.count > 1
                && chat.id == WidgetSnapshot.roomKey(generation: generation, roomID: chat.roomID)
                && chat.name == WidgetSnapshot.boundedName(chat.name)
                && (chat.faceFile.map(validFaceName) ?? true)
        }
    }

    private static func validPNG(_ data: Data) -> Bool {
        guard !data.isEmpty, data.count <= maximumFaceBytes,
              let image = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(image) as String? == UTType.png.identifier,
              let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any] else { return false }
        return properties[kCGImagePropertyPixelWidth] as? Int == facePixels
            && properties[kCGImagePropertyPixelHeight] as? Int == facePixels
    }

    private func stageFaces(_ names: Set<String>, supplied: [String: Data], previous: URL?) throws {
        let destination = staging.appendingPathComponent("faces", isDirectory: true)
        try prepare(destination)
        let previousFaces = previous?.appendingPathComponent("faces", isDirectory: true)
        for name in names {
            if let png = supplied[name] {
                try write(png, to: destination.appendingPathComponent(name), identity: true)
            } else if let cached = previousFaces?.appendingPathComponent(name),
                      let png = try? read(cached, Self.maximumFaceBytes), Self.validPNG(png) {
                try write(png, to: destination.appendingPathComponent(name), identity: true)
            }
        }
    }

    private func facesUnchanged(_ suppliedFaces: [String: Data], in folder: URL) -> Bool {
        let faceFolder = folder.appendingPathComponent("faces", isDirectory: true)
        return suppliedFaces.allSatisfy { name, data in
            (try? read(faceFolder.appendingPathComponent(name), Self.maximumFaceBytes)) == data
        }
    }

    private func read(_ url: URL, _ limit: Int) throws -> Data? {
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: limit + 1) ?? Data()
            guard data.count <= limit else { throw Failure.invalidSnapshot }
            return data
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
    }

    private func write(_ data: Data, to file: URL, identity: Bool = false) throws {
        #if os(iOS)
        try data.write(to: file, options: [.atomic, identity ? .completeFileProtection : .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: file, options: .atomic)
        #endif
    }

    private func prepare(_ folder: URL) throws {
        guard !FileManager.default.fileExists(atPath: folder.path) else { return }
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        #if os(iOS)
        attributes[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
        #endif
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: attributes)
        var folder = folder
        var resources = URLResourceValues()
        resources.isExcludedFromBackup = true
        try folder.setResourceValues(resources)
    }

    private func removeIfPresent(_ url: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {}
    }

    private func locked<T>(_ body: () throws -> T) throws -> T {
        try prepare(lockFolder)
        let descriptor = open(lockFolder.appendingPathComponent("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw posixError() }
        defer { close(descriptor) }
        while flock(descriptor, LOCK_EX) != 0 {
            guard errno == EINTR else { throw posixError() }
        }
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }

    private func posixError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
