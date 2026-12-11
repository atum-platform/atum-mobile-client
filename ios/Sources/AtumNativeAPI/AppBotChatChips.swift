import AtumChat
import Foundation
import Observation

// Bot API 1.3 composer nudge chips (`atum.bot-api/1.3`, `atum.chat-chips/1`;
// platform `packages/protocol/src/bot-api-chips.ts`). Authority lives in the
// Shell's authenticated, revisioned chips state: the phone reads it from
// `GET /apps/{slug}/bot/chips?room_id=` and dismisses through
// `POST /apps/{slug}/bot/chips/dismiss`. Nothing here reads or writes Matrix
// room state or power levels.
//
// The whole module is app-agnostic: every app's chips are judged by the same
// rules against that app's own manifest. iOS store boundary (guideline 3.1.1):
// - `url` chips never render;
// - `route` chips render only for a declared, launchable, non-commerce route
//   of this app's manifest, open only through the signed route launch (with
//   `start_param` as its client-side fragment), and never fall back to the
//   chip's raw `url`, which is not even kept;
// - `reply` chips only fill the composer's draft; nothing is sent.

public enum AppBotChatChipsContract {
    public static let specLevel = "atum.bot-api/1.3"
    /// Sent on the app workspace (manifest) read so the platform adds the
    /// app's static `starter_chips`.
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

    /// `AppBotChatChipsDismissRequestSchema.room_id`: a Matrix room ID.
    public static func isRoomID(_ value: String) -> Bool {
        value.hasPrefix("!") && (3...255).contains(value.utf16.count)
            && !value.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }

    /// The platform's `singleLine(max)`: 1…max UTF-16 units, no control
    /// characters (format characters such as an emoji ZWJ stay allowed).
    static func singleLine(_ value: String, maximumUTF16: Int) throws -> String {
        guard !value.isEmpty, value.utf16.count <= maximumUTF16,
              !value.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
            throw ContractViolation.invalidValue
        }
        return value
    }

    /// The label/reply language the platform picks (`accept-language`
    /// starting with `en` is English, anything else Vietnamese).
    public static func language(_ locale: String) -> String {
        locale.lowercased().hasPrefix("en") ? "en" : "vi"
    }
}

/// The strip's only words of its own: accessibility labels, locked copy
/// (Neon, 2026-12-08). Chip labels are the app's.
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

// MARK: - Wire: dynamic chips

/// One stored chip as the Shell serves it to a native client
/// (`BotApiNativeChatChipSchema`). A `url` chip keeps no URL and a `route`
/// chip drops its fallback `url` at decode time: the phone has no way to open
/// either.
///
/// Decoding is open to additive keys (a newer platform may add fields) but
/// keeps every check on the known ones: patterns, lengths and the kind
/// rules. An unknown `kind` still drops the chip.
public struct AppBotChatChip: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable {
        case reply(text: String)
        case route(routeID: String, startParam: String?)
        /// Never rendered on iOS; the URL itself is not retained.
        case url
    }

    public let instanceID: String
    public let chipID: String
    public let label: String
    public let tone: AppBotChatChipTone
    public let icon: String?
    /// Epoch milliseconds.
    public let expiresAt: Int64
    public let dismissible: Bool
    public let kind: Kind

    public var id: String { instanceID }

    public init(instanceID: String, chipID: String, label: String, tone: AppBotChatChipTone = .neutral,
                icon: String? = nil, expiresAt: Int64, dismissible: Bool, kind: Kind) {
        self.instanceID = instanceID
        self.chipID = chipID
        self.label = label
        self.tone = tone
        self.icon = icon
        self.expiresAt = expiresAt
        self.dismissible = dismissible
        self.kind = kind
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.openFields()
        let rawKind = try c.value("kind", as: String.self)
        switch rawKind {
        case "reply":
            kind = .reply(text: try AppBotChatChipsContract.singleLine(
                c.value("text"), maximumUTF16: AppBotChatChipsContract.maximumReplyUTF16))
        case "route":
            let routeID = try c.string("route_id", minimum: 1, maximum: 64,
                                       pattern: AppBotChatChipsContract.routeIDPattern)
            let startParam: String? = try c.optional("start_param")
            if let startParam {
                _ = try checkedString(startParam, minimum: 1, maximum: 64,
                                      pattern: AppBotChatChipsContract.startParamPattern)
            }
            // The fallback `url` is validated as a string and then dropped.
            _ = try c.optional("url", as: String.self)
            kind = .route(routeID: routeID, startParam: startParam)
        case "url":
            _ = try c.value("url", as: String.self)
            kind = .url
        default:
            // An unknown kind is dropped by the list (`LossyDecodableArray`).
            throw ContractViolation.invalidValue
        }
        instanceID = try c.string("instance_id", minimum: 1, maximum: 101,
                                  pattern: AppBotChatChipsContract.instanceIDPattern)
        chipID = try c.string("id", minimum: 1, maximum: 64, pattern: AppBotChatChipsContract.chipIDPattern)
        label = try AppBotChatChipsContract.singleLine(c.value("label"),
                                                       maximumUTF16: AppBotChatChipsContract.maximumLabelUTF16)
        tone = try c.value("tone")
        icon = c.lossyNullable("icon", as: String.self).flatMap {
            (try? checkedString($0, minimum: 1, maximum: 64, pattern: AppBotChatChipsContract.glyphPattern)) != nil
                ? $0 : nil
        }
        expiresAt = try c.integer("expires_at", minimum: 1)
        dismissible = try c.value("dismissible")
    }

    /// The wire shape again, for the on-device chips cache only
    /// (`AppBotChatChipsDiskCache`), which reads it back through the same
    /// checks. A `url` chip has no URL left to write, so it is never
    /// written (it never renders on iOS either).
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

