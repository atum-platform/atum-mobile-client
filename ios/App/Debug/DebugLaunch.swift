#if DEBUG
import AtumChat
import SwiftUI
import UIKit

/// Debug-only launch handling (plan §2.10). Release builds compile none of
/// it. The owner never passes launch arguments: tapping the icon starts the
/// normal app, with the probe log recording in the background.
@MainActor
enum AtumDebugLaunch {
    /// Reads the launch arguments once at startup. Returns true when SwiftUI
    /// animations must be off too (`-AtumUITestNoAnimations`).
    static func configure(arguments: [String]) -> Bool {
        ProbeFileSink.install()
        let parsed = AtumLaunchArguments(arguments)
        if parsed.disablesAnimations {
            UIView.setAnimationsEnabled(false)
        }
        return parsed.disablesAnimations
    }

    static private(set) var s6Scenario: S6ScriptedScenario?
    static private(set) var s6ClockZero: Date?

    static func configureS6(arguments: [String]) {
        guard let flag = arguments.firstIndex(of: AtumLaunchArguments.scriptedFlag),
              flag + 1 < arguments.count else {
            s6Scenario = nil
            s6ClockZero = nil
            return
        }
        s6Scenario = S6ScriptedScenario(rawValue: arguments[flag + 1])
        if let start = arguments.firstIndex(of: "-AtumScriptedStartAt"),
           start + 1 < arguments.count,
           let seconds = TimeInterval(arguments[start + 1]) {
            s6ClockZero = Date(timeIntervalSince1970: seconds)
        } else {
            s6ClockZero = nil
        }
    }

    /// `-AtumExpiredSessionPreview`: the expired-session sign-in screen
    /// alone (W4 E3, decision 11), for its U screenshot and audit. Reaching
    /// it live takes a stranded custody record, which a simulator build
    /// without Keychain access groups cannot hold. Nothing signs in.
    static let showsExpiredSessionPreview =
        ProcessInfo.processInfo.arguments.contains(expiredSessionPreviewFlag)
    static let expiredSessionPreviewFlag = "-AtumExpiredSessionPreview"

    /// Internal fresh sign-in probe. An ordinary launch and all Release builds
    /// use the existing Matrix authorization path.
    static let sdkMatrixLoginPilot = ProcessInfo.processInfo.arguments.contains("-AtumSDKMatrixLogin")

    /// The scripted hosts' account beta features (W4-Z2): on unless a UI
    /// test passes `-AtumScriptedBetaFeatures NO`, so every existing scripted
    /// walk keeps today's Store and hire, and the gate's walk turns it off.
    static let scriptedBetaFeatures: Bool = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: scriptedBetaFeaturesFlag), flag + 1 < arguments.count
        else { return true }
        return arguments[flag + 1] != "NO"
    }()
    static let scriptedBetaFeaturesFlag = "-AtumScriptedBetaFeatures"

    /// Adds a coming-soon and an unavailable app to the scripted Store's Apps
    /// shelf (desktop #191's dimmed rows). Off by default.
    static let scriptedDimmedApps = ProcessInfo.processInfo.arguments.contains("-AtumScriptedDimmedApps")

    static let betaRevocationFile: String? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-AtumUITestBetaRevocationFile"),
              arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }()

    /// Wait for the UI test to revoke access after it sees the open confirmation.
    static func waitForBetaRevocation() async -> Bool {
        guard let betaRevocationFile else { return false }
        while !FileManager.default.fileExists(atPath: betaRevocationFile) {
            do { try await Task.sleep(for: .milliseconds(100)) }
            catch { return false }
        }
        return !Task.isCancelled
    }
}

