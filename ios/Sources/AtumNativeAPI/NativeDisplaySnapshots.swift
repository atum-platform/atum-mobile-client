import CryptoKit
import Foundation

/// A Matrix self-profile projection. An instance with two nil fields is a
/// successful read of an unset profile. A missing snapshot has no instance.
public struct NativeDisplayProfile: Codable, Equatable, Sendable {
    public let displayName: String?
    public let avatarURL: String?

    public init(displayName: String?, avatarURL: String?) {
        self.displayName = NativeDisplayField.text(displayName, limit: 128)
        self.avatarURL = NativeDisplayField.avatar(avatarURL, scheme: "mxc")
    }

    var isValid: Bool { self == Self(displayName: displayName, avatarURL: avatarURL) }
}

/// Identifies an assistant's presentation across retries and app launches.
/// Neither identifier is a room route or a proof of ownership.
public struct NativeDisplayAssistantID: Codable, Hashable, Sendable {
    public let id: NativeID
    public let principal: NativeID

    public init(_ agent: AgentsResponse.Agent) {
        id = agent.id
        principal = agent.principal
    }

    public init(id: NativeID, principal: NativeID) {
        self.id = id
        self.principal = principal
    }

    fileprivate var fileKey: String { id.rawValue + "-" + principal.rawValue }
}

public struct NativeDisplayAssistant: Codable, Equatable, Identifiable, Sendable {
    public let identity: NativeDisplayAssistantID
    public let displayName: String
    public let title: String?
    public let avatar: String?
    public let avatarURL: String?
    public let mark: AgentMark?
    public let isDefault: Bool

    public var id: NativeID { identity.id }

    public init?(_ agent: AgentsResponse.Agent) {
        guard agent.status == .active,
              let name = NativeDisplayField.text(agent.displayName, limit: 64) else { return nil }
        identity = NativeDisplayAssistantID(agent)
        displayName = name
        title = NativeDisplayField.text(agent.title, limit: 80)
        avatar = NativeDisplayField.text(agent.avatar, limit: 16)
        avatarURL = NativeDisplayField.avatar(agent.avatarURL, scheme: "https")
        mark = agent.mark
        isDefault = agent.isDefault
    }

    var isValid: Bool {
        NativeDisplayField.text(displayName, limit: 64) == displayName
            && NativeDisplayField.text(title, limit: 80) == title
            && NativeDisplayField.text(avatar, limit: 16) == avatar
            && NativeDisplayField.avatar(avatarURL, scheme: "https") == avatarURL
    }
}

enum NativeDisplayField {
    static func text(_ value: String?, limit: Int) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              (1...limit).contains(value.unicodeScalars.count),
              !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        return value
    }

    static func avatar(_ value: String?, scheme: String) -> String? {
        guard let value, value.utf8.count <= 2_048,
              let parts = URLComponents(string: value), parts.scheme?.lowercased() == scheme,
              let host = parts.host, !host.isEmpty, parts.path.count > 1,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else { return nil }
        return value
    }
}

public struct NativeDisplayValue<Value: Equatable & Sendable>: Equatable, Sendable {
    public let value: Value
    public let observedAt: Date

    public init(value: Value, observedAt: Date) {
        self.value = value
        self.observedAt = observedAt
    }
}

/// An age-stamped place label for presentation while live place is unavailable.
/// There is no reachability, device name, identifier or move state here.
public enum NativeDisplayPlace: String, Codable, Equatable, Sendable {
    case cloud
    case mac
    case macLaptop
    case macMini
    case macStudio
    case macs

    public init(_ place: AgentPlaceProjection) {
        switch place {
        case .cloud:
            self = .cloud
        case let .mac(_, machine, _):
            switch machine {
            case .laptop: self = .macLaptop
            case .macMini: self = .macMini
            case .macStudio: self = .macStudio
            case .desktop: self = .mac
            }
        case .macs:
            self = .macs
        }
    }