/// `GET /apps/{slug}/bot/chips?room_id=` (`AppBotChatChipsResponseSchema`).
/// Open to additive envelope keys; `profile`, `revision`, `cleared` and the
/// 0…4 chip bound are still checked.
public struct AppBotChatChipsResponse: Codable, Equatable, Sendable {
    public let revision: Int64
    public let cleared: Bool
    public let chips: [AppBotChatChip]

    public init(revision: Int64, cleared: Bool, chips: [AppBotChatChip]) {
        self.revision = revision
        self.cleared = cleared
        self.chips = chips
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

    /// The wire shape, for the on-device chips cache only. `url` chips are
    /// left out (see `AppBotChatChip.encode(to:)`).
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(AppBotChatChipsContract.profile, forKey: Field("profile"))
        try c.encode(revision, forKey: Field("revision"))
        try c.encode(cleared, forKey: Field("cleared"))
        try c.encode(chips.filter { $0.kind != .url }, forKey: Field("chips"))
    }
}

// MARK: - Wire: dismiss

/// `POST /apps/{slug}/bot/chips/dismiss` (`AppBotChatChipsDismissRequestSchema`).
public struct AppBotChatChipsDismissRequest: Encodable, Equatable, Sendable {
    public let roomID: String
    public let instanceID: String
    public let expectedRevision: Int64

    public init(roomID: String, instanceID: String, expectedRevision: Int64) throws {
        guard AppBotChatChipsContract.isRoomID(roomID),
              (1...NativeAPI.maximumInteger).contains(expectedRevision) else {
            throw ContractViolation.invalidValue
        }
        _ = try checkedString(instanceID, minimum: 1, maximum: 101,
                              pattern: AppBotChatChipsContract.instanceIDPattern)
        self.roomID = roomID
        self.instanceID = instanceID
        self.expectedRevision = expectedRevision
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Field.self)
        try c.encode(roomID, forKey: Field("room_id"))
        try c.encode(instanceID, forKey: Field("instance_id"))
        try c.encode(expectedRevision, forKey: Field("expected_revision"))
    }
}

public enum AppBotChatChipsDismissOutcome: Equatable, Sendable {
    case dismissed(revision: Int64)
    /// `200 { dismissed: false, revision }`: server no-op requiring fresh reconciliation.
    case notDismissed(revision: Int64)
    /// `409 { error: "revision_mismatch", revision }`.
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

/// One of the manifest's `starter_chips` (`AppStarterChipSchema`), received
/// only when the workspace read negotiated `Atum-App-Chips-Profile`.
public struct AppStarterChip: Decodable, Equatable, Sendable, Identifiable {
    public struct Localized: Equatable, Sendable {
        public let vi: String
        public let en: String
        public init(vi: String, en: String) {
            self.vi = vi
            self.en = en
        }
        public func text(locale: String) -> String {
            AppBotChatChipsContract.language(locale) == "en" ? en : vi
        }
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