enum S6ScriptedScenario: String, CaseIterable {
    case systemGallery = "system.gallery"
    case welcome
    case welcomeCancelled = "welcome.cancelled"
    case welcomeExpired = "welcome.expired"
    case welcomeBusy = "welcome.busy"
    case statusCannotConnect = "status.cant-connect"
    case statusDomain = "status.domain"
    case statusExpired = "status.expired"
    case bootSlow = "boot.slow"
    case storeCatalog = "store.catalog"
    case storeFirstLoad = "store.first-load"
    case storeEmpty = "store.empty"
    case storeUnavailable = "store.unavailable"
    case storeStale = "store.stale"
    case storePartial = "store.partial"
    case storeOpenApp = "store.open-app"
    /// Store acquisition over a synthetic `StoreCommerceAPI` (no client, no Protons).
    case storeAcquire = "store.acquire"
    case storeInsufficient = "store.insufficient"
    case storeUncertain = "store.uncertain"
    case storeOwned = "store.owned"
    /// Apple checkout closed (REL-15 gate): paid items offer no Get or
    /// top-up; a free item can still be got.
    case storeClosed = "store.closed"
    /// Apple checkout opens only after a delay: the Store waits neutrally
    /// (no Get, no closed line, no top-up entry), then offers Get.
    case storeCheckoutSlow = "store.checkout-slow"
    case accountDefault = "account.default"
    case accountRestore = "account.restore"
    case recoveryRejected = "recovery.rejected"
    case recoveryDone = "recovery.done"
    case accountKey = "account.key"
    case signOutPlain = "signout.plain"
    case signOutSaveKey = "signout.save-key"
    case accountLegal = "account.legal"
    /// REL-DEL: Settings › Account › Delete account… over a scripted
    /// deletion service (disclosure, confirm, a scripted fresh sign-in, 202).
    case accountDeletion = "account.deletion"
    /// The server has deletion switched off (503): the email request shows.
    case accountDeletionOff = "account.deletion-off"
    /// Settings › Your devices with two other sessions (one unnamed), and
    /// recovery not set up; the sign-out page is intercepted, never opened.
    case accountDevices = "account.devices"
    /// Your devices when the list cannot be read; Try again then loads it.
    case accountDevicesFailed = "account.devices-failed"
    /// Your devices › Approve on this iPhone (phone approvals slice 2b) over
    /// the DEBUG in-memory registry and software keys: off with Face ID.
    case approvalsOff = "approvals.off"
    /// Off; the system prompt is cancelled.
    case approvalsCancel = "approvals.cancel"
    /// Already set up.
    case approvalsOn = "approvals.on"
    /// No device passcode.
    case approvalsNoPasscode = "approvals.no-passcode"
    /// A passcode but no Face ID enrolled.
    case approvalsPasscodeOnly = "approvals.passcode-only"
    /// Set up earlier, then the key was lost (restore, passcode off).
    case approvalsKeyMissing = "approvals.key-missing"
    /// The server does not advertise phone registration: no row.
    case approvalsLegacy = "approvals.legacy"
    /// Setting up while offline.
    case approvalsOffline = "approvals.offline"

    /// Settings › Connections (W4-E6) over a synthetic account registry:
    /// ChatGPT on a Mac, Claude last seen, Antigravity not connected, OpenCode
    /// Go in the cloud and one home hub.
    case connectionsMixed = "connections.mixed"
    /// The first read fails; Try again loads the mixed registry.
    case connectionsFailed = "connections.failed"
    /// Antigravity lands on a Mac while its connect sheet is open.
    case connectionsLands = "connections.lands"
    /// The mixed registry with the owner's assistants using ChatGPT (account
    /// consent on): its row reads "in use" with Stop using, which turns it off.
    case connectionsInUse = "connections.in-use"

    /// REL-B2/B6 first run over a per-launch consent store: the real welcome
    /// (with its usage-data switch), a scripted sign-in, then the real
    /// post-sign-in AI question. Sign out returns to the welcome; signing in
    /// again must not ask again. No account, no network.
    case consentFirstRun = "consent.first-run"

    var isPhoneApprovals: Bool { rawValue.hasPrefix("approvals.") }
    var isConnections: Bool { rawValue.hasPrefix("connections.") }
}

/// The preview host for `-AtumExpiredSessionPreview`: the same S6 welcome
/// state and design as the live app; the button and legal links do nothing.
struct ExpiredSessionPreviewHost: View {
    private let design = try! LiveDesign()
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            design.color("ground", scheme: scheme).ignoresSafeArea()
            S6WelcomeScreen(design: design, presentation: .expired,
                            onContinue: {}, onOpenLegal: { _ in })
        }
        .foregroundStyle(design.color("ink", scheme: scheme))
        .tint(design.color("ink", scheme: scheme))
    }
}
#endif
