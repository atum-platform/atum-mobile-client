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
            AppBotComposerAction(routeID: $0.id, label: $0.label.localized(locale: locale), icon: $0.icon)
        }
    }
}

struct AppBotComposerAction: Equatable, Sendable, Identifiable {
    let routeID: String
    let label: String
    /// The manifest's glyph name, drawn through `AppPanelGlyph`.
    let icon: String
    var id: String { routeID }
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

struct FulfilledProviderIntakeNotice: Equatable, Sendable {
    let notice: AppBotSetupNotice
    let version: AppCatalogID
    let initiationID: NativeID

    func matches(_ app: AppDescriptor, setup: ProviderIntakeSetup) -> Bool {
        app.appID.rawValue == notice.appID && app.appVersionID == version
            && app.intakeProfile == ProviderDirectIntake.profile && setup == .ready(initiationID)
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

@MainActor
@Observable
final class AppBotPresenter {
    var continueRequest: AppBotContinueRequest?
    @ObservationIgnored var openApp: @MainActor @Sendable (String) -> Void = { _ in }
    @ObservationIgnored var beginSetup: @MainActor @Sendable (AppBotPresentation, AppBotSetupNotice?) -> Bool = { _, _ in false }
    @ObservationIgnored var openRoute: @MainActor @Sendable (AppBotPresentation, String) -> Bool = { _, _ in false }
    @ObservationIgnored var openTerms: @MainActor @Sendable (URL) -> Void = { _ in }
    var covers: Bool { continueRequest != nil }

    func dismissAll() { continueRequest = nil }
}

extension EnvironmentValues {
    @Entry var appBotPresentation: AppBotPresentation?
    @Entry var appBotPresenter: AppBotPresenter?
    @Entry var appBotNoticeDisplays: [String: AppBotNoticeDisplay] = [:]
}
