import AtumChat
import Foundation
import Observation

// Bot API 1.3 composer nudge chips (`atum.bot-api/1.3`, `atum.chat-chips/1`).
// App Review 3.1.1 boundary: `url` chips never render; `route` chips require a
// declared launchable non-commerce route and drop any fallback URL at decode;
// `reply` chips only fill the draft.

public enum AppBotChatChipsContract {
    public static let specLevel = "atum.bot-api/1.3"
    public static let negotiationHeader = "Atum-App-Chips-Profile"
    public static let profile = "atum.chat-chips/1"
    public static let maximumChips = 4
    public static let maximumLabelUTF16 = 40
    public static let maximumReplyUTF16 = 256

    static let chipIDPattern = "[A-Za-z0-9_:.~-]{1,64}"
    static let instanceIDPattern = "chip_[A-Za-z0-9_-]{16,96}"
    static let routeIDPattern = "[a-z][a-z0-9_-]{0,63}"
    static let startParamPattern = "[A-Za-z0-9_-]{1,64}"
    static let glyphPattern = "[a-z][a-z0-9-]{0,63}"

    public static func isRoomID(_ value: String) -> Bool {
        value.hasPrefix("!") && (3...255).contains(value.utf16.count)
            && !value.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }

    static func singleLine(_ value: String, maximumUTF16: Int) throws -> String {
        guard !value.isEmpty, value.utf16.count <= maximumUTF16,
              !value.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
            throw ContractViolation.invalidValue
        }
        return value
    }

    public static func language(_ locale: String) -> String {
        locale.lowercased().hasPrefix("en") ? "en" : "vi"
    }
}

public enum AppBotChatChipsCopy {
    public static func stripLabel(locale: String) -> String {
        AppBotChatChipsContract.language(locale) == "en" ? "Suggested actions" : "Gợi ý thao tác"
    }

    public static func dismissLabel(locale: String) -> String {
        AppBotChatChipsContract.language(locale) == "en" ? "Dismiss suggestion" : "Ẩn gợi ý"
    }
}

public enum AppBotChatChipTone: String, Codable, Equatable, Sendable {
    case neutral, accent, subtle
}

// MARK: - Wire: dynamic chips & dismiss

public struct AppBotChatChip: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable {
        case reply(text: String)
        case route(routeID: String, startParam: String?)
        case url
    }

    public let instanceID: String
    public let chipID: String
    public let label: String
    public let tone: AppBotChatChipTone
    public let icon: String?
    public let expiresAt: Int64
    public let dismissible: Bool
    public let kind: Kind

    public var id: String { instanceID }

    public init(instanceID: String, chipID: String, label: String, tone: AppBotChatChipTone = .neutral,
                icon: String? = nil, expiresAt: Int64, dismissible: Bool, kind: Kind) {
        self.instanceID = instanceID; self.chipID = chipID; self.label = label; self.tone = tone
        self.icon = icon; self.expiresAt = expiresAt; self.dismissible = dismissible; self.kind = kind
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        switch try c.value("kind", as: String.self) {
        case "reply":
            kind = .reply(text: try AppBotChatChipsContract.singleLine(
                c.value("text"), maximumUTF16: AppBotChatChipsContract.maximumReplyUTF16))
        case "route":
            let routeID = try c.string("route_id", minimum: 1, maximum: 64, pattern: AppBotChatChipsContract.routeIDPattern)
            let startParam: String? = try c.optional("start_param")
            if let startParam {
                _ = try checkedString(startParam, minimum: 1, maximum: 64, pattern: AppBotChatChipsContract.startParamPattern)
            }
            _ = try c.optional("url", as: String.self)
            kind = .route(routeID: routeID, startParam: startParam)
        case "url":
            _ = try c.value("url", as: String.self)
            kind = .url
        default:
            throw ContractViolation.invalidValue
        }
        instanceID = try c.string("instance_id", minimum: 1, maximum: 101, pattern: AppBotChatChipsContract.instanceIDPattern)
        chipID = try c.string("id", minimum: 1, maximum: 64, pattern: AppBotChatChipsContract.chipIDPattern)
        label = try AppBotChatChipsContract.singleLine(c.value("label"), maximumUTF16: AppBotChatChipsContract.maximumLabelUTF16)
        tone = try c.value("tone")
        icon = c.lossyNullable("icon", as: String.self).flatMap {
            (try? checkedString($0, minimum: 1, maximum: 64, pattern: AppBotChatChipsContract.glyphPattern)) != nil ? $0 : nil
        }
        expiresAt = try c.integer("expires_at", minimum: 1)
        dismissible = try c.value("dismissible")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        switch kind {
        case let .reply(text):
            try c.encode("reply", forKey: Field("kind"))
            try c.encode(text, forKey: Field("text"))
        case let .route(routeID, startParam):
            try c.encode("route", forKey: Field("kind"))
            try c.encode(routeID, forKey: Field("route_id"))
            try c.encodeIfPresent(startParam, forKey: Field("start_param"))
        case .url:
            throw ContractViolation.invalidValue
        }
        try c.encode(instanceID, forKey: Field("instance_id"))
        try c.encode(chipID, forKey: Field("id"))
        try c.encode(label, forKey: Field("label"))
        try c.encode(tone.rawValue, forKey: Field("tone"))
        try c.encodeIfPresent(icon, forKey: Field("icon"))
        try c.encode(expiresAt, forKey: Field("expires_at"))
        try c.encode(dismissible, forKey: Field("dismissible"))
    }
}

