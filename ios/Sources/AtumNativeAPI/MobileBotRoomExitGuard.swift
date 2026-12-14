import AtumChat
import CryptoKit
import Foundation

// Plug-and-Play Wave A, A5 `I-a5` (P0-6): cold-start protection for app-bot
// direct rooms. A bot's one-to-one room must never be left or forgotten by a
// "Delete chat": leaving makes the Mac create a fresh, empty room on the next
// open (0.19.3 diagnosis §2.1). On a cold start the catalog may not have
// loaded, may be partial, or may omit a bot that is not in the bootstrap, so
// every hint that a room is a bot's is collected, and a destructive exit is
// allowed only when the room is positively resolved as a person's.
//
// Cached hints protect; they never authorize. `BotIdentityCache`, the
// bootstrap (`MobileAppBotRoomPolicy.officialBotLocalparts`), the room marker
// (`io.atum.app_bot.dm`) and the account-data pointers
// (`io.atum.app_bot.dm.<appID>`) only ever turn an exit into a hide. None of
// them is used to route a send, create a room or grant a bot affordance.

/// Whose `BotIdentityCache` this is: one per account on one homeserver.
public struct BotIdentityCacheScope: Hashable, Codable, Sendable {
    public let accountUserID: String
    public let homeserver: String

    public init(accountUserID: String, homeserver: String) {
        self.accountUserID = accountUserID
        self.homeserver = homeserver
    }
}

/// Full bot user IDs this account has seen in any successfully parsed app
/// catalog. Additive only: a catalog response is evidence of presence, never
/// of absence (the v1 catalog has no completeness signal, and the platform
/// may serve a partial list), so a response never removes an entry. Entries
/// leave only when the account signs out (`BotIdentityCacheStore.clear`).
///
/// Bounded at `capacity` IDs. When full, a new ID is not added rather than
/// evicting an old one (eviction would be a reduction). A bot ID that cannot
/// be cached stays protected anyway: every bot ID has the `@app-` localpart,
/// so only a loaded marker and pointer state can ever resolve its room as a
/// person's.
public struct BotIdentityCache: Codable, Equatable, Sendable {
    public static let capacity = 256

    public let scope: BotIdentityCacheScope
    public private(set) var botUserIDs: [String]

    public init(scope: BotIdentityCacheScope, botUserIDs: [String] = []) {
        self.scope = scope
        self.botUserIDs = []
        absorb(botUserIDs)
    }

    public var members: Set<String> { Set(botUserIDs) }

    public func contains(_ userID: String) -> Bool { botUserIDs.contains(userID) }

    /// Adds every well-formed ID not already held, in order, up to `capacity`.
    /// Returns true when anything was added.
    @discardableResult
    public mutating func absorb<IDs: Sequence>(_ ids: IDs) -> Bool where IDs.Element == String {
        var known = Set(botUserIDs)
        var changed = false
        for id in ids where botUserIDs.count < Self.capacity
            && MobileBotRoomExitPolicy.isMatrixUserID(id) && !known.contains(id) {
            botUserIDs.append(id)
            known.insert(id)
            changed = true
        }
        return changed
    }
}

/// Persists one `BotIdentityCache` per `(account user id, homeserver)` in the
/// app's own defaults. It holds bot user IDs only: no content, keys or
/// tokens. The key is the full SHA-256 of the scope, so two accounts on one
/// device never share an entry. A missing or unreadable entry is an empty
/// cache, which only means less protection from the cache: the bootstrap,
/// the room marker and the pointers still apply.
public struct BotIdentityCacheStore {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    static func key(_ scope: BotIdentityCacheScope) -> String {
        let material = Data((scope.accountUserID + "\n" + scope.homeserver).utf8)
        let digest = SHA256.hash(data: material).map { String(format: "%02x", $0) }.joined()
        return "atum.live.botIdentityCache.v1." + digest
    }

    public func load(_ scope: BotIdentityCacheScope) -> BotIdentityCache {
        guard let data = defaults.data(forKey: Self.key(scope)),
              let cache = try? JSONDecoder().decode(BotIdentityCache.self, from: data),
              cache.scope == scope else {
            return BotIdentityCache(scope: scope)
        }
        // Re-validate on load: a tampered or older file never exceeds the bound.
        return BotIdentityCache(scope: scope, botUserIDs: cache.botUserIDs)
    }