    /// Presentation-only fallback while live place has not yet answered on cold launch.
    /// Always replaced by the authoritative live projection as soon as the read settles.
    public var displayProjection: AgentPlaceProjection {
        switch self {
        case .cloud: .cloud
        case .macLaptop: .mac(name: nil, machine: .laptop, online: nil)
        case .macMini: .mac(name: nil, machine: .macMini, online: nil)
        case .macStudio: .mac(name: nil, machine: .macStudio, online: nil)
        case .mac: .mac(name: nil, machine: .desktop, online: nil)
        case .macs: .macs(online: nil)
        }
    }
}

/// Last-known display data for one reconciled account and installation. Disk
/// operations are bounded and have no suspension points. The caller retains a
/// generation across network awaits and checks it before publishing in memory.
@MainActor
public final class NativeDisplaySnapshots {
    public struct Scope: Equatable, Sendable {
        public let matrixUserID: String
        public let installationID: UUID

        public init(matrixUserID: String, installationID: UUID) {
            self.matrixUserID = matrixUserID
            self.installationID = installationID
        }

        fileprivate var diskKey: String {
            SHA256.hash(data: Data((installationID.uuidString + "\n" + matrixUserID).utf8))
                .map { String(format: "%02x", $0) }.joined()
        }
    }

    public struct Generation: Hashable, Sendable {
        fileprivate let nonce = UUID()
        fileprivate let diskKey: String
    }

    struct Slot<Value: Codable & Equatable & Sendable> {
        let path: String
        let maximumBytes: Int
        let maximumAge: TimeInterval
        var accepts: (Value) -> Bool = { _ in true }
    }

    private struct Envelope<Value: Codable>: Codable {
        let version: Int
        let scope: String
        let path: String
        let observedAt: Date
        let value: Value
    }

    private static let version = 1
    private static let week: TimeInterval = 7 * 24 * 60 * 60
    private static let profileSlot = Slot<NativeDisplayProfile>(
        path: "profile", maximumBytes: 8 * 1024, maximumAge: week, accepts: { $0.isValid }
    )
    private static let rosterSlot = Slot<[NativeDisplayAssistant]>(
        path: "roster", maximumBytes: 192 * 1024, maximumAge: week,
        accepts: { $0.count <= 51 && Set($0.map(\.id)).count == $0.count && $0.allSatisfy(\.isValid) }
    )
    private static let gallerySlot = Slot<[LookPack]>(
        path: "look-gallery", maximumBytes: 512 * 1024, maximumAge: week,
        accepts: { $0.count <= 24 && Set($0.map(\.id)).count == $0.count }
    )
    private static let placeAge: TimeInterval = week

    private let root: URL?
    private let now: () -> Date
    private var active: Generation?
    private var assistants = Set<NativeDisplayAssistantID>()
    private var preparedDirectories = Set<String>()
    private var excludedFromBackupDirectories = Set<String>()
    package private(set) var directoryPreparationCount = 0