public struct AppBotChatChipsResponse: Codable, Equatable, Sendable {
    public let revision: Int64
    public let cleared: Bool
    public let chips: [AppBotChatChip]

    public init(revision: Int64, cleared: Bool, chips: [AppBotChatChip]) {
        self.revision = revision; self.cleared = cleared; self.chips = chips
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        guard try c.value("profile", as: String.self) == AppBotChatChipsContract.profile else {
            throw ContractViolation.invalidValue
        }
        revision = try c.integer("revision")
        cleared = try c.value("cleared")
        let list = try c.value("chips", as: LossyDecodableArray<AppBotChatChip>.self)
        guard list.sourceCount <= AppBotChatChipsContract.maximumChips else { throw ContractViolation.invariant }
        var ids = Set<String>(), instances = Set<String>()
        chips = list.elements.filter { ids.insert($0.chipID).inserted && instances.insert($0.instanceID).inserted }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(AppBotChatChipsContract.profile, forKey: Field("profile"))
        try c.encode(revision, forKey: Field("revision"))
        try c.encode(cleared, forKey: Field("cleared"))
        try c.encode(chips.filter { $0.kind != .url }, forKey: Field("chips"))
    }
}

public struct AppBotChatChipsDismissRequest: Encodable, Equatable, Sendable {
    public let roomID: String
    public let instanceID: String
    public let expectedRevision: Int64

    public init(roomID: String, instanceID: String, expectedRevision: Int64) throws {
        guard AppBotChatChipsContract.isRoomID(roomID),
              (1...NativeAPI.maximumInteger).contains(expectedRevision) else {
            throw ContractViolation.invalidValue
        }
        _ = try checkedString(instanceID, minimum: 1, maximum: 101, pattern: AppBotChatChipsContract.instanceIDPattern)
        self.roomID = roomID; self.instanceID = instanceID; self.expectedRevision = expectedRevision
    }

    enum CodingKeys: String, CodingKey {
        case roomID = "room_id", instanceID = "instance_id", expectedRevision = "expected_revision"
    }
}

public enum AppBotChatChipsDismissOutcome: Equatable, Sendable {
    case dismissed(revision: Int64)
    case notDismissed(revision: Int64)
    case revisionMismatch(revision: Int64)
}