    /// Adds a successfully parsed catalog response's bot IDs and returns the
    /// cache as now held. Never removes an entry.
    @discardableResult
    public func absorb<IDs: Sequence>(catalogBotUserIDs ids: IDs,
                                      scope: BotIdentityCacheScope) -> BotIdentityCache where IDs.Element == String {
        var cache = load(scope)
        if cache.absorb(ids), let data = try? JSONEncoder().encode(cache) {
            defaults.set(data, forKey: Self.key(scope))
        }
        return cache
    }

    /// Sign-out of this account: the only way entries leave.
    public func clear(_ scope: BotIdentityCacheScope) {
        defaults.removeObject(forKey: Self.key(scope))
    }
}

/// Whether a "Delete chat" or "Leave group" may really leave (and forget) a
/// room, or must only hide it on this phone.
public enum MobileBotRoomExitPolicy {
    /// The room's own `io.atum.app_bot.dm` marker, as far as it is known.
    public enum MarkerState: Equatable, Sendable {
        /// Not read yet, or the read failed.
        case loading
        /// Read authoritatively: the room has no marker.
        case absent
        /// The room carries a marker (any content: protection only).
        case present
    }

    /// The account's `io.atum.app_bot.dm.<appID>` pointers. A pointer seen
    /// so far protects its room even while others are still loading.
    public struct PointersState: Equatable, Sendable {
        public var namedRoomIDs: Set<String>
        /// Every pointer was read without a failure.
        public var finishedLoading: Bool

        public init(namedRoomIDs: Set<String>, finishedLoading: Bool) {
            self.namedRoomIDs = namedRoomIDs
            self.finishedLoading = finishedLoading
        }

        /// Not every pointer has been read yet, or a read failed.
        public static let loading = PointersState(namedRoomIDs: [], finishedLoading: false)

        public static func loading(seen roomIDs: Set<String>) -> PointersState {
            PointersState(namedRoomIDs: roomIDs, finishedLoading: false)
        }

        /// Every pointer was read; these are the rooms they name.
        public static func loaded(roomIDs: Set<String>) -> PointersState {
            PointersState(namedRoomIDs: roomIDs, finishedLoading: true)
        }
    }

    /// The other member of a one-to-one room, from loaded room membership.
    public enum OtherMember: Equatable, Sendable {
        /// Membership not loaded: nothing can be resolved from it.
        case unknown
        /// Loaded, and nobody but this account is in the room.
        case none
        case user(String)
    }

    public struct Evidence: Equatable, Sendable {
        public var roomID: String
        /// Joined plus invited members, this account included.
        public var memberCount: UInt64
        public var otherMember: OtherMember
        /// Every user a hint names as possibly the other member (heroes, the
        /// latest sender), whether or not membership has loaded.
        public var hintedUserIDs: Set<String>
        /// The live catalog's bot IDs; empty while it has not loaded.
        public var liveCatalogBotUserIDs: Set<String>
        /// This account's `BotIdentityCache`.
        public var cachedBotUserIDs: Set<String>
        public var marker: MarkerState
        public var pointers: PointersState

        public init(roomID: String, memberCount: UInt64, otherMember: OtherMember,
                    hintedUserIDs: Set<String> = [], liveCatalogBotUserIDs: Set<String> = [],
                    cachedBotUserIDs: Set<String> = [], marker: MarkerState = .loading,
                    pointers: PointersState = .loading) {
            self.roomID = roomID
            self.memberCount = memberCount
            self.otherMember = otherMember
            self.hintedUserIDs = hintedUserIDs
            self.liveCatalogBotUserIDs = liveCatalogBotUserIDs
            self.cachedBotUserIDs = cachedBotUserIDs
            self.marker = marker
            self.pointers = pointers
        }

        public var isOneToOne: Bool { memberCount <= 2 }

        /// Every user ID that could be this room's other member.
        var candidateUserIDs: Set<String> {
            var ids = hintedUserIDs
            if case let .user(id) = otherMember { ids.insert(id) }
            return ids
        }
    }

    public enum Resolution: Equatable, Sendable {
        /// Hide on this phone only. No leave, no forget.
        case hideOnly
        /// The room is a group, or positively a person's: the Matrix exit runs.
        case mayExit
    }

