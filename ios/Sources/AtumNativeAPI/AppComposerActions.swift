import Foundation

/// An app chat's `+` menu (desktop `matrix/app-bots/use-composer-actions.ts`
/// and `app.tsx`'s app-DM `+`): every manifest route the app places in the
/// composer, in manifest order, with the manifest's own label and icon. Pure:
/// the app's catalog entry and its last manifest read go in, the actions come
/// out; launching stays with the phone's signed route launch.
public enum AppComposerActionsPolicy {
    /// One entry of the `+` menu.
    public struct Action: Equatable, Sendable, Identifiable {
        /// The route id the launch names.
        public let id: String
        public let label: AppWorkspaceSnapshot.RouteLabel
        /// The manifest's glyph name (a Phosphor name or a legacy alias).
        public let icon: String
        public let session: AppWorkspaceSnapshot.Route.Session

        public init(id: String, label: AppWorkspaceSnapshot.RouteLabel, icon: String,
                    session: AppWorkspaceSnapshot.Route.Session) {
            self.id = id
            self.label = label
            self.icon = icon
            self.session = session
        }
    }

    /// Desktop's `ready`: the app is available, its bot is running on a
    /// device, and the account is linked (a Bot API room never needs the link).
    /// Consent is not part of it: an app chat still waiting for setup keeps
    /// its `+`, whose actions lead into setup.
    public static func isReady(_ app: AppDescriptor) -> Bool {
        AppPanelPagesPolicy.isReady(app)
            && (AppPanelPagesPolicy.isLinked(app) || AppPanelPagesPolicy.isBotAPI(app))
    }

    /// The waits before the manifest is asked for again after a failed read
    /// (desktop `MENU_RETRY_MS`: a timeout or a 503 once left a linked Moon
    /// chat with no `+` until the room was reopened).
    public static let readRetryDelays: [Duration] = [.seconds(3), .seconds(10), .seconds(30)]

    /// Whether the chat should read this app's manifest to fill its `+`:
    /// ready, and no manifest for the current version is held yet.
    public static func needsWorkspace(_ app: AppDescriptor, workspace: AppWorkspaceSnapshot?) -> Bool {
        isReady(app) && current(workspace, for: app) == nil
    }

    /// The `+` menu's entries. Empty (no `+`) until the app is ready and a
    /// manifest for its current version is held. Any session is listed, as on
    /// desktop; the phone's signed launch opens session routes, and a route
    /// without one (desktop opens it as a plain page of the app's site) hands
    /// off to the continue-on-computer sheet. Never the route the chat
    /// already is (`open_route_id`), and never a commerce page: App Store
    /// guideline 3.1.1 keeps the purchase route and every route
    /// `AppOnboardingPolicy.allowsLaunch` refuses off the phone (REL-B4's one
    /// list, `LinkPolicy.commerceRouteIDs`).
    public static func actions(app: AppDescriptor, workspace: AppWorkspaceSnapshot?) -> [Action] {
        guard isReady(app), let workspace = current(workspace, for: app) else { return [] }
        return workspace.routes
            .filter { route in
                route.placements.contains(.composer)
                    && route.id != app.bot?.openRouteID
                    && route.id != app.bot?.purchaseRouteID
                    && AppOnboardingPolicy.allowsLaunch(slug: app.app, routeID: route.id)
            }
            .map { Action(id: $0.id, label: $0.label, icon: $0.icon, session: $0.session) }
    }

    private static func current(_ workspace: AppWorkspaceSnapshot?, for app: AppDescriptor) -> AppWorkspaceSnapshot? {
        guard let workspace, workspace.slug == app.app, workspace.appVersionID == app.appVersionID else { return nil }
        return workspace
    }
}

/// R19 fix round: what an app chat's `+` manifest read depends on, as the
/// chat's task key. The read starts again when any part changes: another
/// room or app, a new app version, the app becoming ready without that
/// version's manifest, or the account becoming able to read it.
public struct AppComposerReadKey: Hashable, Sendable {
    public let roomID: String
    public let slug: String
    public let appVersionID: String
    public let needsWorkspace: Bool
    public let canRead: Bool

    public init(roomID: String, slug: String, appVersionID: String, needsWorkspace: Bool, canRead: Bool) {
        self.roomID = roomID
        self.slug = slug
        self.appVersionID = appVersionID
        self.needsWorkspace = needsWorkspace
        self.canRead = canRead
    }

    /// Whether the chat should start the read now.
    public var startsRead: Bool { needsWorkspace && canRead }
}