struct AppBotChatChipsDismissResponse: Decodable {
    let revision: Int64
    let dismissed: Bool
    init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        guard try c.value("profile", as: String.self) == AppBotChatChipsContract.profile else {
            throw ContractViolation.invalidValue
        }
        revision = try c.integer("revision")
        dismissed = try c.value("dismissed", as: Bool.self)
        _ = try c.optional("duplicate", as: Bool.self)
    }
}

struct AppBotChatChipsRevisionMismatch: Decodable {
    let revision: Int64
    init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        guard try c.value("error", as: String.self) == "revision_mismatch" else {
            throw ContractViolation.invalidValue
        }
        revision = try c.integer("revision")
    }
}

// MARK: - Manifest: static starter chips

public struct AppStarterChip: Decodable, Equatable, Sendable, Identifiable {
    public struct Localized: Equatable, Sendable {
        public let vi: String
        public let en: String
        public init(vi: String, en: String) { self.vi = vi; self.en = en }
        public func text(locale: String) -> String { AppBotChatChipsContract.language(locale) == "en" ? en : vi }
        static func decode(_ c: KeyedDecodingContainer<Field>, _ key: String, maximumUTF16: Int) throws -> Localized {
            let nested = try c.nestedContainer(keyedBy: Field.self, forKey: Field(key))
            try nested.closed(["vi", "en"])
            return Localized(
                vi: try AppBotChatChipsContract.singleLine(nested.value("vi"), maximumUTF16: maximumUTF16),
                en: try AppBotChatChipsContract.singleLine(nested.value("en"), maximumUTF16: maximumUTF16))
        }
    }

    public enum Action: Equatable, Sendable {
        case reply(text: Localized)
        case route(routeID: String)
    }

    public let id: String
    public let label: Localized
    public let tone: AppBotChatChipTone?
    public let icon: String?
    public let action: Action

    public init(id: String, label: Localized, tone: AppBotChatChipTone? = nil, icon: String? = nil, action: Action) {
        self.id = id; self.label = label; self.tone = tone; self.icon = icon; self.action = action
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Field.self)
        try c.closed(["id", "label", "tone", "icon", "action"])
        id = try c.string("id", minimum: 1, maximum: 64, pattern: AppBotChatChipsContract.chipIDPattern)
        label = try Localized.decode(c, "label", maximumUTF16: AppBotChatChipsContract.maximumLabelUTF16)
        tone = try c.optional("tone")
        icon = try c.optional("icon", as: String.self).map {
            try checkedString($0, minimum: 1, maximum: 64, pattern: AppBotChatChipsContract.glyphPattern)
        }
        let action = try c.nestedContainer(keyedBy: Field.self, forKey: Field("action"))
        switch try action.value("kind", as: String.self) {
        case "reply":
            try action.closed(["kind", "text"])
            self.action = .reply(text: try Localized.decode(action, "text", maximumUTF16: AppBotChatChipsContract.maximumReplyUTF16))
        case "route":
            try action.closed(["kind", "route_id"])
            self.action = .route(routeID: try action.string("route_id", minimum: 1, maximum: 64, pattern: AppBotChatChipsContract.routeIDPattern))
        default:
            throw ContractViolation.invalidValue
        }
    }
}

struct AppStarterChipList: Decodable {
    let chips: [AppStarterChip]
    init(from decoder: Decoder) throws {
        let chips = try decoder.singleValueContainer().decode([AppStarterChip].self)
        guard (1...AppBotChatChipsContract.maximumChips).contains(chips.count),
              Set(chips.map(\.id)).count == chips.count else { throw ContractViolation.invariant }
        self.chips = chips
    }
}

// MARK: - Policy (pure)

public struct AppBotChatChipsRouteGate: Equatable, Sendable {
    public let launchableRouteIDs: Set<String>
    public let purchaseRouteID: String?
    public static let closed = AppBotChatChipsRouteGate(launchableRouteIDs: [], purchaseRouteID: nil)