    public init(id: String, label: Localized, tone: AppBotChatChipTone? = nil, icon: String? = nil,
                action: Action) {
        self.id = id
        self.label = label
        self.tone = tone
        self.icon = icon
        self.action = action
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
            self.action = .reply(text: try Localized.decode(action, "text",
                                                            maximumUTF16: AppBotChatChipsContract.maximumReplyUTF16))
        case "route":
            try action.closed(["kind", "route_id"])
            self.action = .route(routeID: try action.string("route_id", minimum: 1, maximum: 64,
                                                            pattern: AppBotChatChipsContract.routeIDPattern))
        default:
            throw ContractViolation.invalidValue
        }
    }
}

/// `AppStarterChipsSchema`: 1–4 chips with unique IDs, or the whole list is
/// dropped (never the manifest).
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

/// Which routes a chip may open on this phone: the app manifest's declared
/// routes that the signed launch accepts (`LiveAppModel.appRoutePage`), minus
/// every commerce route and the catalog's purchase route. Built from the
/// app's own manifest; no app is named anywhere.
public struct AppBotChatChipsRouteGate: Equatable, Sendable {
    public let launchableRouteIDs: Set<String>
    public let purchaseRouteID: String?

    public static let closed = AppBotChatChipsRouteGate(launchableRouteIDs: [], purchaseRouteID: nil)

    public init(launchableRouteIDs: Set<String>, purchaseRouteID: String?) {
        self.launchableRouteIDs = launchableRouteIDs
        self.purchaseRouteID = purchaseRouteID
    }

    public init(workspace: AppWorkspaceSnapshot?, purchaseRouteID: String?) {
        let ids = workspace.map { workspace in
            workspace.supportsLaunch
                ? Set(workspace.routes.filter { $0.session == .required }.map(\.id)) : []
        } ?? []
        self.init(launchableRouteIDs: ids, purchaseRouteID: purchaseRouteID)
    }

    public func allows(_ routeID: String) -> Bool {
        launchableRouteIDs.contains(routeID)
            && !LinkPolicy.isCommerceRoute(routeID)
            && !LinkPolicy.holdsAppRoute(routeID, purchaseRouteID: purchaseRouteID)
    }
}

/// One chip the strip draws, dynamic or starter, already judged.
public struct AppBotChatChipDisplay: Equatable, Sendable, Identifiable {
    public enum Action: Equatable, Sendable {
        /// Fill the composer's draft; never send.
        case fillDraft(String)
        /// The app's signed route launch; no URL fallback exists.
        case openRoute(routeID: String, startParam: String?)
    }

    public let id: String
    public let label: String
    public let tone: AppBotChatChipTone
    public let icon: String?
    public let action: Action
    /// The stored chip's instance, when the person may dismiss it.
    public let dismissInstanceID: String?
}

public enum AppBotChatChipsPolicy {
    /// What can make the strip disappear, besides having nothing to show.
    public struct StripFacts: Equatable, Sendable {
        public var verifiedOneToOneAppBot: Bool
        /// The room's encryption; nil (unknown) fails closed.
        public var roomIsEncrypted: Bool?
        public var composerReady: Bool
        public var replyOrEditActive: Bool
        public var voiceActive: Bool
        /// The draft is empty, not even a space (the store's `draftIsEmpty`).
        public var draftIsEmpty: Bool
        public var hasAttachments: Bool
        /// The live checks have not answered yet, nothing disproves the room,
        /// and this account's cache verified it with the same bot before
        /// (`rendersCached`). Cached chips may show meanwhile; an encrypted
        /// room still never shows them.
        public var cachedRoomEligible: Bool

        public init(verifiedOneToOneAppBot: Bool, roomIsEncrypted: Bool?, composerReady: Bool,
                    replyOrEditActive: Bool, voiceActive: Bool, draftIsEmpty: Bool, hasAttachments: Bool,
                    cachedRoomEligible: Bool = false) {
            self.verifiedOneToOneAppBot = verifiedOneToOneAppBot
            self.roomIsEncrypted = roomIsEncrypted
            self.composerReady = composerReady
            self.replyOrEditActive = replyOrEditActive
            self.voiceActive = voiceActive
            self.draftIsEmpty = draftIsEmpty
            self.hasAttachments = hasAttachments
            self.cachedRoomEligible = cachedRoomEligible
        }
    }