    public convenience init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        self.init(root: support?.appendingPathComponent("AtumNativeDisplay", isDirectory: true))
    }

    init(root: URL?, now: @escaping () -> Date = { Date() }) {
        self.root = root
        self.now = now
    }

    /// Activate only after the verified account and local installation agree.
    public func activate(_ scope: Scope) -> Generation {
        let diskKey = scope.diskKey
        if let active, active.diskKey == diskKey { return active }
        if active != nil { retire() }
        let generation = Generation(diskKey: diskKey)
        active = generation
        if let root, let files = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            for file in files where file.lastPathComponent != diskKey {
                try? FileManager.default.removeItem(at: file)
                invalidatePreparedDirectory(under: file)
            }
        }
        reconcileAssistants(roster(in: generation)?.value ?? [], in: generation)
        return generation
    }

    public func isCurrent(_ generation: Generation) -> Bool { active == generation }

    public nonisolated static func wasWithdrawn(_ error: any Error) -> Bool {
        guard case let .http(http)? = error as? NativeDomainClientFailure else { return false }
        return http.response.error == .denied || http.response.error == .notFound
    }

    /// Also supports a contextless sign-out, before any display scope was opened.
    public func retire(clear: Bool = true) {
        active = nil
        assistants.removeAll()
        if clear, let root {
            try? FileManager.default.removeItem(at: root)
            preparedDirectories.removeAll()
            excludedFromBackupDirectories.removeAll()
        }
    }

    public func profile(in generation: Generation) -> NativeDisplayValue<NativeDisplayProfile>? {
        read(Self.profileSlot, in: generation)
    }

    public func roster(in generation: Generation) -> NativeDisplayValue<[NativeDisplayAssistant]>? {
        read(Self.rosterSlot, in: generation)
    }

    public func saveProfile(_ profile: NativeDisplayValue<NativeDisplayProfile>, in generation: Generation) {
        write(profile, to: Self.profileSlot, in: generation)
    }

    public func saveRoster(_ roster: NativeDisplayValue<[NativeDisplayAssistant]>, in generation: Generation) {
        guard isCurrent(generation) else { return }
        guard Self.rosterSlot.accepts(roster.value) else {
            clearRoster(in: generation)
            return
        }
        write(roster, to: Self.rosterSlot, in: generation)
        reconcileAssistants(roster.value, in: generation)
    }

    public func clearProfile(in generation: Generation) { remove(Self.profileSlot.path, in: generation) }
    public func clearRoster(in generation: Generation) {
        guard isCurrent(generation) else { return }
        remove(Self.rosterSlot.path, in: generation)
        reconcileAssistants([], in: generation)
    }

    public func lookGallery(in generation: Generation) -> NativeDisplayValue<[LookPack]>? {
        read(Self.gallerySlot, in: generation)
    }

    public func saveLookGallery(_ gallery: NativeDisplayValue<[LookPack]>, in generation: Generation) {
        write(gallery, to: Self.gallerySlot, in: generation)
    }

    public func clearLookGallery(in generation: Generation) { remove(Self.gallerySlot.path, in: generation) }

    public func place(for assistant: NativeDisplayAssistantID, in generation: Generation) -> NativeDisplayValue<NativeDisplayPlace>? {
        guard assistants.contains(assistant) else { return nil }
        return read(placeSlot(assistant), in: generation)
    }

    public func setPlace(_ entry: NativeDisplayValue<NativeDisplayPlace>?, for assistant: NativeDisplayAssistantID,
                         in generation: Generation) {
        guard assistants.contains(assistant) else { return }
        let slot = placeSlot(assistant)
        if let entry { write(entry, to: slot, in: generation) }
        else { remove(slot.path, in: generation) }
    }

    public func clearAssistant(_ assistant: NativeDisplayAssistantID, in generation: Generation) {
        guard isCurrent(generation) else { return }
        assistants.remove(assistant)
        remove(placeSlot(assistant).path, in: generation)
    }

    private func reconcileAssistants(_ roster: [NativeDisplayAssistant], in generation: Generation) {
        assistants = Set(roster.map(\.identity))
        let keys = Set(assistants.map(\.fileKey))
        retainFiles(in: "place", names: keys, generation: generation)
        // Purge any legacy per-assistant pet cache left by earlier builds.
        remove("pet", in: generation)
    }

    private func placeSlot(_ assistant: NativeDisplayAssistantID) -> Slot<NativeDisplayPlace> {
        Slot(path: "place/" + assistant.fileKey, maximumBytes: 1_024, maximumAge: Self.placeAge)
    }

    func retainFiles(in path: String, names: Set<String>, generation: Generation) {
        guard let directory = file(path, in: generation),
              let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for file in files where !names.contains(file.lastPathComponent) { try? FileManager.default.removeItem(at: file) }
    }

    func read<Value>(_ slot: Slot<Value>, in generation: Generation) -> NativeDisplayValue<Value>? {
        guard let file = file(slot.path, in: generation) else { return nil }
        let data: Data
        do {
            let properties = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard properties.isRegularFile == true, properties.isSymbolicLink != true else { return nil }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            data = try handle.read(upToCount: slot.maximumBytes + 1) ?? Data()
        } catch {
            // Protected storage can be temporarily unavailable before unlock.
            return nil
        }
        guard data.count <= slot.maximumBytes,
              let decoded = try? JSONDecoder().decode(Envelope<Value>.self, from: data),
              decoded.version == Self.version, decoded.scope == generation.diskKey,
              decoded.path == slot.path, isUsable(decoded.observedAt, maximumAge: slot.maximumAge),
              slot.accepts(decoded.value) else {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        return NativeDisplayValue(value: decoded.value, observedAt: decoded.observedAt)
    }

    func write<Value>(_ entry: NativeDisplayValue<Value>, to slot: Slot<Value>, in generation: Generation) {
        guard let root, let file = file(slot.path, in: generation) else { return }
        let envelope = Envelope(version: Self.version, scope: generation.diskKey, path: slot.path,
                                observedAt: entry.observedAt, value: entry.value)
        do {
            guard isUsable(entry.observedAt, maximumAge: slot.maximumAge), slot.accepts(entry.value) else {
                throw ContractViolation.invalidValue
            }
            let data = try JSONEncoder().encode(envelope)
            guard data.count <= slot.maximumBytes else { throw ContractViolation.invalidValue }
            try prepareDirectory(root, excludeFromBackup: true)
            try prepareDirectory(file.deletingLastPathComponent(), excludeFromBackup: false)
            do {
                try writeAtomically(data, to: file)
            } catch {
                // Self-heal if a cached directory was removed underneath us.
                preparedDirectories.removeAll()
                excludedFromBackupDirectories.removeAll()
                try prepareDirectory(root, excludeFromBackup: true)
                try prepareDirectory(file.deletingLastPathComponent(), excludeFromBackup: false)
                try writeAtomically(data, to: file)
            }
        } catch {
            // An unpersistable authoritative replacement must not leave a
            // previous (possibly withdrawn) projection eligible for restore.
            try? FileManager.default.removeItem(at: file)
        }
    }

    func remove(_ path: String, in generation: Generation) {
        if let file = file(path, in: generation) {
            try? FileManager.default.removeItem(at: file)
            invalidatePreparedDirectory(under: file)
        }
    }

    private func writeAtomically(_ data: Data, to file: URL) throws {
        #if os(iOS)
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: file, options: .atomic)
        #endif
    }

    private func invalidatePreparedDirectory(under removed: URL) {
        let prefix = removed.standardizedFileURL.path
        preparedDirectories = preparedDirectories.filter { path in
            path != prefix && !path.hasPrefix(prefix + "/")
        }
        excludedFromBackupDirectories = excludedFromBackupDirectories.filter { path in
            path != prefix && !path.hasPrefix(prefix + "/")
        }
    }

    private func file(_ path: String, in generation: Generation) -> URL? {
        guard isCurrent(generation), let root else { return nil }
        return root.appendingPathComponent(generation.diskKey, isDirectory: true).appendingPathComponent(path)
    }

    private func isUsable(_ date: Date, maximumAge: TimeInterval) -> Bool {
        let age = now().timeIntervalSince(date)
        return age >= 0 && age < maximumAge
    }

    private func prepareDirectory(_ directory: URL, excludeFromBackup: Bool) throws {
        let key = directory.standardizedFileURL.path
        let needsCreate = !preparedDirectories.contains(key)
        let needsExclude = excludeFromBackup && !excludedFromBackupDirectories.contains(key)
        guard needsCreate || needsExclude else { return }
        // Creating a new child with intermediate directories would silently
        // recreate a deleted root without its backup exclusion.
        if needsCreate, !excludeFromBackup, let root, !FileManager.default.fileExists(atPath: root.path) {
            preparedDirectories.removeAll()
            excludedFromBackupDirectories.removeAll()
            try prepareDirectory(root, excludeFromBackup: true)
        }
        directoryPreparationCount += 1
        if needsCreate {
            #if os(iOS)
            let attributes: [FileAttributeKey: Any] = [
                .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication
            ]
            #else
            let attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
            #endif
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: attributes)
            preparedDirectories.insert(key)
        }
        if needsExclude {
            var url = directory
            var resources = URLResourceValues()
            resources.isExcludedFromBackup = true
            try url.setResourceValues(resources)
            excludedFromBackupDirectories.insert(key)
        }
    }
}