    public init(launchableRouteIDs: Set<String>, purchaseRouteID: String?) {
        self.launchableRouteIDs = launchableRouteIDs; self.purchaseRouteID = purchaseRouteID
    }

    public init(workspace: AppWorkspaceSnapshot?, purchaseRouteID: String?) {
        let ids = workspace.map { $0.supportsLaunch ? Set($0.routes.filter { $0.session == .required }.map(\.id)) : [] } ?? []
        self.init(launchableRouteIDs: ids, purchaseRouteID: purchaseRouteID)
    }

    public func allows(_ routeID: String) -> Bool {
        launchableRouteIDs.contains(routeID)
            && !LinkPolicy.isCommerceRoute(routeID)
            && !LinkPolicy.holdsAppRoute(routeID, purchaseRouteID: purchaseRouteID)
    }
}

public struct AppBotChatChipDisplay: Equatable, Sendable, Identifiable {
    public enum Action: Equatable, Sendable {
        case fillDraft(String)
        case openRoute(routeID: String, startParam: String?)
    }

    public let id: String
    public let label: String
    public let tone: AppBotChatChipTone
    public let icon: String?
    public let action: Action
    public let dismissInstanceID: String?
}

public enum AppBotChatChipsPolicy {
    public struct StripFacts: Equatable, Sendable {
        public var verifiedOneToOneAppBot: Bool
        public var roomIsEncrypted: Bool?
        public var composerReady: Bool
        public var replyOrEditActive: Bool
        public var voiceActive: Bool
        public var draftIsEmpty: Bool
        public var hasAttachments: Bool
        public var cachedRoomEligible: Bool

        public init(verifiedOneToOneAppBot: Bool, roomIsEncrypted: Bool?, composerReady: Bool,
                    replyOrEditActive: Bool, voiceActive: Bool, draftIsEmpty: Bool, hasAttachments: Bool,
                    cachedRoomEligible: Bool = false) {
            self.verifiedOneToOneAppBot = verifiedOneToOneAppBot; self.roomIsEncrypted = roomIsEncrypted
            self.composerReady = composerReady; self.replyOrEditActive = replyOrEditActive
            self.voiceActive = voiceActive; self.draftIsEmpty = draftIsEmpty
            self.hasAttachments = hasAttachments; self.cachedRoomEligible = cachedRoomEligible
        }
    }

    public enum RoomEvidence: Equatable, Sendable {
        case verified, unknown, disproven, unavailable
    }

    public static func roomEvidence(isOpen: Bool, ownUserID: String, expectedBotUserID: String,
                                    confirmedMemberUserIDs: Set<String>?, liveBotUserID: String?,
                                    roomIsEncrypted: Bool?) -> RoomEvidence {
        guard isOpen, !expectedBotUserID.isEmpty else { return .unavailable }
        if roomIsEncrypted == true { return .disproven }
        if let members = confirmedMemberUserIDs, members.subtracting([ownUserID]) != [expectedBotUserID] {
            return .disproven
        }
        return (liveBotUserID == expectedBotUserID && roomIsEncrypted == false) ? .verified : .unknown
    }

    public static func rendersCached(_ evidence: RoomEvidence, cachedBotUserID: String?,
                                     expectedBotUserID: String) -> Bool {
        evidence == .unknown && cachedBotUserID != nil && cachedBotUserID == expectedBotUserID
    }

    public static func fetchEligible(verifiedOneToOneAppBot: Bool, roomIsEncrypted: Bool?) -> Bool {
        verifiedOneToOneAppBot && roomIsEncrypted == false
    }

