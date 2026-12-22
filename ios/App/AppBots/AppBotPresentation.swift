import AtumChat
import AtumNativeAPI
import Foundation
import Observation
import SwiftUI

struct AppBotPresentation: Equatable, Sendable {
    let appID: String
    let slug: String
    let botUserID: String
    let name: String
    let subtitle: String?
    let avatarURL: URL
    let avatarSHA256: String
    let accentHex: String?
    let verification: AppVerificationTier?
    let purchaseRouteID: String
    let transportMode: AppBotDescriptor.TransportMode
    let hasProviderDirectIntake: Bool
    let setupComplete: Bool
    let onboardingCopy: AppOnboardingCopy?
    /// The app's `+` menu (desktop's app-DM composer actions), in manifest
    /// order; empty draws no `+`.
    let composerActions: [AppBotComposerAction]

    init(appID: String, slug: String, botUserID: String, name: String,
         subtitle: String?, avatarURL: URL, avatarSHA256: String,
         accentHex: String?, verification: AppVerificationTier?,
         purchaseRouteID: String, transportMode: AppBotDescriptor.TransportMode = .legacyTurn,
         hasProviderDirectIntake: Bool = false,
         setupComplete: Bool,
         onboardingCopy: AppOnboardingCopy? = nil,
         composerActions: [AppBotComposerAction] = []) {
        self.appID = appID
        self.slug = slug
        self.botUserID = botUserID
        self.name = name
        self.subtitle = subtitle
        self.avatarURL = avatarURL
        self.avatarSHA256 = avatarSHA256
        self.accentHex = accentHex
        self.verification = verification
        self.purchaseRouteID = purchaseRouteID
        self.transportMode = transportMode
        self.hasProviderDirectIntake = hasProviderDirectIntake
        self.setupComplete = setupComplete
        self.onboardingCopy = onboardingCopy
        self.composerActions = composerActions
    }

    init?(app: AppDescriptor, locale: String,
          workspace: AppWorkspaceSnapshot? = nil,
          onboardingCopy: AppOnboardingCopy? = nil) {
        guard let bot = app.bot else { return nil }
        appID = app.appID.rawValue
        slug = app.app
        botUserID = bot.userID.rawValue
        name = app.name.localized(locale: locale, fallback: bot.displayName)
        subtitle = app.subtitle?.localized(locale: locale, fallback: "")
        avatarURL = bot.avatar.url
        avatarSHA256 = bot.avatar.sha256
        accentHex = app.accent
        verification = switch app.verification {
        case .official: .official
        case .verified: .verified
        case nil: nil
        }
        purchaseRouteID = bot.purchaseRouteID
        transportMode = bot.transportMode
        hasProviderDirectIntake = app.intakeProfile == ProviderDirectIntake.profile
        let isSetupComplete = bot.transportMode == .botAPI
            || (bot.consent == .accepted && app.link.state == .linked)
        setupComplete = isSetupComplete
        self.onboardingCopy = bot.transportMode == .legacyTurn || hasProviderDirectIntake ? onboardingCopy : nil
        composerActions = AppComposerActionsPolicy.actions(app: app, workspace: workspace).map {
            AppBotComposerAction(routeID: $0.id, routeLabel: $0.label, locale: locale, icon: $0.icon)
        }
    }
}

struct AppBotComposerAction: Equatable, Sendable, Identifiable {
    let routeID: String
    let label: String
    /// Full BCP-47 route label so views can stay locale-reactive via `design.locale`.
    let routeLabel: AppWorkspaceSnapshot.RouteLabel
    /// The manifest's glyph name, drawn through `AppPanelGlyph`.
    let icon: String
    var id: String { routeID }

    init(routeID: String, routeLabel: AppWorkspaceSnapshot.RouteLabel, locale: String, icon: String) {
        self.routeID = routeID
        self.routeLabel = routeLabel
        self.label = routeLabel.localized(locale: locale, fallback: routeID)
        self.icon = icon
    }

    init(routeID: String, label: String, icon: String) {
        self.routeID = routeID
        self.label = label
        self.routeLabel = AppWorkspaceSnapshot.RouteLabel(values: ["en": label])
        self.icon = icon
    }

    func localizedLabel(locale: String) -> String {
        routeLabel.localized(locale: locale, fallback: label)
    }
}

struct AppBotCatalogPresentation: Equatable, Sendable {
    var appsByBotUserID: [String: AppBotPresentation]
    var roomIDBySlug: [String: String]
    var fulfilledSetupNotices: Set<AppBotSetupNotice> = []

    static let empty = AppBotCatalogPresentation(appsByBotUserID: [:], roomIDBySlug: [:])
}

struct AppBotSetupNotice: Hashable, Sendable {
    let appID: String
    let roomID: String
    let rowID: String
}

struct ProviderIntakeNoticeHistory {
    struct Fulfillment: Equatable, Sendable {
        let version: AppCatalogID
        let initiationID: NativeID
        var notices: Set<AppBotSetupNotice>

        func matchesRegistration(_ app: AppDescriptor) -> Bool {
            app.appVersionID == version && app.intakeProfile == ProviderDirectIntake.profile
        }
    }

    private var account: UUID?
    private(set) var records: [String: Fulfillment] = [:]

    var suppressed: Set<AppBotSetupNotice> { Set(records.values.flatMap(\.notices)) }

    mutating func bind(account: UUID?) {
        guard self.account != account else { return }
        self.account = account
        records = [:]
    }