    /// What the open chat's live facts say about the room right now.
    public enum RoomEvidence: Equatable, Sendable {
        /// A confirmed one-to-one chat with the expected bot, not encrypted.
        case verified
        /// Members or encryption are not known yet, and nothing disproves it.
        case unknown
        /// Encrypted, or confirmed members other than me and the expected bot.
        case disproven
        /// No open, non-thread chat to judge.
        case unavailable
    }

    /// Positive proof only: `verified` needs the store's confirmed one-to-one
    /// bot and a known plain room; `disproven` needs a known encrypted room
    /// or a confirmed member list that is not exactly me and the bot.
    public static func roomEvidence(isOpen: Bool, ownUserID: String, expectedBotUserID: String,
                                    confirmedMemberUserIDs: Set<String>?, liveBotUserID: String?,
                                    roomIsEncrypted: Bool?) -> RoomEvidence {
        guard isOpen, !expectedBotUserID.isEmpty else { return .unavailable }
        if roomIsEncrypted == true { return .disproven }
        if let members = confirmedMemberUserIDs, members.subtracting([ownUserID]) != [expectedBotUserID] {
            return .disproven
        }
        if liveBotUserID == expectedBotUserID, roomIsEncrypted == false { return .verified }
        return .unknown
    }

    /// Cached chips render before the live checks finish only while nothing
    /// disproves the room and the cache verified the same bot here before.
    public static func rendersCached(_ evidence: RoomEvidence, cachedBotUserID: String?,
                                     expectedBotUserID: String) -> Bool {
        evidence == .unknown && cachedBotUserID != nil && cachedBotUserID == expectedBotUserID
    }

    /// Chips are read only for a plain, verified one-to-one app bot chat.
    public static func fetchEligible(verifiedOneToOneAppBot: Bool, roomIsEncrypted: Bool?) -> Bool {
        verifiedOneToOneAppBot && roomIsEncrypted == false
    }

    public static func stripVisible(_ facts: StripFacts) -> Bool {
        let room = fetchEligible(verifiedOneToOneAppBot: facts.verifiedOneToOneAppBot,
                                 roomIsEncrypted: facts.roomIsEncrypted)
            || (facts.cachedRoomEligible && facts.roomIsEncrypted != true)
        return room && facts.composerReady && !facts.replyOrEditActive && !facts.voiceActive
            && facts.draftIsEmpty && !facts.hasAttachments
    }

    /// The stored chips that can show here: unexpired, not dismissed locally,
    /// never `url`, and `route` only through the gate (with no URL fallback).
    public static func dynamicChips(_ chips: [AppBotChatChip], hidden: Set<String>,
                                    gate: AppBotChatChipsRouteGate, nowMs: Int64) -> [AppBotChatChipDisplay] {
        var out = [AppBotChatChipDisplay]()
        for chip in chips where chip.expiresAt > nowMs && !hidden.contains(chip.instanceID) {
            let action: AppBotChatChipDisplay.Action
            switch chip.kind {
            case .url:
                continue
            case let .route(routeID, startParam):
                guard gate.allows(routeID) else { continue }
                action = .openRoute(routeID: routeID, startParam: startParam)
            case let .reply(text):
                action = .fillDraft(text)
            }
            out.append(AppBotChatChipDisplay(id: "chip:" + chip.instanceID, label: chip.label, tone: chip.tone,
                                             icon: chip.icon, action: action,
                                             dismissInstanceID: chip.dismissible ? chip.instanceID : nil))
            if out.count == AppBotChatChipsContract.maximumChips { break }
        }
        return out
    }