    public static func stripVisible(_ facts: StripFacts) -> Bool {
        let room = fetchEligible(verifiedOneToOneAppBot: facts.verifiedOneToOneAppBot, roomIsEncrypted: facts.roomIsEncrypted)
            || (facts.cachedRoomEligible && facts.roomIsEncrypted != true)
        return room && facts.composerReady && !facts.replyOrEditActive && !facts.voiceActive
            && facts.draftIsEmpty && !facts.hasAttachments
    }

    public static func dynamicChips(_ chips: [AppBotChatChip], hidden: Set<String>,
                                    gate: AppBotChatChipsRouteGate, nowMs: Int64) -> [AppBotChatChipDisplay] {
        var out = [AppBotChatChipDisplay]()
        for chip in chips where chip.expiresAt > nowMs && !hidden.contains(chip.instanceID) {
            let action: AppBotChatChipDisplay.Action
            switch chip.kind {
            case .url: continue
            case let .route(routeID, startParam):
                guard gate.allows(routeID) else { continue }
                action = .openRoute(routeID: routeID, startParam: startParam)
            case let .reply(text): action = .fillDraft(text)
            }
            out.append(.init(id: "chip:" + chip.instanceID, label: chip.label, tone: chip.tone,
                             icon: chip.icon, action: action,
                             dismissInstanceID: chip.dismissible ? chip.instanceID : nil))
            if out.count == AppBotChatChipsContract.maximumChips { break }
        }
        return out
    }

    public static func starterChips(_ starters: [AppStarterChip], locale: String,
                                    gate: AppBotChatChipsRouteGate) -> [AppBotChatChipDisplay] {
        var out = [AppBotChatChipDisplay]()
        for starter in starters {
            let action: AppBotChatChipDisplay.Action
            switch starter.action {
            case let .route(routeID):
                guard gate.allows(routeID) else { continue }
                action = .openRoute(routeID: routeID, startParam: nil)
            case let .reply(text): action = .fillDraft(text.text(locale: locale))
            }
            out.append(.init(id: "starter:" + starter.id, label: starter.label.text(locale: locale),
                             tone: starter.tone ?? .neutral, icon: starter.icon, action: action, dismissInstanceID: nil))
            if out.count == AppBotChatChipsContract.maximumChips { break }
        }
        return out
    }

    public static func chips(response: AppBotChatChipsResponse?, hidden: Set<String>,
                             starters: [AppStarterChip], hasUserMessages: Bool,
                             gate: AppBotChatChipsRouteGate, nowMs: Int64,
                             locale: String) -> [AppBotChatChipDisplay] {
        guard let response else { return [] }
        let dynamic = dynamicChips(response.chips, hidden: hidden, gate: gate, nowMs: nowMs)
        if !dynamic.isEmpty { return dynamic }
        guard response.revision == 0, !response.cleared, !hasUserMessages else { return [] }
        return starterChips(starters, locale: locale, gate: gate)
    }
}

// MARK: - Controller

@available(macOS 14.0, *)
@MainActor
@Observable
public final class AppBotChatChipsController {
    public struct Scope: Hashable, Sendable {
        public let accountGeneration: UInt64
        public let slug: String
        public let roomID: String
        public init(accountGeneration: UInt64, slug: String, roomID: String) {
            self.accountGeneration = accountGeneration; self.slug = slug; self.roomID = roomID
        }
    }

    public struct RoomState: Equatable, Sendable {
        public var response: AppBotChatChipsResponse
        public var hidden: Set<String>
        public var dismissedAt: [String: Int64] = [:]

        public var dismissalRevision: Int64 { dismissedAt.values.max() ?? 0 }
        public var knownRevision: Int64 { max(response.revision, dismissalRevision) }
        public var visibleChips: [AppBotChatChip] { response.chips.filter { !hidden.contains($0.instanceID) } }
    }

    public struct PendingDismiss: Hashable, Sendable {
        public let scope: Scope
        public let instanceID: String
    }