    mutating func fulfill(_ known: Set<AppBotSetupNotice>, app: AppDescriptor,
                          initiationID: NativeID, account: UUID) {
        guard self.account == account, app.intakeProfile == ProviderDirectIntake.profile else { return }
        let appID = app.appID.rawValue
        let applicable = known.filter { $0.appID == appID }
        guard !applicable.isEmpty else { return }
        if let previous = records[appID], previous.matchesRegistration(app), previous.initiationID == initiationID {
            records[appID]?.notices.formUnion(applicable)
        } else {
            records[appID] = Fulfillment(version: app.appVersionID, initiationID: initiationID, notices: applicable)
        }
    }

    mutating func reconcile(catalog: AppCatalogResponse?) {
        guard let catalog else { return }
        records = records.filter { appID, record in
            catalog.apps.contains {
                $0.appID.rawValue == appID && record.matchesRegistration($0) && $0.link.state == .linked
            }
        }
    }

    mutating func reconcile(app: AppDescriptor, setup: ProviderIntakeSetup?) {
        let appID = app.appID.rawValue
        guard let setup, let record = records[appID] else { return }
        if !record.matchesRegistration(app) || setup != .ready(record.initiationID) {
            records[appID] = nil
        }
    }
}

enum AppBotRoomOpeningPhase: Equatable, Sendable { case joining, failed }

struct AppBotRoomOpening: Equatable, Sendable {
    let roomID: String
    let app: AppBotPresentation
    var phase: AppBotRoomOpeningPhase
}

enum AppBotContinueKind: Equatable, Sendable {
    case setup
    case route
}

struct AppBotContinueRequest: Identifiable, Equatable, Sendable {
    let app: AppBotPresentation
    let kind: AppBotContinueKind
    var id: String { app.appID + ":" + String(describing: kind) }
}

/// REQ-APP-PAGE-UNIFIED-LAUNCH-01: one app page opened from the chat (the
/// composer's `+`, a chip, a Bot API route button, a notice). It opens in the
/// same browser sheet as the side panel's pages (`AppContentBrowser(design:launch:)`,
/// presented at once, minting the signed launch itself) on the target app's
/// panel look, with the panel's own page actions (`LiveAppModel.appRoutePage`).
struct AppBotPageRequest: Identifiable {
    let id = UUID()
    let routeID: String
    /// A Bot API route button's `start_param`: `routeID`'s launches only.
    let startParam: String?
    /// The app's pages, launches and container authority, as the panel has them.
    let actions: AppPanelActions
    /// The target app's panel look for the window's appearance.
    let look: @MainActor (LookAppearance) -> ResolvedAppPanelLook?
}

@MainActor
@Observable
final class AppBotPresenter {
    var continueRequest: AppBotContinueRequest?
    /// The chat's open app page sheet.
    var pageRequest: AppBotPageRequest?
    @ObservationIgnored var openApp: @MainActor @Sendable (String) -> Void = { _ in }
    @ObservationIgnored var beginSetup: @MainActor @Sendable (AppBotPresentation, AppBotSetupNotice?) -> Bool = { _, _ in false }
    /// The model's gate for a chat route: the sheet's request, or nil when the
    /// route cannot open here (the caller then hands off or falls back).
    @ObservationIgnored var routePage:
        @MainActor (AppBotPresentation, String, String?) -> AppBotPageRequest? = { _, _, _ in nil }
    @ObservationIgnored var openTerms: @MainActor @Sendable (URL) -> Void = { _ in }
    var covers: Bool { continueRequest != nil || pageRequest != nil }

    func openRoute(_ app: AppBotPresentation, _ routeID: String) -> Bool {
        openRouteWithStartParam(app, routeID, nil)
    }

    /// A Bot API 1.2 route button: the route's signed launch, with its
    /// `start_param` carried as the client-side `#atum_start_param` fragment.
    func openRouteWithStartParam(_ app: AppBotPresentation, _ routeID: String, _ startParam: String?) -> Bool {
        guard let request = routePage(app, routeID, startParam) else { return false }
        pageRequest = request
        return true
    }

    func dismissAll() {
        continueRequest = nil
        pageRequest = nil
    }
}

/// Per-`(accountGeneration, slug)` cache of canonical `appBotStatus.roomID`
/// hints. A hit permits parallel reads, never a write or publication
/// without fresh authority. Invalidation fences late responses.
/// Invalidated on account change, catalog refresh, room-list membership or
/// encryption changes, pointer updates, mismatch, or downstream error.
struct AppBotCanonicalRoomCache: Equatable, Sendable {
    struct Key: Hashable, Sendable {
        let accountGeneration: UInt64
        let slug: String
    }

    private var roomIDByKey = [Key: String]()
    private(set) var revision: UInt64 = 0

    func roomID(accountGeneration: UInt64, slug: String) -> String? {
        roomIDByKey[Key(accountGeneration: accountGeneration, slug: slug)]
    }

    mutating func store(_ roomID: String, accountGeneration: UInt64, slug: String) {
        guard !roomID.isEmpty else { return }
        roomIDByKey[Key(accountGeneration: accountGeneration, slug: slug)] = roomID
    }

    mutating func invalidate(accountGeneration: UInt64, slug: String) {
        revision &+= 1
        roomIDByKey.removeValue(forKey: Key(accountGeneration: accountGeneration, slug: slug))
    }

    mutating func invalidateAll() {
        revision &+= 1
        roomIDByKey.removeAll()
    }
}

extension EnvironmentValues {
    @Entry var appBotPresentation: AppBotPresentation?
    @Entry var appBotPresenter: AppBotPresenter?
}
