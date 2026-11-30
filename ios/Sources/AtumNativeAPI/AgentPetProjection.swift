import Foundation
import Observation
import os

public enum AgentPetProjection: Equatable, Sendable {
    public enum CompanionID: Hashable, Sendable {
        case bundled(slug: String)
        case personal(petID: String)
    }

    public enum AssetReference: Equatable, Sendable {
        case bundled(slug: String)
        case personal(contentSHA256: String, byteSize: Int)
    }

    public struct Companion: Equatable, Sendable, Identifiable {
        public let id: CompanionID
        public let asset: AssetReference
        public let name: String
        public let scale: Double
    }

    case loading
    case none
    case off
    case unavailable
    case selected(Companion)

    public var companion: Companion? {
        guard case let .selected(companion) = self else { return nil }
        return companion
    }

    public static func resolve(_ selection: AgentPetSelection, catalog: AgentPetCatalog?,
                               isPrimary: Bool) -> Self {
        if let pet = selection.pet {
            guard let ref = pet.ref else { return .none }
            guard pet.enabled else { return .off }
            switch ref {
            case let .bundled(slug):
                return bundled(slug, scale: pet.scale)
            case let .personal(petID):
                guard let record = catalog?.activePersonalPet(petID),
                      let name = AgentPetName.resolve(selection, catalog: catalog, isPrimary: isPrimary),
                      let hash = record.contentSHA256,
                      hash.range(of: #"\A[a-f0-9]{64}\z"#, options: .regularExpression) != nil,
                      let size = record.byteSize, (1...4_300_000).contains(size) else { return .unavailable }
                return .selected(.init(id: .personal(petID: petID), asset: .personal(contentSHA256: hash, byteSize: size),
                                       name: name, scale: pet.scale))
            case .other:
                return .unavailable
            }
        }
        guard isPrimary else { return .none }
        guard let catalog else { return .unavailable }
        guard catalog.primaryStandIn != nil else { return .none }
        return bundled("gigi", scale: 1)
    }

    private static func bundled(_ slug: String, scale: Double) -> Self {
        guard let name = AgentPetName.bundled[slug] else { return .unavailable }
        return .selected(.init(id: .bundled(slug: slug), asset: .bundled(slug: slug), name: name, scale: scale))
    }

    fileprivate var logValue: String {
        switch self {
        case .loading: "loading"
        case .none: "none"
        case .off: "off"
        case .unavailable: "unavailable"
        case .selected: "selected"
        }
    }
}

/// The last-known companion appearance. Asset lookups and pet actions retain
/// their existing authorization checks. Timed visits never use this snapshot.
public enum NativeDisplayPet: Codable, Equatable, Sendable {
    case none, off
    case bundled(slug: String, scale: Double)
    case personal(id: String, name: String, contentSHA256: String, byteSize: Int, scale: Double)

    public var projection: AgentPetProjection {
        switch self {
        case .none: return .none
        case .off: return .off
        case .bundled(let slug, let scale):
            guard let name = AgentPetName.bundled[slug] else { return .unavailable }
            return .selected(.init(id: .bundled(slug: slug), asset: .bundled(slug: slug), name: name, scale: scale))
        case .personal(let id, let name, let hash, let size, let scale):
            return .selected(.init(id: .personal(petID: id), asset: .personal(contentSHA256: hash, byteSize: size),
                                   name: name, scale: scale))
        }
    }