    public struct Transport: Sendable {
        public var fetch: @MainActor @Sendable (Scope) async throws -> AppBotChatChipsResponse
        public var dismiss: @MainActor @Sendable (Scope, AppBotChatChipsDismissRequest) async throws
            -> AppBotChatChipsDismissOutcome
        public init(fetch: @escaping @MainActor @Sendable (Scope) async throws -> AppBotChatChipsResponse,
                    dismiss: @escaping @MainActor @Sendable (Scope, AppBotChatChipsDismissRequest) async throws
                        -> AppBotChatChipsDismissOutcome) {
            self.fetch = fetch; self.dismiss = dismiss
        }
    }

    public private(set) var states = [Scope: RoomState]()
    public private(set) var pendingDismissals = Set<PendingDismiss>()
    public private(set) var accountGeneration: UInt64
    public private(set) var verifiedBots = [Scope: String]()

    @ObservationIgnored private let transport: Transport
    @ObservationIgnored private let coalesceDelay: Duration
    @ObservationIgnored private let isOffline: @Sendable (any Error) -> Bool
    @ObservationIgnored private let cache: AppBotChatChipsDiskCache?
    @ObservationIgnored private let nowMs: @Sendable () -> Int64
    @ObservationIgnored private var accountKey: String?
    @ObservationIgnored private var savedAt = [Scope: Int64]()
    @ObservationIgnored private var requestTokens = [Scope: UInt64]()
    @ObservationIgnored private var nextToken: UInt64 = 0
    @ObservationIgnored private var coalesced = [Scope: Task<Void, Never>]()
    @ObservationIgnored private var signalInFlight = [Scope: Int64]()

    public init(accountGeneration: UInt64 = 0, transport: Transport,
                coalesceDelay: Duration = .milliseconds(750),
                isOffline: @escaping @Sendable (any Error) -> Bool = AppBotChatChipsController.defaultIsOffline,
                cache: AppBotChatChipsDiskCache? = nil,
                nowMs: @escaping @Sendable () -> Int64 = { Int64((Date().timeIntervalSince1970 * 1_000).rounded(.down)) }) {
        self.accountGeneration = accountGeneration; self.transport = transport; self.coalesceDelay = coalesceDelay
        self.isOffline = isOffline; self.cache = cache; self.nowMs = nowMs
    }

    public nonisolated static func defaultIsOffline(_ error: any Error) -> Bool {
        if error is URLError { return true }
        guard let failure = error as? NativeDomainClientFailure else { return false }
        switch failure {
        case .transportUnavailable: return true
        case let .http(http): return http.response.error.status >= 500
        default: return false
        }
    }

    public func beginAccount(_ generation: UInt64, accountKey: String? = nil) {
        coalesced.values.forEach { $0.cancel() }
        coalesced.removeAll(); requestTokens.removeAll(); states.removeAll()
        pendingDismissals.removeAll(); verifiedBots.removeAll(); savedAt.removeAll()
        accountGeneration = generation
        self.accountKey = accountKey.flatMap { AppBotChatChipsDiskCache.isAccountKey($0) ? $0 : nil }
        guard let cache else { return }
        cache.retainOnly(accountKey: self.accountKey)
        guard let key = self.accountKey else { return }
        for entry in cache.load(accountKey: key, nowMs: nowMs()) {
            let scope = Scope(accountGeneration: generation, slug: entry.slug, roomID: entry.roomID)
            states[scope] = RoomState(response: entry.response, hidden: [])
            verifiedBots[scope] = entry.botUserID
            savedAt[scope] = entry.savedAtMs
        }
    }

    public func confirmRoom(_ scope: Scope, botUserID: String) {
        guard scope.accountGeneration == accountGeneration, !botUserID.isEmpty else { return }
        if verifiedBots[scope] != botUserID {
            if verifiedBots[scope] != nil { dropState(scope) }
            verifiedBots[scope] = botUserID
        }
        persist(scope)
    }

    public func forgetRoom(_ scope: Scope) { invalidate(scope) }