    /// The manifest's starter chips, in the app language, by the same rules.
    public static func starterChips(_ starters: [AppStarterChip], locale: String,
                                    gate: AppBotChatChipsRouteGate) -> [AppBotChatChipDisplay] {
        var out = [AppBotChatChipDisplay]()
        for starter in starters {
            let action: AppBotChatChipDisplay.Action
            switch starter.action {
            case let .route(routeID):
                guard gate.allows(routeID) else { continue }
                action = .openRoute(routeID: routeID, startParam: nil)
            case let .reply(text):
                action = .fillDraft(text.text(locale: locale))
            }
            out.append(AppBotChatChipDisplay(id: "starter:" + starter.id, label: starter.label.text(locale: locale),
                                             tone: starter.tone ?? .neutral, icon: starter.icon, action: action,
                                             dismissInstanceID: nil))
            if out.count == AppBotChatChipsContract.maximumChips { break }
        }
        return out
    }

    /// What the strip shows. Without a read (offline, 503, not yet answered)
    /// nothing shows. Starter chips only before the bot ever set chips
    /// (`revision == 0`), when it has not cleared them, and before the person
    /// wrote anything in this chat.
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

/// The phone's chips state: one Shell read per eligible chat, optimistic
/// dismissals, and the dismissals that could not reach the Shell yet. Every
/// result is checked against the account generation, the scope (slug and
/// room) and the latest request token before it lands; an account change
/// purges everything, pending dismissals included.
///
/// With a disk cache, the last read of each verified room is kept per
/// account (`AppBotChatChipsDiskCache`) and seeded at `beginAccount`, so a
/// chat shows its last chips at once and the next read refreshes them
/// quietly: nothing is blanked while a read is in flight, and a read that
/// serves a different chip set replaces it (at any revision). A room the
/// live checks disprove is dropped (`forgetRoom`, `reconcileRoomFacts`).
///
/// Revisions: `response` is always the last chip set a GET served, with
/// that GET's revision. A dismissal the Shell accepted never rewrites it;
/// its acknowledged revision is kept apart (`RoomState.dismissedAt`), the
/// chip stays hidden until a GET at or after that revision decides, and an
/// ack never cancels or overrides a GET in flight.
@available(macOS 14.0, *)
@MainActor
@Observable
public final class AppBotChatChipsController {
    public struct Scope: Hashable, Sendable {
        public let accountGeneration: UInt64
        public let slug: String
        public let roomID: String
        public init(accountGeneration: UInt64, slug: String, roomID: String) {
            self.accountGeneration = accountGeneration
            self.slug = slug
            self.roomID = roomID
        }
    }

    public struct RoomState: Equatable, Sendable {
        /// The last chip set a GET served, with that GET's revision.
        public var response: AppBotChatChipsResponse
        /// Instance IDs dismissed on this phone, hidden at once (optimistic,
        /// pending, or accepted by the Shell).
        public var hidden: Set<String>
        /// Dismissals the Shell accepted: instance → the revision its answer
        /// carried. Hidden until a GET at or after that revision decides.
        public var dismissedAt: [String: Int64] = [:]

        /// The newest revision a dismissal answer reported (0 when none);
        /// never the chip set's own revision.
        public var dismissalRevision: Int64 { dismissedAt.values.max() ?? 0 }

        /// The newest revision this phone knows the Shell reached.
        public var knownRevision: Int64 { max(response.revision, dismissalRevision) }

        /// The served chips minus every chip hidden here.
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
            self.fetch = fetch
            self.dismiss = dismiss
        }
    }

    public private(set) var states = [Scope: RoomState]()
    public private(set) var pendingDismissals = Set<PendingDismiss>()
    public private(set) var accountGeneration: UInt64
    /// The app bot each room was last verified with (a plain one-to-one
    /// chat), from this run or from the cache. Lets cached chips render
    /// before the live checks answer (`AppBotChatChipsPolicy.rendersCached`).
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
    /// The highest signal revision whose read is scheduled or in flight, so a
    /// replay of the same signal (the lifecycle's after-first-read replay, or
    /// a second `onChange`) does not start a read that supersedes it.
    @ObservationIgnored private var signalInFlight = [Scope: Int64]()

    public init(accountGeneration: UInt64 = 0, transport: Transport,
                coalesceDelay: Duration = .milliseconds(750),
                isOffline: @escaping @Sendable (any Error) -> Bool = AppBotChatChipsController.defaultIsOffline,
                cache: AppBotChatChipsDiskCache? = nil,
                nowMs: @escaping @Sendable () -> Int64 = { Int64((Date().timeIntervalSince1970 * 1_000).rounded(.down)) }) {
        self.accountGeneration = accountGeneration
        self.transport = transport
        self.coalesceDelay = coalesceDelay
        self.isOffline = isOffline
        self.cache = cache
        self.nowMs = nowMs
    }