    var isValid: Bool {
        switch self {
        case .none, .off: true
        case .bundled(let slug, let scale): AgentPetName.bundled[slug] != nil && (0.1...3).contains(scale)
        case .personal(let id, let name, let hash, let size, let scale):
            NativeDisplayField.text(id, limit: 128) == id && NativeDisplayField.text(name, limit: 128) == name
                && hash.range(of: #"\A[a-f0-9]{64}\z"#, options: .regularExpression) != nil
                && (1...4_300_000).contains(size) && (0.1...3).contains(scale)
        }
    }

    fileprivate static func from(_ value: AgentPetProjection, selection: AgentPetSelection,
                                 catalog: AgentPetCatalog?) -> Self? {
        guard selection.access != .visiting, selection.access != .available,
              selection.pet != nil || catalog?.primaryStandIn?.access != .visiting else { return nil }
        let display: Self
        switch value {
        case .loading, .unavailable: return nil
        case .none: display = .none
        case .off: display = .off
        case .selected(let pet):
            switch (pet.id, pet.asset) {
            case (.bundled(let slug), .bundled): display = .bundled(slug: slug, scale: pet.scale)
            case (.personal(let id), .personal(let hash, let size)) where selection.access == .owned:
                display = .personal(id: id, name: pet.name, contentSHA256: hash, byteSize: size, scale: pet.scale)
            default: return nil
            }
        }
        return display.isValid ? display : nil
    }

    fileprivate func matches(_ selection: AgentPetSelection, isPrimary: Bool) -> Bool {
        guard selection.access != .visiting, selection.access != .available else { return false }
        guard let binding = selection.pet else {
            if case .bundled(slug: "gigi", scale: 1) = self { return isPrimary }
            return self == .none
        }
        guard let ref = binding.ref else { return self == .none }
        guard binding.enabled else { return self == .off }
        switch (self, ref) {
        case (.bundled(let slug, let scale), .bundled(let selected)):
            return slug == selected && scale == binding.scale
        case (.personal(let id, _, _, _, let scale), .personal(let selected)):
            return id == selected && scale == binding.scale && selection.access == .owned
        default:
            return false
        }
    }
}

/// Desktop's Hide/Show (`pet/actions.ts:144`): the binding the action writes
/// and whether the companion is drawn now.
public struct AgentPetVisibility: Equatable, Sendable {
    public let shown: Bool
    public let binding: AgentPetSelection.Binding
}

/// Desktop's write errors (`pet/selection.ts:204-226`).
public enum AgentPetWriteFailure: Equatable, Sendable { case conflict, unavailable }

/// One assistant's read and retry timer, owned by a single signed-in account session.
@available(macOS 14.0, *)
@MainActor @Observable
public final class AgentPetReader {
    public typealias Sleep = @MainActor (Duration) async throws -> Void

    private static let retryDelays: [Duration] = [.seconds(2), .seconds(5), .seconds(15), .seconds(60)]
    private static let log = Logger(subsystem: "com.atum.mobile", category: "agent-pet")

    private let agentPrincipal: String
    private let isPrimary: Bool
    private let isCurrent: NativeDispatchGate
    private let readSelection: @MainActor () async throws -> AgentPetSelection
    private let readCatalog: @MainActor () async throws -> AgentPetCatalog
    public typealias WriteSelection = @MainActor (_ expectedRevision: Int64, _ pet: AgentPetSelection.Binding)
        async throws -> AgentPetSelection
    private let writeSelection: WriteSelection?
    private let sleep: Sleep
    private let cacheDisplay: @MainActor (NativeDisplayValue<NativeDisplayPet>?) -> Void
    private var projection: AgentPetProjection?
    /// The last saved selection this reader read or wrote; the write's fence.
    private var selection: AgentPetSelection?
    /// Set while a Hide or Show is being saved: the stage draws the asked-for state.
    public private(set) var requestedShown: Bool?
    public private(set) var writeFailure: AgentPetWriteFailure?
    private var lastKnownDisplay: NativeDisplayValue<NativeDisplayPet>?
    private var retired = false
    @ObservationIgnored private var request: Task<Void, Never>?
    @ObservationIgnored private var scheduled: Task<Void, Never>?
    @ObservationIgnored private var failureIndex = 0
    @ObservationIgnored private var observers = 0

    public var value: AgentPetProjection? { scopeIsCurrent ? projection : nil }

    /// The companion to draw: the live value, except that a Hide being saved
    /// takes her away at once. Nothing is drawn until a read resolves, so a
    /// hidden companion never shows, not even for a first frame.
    public var shownCompanion: AgentPetProjection.Companion? {
        requestedShown == false ? nil : value?.companion
    }