    public func reconcileRoomFacts(roomID: String, ownUserID: String, confirmedMemberUserIDs: Set<String>?,
                                   roomIsEncrypted: Bool?) {
        let scopes = Set(states.keys).union(verifiedBots.keys)
            .filter { $0.roomID == roomID && $0.accountGeneration == accountGeneration }
        let others = confirmedMemberUserIDs?.subtracting([ownUserID])
        for scope in scopes {
            let membersDisprove = others.map { members in
                members.count != 1 || verifiedBots[scope].map { bot in members != [bot] } == true
            } ?? false
            if roomIsEncrypted == true || membersDisprove { invalidate(scope) }
        }
    }

    @discardableResult
    public func noteSignal(_ scope: Scope, revision: Int64) -> Bool {
        guard scope.accountGeneration == accountGeneration, revision > 0,
              revision > (states[scope]?.response.revision ?? 0),
              revision > (signalInFlight[scope] ?? 0) else { return false }
        signalInFlight[scope] = revision
        scheduleRefresh(scope) { [weak self] in
            if self?.signalInFlight[scope] == revision { self?.signalInFlight[scope] = nil }
        }
        return true
    }

    public func state(for scope: Scope) -> RoomState? {
        scope.accountGeneration == accountGeneration ? states[scope] : nil
    }

    public func invalidate(_ scope: Scope) {
        guard scope.accountGeneration == accountGeneration else { return }
        coalesced[scope]?.cancel(); coalesced[scope] = nil
        nextToken &+= 1; requestTokens[scope] = nextToken
        dropState(scope)
        verifiedBots.removeValue(forKey: scope)
        savePersisted()
    }

    private func dropState(_ scope: Scope) {
        signalInFlight.removeValue(forKey: scope)
        states.removeValue(forKey: scope)
        savedAt.removeValue(forKey: scope)
        pendingDismissals = pendingDismissals.filter { $0.scope != scope }
    }

    public func refresh(_ scope: Scope) async {
        guard scope.accountGeneration == accountGeneration else { return }
        nextToken &+= 1
        let token = nextToken
        requestTokens[scope] = token
        guard let response = try? await transport.fetch(scope), isCurrent(scope, token: token) else { return }
        apply(response, to: scope)
        await reconcilePending(in: scope)
    }

    public func scheduleRefresh(_ scope: Scope, completion: (@MainActor () -> Void)? = nil) {
        guard scope.accountGeneration == accountGeneration else { return }
        coalesced[scope]?.cancel()
        let delay = coalesceDelay
        coalesced[scope] = Task { @MainActor [weak self] in
            defer { completion?() }
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.coalesced[scope] = nil
            await self.refresh(scope)
        }
    }

    public func reconcilePendingDismissals() async {
        let scopes = Set(pendingDismissals.map(\.scope)).filter { $0.accountGeneration == accountGeneration }
        for scope in scopes { await refresh(scope) }
    }

    public func dismiss(_ scope: Scope, instanceID: String) async {
        guard scope.accountGeneration == accountGeneration, var state = states[scope],
              state.response.chips.contains(where: { $0.instanceID == instanceID && $0.dismissible }) else { return }
        state.hidden.insert(instanceID)
        states[scope] = state
        await send(scope, instanceID: instanceID, revision: state.knownRevision, retriesConflict: true)
    }

    private func isCurrent(_ scope: Scope, token: UInt64) -> Bool {
        scope.accountGeneration == accountGeneration && requestTokens[scope] == token
    }