    /// Every bot user ID's localpart starts with this
    /// (`packages/protocol/src/app-catalog.ts:39`).
    public static let botLocalpartPrefix = "app-"

    public static func resolve(_ evidence: Evidence) -> Resolution {
        // A group that contains a bot is still a group: leaving stays available.
        guard evidence.isOneToOne else { return .mayExit }
        if namesBotRoom(evidence) { return .hideOnly }
        let other: String?
        switch evidence.otherMember {
        case .unknown:
            // Membership not loaded: the other member can't be checked.
            return .hideOnly
        case .none:
            other = nil
        case let .user(id):
            other = id
        }
        // 1. The marker and the pointers have both loaded, and neither names it.
        if evidence.marker == .absent, evidence.pointers.finishedLoading { return .mayExit }
        // 2. Authoritative peer evidence of a person: the loaded member's ID
        //    lacks the `@app-` localpart every bot has. A person whose own ID
        //    begins with `app-` falls back to 1. A loaded catalog is
        //    deliberately not a condition.
        if let other, !hasBotLocalpartPrefix(other) { return .mayExit }
        return .hideOnly
    }

    /// Whether any source names this room as a bot's: the live catalog, the
    /// cache, the bootstrap, the room's marker, or a pointer.
    public static func namesBotRoom(_ evidence: Evidence) -> Bool {
        if evidence.marker == .present { return true }
        if evidence.pointers.namedRoomIDs.contains(evidence.roomID) { return true }
        return evidence.candidateUserIDs.contains { id in
            evidence.liveCatalogBotUserIDs.contains(id)
                || evidence.cachedBotUserIDs.contains(id)
                || isBootstrapBot(id)
        }
    }

    /// The permanent protection-only bootstrap. Never dropped when a catalog
    /// loads: a catalog may omit a bot.
    public static func isBootstrapBot(_ userID: String) -> Bool {
        guard let localpart = localpart(userID) else { return false }
        return MobileAppBotRoomPolicy.officialBotLocalparts.contains(localpart)
    }

    public static func hasBotLocalpartPrefix(_ userID: String) -> Bool {
        localpart(userID)?.hasPrefix(botLocalpartPrefix) ?? false
    }

    static func isMatrixUserID(_ value: String) -> Bool {
        guard value.count <= 255, let localpart = localpart(value), !localpart.isEmpty,
              let separator = value.firstIndex(of: ":") else { return false }
        return value.index(after: separator) < value.endIndex
    }

    private static func localpart(_ userID: String) -> String? {
        guard userID.hasPrefix("@"), let separator = userID.firstIndex(of: ":") else { return nil }
        return String(userID[userID.index(after: userID.startIndex)..<separator])
    }
}

/// The Matrix calls a room exit can make. `LiveMatrixSession` is the live
/// one; tests use a spy.
@MainActor
public protocol MobileRoomExitSession: AnyObject {
    /// Leave, then forget when `forget`.
    func exit(roomID: String, forget: Bool) async -> Bool
}

public enum MobileRoomExitOutcome: Equatable, Sendable {
    /// Hidden on this phone; nothing was sent to the homeserver.
    case hidden
    /// The Matrix exit ran and reported this.
    case exited(succeeded: Bool)
}

/// Runs a "Delete chat" / "Leave group" with the decision made at the moment
/// of the action, not when the menu was built: a marker or pointer that
/// arrived after the menu was shown still turns the action into a hide.
@MainActor
public enum MobileRoomExitCoordinator {
    /// `evidence` is gathered now; nil (the room is not known) hides.
    /// `willExit` runs only when the Matrix exit is about to be sent.
    public static func perform(roomID: String, action: ChatExitAction,
                               evidence: () async -> MobileBotRoomExitPolicy.Evidence?,
                               session: MobileRoomExitSession,
                               hide: (String) -> Void,
                               willExit: () -> Void = {}) async -> MobileRoomExitOutcome {
        guard let gathered = await evidence(), gathered.roomID == roomID,
              MobileBotRoomExitPolicy.resolve(gathered) == .mayExit else {
            hide(roomID)
            return .hidden
        }
        willExit()
        let succeeded = await session.exit(roomID: roomID, forget: action == .deleteChat)
        return .exited(succeeded: succeeded)
    }
}