    /// Nil when this reader cannot save (no write route, no current read, a
    /// save already running, or nothing a Hide or Show could name).
    public var visibility: AgentPetVisibility? {
        guard scopeIsCurrent, writeSelection != nil, requestedShown == nil, let selection,
              let projection, projection != .loading, projection != .unavailable else { return nil }
        let shown = projection.companion != nil
        if let pet = selection.pet, let ref = pet.ref, ref != .other {
            return AgentPetVisibility(shown: shown, binding: pet)
        }
        // Desktop's `defaultBinding`: the unsaved stand-in becomes an explicit pick.
        guard case let .bundled(slug)? = projection.companion?.asset else { return nil }
        return AgentPetVisibility(shown: shown, binding: .init(ref: .bundled(slug: slug), enabled: true,
                                                               scale: AgentPetWrite.defaultScale))
    }
    /// UI may draw this during a cold read or transient failure. The live
    /// value still distinguishes a loading, unavailable or expired selection.
    public var cachedDisplay: NativeDisplayValue<NativeDisplayPet>? {
        guard scopeIsCurrent, let lastKnownDisplay,
              (0..<NativeDisplaySnapshots.petAge).contains(Date().timeIntervalSince(lastKnownDisplay.observedAt)) else {
            return nil
        }
        return lastKnownDisplay
    }
    private var scopeIsCurrent: Bool { !retired && isCurrent() }

    public init(agentPrincipal: String, isPrimary: Bool, isCurrent: @escaping NativeDispatchGate,
                readSelection: @escaping @MainActor () async throws -> AgentPetSelection,
                readCatalog: @escaping @MainActor () async throws -> AgentPetCatalog,
                writeSelection: WriteSelection? = nil,
                sleep: @escaping Sleep = { try await ContinuousClock().sleep(for: $0) },
                seed: NativeDisplayValue<NativeDisplayPet>? = nil,
                cacheDisplay: @escaping @MainActor (NativeDisplayValue<NativeDisplayPet>?) -> Void = { _ in }) {
        self.agentPrincipal = agentPrincipal
        self.isPrimary = isPrimary
        self.isCurrent = isCurrent
        self.readSelection = readSelection
        self.readCatalog = readCatalog
        self.writeSelection = writeSelection
        self.sleep = sleep
        self.lastKnownDisplay = seed
        self.cacheDisplay = cacheDisplay
    }

    /// Starts a read when the first surface begins observing this reader.
    public func beginObserving() {
        guard scopeIsCurrent else { return }
        observers += 1
        if observers == 1 { _ = startRead() }
    }

    public func endObserving() {
        guard observers > 0 else { return }
        observers -= 1
        guard observers == 0 else { return }
        cancelReads()
        failureIndex = 0
        projection = nil
        selection = nil
        requestedShown = nil
    }

    public func refreshIfObserved() {
        guard observers > 0 else { return }
        _ = startRead()
    }

    /// Waits for one read. Visible observers also receive retries through `value`.
    public func refresh() async {
        await startRead()?.value
    }

    private func startRead() -> Task<Void, Never>? {
        guard scopeIsCurrent, !Task.isCancelled else { return nil }
        if let request { return request }
        scheduled?.cancel()
        scheduled = nil
        if projection == nil { publish(.loading) }
        let request = Task { [weak self] in
            guard let self else { return }
            await self.read()
        }
        self.request = request
        return request
    }

    public func retire() {
        retired = true
        observers = 0
        cancelReads()
        lastKnownDisplay = nil
        selection = nil
        requestedShown = nil
        publish(nil)
    }

    private func cancelReads() {
        request?.cancel()
        request = nil
        scheduled?.cancel()
        scheduled = nil
    }

    private func read() async {
        defer { if !Task.isCancelled { request = nil } }
        guard scopeIsCurrent, !Task.isCancelled else { return }
        do {
            try await apply(try await readSelection())
        } catch {
            guard scopeIsCurrent, !Task.isCancelled else { return }
            if NativeDisplaySnapshots.wasWithdrawn(error) { updateDisplay(nil) }
            publish(.unavailable)
            schedule(after: Self.retryDelays[failureIndex], expiresVisit: false)
            failureIndex = min(failureIndex + 1, Self.retryDelays.count - 1)
        }
    }

    private func apply(_ selection: AgentPetSelection) async throws {
        guard scopeIsCurrent, !Task.isCancelled else { return }
        guard selection.agent == agentPrincipal else { throw NativeDomainClientFailure.invalidResponse }
        if let previous = lastKnownDisplay, !previous.value.matches(selection, isPrimary: isPrimary) {
            updateDisplay(nil)
        }
        let catalog: AgentPetCatalog?
        if AgentPetName.needsCatalog(selection, isPrimary: isPrimary) {
            let response = try await readCatalog()
            guard scopeIsCurrent, !Task.isCancelled else { return }
            guard response.agent == agentPrincipal else { throw NativeDomainClientFailure.invalidResponse }
            catalog = response
        } else {
            catalog = nil
        }

        failureIndex = 0
        self.selection = selection
        let value = AgentPetProjection.resolve(selection, catalog: catalog, isPrimary: isPrimary)
        updateDisplay(NativeDisplayPet.from(value, selection: selection, catalog: catalog))
        let remaining = Self.visitRemaining(selection, catalog: catalog)
        if value.companion != nil, let remaining {
            guard remaining > 0 else { return publish(.unavailable) }
            schedule(after: .seconds(min(remaining + 1, 2_147_483)), expiresVisit: true)
        }
        publish(value)
    }