    /// A transport outage or a Shell 5xx: the dismissal waits for the next
    /// read. Any other failure is the Shell's answer.
    public nonisolated static func defaultIsOffline(_ error: any Error) -> Bool {
        if error is URLError { return true }
        guard let failure = error as? NativeDomainClientFailure else { return false }
        switch failure {
        case .transportUnavailable: return true
        case let .http(http): return http.response.error.status >= 500
        default: return false
        }
    }

    /// A new account (or sign-out): drop every chip, token, coalesced read
    /// and pending dismissal that belonged to the previous one. The disk
    /// cache keeps only `accountKey`'s file (none when nil, signed out) and
    /// that account's cached rooms are seeded under the new generation.
    public func beginAccount(_ generation: UInt64, accountKey: String? = nil) {
        for task in coalesced.values { task.cancel() }
        coalesced.removeAll()
        requestTokens.removeAll()
        states.removeAll()
        pendingDismissals.removeAll()
        verifiedBots.removeAll()
        savedAt.removeAll()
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

    /// The live checks verified this room as a plain one-to-one chat with
    /// `botUserID`. Remembered (and cached with the room's chips) so the
    /// next open can render at once.
    public func confirmRoom(_ scope: Scope, botUserID: String) {
        guard scope.accountGeneration == accountGeneration, !botUserID.isEmpty else { return }
        if verifiedBots[scope] != botUserID {
            if verifiedBots[scope] != nil { dropState(scope) }
            verifiedBots[scope] = botUserID
        }
        persist(scope)
    }

    /// The live checks disproved the room (encrypted, or not a one-to-one
    /// chat with its app bot): drop its chips, here and on disk, at once.
    public func forgetRoom(_ scope: Scope) {
        invalidate(scope)
    }

    /// The room's latest facts from the room list, whatever app chat (if
    /// any) is still bound to it: a known encrypted room, or confirmed
    /// members other than me plus exactly the bot it was verified with,
    /// drops the room's chips under every scope of this account, here and
    /// on disk. Unknown facts change nothing.
    public func reconcileRoomFacts(roomID: String, ownUserID: String, confirmedMemberUserIDs: Set<String>?,
                                   roomIsEncrypted: Bool?) {
        let scopes = Set(states.keys).union(verifiedBots.keys)
            .filter { $0.roomID == roomID && $0.accountGeneration == accountGeneration }
        let others = confirmedMemberUserIDs?.subtracting([ownUserID])
        for scope in scopes {
            let membersDisprove = others.map { others in
                others.count != 1 || verifiedBots[scope].map { others != [$0] } == true
            } ?? false
            if roomIsEncrypted == true || membersDisprove { invalidate(scope) }
        }
    }

    /// A chips signal (`io.atum.chat_chips`) from the room's app bot: one
    /// coalesced read when it announces a newer revision than the last chip
    /// set read (a GET's revision, never a dismissal answer's); anything
    /// older or equal is ignored.
    @discardableResult
    public func noteSignal(_ scope: Scope, revision: Int64) -> Bool {
        guard scope.accountGeneration == accountGeneration, revision > 0,
              revision > (states[scope]?.response.revision ?? 0),
              revision > (signalInFlight[scope] ?? 0) else { return false }
        signalInFlight[scope] = revision
        scheduleRefresh(scope) { [weak self] in
            // Done, read or failed: a later replay may ask again.
            if self?.signalInFlight[scope] == revision { self?.signalInFlight[scope] = nil }
        }
        return true
    }

    public func state(for scope: Scope) -> RoomState? {
        scope.accountGeneration == accountGeneration ? states[scope] : nil
    }

    /// Drop cached chip state and pending dismissals for a scope that is no longer canonical.
    public func invalidate(_ scope: Scope) {
        guard scope.accountGeneration == accountGeneration else { return }
        coalesced[scope]?.cancel()
        coalesced[scope] = nil
        nextToken &+= 1
        requestTokens[scope] = nextToken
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

    /// Read the room's chips now. A failed read keeps the last good state.
    public func refresh(_ scope: Scope) async {
        guard scope.accountGeneration == accountGeneration else { return }
        nextToken &+= 1
        let token = nextToken
        requestTokens[scope] = token
        let response: AppBotChatChipsResponse
        do { response = try await transport.fetch(scope) }
        catch { return }
        guard isCurrent(scope, token: token) else { return }
        apply(response, to: scope)
        await reconcilePending(in: scope)
    }

    /// Several bot messages in a row make one read.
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

    /// Read again every chat that still owes the Shell a dismissal.
    public func reconcilePendingDismissals() async {
        let scopes = Set(pendingDismissals.map(\.scope)).filter { $0.accountGeneration == accountGeneration }
        for scope in scopes { await refresh(scope) }
    }

    /// The person's ✕: hidden at once, then told to the Shell. A `409`
    /// reads again and retries once against the new revision; an offline
    /// failure keeps it hidden and pending until the next read; a refusal
    /// shows the chip again.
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
        // A dismissal whose chip is gone is settled.
        for instance in pending where !present.contains(instance) {
            pendingDismissals.remove(PendingDismiss(scope: scope, instanceID: instance))
        }
        let previous = states[scope]
        var hidden = (previous?.hidden ?? []).union(pending).intersection(present)
        // An accepted dismissal stays hidden while this GET predates its
        // answer; a GET at or after that revision is the Shell's word.
        var dismissedAt = [String: Int64]()
        for (instance, revision) in previous?.dismissedAt ?? [:] where present.contains(instance) {
            if response.revision < revision {
                dismissedAt[instance] = revision
            } else {
                hidden.remove(instance)
            }
        }
        // Any served chip set that differs replaces the one on screen, at
        // any revision; an identical one changes nothing.
        let next = RoomState(response: response, hidden: hidden, dismissedAt: dismissedAt)
        if previous != next { states[scope] = next }
        persist(scope)
    }

    /// Write this room's last read to the account's cache, when the room
    /// was verified and the cache is on. Chips whose dismissal the Shell
    /// accepted are left out; one still pending stays in memory only (as
    /// before), so the cache never shows what the Shell already removed.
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
                response: AppBotChatChipsResponse(revision: state.response.revision,
                                                  cleared: state.response.cleared, chips: kept))
        }
        cache.save(accountKey: key, entries: entries, nowMs: nowMs())
    }

    private func reconcilePending(in scope: Scope) async {
        guard let state = states[scope] else { return }
        let owed = pendingDismissals.filter { $0.scope == scope }
        for intent in owed {
            guard state.response.chips.contains(where: { $0.instanceID == intent.instanceID }) else { continue }
            pendingDismissals.remove(intent)
            await send(scope, instanceID: intent.instanceID,
                       revision: states[scope]?.knownRevision ?? state.knownRevision,
                       retriesConflict: true)
        }
    }

    private func send(_ scope: Scope, instanceID: String, revision: Int64, retriesConflict: Bool) async {
        guard let request = try? AppBotChatChipsDismissRequest(roomID: scope.roomID, instanceID: instanceID,
                                                                expectedRevision: revision) else {
            unhide(instanceID, in: scope)
            return
        }
        let intent = PendingDismiss(scope: scope, instanceID: instanceID)
        do {
            let outcome = try await transport.dismiss(scope, request)
            guard scope.accountGeneration == accountGeneration else { return }
            pendingDismissals.remove(intent)
            switch outcome {
            case let .dismissed(newRevision):
                // Kept apart from the chip set's revision, and no GET is
                // fenced: a stale GET (older than this answer) keeps the
                // chip hidden in `apply`, and a newer publish still lands.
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
                    await send(scope, instanceID: instanceID, revision: state.knownRevision,
                               retriesConflict: false)
                } else {
                    unhide(instanceID, in: scope)
                }
            }
        } catch {
            guard scope.accountGeneration == accountGeneration else { return }
            if isOffline(error) {
                pendingDismissals.insert(intent)
            } else {
                pendingDismissals.remove(intent)
                unhide(instanceID, in: scope)
            }
        }
    }

    private func unhide(_ instanceID: String, in scope: Scope) {
        guard var state = states[scope] else { return }
        state.hidden.remove(instanceID)
        state.dismissedAt.removeValue(forKey: instanceID)
        states[scope] = state
    }
}
