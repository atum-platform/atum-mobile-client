import Foundation

/// The Team Space beta gate, read from the account's native `/me`
/// `betaFeatures`.
///
/// REL-B1 (owner, 1 Dec 2026, App Store 1.0): an account without beta
/// features never sees Team Space. There is no tab, no Settings section and
/// no "Coming soon" page. Every route whose authoritative destination is Team
/// Space (a notification, a room link, a board link, a search result, a
/// retained room) opens nothing: no transcript and no composer. Personal
/// chats are not affected. Desktop #132 greys the rail item instead; the
/// phone hides it for App Review 2.1 (`docs/plans/rel-b1-hide-placeholders.md`).
/// The gate is presentation only; the platform authorizes each company action.
public enum TeamSpaceBetaGate: Equatable, Sendable {
    case open
    case hidden

    public init(betaFeatures: Bool) {
        self = betaFeatures ? .open : .hidden
    }

    public var isHidden: Bool { self == .hidden }

    /// A hidden tab has no mark to carry.
    public func tabBadge(_ badge: Badge) -> Badge {
        isHidden ? .none : badge
    }

    /// Where a route lands once its destination is known.
    public func landing(routesToTeamSpace: Bool) -> TeamSpaceRouteLanding {
        routesToTeamSpace && isHidden ? .hidden : .room
    }

    /// A Team Space room still open when the gate closes (another account,
    /// or a `/me` answer that turned beta features off) leaves the screen.
    public func closesOpenRoom(teamSpaceRoomID: String?) -> Bool {
        isHidden && teamSpaceRoomID != nil
    }
}

public enum TeamSpaceRouteLanding: Equatable, Sendable {
    /// The room opens in its own tab, as before.
    case room
    /// Team Space is hidden for this account; the room is never opened.
    case hidden
}