    /// Desktop's Hide/Show (`pet/actions.ts:144`, `selection.ts:184`): one
    /// revision-fenced write of the same binding with `enabled` flipped. A
    /// Hide takes her off the stage at once. A conflict is final; any other
    /// failure may still have landed, so one fresh read decides.
    public func setShown(_ shown: Bool) async {
        guard let write = writeSelection, let visibility, visibility.shown != shown,
              let selection else { return }
        let binding = AgentPetSelection.Binding(ref: visibility.binding.ref, enabled: shown,
                                                scale: visibility.binding.scale)
        writeFailure = nil
        requestedShown = shown
        cancelReads()
        let task = Task { [weak self] in
            guard let self else { return }
            await self.save(binding, revision: selection.revision, write: write)
        }
        request = task
        await task.value
    }

    private func save(_ binding: AgentPetSelection.Binding, revision: Int64, write: WriteSelection) async {
        defer {
            if !Task.isCancelled {
                request = nil
                requestedShown = nil
            }
        }
        guard scopeIsCurrent, !Task.isCancelled else { return }
        do {
            let saved = try await write(revision, binding)
            guard scopeIsCurrent, !Task.isCancelled else { return }
            guard saved.agent == agentPrincipal, saved.pet == binding,
                  (revision...revision + 1).contains(saved.revision) else {
                throw NativeDomainClientFailure.invalidResponse
            }
            try await apply(saved)
        } catch {
            guard scopeIsCurrent, !Task.isCancelled else { return }
            let conflict = if case let NativeDomainClientFailure.http(failure) = error {
                failure.response.error == .conflict
            } else { false }
            do {
                let current = try await readSelection()
                guard scopeIsCurrent, !Task.isCancelled else { return }
                try await apply(current)
                if conflict || current.pet != binding {
                    writeFailure = conflict || current.revision != revision ? .conflict : .unavailable
                }
            } catch {
                guard scopeIsCurrent, !Task.isCancelled else { return }
                writeFailure = conflict ? .conflict : .unavailable
            }
        }
    }

    private func updateDisplay(_ value: NativeDisplayPet?) {
        let entry = value.map { NativeDisplayValue(value: $0, observedAt: Date()) }
        lastKnownDisplay = entry
        cacheDisplay(entry)
    }

    private func schedule(after delay: Duration, expiresVisit: Bool) {
        guard observers > 0 else { return }
        scheduled = Task { [weak self, sleep] in
            do { try await sleep(delay) } catch { return }
            guard let self, self.scopeIsCurrent, !Task.isCancelled else { return }
            self.scheduled = nil
            if expiresVisit { self.publish(.loading) }
            await self.refresh()
        }
    }

    private func publish(_ value: AgentPetProjection?) {
        guard projection != value else { return }
        projection = value
        Self.log.info("agent_pet state=\(value?.logValue ?? "retired", privacy: .public)")
    }

    private static func visitRemaining(_ selection: AgentPetSelection, catalog: AgentPetCatalog?) -> TimeInterval? {
        let endsAt: String?
        let serverTime: String?
        if selection.pet == nil, let standIn = catalog?.primaryStandIn, standIn.access == .visiting {
            endsAt = standIn.visitEndsAt
            serverTime = catalog?.serverTime
        } else if selection.access == .visiting {
            endsAt = selection.visitEndsAt
            serverTime = selection.serverTime
        } else {
            return nil
        }
        guard let endsAt, let serverTime else { return nil }
        let plain = Date.ISO8601FormatStyle()
        let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        guard let end = (try? fractional.parse(endsAt)) ?? (try? plain.parse(endsAt)),
              let now = (try? fractional.parse(serverTime)) ?? (try? plain.parse(serverTime)) else { return nil }
        return end.timeIntervalSince(now)
    }
}