    private func apply(_ response: AppBotChatChipsResponse, to scope: Scope) {
        let present = Set(response.chips.map(\.instanceID))
        let pending = Set(pendingDismissals.filter { $0.scope == scope }.map(\.instanceID))
        for instance in pending where !present.contains(instance) {
            pendingDismissals.remove(PendingDismiss(scope: scope, instanceID: instance))
        }
        let previous = states[scope]
        var hidden = (previous?.hidden ?? []).union(pending).intersection(present)
        var dismissedAt = [String: Int64]()
        for (instance, revision) in previous?.dismissedAt ?? [:] where present.contains(instance) {
            if response.revision < revision { dismissedAt[instance] = revision } else { hidden.remove(instance) }
        }
        let next = RoomState(response: response, hidden: hidden, dismissedAt: dismissedAt)
        if previous != next { states[scope] = next }
        persist(scope)
    }

    private func persist(_ scope: Scope) {
        guard cache != nil, accountKey != nil, verifiedBots[scope] != nil, states[scope] != nil else { return }
        savedAt[scope] = nowMs()
        savePersisted()
    }

    private func savePersisted() {
        guard let cache, let key = accountKey else { return }
        let entries: [AppBotChatChipsCacheEntry] = states.compactMap { scope, state in
            guard scope.accountGeneration == accountGeneration, let bot = verifiedBots[scope],
                  let saved = savedAt[scope] else { return nil }
            let kept = state.response.chips.filter { state.dismissedAt[$0.instanceID] == nil }
            return AppBotChatChipsCacheEntry(
                slug: scope.slug, roomID: scope.roomID, botUserID: bot, savedAtMs: saved,
                response: AppBotChatChipsResponse(revision: state.response.revision, cleared: state.response.cleared, chips: kept))
        }
        cache.save(accountKey: key, entries: entries, nowMs: nowMs())
    }

    private func reconcilePending(in scope: Scope) async {
        guard let state = states[scope] else { return }
        for intent in pendingDismissals.filter({ $0.scope == scope }) {
            guard state.response.chips.contains(where: { $0.instanceID == intent.instanceID }) else { continue }
            pendingDismissals.remove(intent)
            await send(scope, instanceID: intent.instanceID,
                       revision: states[scope]?.knownRevision ?? state.knownRevision, retriesConflict: true)
        }
    }

    private func send(_ scope: Scope, instanceID: String, revision: Int64, retriesConflict: Bool) async {
        guard let request = try? AppBotChatChipsDismissRequest(roomID: scope.roomID, instanceID: instanceID,
                                                                expectedRevision: revision) else {
            unhide(instanceID, in: scope); return
        }
        let intent = PendingDismiss(scope: scope, instanceID: instanceID)
        do {
            let outcome = try await transport.dismiss(scope, request)
            guard scope.accountGeneration == accountGeneration else { return }
            pendingDismissals.remove(intent)
            switch outcome {
            case let .dismissed(newRevision):
                if var state = states[scope], state.response.chips.contains(where: { $0.instanceID == instanceID }) {
                    state.hidden.insert(instanceID)
                    state.dismissedAt[instanceID] = max(state.dismissedAt[instanceID] ?? 0, newRevision)
                    states[scope] = state
                    persist(scope)
                }
            case .notDismissed:
                unhide(instanceID, in: scope)
                await refresh(scope)
            case .revisionMismatch:
                await refresh(scope)
                guard scope.accountGeneration == accountGeneration,
                      let state = states[scope], state.hidden.contains(instanceID),
                      state.response.chips.contains(where: { $0.instanceID == instanceID }) else { return }
                if retriesConflict {
                    await send(scope, instanceID: instanceID, revision: state.knownRevision, retriesConflict: false)
                } else {
                    unhide(instanceID, in: scope)
                }
            }
        } catch {
            guard scope.accountGeneration == accountGeneration else { return }
            if isOffline(error) { pendingDismissals.insert(intent) }
            else { pendingDismissals.remove(intent); unhide(instanceID, in: scope) }
        }
    }

    private func unhide(_ instanceID: String, in scope: Scope) {
        guard var state = states[scope] else { return }
        state.hidden.remove(instanceID)
        state.dismissedAt.removeValue(forKey: instanceID)
        states[scope] = state
    }
}
