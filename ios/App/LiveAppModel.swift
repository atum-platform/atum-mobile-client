import AVFoundation
import CryptoKit
import Foundation
import Observation
import OSLog
import SwiftUI
import UIKit
import UserNotifications
import AtumNativeAPI
import AtumDrive
import AtumChat
import AtumVoiceNote
import AtumDesign
import enum MatrixRustSDK.OAuthExchangeRecovery

private enum InstalledStoreArtError: Error { case invalidResource }

enum LiveSignInNotice: Equatable {
    case cancelled
    /// A sign-in attempt that failed for a reason other than the person
    /// cancelling. The Welcome screen shows the generic error line.
    case failed
    case domainUnavailable
    case phoneApprovalCleanupRequired
    case subjectMismatch
    case refused
    case rateLimited(retryAfterSeconds: Int)
    case network
    case schema
    case storage
}

extension LiveSignInNotice {
    /// The Welcome screen's notice for a signed-out stage. The domain notices
    /// belong to the status screen and never reach this mapping.
    var welcomePresentation: WelcomePresentation {
        switch self {
        case .cancelled: .cancelled
        case .failed, .refused, .rateLimited, .network, .schema, .storage, .subjectMismatch: .failed
        case .domainUnavailable, .phoneApprovalCleanupRequired: .idle
        }
    }
}

struct LiveAccountSummary: Equatable {
    let matrixUserID: String
    let displayName: String?
    var avatarURL: String? = nil
}

enum LiveAppStage: Equatable {
    case booting
    case signedOut(LiveSignInNotice?)
    case authorizingMatrix
    case preparingDevice
    case authorizingDomain
    case domainRequired(LiveSignInNotice)
    case signedIn(LiveAccountSummary)
    /// No Matrix session could be opened at launch or sign-in (a keychain or
    /// custody failure). W4 E3 (coordinator decisions 5 and 11): never a lock
    /// screen and never "this device needs recovery". The root shows the
    /// quiet "not connected, try again" state, retried on a return to the
    /// foreground, or, when the session can no longer be renewed here
    /// (`LiveAppModel.launchSessionExpired`: custody refuses, or records
    /// survived without their installation), the sign-in screen with the
    /// expired-session notice and "Đăng nhập lại" (`signInAgain`), which
    /// moves the stranded records aside, never deleting or overwriting them.
    /// From the product only a custody refusal comes back here, once the
    /// working session's token has expired.
    case recoveryRequired
    case unavailable
}

struct LiveRoomActionFailure: Equatable {
    var token: UInt64 = 0
    var roomID: String?
}

enum StatusRecoverySignOutPolicy {
    static func requiresSave(hasRecoveryKey: Bool, saved: Bool) -> Bool {
        hasRecoveryKey && !saved
    }

    static func authorizesArchive(hasRecoveryKey: Bool, saved: Bool,
                                  confirmedSaved: Bool) -> Bool {
        !hasRecoveryKey || saved || confirmedSaved
    }
}

@MainActor
@Observable
final class LiveAppModel {
    let widgetRouter = Router()
    @ObservationIgnored private var widgetPublisher: WidgetSnapshotPublisher?
    @ObservationIgnored private var widgetStore: WidgetSnapshotStore?

    private static let captureLog = Logger(subsystem: "com.atum.mobile", category: "capture-integration")
    @ObservationIgnored private lazy var captureQueue = try? CaptureQueue()
    @ObservationIgnored private let captureDefaults: UserDefaults
    @ObservationIgnored private let captureActivity = CaptureActivityDriver()
    @ObservationIgnored private var captureRecovery: Task<Void, Never>?
    @ObservationIgnored private var captureSession: LiveCaptureSession?
    @ObservationIgnored private var lockedCaptureOwner: CaptureQueue.Owner?
    @ObservationIgnored private var captureRegistration: (owner: CaptureQueue.Owner, roomID: String)?
    @ObservationIgnored private var cachedPrimaryCaptureDestination: (owner: CaptureQueue.Owner, destination: CaptureDestination)?
    @ObservationIgnored private var captureWork: Task<Bool, Never>?
    @ObservationIgnored private var captureWorkRequested = false
    /// Pairs each owner "Try now" with the one pass that served it.
    @ObservationIgnored private var captureWake: Task<Void, Never>?
    @ObservationIgnored private let captureConnectivityMonitor = CaptureConnectivityMonitor()
    @ObservationIgnored private let captureNotificationStop = CaptureNotificationStop()
    private(set) var voiceCaptureSettings: VoiceCaptureSettingsModel?
    private(set) var selectedCaptureAssistantUserID: String?
    /// RD-4 (A7): live active upload attempt and byte measurement mirrored from
    /// `CaptureDelivery`, cleared immediately on completion, error, cancel, or reset.
    private(set) var liveCaptureUploadAttempt: CaptureUploadAttempt?
    private(set) var liveCaptureUploadMeasurement: CaptureUploadMeasurement?
    /// Authoritative shell space scope provider registered when `RootShell`
    /// binds its `Router` (defaults to `widgetRouter.spaceScope`).
    @ObservationIgnored private var spaceScopeProvider: (@MainActor () -> SpaceScope)?

    /// Registers the shell router's live `spaceScope` reader so `RootShell`
    /// and `LiveAppModel` share one authoritative space scope (A10, RD-5).
    func bindSpaceScopeProvider(_ provider: @escaping @MainActor () -> SpaceScope) {
        spaceScopeProvider = provider
    }

    /// RD-5 / Decision A10: authoritative live shell space scope.
    var activeSpaceScope: SpaceScope {
        spaceScopeProvider?() ?? widgetRouter.spaceScope
    }
    private(set) var aiConsentPromptRequested = false
    // Set synchronously on revocation or deletion, before async cleanup.
    private var accountAccessFenced = false
    private var captureStateRevision: UInt64 = 0
    private(set) var captureSetupRequest: UInt64 = 0
    struct CaptureChatRequest: Equatable {
        let id = UUID()
        let roomID: String
    }
    private(set) var captureChatRequest: CaptureChatRequest?
    @ObservationIgnored private(set) lazy var captureController: CaptureController? = {
        guard let queue = captureQueue else { return nil }
        return CaptureController(queue: queue, activity: captureActivity, access: { [weak self] in
            self?.captureAccess ?? .signedOut
        }, initialTarget: { [weak self] in
            self?.selectedCaptureDestination
        }, onUnavailable: { [weak self] in self?.captureUnavailable($0) }, onQueued: { [weak self] id, owner in
            self?.handleQueuedCapture(id: id, owner: owner)
        })
    }()

    /// Immutable resources from the installed design-export bundle. A missing
    /// older export simply leaves Store rows on their catalog glyphs.
    private static let storeArtLog = Logger(subsystem: "com.atum.mobile", category: "store-art")
    private static let installedStoreArt: [String: LiveProductStoreArt] = {
        do {
            let catalog = try AtumStoreArtCatalog.load()
            let maximumPointSide = AtumAvatar.cappedPointSize(base: 44, scaled: 44 * 1.35)
            let pixelSide = AtumAvatar.thumbnailPixelSide(for: maximumPointSide)
            var result = [String: LiveProductStoreArt]()
            for (itemID, item) in catalog.items {
                let data = try AtumDesign.data(for: item.resource)
                let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                guard digest == item.sha256,
                      let art = AtumAvatarArt.decode(data: data, pixelSide: pixelSide) else {
                    throw InstalledStoreArtError.invalidResource
                }
                result[itemID] = LiveProductStoreArt(
                    resource: item.resource, sha256: item.sha256, value: art
                )
            }
            return result
        } catch {
            // Static initialization runs once, so a broken/missing export is
            // visible once without turning every Store render into log noise.
            storeArtLog.error("Installed Store art inventory could not be loaded")
            return [:]
        }
    }()
    private(set) var stage: LiveAppStage = .booting
    @ObservationIgnored private var sdkMatrixLoginEnabled: Bool
    @ObservationIgnored private var sdkMatrixRetryRequiresSignIn = false
    @ObservationIgnored private var rejectedCombinedBearer: (installation: OIDCInstallation, recovery: MatrixBearerRecovery)?
    @ObservationIgnored private var sdkMatrixAdmissionInProgress = false
    private let betaFeatureState = AccountBetaFeatures()
    /// Account-scoped presentation flag from the native /me response.
    var betaFeatures: Bool {
        guard case .signedIn = stage, !signOutInProgress else { return false }
        return betaFeatureState.isEnabled
    }
    /// Settings › Your devices › Approve on this iPhone for the signed-in
    /// account (phone approvals slice 2b). Nil without a domain client.
    private(set) var phoneApprovals: PhoneApprovalSettingsModel?
    /// REQ-AGENT-CONTEXT-APPLE-GOOGLE-RELIABILITY-01 Track B: Google OAuth
    /// status and Gmail / Calendar write proposals, rebuilt per domain client
    /// and bound to its account (nil while signed out). Strictly lazy: only
    /// Settings › Connections and an open assistant chat read them.
    private(set) var googleConnectionStore: GoogleConnectionStore?
    private(set) var googleProposalsStore: GoogleProposalsStore?
    /// RD-7 Mobile Work v1: memory-only, account-scoped store bound to the
    /// active `NativeDomainClient` (`MobileWorkPlatformAPI`), direct Mac door
    /// client (`MobileWorkDoorClient`), and hardware-backed Secure Enclave
    /// P-256 approval keys (`SecureEnclavePhoneKeyStore`).
    let mobileWorkStore = MobileWorkStore()
    /// REQ-MOBILE-WORK-GRAFT-NAV-01: Real T3 Code mobile web graft store,
    /// account-generation fenced and backed by MAS Bearer mobile-sync routes
    /// plus direct tunnel browser-session exchange.
    let workMobileSyncStore = WorkMobileSyncStore()
    /// REQ-MULTIMAC-T3-FAILOVER-01: the owner's Mac priority and Mac names,
    /// memory only and bound to the signed-in account's client.
    let workRelayPriorityStore = WorkRelayPriorityStore()
    @ObservationIgnored private let mobileWorkDoor = MobileWorkDoorClient()
    @ObservationIgnored private var mobileWorkBindTask: Task<Void, Never>?
    @ObservationIgnored private var mobileWorkBindGeneration: UInt64 = 0
    @ObservationIgnored private var mobileWorkBoundScope: MobileWorkBoundScope?

    private struct MobileWorkBoundScope: Equatable {
        let clientID: ObjectIdentifier
        let accountID: String
        let ownerPrincipal: NativeID
        let phoneID: NativeID?
        let phoneEpoch: Int64?
        let keyNamespace: String?
    }

    @MainActor
    private final class CompanyWorkLiveBinding {
        let clientBridge = CompanyWorkScopedClient()
        let signerBridge = CompanyWorkLiveSigner()
        let store: CompanyWorkStore

        init() {
            store = CompanyWorkStore(client: clientBridge, signer: signerBridge)
        }
    }

    /// Team Space › Work (`atum.company-work/1`, Mobile M1c): strictly
    /// memory-only, default-OFF/hidden store owned by `LiveAppModel` and
    /// wired to `NativeDomainClient` + `SecureEnclavePhoneKeyStore`.
    @ObservationIgnored private let companyWorkBinding = CompanyWorkLiveBinding()
    @ObservationIgnored private var companyWorkConfigured = false
    @ObservationIgnored private(set) var companyWorkClient: CompanyWorkClient?
    @ObservationIgnored private var companyWorkDomainClient: NativeDomainClient?
    @ObservationIgnored private var companyWorkBoundAccountID: String?
    @ObservationIgnored private var companyWorkShellCompanyProvider: (@MainActor () -> String?)?
    @ObservationIgnored private var companyWorkCapabilityTask: Task<Void, Never>?
    @ObservationIgnored private var companyWorkCapabilityGeneration: UInt64 = 0
    @ObservationIgnored private var companyWorkProbedCompanyID: NativeID?
    @ObservationIgnored private var companyWorkProbedClientID: ObjectIdentifier?

    var companyWorkStore: CompanyWorkStore { companyWorkBinding.store }
    /// REQ-APPLE-INTEGRATIONS-01 Wave 3 (default off): the iPhone's Apple
    /// sources engine. S4u reads `appleSources.state` and `.prompts`.
    let appleSources = AppleSourcesEngine()
    private(set) var liveMatrix: LiveMatrixSession? {
        didSet {
            guard oldValue !== liveMatrix else { return }
            oldValue?.cancelPushRoomObservation()
            oldValue?.appleSources = nil
            roomCreation.attemptedInvites.removeAll()
            roomCreation.loggedPersonInvites.removeAll()
            appleSources.setFeatureEnabled(AppleSourcesFeatureFlag.isEnabled(betaFeatures: betaFeatures))
            liveMatrix?.appleSources = bindAppleSources(for: liveMatrix)
            oldValue?.stopObservingRoomLook()
            appBotCanonicalRoomCache.invalidateAll()
            // A replaced session's rows are never served from the memo.
            productRoomsMemo.reset()
            appBotCatalogMemo.reset()
            appBotCatalogCache = nil
            chatInfoCache = nil
        }
    }
    /// True while the Matrix runtime is being replaced with a renewed token.
    /// The open chat keeps its transcript; the reconnect notice stays hidden.
    private(set) var isRenewingMatrixSession = false
    private(set) var matrixRecoverySnapshot: MatrixLiveRecoverySnapshot?
    private(set) var recoveryInProgress = false
    /// The one-time "allow notifications?" card on the chat list.
    private(set) var notificationPromptVisible = false
    /// The account-wide first-run answer (`io.atum.onboarding.first_run.v2` with
    /// legacy `io.atum.onboarding.first_run` read compat). Unknown is never offered;
    /// an open chat also requires a fresh server read (`firstRunVerifiedRoomID`).
    private(set) var firstRunMarker: FirstRunMarkerState = .unknown
    private(set) var firstRunVerifiedRoomID: String?
    @ObservationIgnored private var firstRunVerificationEpoch: UInt64 = 0
    @ObservationIgnored private var firstRunMarkerCoordinator: FirstRunMarkerCoordinator?
    private(set) var holdsRecoveryKey = false
    private(set) var recoveryKeySavedOnThisPhone = false
    private(set) var signOutInProgress = false
    private(set) var signOutFailureToken: UInt64 = 0
    /// The owner's activity switch (`io.atum.desktop.share_activity`): public
    /// receipts and typing by default. Loaded from Matrix account data on
    /// each established session; the Account screen writes it back.
    private(set) var shareActivity = true
    /// The open chat (plan §2.6): its own store, which holds its own room and
    /// timeline, independent of the roster rows.
    private(set) var conversation: LiveConversationStore?
    private(set) var appBotRoomOpening: AppBotRoomOpening?
    private(set) var appOnboarding: AppOnboardingPresentation?
    /// Bumped each time an app onboarding finishes (account-settings slice 5):
    /// an open app panel reads its connection and permission again.
    private(set) var appOnboardingRevision: UInt64 = 0
    private(set) var appOnboardingReadyRoomID: String?
    private(set) var appContentPage: AppContentPage?
    /// The open chat's avatar, from the row it was opened from (Home's
    /// identity: the eclipse, a photo, a catalog avatar).
    private(set) var conversationAvatar: LiveProductAvatar?
    /// Joined members for the open group, loaded from the current SDK cache.
    /// The info sheet remains usable while this is still empty.
    private(set) var conversationMembers = [LiveMatrixMemberRow]()
    /// A rollback announces only on the surface for the room whose action
    /// failed; Home receives every row failure while the info sheet filters by
    /// its room ID.
    private(set) var roomActionFailure = LiveRoomActionFailure()
    /// The pushed chat (B31): one room ID while a chat is open. Popping it
    /// (back, or the swipe once the system toolbar lands) closes the chat.
    /// Each room keeps its draft while the app runs (B25).
    @ObservationIgnored private var drafts = [String: String]()
    @ObservationIgnored let threadDrafts = ThreadUnsentDrafts()
    @ObservationIgnored private var mediaDrafts = [String: ChatMediaComposerState]()
    @ObservationIgnored private var localMediaDrafts = [String: ConversationLocalMediaDraft]()
    private struct TurnStopScope: Hashable {
        let ownUserID: String
        let roomID: String
    }
    @ObservationIgnored private var roomTurnStops = [TurnStopScope: AssistantTurnStopController]()
    @ObservationIgnored private var conversationMembersTask: Task<Void, Never>?
    @ObservationIgnored private var privateCosTurnProof: (PrivateCosTurnKey, CompanyTurnBinding)?
    @ObservationIgnored private let privateCosTurnLease = CompanyTurnProofLease()
    private var conversationOpenedRoom: LiveProductRoom?
    @ObservationIgnored private var isRefreshingDomainOnForeground = false
    /// One coalesced rerun of the domain reads: after a transient auth
    /// failure (once auth recovers) or a response a runtime swap discarded.
    @ObservationIgnored private var domainReread = MobileDomainRereadGate()
    /// The app's copy language (`LiveDesign.locale`), set by the root view:
    /// a catalog bot's two-language notice shows the line in it.
    @ObservationIgnored var appLanguage = "vi"
    /// The vendored "Getting ready" line for an active agent whose chat room
    /// has not reached this phone yet.
    private var waitingDetail: String? {
        guard let copyCatalog else { return nil }
        let locale = copyCatalog.locales.contains(Self.currentLocale) ? Self.currentLocale : "en"
        return try? copyCatalog.text(LiveRosterRows.waitingCopyKey, locale: locale)
    }
    /// The desktop's pointer room per app ID (`io.atum.app_bot.dm.<appId>`
    /// account data), read after each refresh, so the list and reopening pick
    /// the same bot room as the Mac (§4.2 item 2).
    private var appBotPointers = [String: String]()
    /// The person's explicit `io.atum.app_shortcut.<appId>` choice, read from
    /// the same SDK global account data the desktop writes. Unknown covers
    /// loading/failed reads; the roster fails closed on it.
    private var appShortcuts = [AppCatalogID: MobileAppShortcutState]()
    /// Only the latest refresh pass may publish. A newer overlapping refresh,
    /// account invalidation or session replacement retires every older pass.
    @ObservationIgnored private var appShortcutRefreshEpoch: UInt64 = 0
    /// The platform's official-accounts answer. A failed read keeps the last
    /// good answer; an unknown answer never creates a Founder chat or draws a
    /// mark.
    private(set) var officialAccountsRead = NativeRead<OfficialAccountsResponse>()
    /// Single-flight and bounded failure retry for the current account's
    /// official-accounts read. Its value cache remains `officialAccountsRead`.
    @ObservationIgnored private var officialAccountsCadence = OfficialAccountsRetryCadence()
    /// Bumped whenever the bearer-owning native client object changes. It is
    /// part of the cadence scope so a discarded old-client completion cannot
    /// release or complete the new client's in-flight read.
    @ObservationIgnored private var officialAccountsClientGeneration: UInt64 = 0
    /// The one joined, account-marked Founder room this account may show.
    private(set) var founderRoomID: String?
/** Preserve user-visible identity, state and recovery behavior across connection changes. */
    /// read while no chat exists. Opening it creates nothing; the first message makes the room.
    private(set) var founderDraftAvailable = false
    /// The Founder's Matrix profile avatar, loaded from the exact room member.
    /// Marked Founder surfaces render the bundled raven; this metadata never
    /// grants the mark or overrides that local art.
    private(set) var founderAvatarURL: String?
    @ObservationIgnored private var founderBoundUserID: String?
    @ObservationIgnored private var founderChatMarker = MobileFounderPolicy.ChatMarker.unknown
    @ObservationIgnored private var founderEnsureInFlight = false
    /// A room this device created but could not record yet. It is retried on
    /// the next readiness callback; it is never invented after a restart.
    @ObservationIgnored private var founderUnrecordedRoomID: String?
    private let appWorkspaceReads = AppWorkspaceReads()
    private let nativeDisplay = NativeDisplayRefresh()
    private var lookGallery: [LookPack] { nativeDisplay.lookGallery.entry?.value ?? [] }
    private var openRoomLook: RoomLookSelection = .default
    @ObservationIgnored private var domainReadScheduler = DomainReadScheduler()
    @ObservationIgnored private var tier1DomainReadTask: Task<Void, Never>?
    @ObservationIgnored private var lazyReads: [DomainReadScheduler.Pipeline: Task<Void, Never>] = [:]
    private(set) var domainLoadRevision: UInt64 = 0
    @ObservationIgnored private var roomLookWrites = [String: UUID]()
    @ObservationIgnored private let lookAssets = LookAssetStore()
    @ObservationIgnored private var appCatalogRefresh = AppCatalogRefresh()
    /// Bumped each time a catalog read is published, so an app panel's
    /// post-mutation refresh knows a catalog begun after its action landed.
    @ObservationIgnored private var appCatalogPublishSerial: UInt64 = 0
    /// Account-settings slice 1: the account's Disconnect/Withdraw facts and
    /// the per-app page closure (observable: `appContentAuthority` reads it).
    @ObservationIgnored private let appManageMemory = AppManageMemory()
    private struct AppOnboardingAttempt {
        let id: UUID
        let app: AppDescriptor
        let legalURL: URL
        var slug: String { app.app }
        let accountGeneration: UInt64
        let disclosureVersion: Int64
        let knownSetupNotices: Set<AppBotSetupNotice>
        /// Forces `.consent` to be shown even when the server already recorded
        /// consent for this disclosure version (e.g., post-409 cutover restart).
        let requiresExplicitDisclosure: Bool
        /// Whether the person has agreed yet. A retry never goes past the
        /// disclosure on its own before they have.
        var gate: AppOnboardingGate
        var mode: AppStartPolicy.Mode = .linked
        var initiationID: NativeID?
        var providerIntakeStarted = false
        var legacyIntakeRefused = false
        var providerLink = ProviderIntakeLinkProgress()
        var providerIntakeSession: ProviderIntakeSession?
    }
    private struct BotAPIDirectStartAttempt {
        let id: UUID
        let app: AppDescriptor
        weak var session: LiveMatrixSession?
        let generation: UInt64
    }
    @ObservationIgnored private var appOnboardingAttempt: AppOnboardingAttempt?
    @ObservationIgnored private var activeBotAPIDirectStart: BotAPIDirectStartAttempt?
    @ObservationIgnored private var appOnboardingTask: Task<Void, Never>?
    @ObservationIgnored private var appCatalogRetryRefreshTask: Task<Void, Never>?
    /// Identifies the Bot API direct-start task that owns `appOnboardingTask`,
    /// so a superseded task never clears or reports over its replacement.
    @ObservationIgnored private var appOnboardingTaskID: UUID?
    @ObservationIgnored private var appLinkPresenter: AppLinkWebAuthPresenter?
    @ObservationIgnored private let providerRoomStarts = ProviderIntakeRoomStartJournal(
        file: URL.applicationSupportDirectory.appendingPathComponent("Atum/provider-intake-room-start.json")
    )
    @ObservationIgnored private var providerNoticeRefresh: Task<Void, Never>?
    private var providerNoticeHistory = ProviderIntakeNoticeHistory()
    @ObservationIgnored private var appAccountGeneration: UInt64 = 0
    @ObservationIgnored private var appAccountInstallationID: UUID?
    /// The last launch attempt, for the spaced foreground retry (W4 E3).
    @ObservationIgnored private var lastLaunchAttemptAt: Date?
    /// What the last failed launch showed (W4 E3); nil after a launch that
    /// opened a session.
    private(set) var launchFailureOutcome: MobileSessionContinuityPolicy.LaunchOutcome?
    /// W4 E3: automatic renewals back off after failures and stop when
    /// custody refuses (`MobileSessionContinuityPolicy.RenewalRetry`).
    @ObservationIgnored private var renewalRetry = MobileSessionContinuityPolicy.RenewalRetry()
    @ObservationIgnored private var lastRenewalResult = MobileSessionContinuityPolicy.RenewalResult.superseded
    /// Set on entering the background; the next activation is a return.
    @ObservationIgnored private var returningFromBackground = false
    @ObservationIgnored private var didFirstActivation = false
    @ObservationIgnored private var didRefreshDomainOnForegroundEntry = false
    @ObservationIgnored private var foregroundRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var sessionAccountDataTask: Task<Void, Never>?
    @ObservationIgnored private var sessionAccountDataRefreshed: (session: ObjectIdentifier, epoch: UInt64)?
    @ObservationIgnored private var scenePhaseToken: LiveScenePhaseRelay.Token?
    @ObservationIgnored private var willEnterForegroundToken: LiveScenePhaseRelay.Token?
    private(set) var activeAgentScreen: AgentScreen?

    private let marker: OIDCInstallationMarker
    private let recovery: MatrixRecoveryKeychain
    private let strandedArchive: StrandedSessionArchive
    private let recoverySavedStore = LiveRecoverySavedStore()
    @ObservationIgnored private let localSignOut: LocalSignOutCoordinator?
    private let usesLiveAccountCleanup: Bool
    typealias PhoneApprovalCleanup = @MainActor (String, PhoneApprovalSettingsModel?, String?, PhoneApprovalServer?)
        async -> PhoneApprovalSignOutResult
    @ObservationIgnored private let phoneApprovalCleanup: PhoneApprovalCleanup
    private let transport: MASHTTP
    @ObservationIgnored private var domainQuarantineReplayTask: Task<Void, Never>?
    @ObservationIgnored private var domainQuarantineRetryUntil: Date?
    @ObservationIgnored private var signInRetryUntil: Date?
    @ObservationIgnored private var revocationReplayTask: Task<Void, Never>?
    @ObservationIgnored private var revocationReplayRequested = false
    @ObservationIgnored private var archivedSDKRecoveryTask: Task<Void, Never>?
    @ObservationIgnored private let oidcRevocations: OIDCRevocationJournal?
    @ObservationIgnored private let sdkMatrixExchanges: MatrixSDKExchangeStore?
    @ObservationIgnored private weak var domainRefreshForClient: OIDCGrantRefresh?
    /// The vendored copy pack, read once for the roster's waiting line.
    private let copyCatalog: AtumCopy?
    private var clients: MASPublicClients?
    private var metadata: MASMetadata?
    private var context: Context? {
        didSet {
            let previousAccountID = oldValue?.runtime.ticket.session.userID
            let nextAccountID = context?.runtime.ticket.session.userID
            let accountChanged = previousAccountID != nextAccountID
            if accountChanged {
                cancelScheduledDomainReads()
                assistantReachabilityBinder.teardown()
                if widgetRouter.spaceScope.isCompany {
                    widgetRouter.selectSpace(.personal)
                }
                productRoomsMemo.reset()
                appBotCatalogMemo.reset()
                appBotCatalogCache = nil
                chatInfoCache = nil
                if let previousAccountID, let nextAccountID, previousAccountID != nextAccountID {
                    ModelNameMemory.clear(accountID: previousAccountID)
                }
                assistantProjections.retire()
                applePurchases.bind(accountID: nil, api: nil)
                if let domainClient, let accountID = nextAccountID {
                    assistantProjections.bindModelBootstrap(modelBootstrapStore)
                    configureModelBootstrapStore(client: domainClient, accountID: accountID)
                } else {
                    modelBootstrapStore.reset(clearDurableCache: false)
                }
            }
            if accountChanged || oldValue?.installation != context?.installation {
                betaFeatureState.endAccountScope()
                liveMatrix?.appleSources = nil
                appleSources.beginSignOut()
                appleSources.setFeatureEnabled(AppleSourcesFeatureFlag.isEnabled(betaFeatures: false))
                // The outgoing client cannot be paired with the new context.
                // publishSignedIn and the new domain client activate Work.
                resetMobileWorkStore()
                resetCompanyWorkForAccountSwitch()
                // Only a newly bound client may serve the next account.
                clearChatMemoryAccountScope()
                retireGoogleStores()
                workRelayPriorityStore.reset()
            }
        }
    }
    private var bootstrapTask: Task<Void, Never>?
    private var productTask: Task<Void, Never>?
    /// One placement request per sign-in product start (owner decision
    /// 2026-10-19: a new account's assistant runs in the cloud at sign-up,
    /// phone-first included). It never gates sign-in, and a failure is retried
    /// by the next sign-in.
    private var assistantPlacementTask: Task<Void, Never>?
    private var assistantLifecycleCapability: AgentLifecycleCapability?
    /// A refused source stays unavailable until product facts refresh.
    /// A transport failure remains retryable with the original request UUID.
    private var assistantTurnStopUnavailable = [NativeID: Set<AssistantTurnStopIntent.Target>]()
    private var assistantLifecycleStore: LiveAssistantLifecycleStore?
    @ObservationIgnored private var assistantLifecycleTask: Task<Void, Never>?
    /// Identifies an interactive begin/resume across suspension points. The
    /// token is process-local; the request UUID remains the sole durable state.
    @ObservationIgnored private var assistantLifecycleOperationToken: UUID?
    /// Bumped when the signed-in account or live session is replaced. A
    /// lifecycle begin/resume from an older generation can never publish a
    /// room or clear another account's retained UUID.
    @ObservationIgnored private var assistantLifecycleGeneration: UInt64 = 0
    private var isRefreshingProduct = false
    private(set) var domainRecoveryState = MobileDomainRecoveryState.temporarilyUnavailable
    private(set) var domainReauthenticationInProgress = false
    /// Non-UI purchase owner. API origin remains the client's fixed build origin.
    /// The account's catalogue selects Sandbox for allowlisted TestFlight/App Review users.
    @ObservationIgnored lazy var applePurchases = ApplePurchaseCoordinator(
        store: StoreKitPurchaseStore(), environment: .production,
        refreshWallet: { [weak self] in await self?.refreshApplePurchaseWallet() }
    )

    /// The one top-up entry's context (lane 4 ST-5): the pack sheet over
    /// `applePurchases`, with the fresh spendable balance.
    @ObservationIgnored lazy var protonTopUp = ProtonTopUpContext(
        purchases: applePurchases,
        balance: { [weak self] in self?.freshWalletAvailable },
        betaFeatures: { [weak self] in self?.betaFeatures == true },
        refreshBalance: { [weak self] force in await self?.ensureWalletLoaded(force: force) }
    )

    /// The ledger balance for purchase authorization, from a fresh wallet read only.
    var freshWalletAvailable: Int64? {
        walletRead.condition == .fresh ? walletRead.value?.balances.available : nil
    }

    func refreshApplePurchaseWallet() async {
        guard let client = domainClient else { return }
        let fence = domainReadScheduler.fence
        let request = beginWalletRefresh()
        domainReadScheduler.invalidate([.wallet])
        let result = await readWallet(using: client)
        guard request == walletRefreshGeneration, domainReadScheduler.isCurrent(fence),
              !signOutInProgress, !accountAccessFenced else { return }
        applyWalletRefresh(result, request: request, client: client)
        if case .success = result, case .signedIn = stage, !signOutInProgress,
           domainClient === client {
            domainReadScheduler.recordExternalSuccess(.wallet, at: .now)
        }
    }

    init(domainClient: NativeDomainClient? = nil,
         copyCatalog: AtumCopy? = try? AtumCopy(),
         appLanguage: String = "vi") {
        self.copyCatalog = copyCatalog
        self.appLanguage = appLanguage
        captureDefaults = .standard
        let marker = OIDCInstallationMarker()
        self.marker = marker
        recovery = MatrixRecoveryKeychain()
        strandedArchive = StrandedSessionArchive(marker: marker)
        transport = MASHTTP(observe: LiveAuthDiagnostics.transport)
        localSignOut = try? LocalSignOutCoordinator()
        usesLiveAccountCleanup = true
        phoneApprovalCleanup = PhoneApprovalLive.signOut
        oidcRevocations = OIDCRevocationJournal()
        sdkMatrixExchanges = MatrixSDKExchangeStore()
        let combinedSignIn = Bundle.main.object(forInfoDictionaryKey: "AtumCombinedSignIn") as? String == "YES"
        sdkMatrixLoginEnabled = combinedSignIn
        self.domainClient = domainClient
    }

    #if DEBUG
    struct AuthFixture {
        let transport: MASHTTP
        let reader: @MainActor (MASPublicClients, MASMetadata) -> MatrixSessionReader
        let stores: @MainActor (UUID, MASPublicClients, MASMetadata) -> (MatrixSessionKeychain, OIDCDomainKeychain)
        let signIn: @MainActor (MASPublicClients, MASMetadata) -> OIDCSignIn
        let prepare: @MainActor (MatrixCustodyTicket, MatrixSessionKeychain, MatrixSessionReader,
                                 () -> Void) async throws -> MatrixLiveRuntime
        let resume: @MainActor (MatrixCustodyTicket, MatrixSessionKeychain, MatrixSessionReader,
                                MatrixRecoveryOperationGate) async throws -> MatrixLiveRuntime
    }
    @ObservationIgnored private var authFixture: AuthFixture?
    @ObservationIgnored private var statusFixtureRetry: (() -> LiveAppStage)?
    typealias SDKMatrixLoginFixture = @MainActor (_ onCustodyOwnsGrant: () -> Void) async throws -> Never
    @ObservationIgnored private var sdkMatrixLoginFixture: SDKMatrixLoginFixture?
    typealias CombinedSDKGrantFixture = @MainActor (CombinedSDKAuthorization, MatrixSDKTokenCustody) async throws
        -> (MatrixSDKGrant, VerifiedCombinedSDKIdentity)
    @ObservationIgnored private var combinedSDKGrantFixture: CombinedSDKGrantFixture?
    typealias SDKMatrixRecoveryFixture = @MainActor (MatrixSDKExchangeStore.Pending, MatrixSDKTokenCustody) async throws -> OAuthExchangeRecovery
    @ObservationIgnored private var sdkMatrixRecoveryFixture: SDKMatrixRecoveryFixture?

    init(marker: OIDCInstallationMarker, recovery: MatrixRecoveryKeychain,
         localSignOut: LocalSignOutCoordinator?, strandedArchive: StrandedSessionArchive,
         authFixture: AuthFixture? = nil, oidcRevocations: OIDCRevocationJournal? = nil,
         sdkMatrixLoginPilot: Bool = false, sdkMatrixLoginFixture: SDKMatrixLoginFixture? = nil,
         combinedSDKGrantFixture: CombinedSDKGrantFixture? = nil,
         sdkMatrixExchanges: MatrixSDKExchangeStore? = nil, sdkMatrixRecoveryFixture: SDKMatrixRecoveryFixture? = nil,
         captureDefaults: UserDefaults = .standard,
         phoneApprovalCleanup: @escaping PhoneApprovalCleanup = { _, _, _, _ in
             PhoneApprovalSignOutResult(keysDeleted: true, revocationRecorded: false, serverRevoked: false,
                                        unresolvedAttempt: false, keysSuffice: true)
         }) {
        copyCatalog = try? AtumCopy()
        self.captureDefaults = captureDefaults
        self.marker = marker
        self.recovery = recovery
        self.strandedArchive = strandedArchive
        self.localSignOut = localSignOut
        usesLiveAccountCleanup = false
        self.phoneApprovalCleanup = phoneApprovalCleanup
        self.authFixture = authFixture
        self.oidcRevocations = oidcRevocations
        sdkMatrixLoginEnabled = sdkMatrixLoginPilot || sdkMatrixLoginFixture != nil
        self.sdkMatrixLoginFixture = sdkMatrixLoginFixture
        self.combinedSDKGrantFixture = combinedSDKGrantFixture
        self.sdkMatrixExchanges = sdkMatrixExchanges
        self.sdkMatrixRecoveryFixture = sdkMatrixRecoveryFixture
        transport = authFixture?.transport ?? MASHTTP(observe: LiveAuthDiagnostics.transport)
    }

    convenience init(statusFixture stage: LiveAppStage, expired: Bool = false) throws {
        let (marker, recovery, archive) = try StrandedSessionArchive.makeStatusFixture()
        self.init(marker: marker, recovery: recovery, localSignOut: nil, strandedArchive: archive)
        self.stage = stage
        launchFailureOutcome = expired ? .sessionExpired : .retryLaunch
        statusFixtureRetry = { stage }
    }

    convenience init(domainStatusRuntime: MatrixLiveRuntime, installation: OIDCInstallation,
                     sessionStore: MatrixSessionKeychain, domainStore: OIDCDomainKeychain,
                     marker: OIDCInstallationMarker, recovery: MatrixRecoveryKeychain,
                     localSignOut: LocalSignOutCoordinator, strandedArchive: StrandedSessionArchive,
                     phoneApprovalCleanup: @escaping PhoneApprovalCleanup) {
        self.init(marker: marker, recovery: recovery, localSignOut: localSignOut,
                  strandedArchive: strandedArchive, phoneApprovalCleanup: phoneApprovalCleanup)
        context = Context(installation: installation, sessionStore: sessionStore,
                          domainStore: domainStore, runtime: domainStatusRuntime, domainRefresh: nil)
        stage = .domainRequired(.domainUnavailable)
    }

    func installTestCaptureController(_ controller: CaptureController) {
        captureController = controller
    }

    func setStageForTesting(_ newStage: LiveAppStage) {
        stage = newStage
    }

    func endStrandedSessionForTesting() async {
        await endStrandedSession()
    }
    #endif

    /// Directory-proven bare handles. Observation tracks reads through handle(for:)
    /// and ownHandle, including asynchronous backfill after a search has returned.
    private(set) var knownHandles = [String: String]()
    var ownHandle: String? {
        guard case let .signedIn(account) = stage else { return nil }
        return knownHandles[account.matrixUserID]
    }
    func handle(for userID: String) -> String? { knownHandles[userID] }

    /// REQ-CONTACT-MANAGEMENT-01: the account's personal contacts
    /// (`atum.contacts/1`). Owner-private, Personal mode only; it never reads
    /// the device address book and is wiped with the account.
    @ObservationIgnored let personalContacts = PersonalContactsStore()
    /// The store's state as the shell's entry points see it (observable).
    private(set) var personalContactsStatus: PersonalContactsStoreStatus = .idle
    /// The Contacts service has answered this account with something other
    /// than "off" (`PersonalContactsStore.hasConfirmedAvailability`); a
    /// transport failure before any answer never sets it (fail closed).
    private(set) var personalContactsAvailabilityConfirmed = false
    @ObservationIgnored private var personalContactsClient: NativeDomainClient?

    /// Home, Start chat and a person chat's info show Contacts only after the
    /// account has answered and Contacts is not off (`404 not_found`).
    var personalContactsEntryVisible: Bool {
        PersonalContactsListProjection.entryVisible(status: personalContactsStatus,
                                                    availabilityConfirmed: personalContactsAvailabilityConfirmed)
    }

    @ObservationIgnored private lazy var handleStore: VerifiedHandleStore = {
        let store = VerifiedHandleStore()
        store.onChange = { [weak self] in self?.knownHandles = $0 }
        return store
    }()

    /// Settings › Account › Public handle: per account, the ordered lane for
    /// `current` reads and claims/renames, and the confirmed change kept on
    /// disk until its answer is known. It outlives every editor.
    @ObservationIgnored let handleChanges = AccountHandleChanges()
    /// Settings' photo writes, one after another per account, so an earlier
    /// upload can never land after (and undo) a later removal or upload.
    @ObservationIgnored private let profilePhotoLane = AccountWriteLane()

    /// A UI task can request visible identities and repeat after the refresh interval.
    /// This never waits for the network or changes discovery/roster readiness.
    func requestHandles(for userIDs: [String]) { handleStore.requestHandles(for: userIDs) }
    func loadOwnHandle() async { await handleStore.loadOwnHandle() }

    private func configureHandleDirectory() {
        guard let client = domainClient, let owner = context?.runtime.ticket.session.userID else {
            handleStore.setDirectory(current: nil, contacts: nil)
            return
        }
        handleStore.bind(owner: owner)
        handleStore.setDirectory(current: { try await client.aliasCurrent() },
                                 contacts: { try await client.aliasContacts($0) })
        Task { @MainActor [weak self] in await self?.loadOwnHandle() }
    }

    /// Binds the contacts store to this account and its domain client (a new
    /// account wipes it; a renewed client keeps the book). Reads go through
    /// `refreshPersonalContactsQuietly`: launch never waits on them, a `404`
    /// hides every entry point, and a failed read keeps them (the list says so).
    private func configurePersonalContacts() {
        personalContacts.onChange = { [weak self] state in self?.personalContactsDidChange(state) }
        guard let client = domainClient, let owner = context?.runtime.ticket.session.userID else {
            personalContactsClient = nil
            personalContacts.setAPI(nil)
            return
        }
        guard personalContacts.owner != owner || personalContactsClient !== client else { return }
        personalContactsClient = client
        personalContacts.bind(owner: owner, api: client)
        personalContactsDidChange(personalContacts.state)
    }

    /// Sign-in, a new domain client, launch, pull to refresh and every
    /// foreground return: bind if needed, then one background read (the
    /// store joins a read already in flight).
    func refreshPersonalContactsQuietly() {
        configurePersonalContacts()
        guard let owner = personalContacts.owner else { return }
        // Fenced on the account scope and owner it was asked for: a read that
        // starts after sign-out or a switch never runs (the store also drops
        // a late answer from a retired binding).
        let generation = accountScopeGeneration
        Task { @MainActor [weak self] in
            guard let self, self.accountScopeGeneration == generation,
                  self.personalContacts.owner == owner else { return }
            await self.personalContacts.refresh()
        }
    }

    private func personalContactsDidChange(_ state: PersonalContactsStore.State) {
        personalContactsStatus = PersonalContactsEditing.status(state)
        personalContactsAvailabilityConfirmed = personalContacts.hasConfirmedAvailability
    }

    private var domainClient: NativeDomainClient? {
        didSet {
            let replaced: Bool
            switch (oldValue, domainClient) {
            case (nil, nil): replaced = false
            case let (old?, new?): replaced = old !== new
            default: replaced = true
            }
            guard replaced else { return }
            cancelScheduledDomainReads()
            nativeDisplay.cancelDomainReads()
            retireWorkModelPickers()
            assistantProjections.retire()
            assistantProjections.bindModelBootstrap(modelBootstrapStore)
            if let domainClient, let accountID = context?.runtime.ticket.session.userID {
                configureModelBootstrapStore(client: domainClient, accountID: accountID)
            } else {
                modelBootstrapStore.reset(clearDurableCache: false)
            }
            bindNativeDisplayReaders()
            configureHandleDirectory()
            resetMobileWorkStore()
            refreshPersonalContactsQuietly()
            syncCompanyPeopleRoles()
            rebindPhoneApprovals()
            rebindGoogleStores()
            rebindMobileWorkStore()
            rebindWorkRelayPriorityStore()
            resetCompanyWorkForAccountSwitch()
            syncCompanyWork(probeCapabilities: true)
            applePurchases.bind(accountID: context?.runtime.ticket.session.userID, api: domainClient)
            syncChatMemoryScope(clientReplaced: true)
            // W4 M3b: another owner (or none) wipes reach state; the same owner
            // on a renewed client keeps snapshots and retires in-flight reads.
            assistantReachabilityBinder.accountChanged(owner: context?.runtime.ticket.session.userID,
                                                       client: domainClient)
            assistantTurnStopUnavailable.removeAll()
            modelOffers.removeAll()
            modelDestinations.removeAll()
            officialAccountsClientGeneration &+= 1
            officialAccountsCadence.activate(nil)
            if let accountID = context?.runtime.ticket.session.userID {
                officialAccountsCadence.activate(.init(
                    accountID: accountID,
                    generation: officialAccountsClientGeneration
                ))
            }
        }
    }
    @ObservationIgnored private var modelOffers = [NativeID: ManagedModelPickerState<ManagedModelSnapshot>]()
    @ObservationIgnored private var modelDestinations = [NativeID: ManagedModelPickerState<ManagedModelDestinationSnapshot>]()
    @ObservationIgnored private let workModelPickers = NSHashTable<PhoneModelPickerWorkSelection>.weakObjects()
    private let modelBootstrapStore = LiveModelBootstrapStore(
        accountWarmTTL: DomainReadScheduler.Policy.default.tier1TTL
    )
    /// REQ-AGENT-INCOGNITO-01: account-scoped "Pause memory for this chat" store
    /// backed by the active `NativeDomainClient`. Cleared on every sign-out,
    /// teardown, and account switch so cross-account state can never bleed.
    @ObservationIgnored private let chatMemoryBridge = ChatMemoryDomainBridge()
    @ObservationIgnored private(set) lazy var chatMemoryStore = ChatMemoryStore(client: chatMemoryBridge)
    /// REQ-VOICE-RETRY-LOST-ACK-01: the composer voice-send journal, keyed by
    /// account, room and draft. Every sign-out removes the account's entries.
    @ObservationIgnored private(set) lazy var voiceNoteSendJournal: VoiceNoteSendJournal = {
        let journal = VoiceNoteSendJournal()
        journal.pruneExpired(now: Date())
        return journal
    }()
    @ObservationIgnored private var chatMemoryControllers = [ChatMemoryRoomKey: ChatMemoryRoomController]()

    private func syncChatMemoryScope(clientReplaced: Bool = false) {
        guard !signOutInProgress,
              let accountID = context?.runtime.ticket.session.userID,
              !accountID.isEmpty else {
            clearChatMemoryAccountScope()
            return
        }
        if chatMemoryStore.activeAccountID != accountID {
            clearChatMemoryAccountScope()
            guard domainClient != nil else { return }
            chatMemoryStore.beginAccountScope(accountID)
        } else if clientReplaced {
            chatMemoryStore.invalidateTransport()
            chatMemoryControllers.removeAll()
        }
        chatMemoryBridge.bind(domainClient: domainClient)
    }

    private func clearChatMemoryAccountScope() {
        chatMemoryBridge.bind(domainClient: nil)
        chatMemoryStore.clearAccountScope()
        chatMemoryControllers.removeAll()
    }

    private func refreshChatMemoryIfBound() async -> Bool {
        guard !Task.isCancelled, chatMemoryStore.activeAccountID != nil, chatMemoryBridge.isBound else { return false }
        guard chatMemoryStore.needsListRefresh else { return true }
        if case .success = await chatMemoryStore.refreshAll() { return true }
        return false
    }

    func reauthenticateChatMemory() {
        Task {
            if stage == .recoveryRequired {
                await signInAgain()
            } else {
                await reauthenticateDomain()
            }
        }
    }

    /// REQ-AGENT-DEFAULT-REACHABILITY-01 W4 M3b: the owner's assistant reach,
    /// access policy, blocks and outside visitors. One store, bound lazily to
    /// one of the owner's own active assistants at a time, wiped on sign-out,
    /// revocation and account switch (`invalidateAppAccount`, `domainClient`).
    @ObservationIgnored let assistantReachabilityBinder = AssistantReachabilityBinder()

    /// The owner's own active assistant in a Personal room: never a person,
    /// group, app, Team Space room or conversation, Chief of Staff or Notes.
    func assistantReachabilityContext(roomID: String) -> AssistantReachabilityContext? {
        guard let principal = reachAssistantPrincipal(roomID: roomID) else { return nil }
        return assistantReachabilityContext(principal: principal, roomID: roomID)
    }

    private func reachAssistantPrincipal(roomID: String) -> NativeID? {
        guard !signOutInProgress, let conversation, conversation.roomID == roomID,
              conversation.ownUserID == context?.runtime.ticket.session.userID,
              conversation.kind == .assistant, conversation.admitsWorkConsent,
              companyWorkspace.personalChatRestoreClassification(roomID) == .personal,
              presentationBotDMClaim(roomID: roomID) != .claimed,
              let room = liveMatrix?.rooms.first(where: { $0.roomID == roomID }),
              room.hasCreateState, !TeamSpaceRoomType.isClaimed(room.roomType) else { return nil }
        return agentForRoom(roomID).flatMap(AssistantReachabilityContract.routePrincipal(for:))
    }

    /// The owner's primary (default) assistant, for Block / Unblock on a
    /// saved person's card.
    func primaryAssistantReachabilityContext() -> AssistantReachabilityContext? {
        guard !signOutInProgress,
              let agent = agentsRead.value?.agents.first(where: { $0.isDefault }),
              let principal = AssistantReachabilityContract.routePrincipal(for: agent)
        else { return nil }
        return assistantReachabilityContext(principal: principal)
    }

    private func assistantReachabilityContext(principal: NativeID, roomID: String? = nil) -> AssistantReachabilityContext? {
        guard let client = domainClient, let session = liveMatrix, let owner = context?.runtime.ticket.session.userID,
              !owner.isEmpty else { return nil }
        let generation = accountScopeGeneration
        let binder = assistantReachabilityBinder
        // Same account scope, client and owner, and the assistant is still
        // one of the owner's active assistants.
        let accountCurrent: @MainActor () -> Bool = { [weak self, weak session] in
            guard let self, !self.signOutInProgress, self.accountScopeGeneration == generation,
                  self.domainClient === client, self.context?.runtime.ticket.session.userID == owner else {
                return false
            }
            guard let session, self.liveMatrix === session else { return false }
            if let roomID { return self.reachAssistantPrincipal(roomID: roomID) == principal }
            return self.agentsRead.value?.agents.contains { $0.principal == principal && $0.isDefault && $0.status == .active } == true
        }
        return AssistantReachabilityContext(
            store: binder.store,
            assistantID: principal,
            accountGeneration: generation,
            clientID: ObjectIdentifier(client),
            sessionID: ObjectIdentifier(session),
            activate: {
                guard accountCurrent() else { return false }
                let bound = binder.activate(owner: owner, assistantID: principal, client: client)
                if bound { binder.store.setSafetyHandler(LiveAssistantSafetyHandler(session: session, isCurrent: accountCurrent)) }
                return bound
            },
            // Eligibility is checked before the first activation, when the store has no owner.
            isCurrent: accountCurrent,
            bound: { accountCurrent() && binder.isBound(owner: owner, assistantID: principal, client: client) })
    }

    /// REQ-AGENT-INCOGNITO-01: personal assistant room controller bound strictly
    /// to `(accountID, canonicalRoomID)`. Returns `nil` for human DMs, groups,
    /// app bots, company channels/conversations, Chief of Staff, and Notes rooms.
    func chatMemoryContext(roomID: String) -> ChatMemoryScreenContext? {
        guard !signOutInProgress,
              let accountID = context?.runtime.ticket.session.userID,
              !accountID.isEmpty,
              chatMemoryStore.activeAccountID == accountID,
              domainClient != nil || chatMemoryStore.requiresProtectedSendAuthorization(roomID: roomID),
              ChatMemoryContract.isCanonicalRoomID(roomID),
              admitsWorkConsent(roomID: roomID),
              let store = conversation,
              store.ownUserID == accountID,
              store.roomID == roomID,
              store.kind == .assistant,
              store.admitsWorkConsent else {
            return nil
        }
        let key = ChatMemoryRoomKey(accountID: accountID, roomID: roomID)
        let controller: ChatMemoryRoomController
        if let existing = chatMemoryControllers[key] {
            controller = existing
        } else {
            let created = ChatMemoryRoomController(store: chatMemoryStore, accountID: accountID, roomID: roomID)
            chatMemoryControllers[key] = created
            controller = created
        }
        return ChatMemoryScreenContext(controller: controller, isCurrent: { [weak self, weak store] in
            guard let self, let store, !self.signOutInProgress, self.conversation === store,
                  store.admitsWorkConsent, self.admitsWorkConsent(roomID: roomID),
                  self.presentationBotDMClaim(roomID: roomID) != .claimed else { return false }
            return controller.isBound
        }) { [weak self] in
            self?.reauthenticateChatMemory()
        }
    }
    /// REQ-NF4B-COMPANION-BRIDGES-01: whether this account has a Mac linked,
    /// from the shared, account-scoped bootstrap store (`.unknown` until a
    /// complete, verified read or while offline; `.unknown` again after
    /// sign-out or a switch; `.paired` always wins).
    var macPairingPresence: MacPairingPresence {
        modelBootstrapStore.macPairingPresence(isOffline: accountConnection != .ready)
    }
    private let assistantProjections = LiveAssistantProjections()

    private func configureModelBootstrapStore(client: NativeDomainClient, accountID: String) {
        let generation = accountScopeGeneration
        let accountCurrent: NativeDispatchGate = { [weak self] in
            guard let self else { return false }
            return self.accountScopeGeneration == generation
                && self.domainClient === client
                && self.context?.runtime.ticket.session.userID == accountID
        }
        let transport = ModelBootstrapTransport(
            readOffer: { [weak self] principal in
                guard let self, accountCurrent() else { return .unavailable }
                return await self.readAssistantModels(for: principal, client: client, isCurrent: accountCurrent)
            },
            readDestination: { [weak self] principal in
                guard let self, accountCurrent() else { return .unavailable }
                return await self.readAssistantModelDestinations(for: principal, client: client,
                                                                 isCurrent: accountCurrent)
            },
            readWorkSelection: { principal, isCurrent in
                try await client.workSelection(agentPrincipal: principal, isCurrent: isCurrent)
            },
            readWorkEligibility: { principal, isCurrent in
                try await client.workPlanEligibility(agentPrincipal: principal, isCurrent: isCurrent)
            },
            readWorkMachines: { plan, isCurrent in
                try await client.workPlanMachines(plan: plan, isCurrent: isCurrent)
            },
            writeWorkSelection: { [weak self] targetPrincipal, selection, revision, isCurrent in
                guard let self, await self.aiConsentFreshAnswer() == .allowed, isCurrent() else {
                    throw NativeDomainClientFailure.cancelled
                }
                let consentRevision = self.aiConsentRevision
                return try await client.setWorkSelection(
                    agentPrincipal: targetPrincipal, selection: selection,
                    expectedRevision: revision,
                    isCurrent: { [weak self] in
                        guard let self else { return false }
                        return isCurrent()
                            && self.aiConsentRevision == consentRevision
                            && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
                    }
                )
            },
            readAccount: {
                PhoneSubscriptionAccountReads(
                    chatGPT: { try await client.chatGPTRelayStatus() },
                    openCodeGo: { try await client.providerConnectionsStatus() },
                    accountConnections: { try await client.accountConnections() },
                    isCurrent: accountCurrent
                )
            },
            fetchBootstrap: { principals, includeAccount, sinceRevision, etag, isCurrent in
                try await client.agentModelBootstrap(
                    principals: principals,
                    includeAccount: includeAccount,
                    sinceRevision: sinceRevision,
                    etag: etag,
                    isCurrent: isCurrent
                )
            }
        )
        modelBootstrapStore.bind(
            accountID: accountID,
            transport: transport,
            allowsWorkReads: { [weak self] in
                guard let self else { return false }
                return AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
            },
            onWorkSelectionSaved: { [weak self] targetPrincipal, reconciled, saveGate in
                guard let self, accountCurrent(), saveGate(),
                      AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent),
                      let roomID = self.liveMatrix?.rooms.first(where: {
                          self.agentForRoom($0.roomID)?.principal == targetPrincipal
                      })?.roomID else { return }
                let consentRevision = self.aiConsentRevision
                let liveFence: NativeDispatchGate = { [weak self] in
                    guard let self else { return false }
                    return accountCurrent()
                        && saveGate()
                        && self.aiConsentRevision == consentRevision
                        && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
                }
                self.refreshAssistantPlaceAfterChange(
                    roomID: roomID, client: client, principal: targetPrincipal,
                    update: .work(reconciled), extraFence: liveFence
                )
            },
            isCurrent: accountCurrent
        )
    }

    private func retireWorkModelPickers() {
        for picker in workModelPickers.allObjects { picker.retire() }
        workModelPickers.removeAllObjects()
    }

    private func modelOfferState(for principal: NativeID) -> ManagedModelPickerState<ManagedModelSnapshot> {
        if let state = modelOffers[principal] { return state }
        let state = ManagedModelPickerState<ManagedModelSnapshot>(revision: \.revision)
        modelOffers[principal] = state
        return state
    }

    private func modelDestinationState(for principal: NativeID) -> ManagedModelPickerState<ManagedModelDestinationSnapshot> {
        if let state = modelDestinations[principal] { return state }
        let state = ManagedModelPickerState<ManagedModelDestinationSnapshot>(revision: \.revision)
        modelDestinations[principal] = state
        return state
    }

    private func modelPickerScope(client: NativeDomainClient, roomID: String, principal: NativeID) -> NativeDispatchGate {
        let generation = accountScopeGeneration
        return { [weak self] in
            self?.accountScopeGeneration == generation && self?.domainClient === client
                && self?.agentForRoom(roomID)?.principal == principal
        }
    }

    /// A38: the per-account acknowledged zone for the roster read, and the
    /// one system-time-zone observer, which reuses the foreground refresh.
    @ObservationIgnored private let ownerTimeZone = OwnerTimeZoneBookkeeper()
    @ObservationIgnored private var timeZoneObserver: OwnerTimeZoneChangeObserver?
    private var agentsRead = NativeRead<AgentsResponse>()
    private var appsRead = NativeRead<AppCatalogResponse>()
    let storeCommerce = LiveStoreCommerce()
    private var storeCatalogRead = NativeRead<StoreCatalogResponse>()
    private var walletRead = NativeRead<WalletResponse>()
    @ObservationIgnored private var walletRefreshGeneration = 0
    private var routineSnapshots = [NativeID: AgentRoutinesSnapshot]()
    private var lastLoggedRecoveryState: String?
    private var hiddenRooms = MobileHiddenRoomLedger()
    private var homeHoldExpired = false
    @ObservationIgnored private var homeHoldTask: Task<Void, Never>?
    /// The last complete chat list from disk, painted before the room list
    /// and the catalog reads answer. Presentation only; it never opens a
    /// room or performs a room action on its own.
    private var savedChatList: [ChatListSnapshot.Room]?
    var cachedChatList: [ChatListSnapshot.Room] {
        guard !signOutInProgress, !rosterAccessWithdrawn else { return [] }
        return eligibleRosterSnapshot(savedChatList ?? [])
    }
    private(set) var chatListSnapshotScope: ChatListSnapshotSession.Scope?
    @ObservationIgnored private let chatListSnapshots = ChatListSnapshotSession()
    @ObservationIgnored private var personalChatRestoreSession = PersonalChatRestoreSession()
    private var preparedChatRestore: UUID?
    @ObservationIgnored private var conversationAttachTask: Task<Void, Never>?
    @ObservationIgnored private weak var conversationAttachSession: LiveMatrixSession?
    @ObservationIgnored private var conversationAttachEpoch: UInt64?
    private var assistantRoster = MobileAssistantRoster()
    private var retiredAssistantRoomIDs = Set<String>()
    @ObservationIgnored private var retiredCaptureRoomCache = RetiredCaptureRoomCache()
    @ObservationIgnored private var retiredCaptureProbeTask: Task<Void, Never>?
    @ObservationIgnored private var retiredCaptureProbeToken: UInt64 = 0
    @ObservationIgnored private var retiredCaptureProbeSessionID: ObjectIdentifier?
    @ObservationIgnored private var lastAuthoritativeHome: HomePresentation?
    private(set) var retiredCaptureRoomIDs = Set<String>()
    private var departedAssistantIDs = Set<String>()
    private var rosterAccessWithdrawn = false
    private var hiddenRoomStore: LiveHiddenRoomStore?
    /// Plug-and-Play A5 `I-a5`: every bot ID this account's catalog has ever
    /// named, per `(account, homeserver)`. Protection only: it turns a
    /// Delete chat into a hide and is never used to route, create or grant.
    @ObservationIgnored private var botIdentityCache: BotIdentityCache?
    @ObservationIgnored private let botIdentityCacheStore = BotIdentityCacheStore()
    @ObservationIgnored private var loggedAgentRoomChoices = [String: String]()
    /// Room creation retry gates, app-bot chat memory and invite-join
    /// attempts for the signed-in account. Cleared together when a product
    /// session begins and on every local sign-out path.
    @ObservationIgnored private let roomCreation = RoomCreationSessionState()
    private var suppressedInvitationIDs = Set<String>()
    private var invitationDeclinesAwaitingReplacement = Set<String>()
    /// Verified invite-decline attempts in this session (roomID -> blocked
    /// inviterID if any), so a retry after a partial failure succeeds
    /// idempotently even if sync already removed the invite row.
    @ObservationIgnored private var inviteDeclineRetryInviters = [String: String?]()
    private var pendingRoomMutations = [RoomMutationKey: PendingRoomMutation]()
    @ObservationIgnored private var nextRoomMutationGeneration: UInt64 = 0
    @ObservationIgnored private var roomPublicationRevision: UInt64 = 0
    @ObservationIgnored private var roomMutationQueue = RoomMutationQueue<RoomMutationKey>()
    @ObservationIgnored private var pushConsidered = false
    /// S3: the phone's in-memory pusher identity; removed on sign-out and on
    /// token rotation. Never persisted, never logged.
    @ObservationIgnored private let push = MobilePushCoordinator()
    /// The one in-flight runtime renewal; every caller joins it.
    private let matrixRenewal = MobileSingleFlight()
    @ObservationIgnored private var lastRenewalAttemptAt: Date?
    @ObservationIgnored private var isSceneActive = false
    @ObservationIgnored private let shareIntake = ShareIntake()
    /// REL-B2: the per-account third-party AI choice. The account's copy is
    /// Matrix account data (`AIProviderConsentRecord.accountDataType`); this
    /// store is the device's cache of it. `aiConsentRevision` makes a write
    /// observable.
    @ObservationIgnored private let aiConsentStore = AIProviderConsentStore()
    private var aiConsentRevision: UInt64 = 0 {
        // REQ-APPLE-INTEGRATIONS-01 (Sol R1 P1 #1): a withdrawal reaches the
        // Apple write fence synchronously, before any awaited save.
        didSet { appleSources.aiConsentDidChange() }
    }
    /// The account whose account-data copy has been read this session (or
    /// whose read gave up), so the post-sign-in question can ask.
    private var aiConsentSettledAccount: String?
    /// One account read at a time; later callers share it. Its value is
    /// whether the homeserver's copy was read (R19 consent round 2: every
    /// assistant handoff reads it fresh, `aiConsentFreshAnswer`).
    @ObservationIgnored private var aiConsentSyncTask: Task<Bool, Never>?
    /// F4: open chats (main and focused threads) whose sends meet the fence,
    /// asked again when the answer, a member list or the agent roster
    /// changes.
    @ObservationIgnored private let aiConsentStores = NSHashTable<LiveConversationStore>.weakObjects()
    @ObservationIgnored private var aiConsentInputsTask: Task<Void, Never>?
    /// F6: reply targets of items refused or held after their chat closed,
    /// for the room's next composer (text goes to `drafts`, media to
    /// `mediaDrafts`).
    @ObservationIgnored private var unsentReplies = [String: String]()
    @ObservationIgnored private var keepAliveTask: Task<Void, Never>?
    @ObservationIgnored private var keepAliveSleep: Task<Void, Error>?
    @ObservationIgnored private var keepAliveGeneration: UInt64 = 0
    private let pushPromptStore = LivePushPromptStore()
    /// Team Space (B19 S4): the company directory, channels, members and the
    /// leave journal. It holds no authority; every action re-reads the
    /// platform and every 1.1 shape is refused rather than widened.
    private(set) var companyWorkspace = CompanyWorkspaceModel()
    /// Personal Drive uses the account bearer and its own cache. Company files
    /// remain exclusively in the company authority flow.
    private(set) var drive = DriveFeatureModel()
    @ObservationIgnored private var driveSession: LiveDriveSession?
    /// The rooms of a company the person just left; the root pops the open
    /// chat when it is one of them.
    private(set) var companyLeftRooms = Set<String>()
    private(set) var companyLeftToken: UInt64 = 0
    private(set) var accountScopeGeneration: UInt64 = 0
    /// The Matrix account the current scope belongs to; nil with none. Read
    /// it when `accountScopeGeneration` changes.
    var accountScopeID: String? { companyAccountID }
    @ObservationIgnored private var companyConfigured = false
    @ObservationIgnored private var companyAccountID: String?

    private enum RoomMutationKind: Hashable {
        case unread
        case pinned
        case muted
        case lowPriority
    }

    private struct RoomMutationKey: Hashable {
        let roomID: String
        let kind: RoomMutationKind
    }

    private struct Context {
        let installation: OIDCInstallation
        let sessionStore: MatrixSessionKeychain
        let domainStore: OIDCDomainKeychain
        let runtime: MatrixLiveRuntime
        let domainRefresh: OIDCGrantRefresh?
        var combinedAccount: OIDCRestoredAccount? = nil
    }

    private final class LiveDriveSession {
        let generation: UUID
        let account: OIDCRestoredAccount
        let cache: DriveCache
        let store: OIDCDriveKeychain
        var legacyGrantCleaned = false
        var domainClient: NativeDomainClient?
        var client: DriveClient?
        var activationFlight: Task<LiveDriveAccess, Never>?

        init(generation: UUID, account: OIDCRestoredAccount, cache: DriveCache,
             store: OIDCDriveKeychain) {
            self.generation = generation
            self.account = account
            self.cache = cache
            self.store = store
        }
    }

    /// The shell's rooms. The Store is not part of it (S2a): a view that
    /// draws the Store calls `storePresentation(rooms:)` in its own body, so
    /// the catalog, wallet and app reads are tracked, and the shelf is built,
    /// only while such a view is mounted.
    func presentation() -> LiveProductPresentation {
        let rows = cachedProductRooms()
        return LiveProductPresentation(
            rooms: LiveProductRoomList(availability: roomAvailability(rows: rows),
                                       rooms: rows),
            notificationPrompt: notificationPromptVisible
        )
    }

    /// W4 E3: the account offers the quiet recovery row (its key backup is
    /// not open on this phone, and old history can open here at all).
    var offersHistoryRecovery: Bool {
        matrixRecoverySnapshot?.recovery == .available
            && context?.runtime.oldHistoryUnavailable != true
    }

    /// The platform-named Founder, never a name or avatar heuristic.
    var founderUserID: String? { officialAccountsRead.value?.founder?.userID }

    var founderHandle: String? { officialAccountsRead.value?.founderHandle }

    var founderRoster: OfficialFounderRoster? { officialAccountsRead.value?.founderRoster }

    /// The Founder's own account has no Founder row, no automatic creation and
    /// no Contact us entry.
    var isFounderAccount: Bool {
        guard let founderUserID else { return false }
        return founderUserID == context?.runtime.ticket.session.userID
    }

    /// Contact us exists only for another person's account while the platform
    /// names a Founder. The server answer is the whole authority.
    var founderContactAvailable: Bool {
        guard founderUserID != nil, !isFounderAccount, let matrix = liveMatrix else {
            return false
        }
        return FirstRunMarkerReadiness.canRead(sessionReady: matrix.isReady,
                                               completedInitialSync: matrix.hasCompletedInitialSync)
    }

    /// The local Founder words from the pinned copy bundle. Missing copy keeps
    /// a safe English fallback; no invented disclosure or encryption claim.
    private var founderName: String {
        founderText("src.matrix.founder.founder-copy.FOUNDER_COPY.name", fallback: "Founder")
    }

    private var founderSubtitle: String {
        founderText("src.matrix.founder.founder-copy.FOUNDER_COPY.subtitle",
                    fallback: "Atum founder")
    }

    var founderContactTitle: String {
        founderText("src.matrix.founder.founder-copy.FOUNDER_COPY.contactTitle",
                    fallback: "Contact us")
    }

    /// The Founder draft's words and its one row. Present only while the platform offers the
    /// Founder and this account has no chat: opening it is a local act, the first message makes
    /// the room (Element's create-the-DM-on-first-message).
    struct FounderDraftPresentation: Equatable {
        let name: String
        let subtitle: String
        let intro: String
        let unready: String
    }

    var founderDraftPresentation: FounderDraftPresentation? {
        guard founderDraftAvailable else { return nil }
        return FounderDraftPresentation(
            name: founderName,
            subtitle: founderSubtitle,
            intro: founderText("src.matrix.founder.founder-copy.FOUNDER_COPY.intro",
                               fallback: "Questions, ideas or problems? Message me here. I usually reply within a day."),
            unready: founderText("src.matrix.founder.founder-copy.FOUNDER_COPY.unready",
                                 fallback: "Founder can't receive messages yet. Nothing was sent; try again in a little while.")
        )
    }

    /// The Home row for the draft. Its row ID is not a room ID, so nothing can open, join,
    /// mute or pin it; tapping it presents the local draft.
    var founderDraftRow: LiveProductRoom? {
        guard let presentation = founderDraftPresentation else { return nil }
        return LiveProductRoom(
            id: MobileFounderPolicy.draftRowID,
            kind: .people,
            title: presentation.name,
            detail: presentation.subtitle,
            previewContent: .text(presentation.subtitle),
            avatar: .monogram(LiveProductAvatar.fallbackMonogram(for: presentation.name)),
            appVerification: .official,
            isFounder: true
        )
    }

    /// One creation shared by every send tapped while it runs; a failed attempt can be tried
    /// again, a made chat is kept.
    @ObservationIgnored private lazy var founderDraftOpen = MobileFounderPolicy.DraftOpen { [weak self] in
        await self?.contactFounder()
    }

    /// The draft's first send: its room (made here or found on another device), never a second.
    func openFounderDraftRoom() async -> String? {
        await founderDraftOpen.room()
    }

    /// Puts the person's first message into the chat that just opened for it. A chat opened
    /// in the gap (another row, a notification) is a different room and never receives it.
    @discardableResult
    func sendInOpenConversation(_ body: String, roomID: String) -> Bool {
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty,
              let conversation,
              MobileFounderPolicy.draftSendAllowed(roomID: roomID,
                                                   conversationRoomID: conversation.roomID) else {
            return false
        }
        conversation.draft = text
        conversation.send()
        return true
    }

    /// The empty-chat card exists only for the one room bound from this
    /// account's marker to the platform-named Founder. It is not inferred
    /// from the room's display name, handle or avatar.
    func founderIntroPresentation(roomID: String) -> FounderIntroPresentation? {
        guard let founderUserID,
              let room = liveMatrix?.rooms.first(where: { $0.roomID == roomID }),
              room.memberCount <= 2,
              room.memberUserIDs.isEmpty || room.memberUserIDs.contains(founderUserID) else {
            return nil
        }
        return FounderIntroPresentation.exactRoom(
            roomID: roomID,
            founderRoomID: founderRoomID,
            isFounderAccount: isFounderAccount,
            name: founderName,
            subtitle: founderSubtitle,
            intro: founderText("src.matrix.founder.founder-copy.FOUNDER_COPY.intro",
                               fallback: "Questions, ideas or problems? Message me here. I usually reply within a day.")
        )
    }

    private func founderText(_ key: String, fallback: String) -> String {
        guard let copyCatalog else { return fallback }
        let locale = copyCatalog.locales.contains(appLanguage) ? appLanguage : "en"
        return (try? copyCatalog.text(key, locale: locale)) ?? fallback
    }

    /// B30: the quiet `wifi.slash` glyph in the chat's navigation bar while
    /// sync is offline or in error (`SessionLifecycle`), and while a session
    /// that failed is suspended and kept on screen (W4 E3) until a renewal
    /// brings it back. Never during the second or two of a renewal.
    var showsConnectionGlyph: Bool {
        guard case .signedIn = stage, let liveMatrix else { return false }
        if let lifecycle = liveMatrix.lifecycle { return lifecycle.showsConnectionGlyph }
        return liveMatrix.error != nil && !isRenewingMatrixSession
    }

    /// How this phone is connected, for Settings > This iPhone. It follows the
    /// same session lifecycle as the quiet offline glyph, so the two never
    /// disagree; before sync has started it is "connecting".
    var accountConnection: AccountConnectionState {
        guard case .signedIn = stage, let liveMatrix else { return .connecting }
        if let lifecycle = liveMatrix.lifecycle {
            switch lifecycle.syncState {
            case .running: return .ready
            case .offline: return .offline
            case .error: return .error
            case .idle, .terminated: return .connecting
            }
        }
        switch liveMatrix.error {
        case nil: return liveMatrix.isReady ? .ready : .connecting
        case .offline?: return .offline
        case _?: return isRenewingMatrixSession ? .connecting : .error
        }
    }

    func avatarThumbnail(uri: String, pixelSide: Int) async -> Data? {
        guard let liveMatrix else { return nil }
        return await liveMatrix.avatarThumbnail(uri: uri, pixelSide: pixelSide)
    }

    func mediaThumbnail(sourceHandle: String, pixelWidth: Int, pixelHeight: Int) async -> Data? {
        guard let liveMatrix else { return nil }
        return await liveMatrix.mediaThumbnail(sourceHandle: sourceHandle,
                                               pixelWidth: pixelWidth,
                                               pixelHeight: pixelHeight)
    }

    func mediaContent(sourceHandle: String) async -> Data? {
        guard let liveMatrix else { return nil }
        return await liveMatrix.mediaContent(sourceHandle: sourceHandle)
    }

    func mediaFile(sourceHandle: String, filename: String?, mimetype: String) async -> LiveMediaFile? {
        guard let liveMatrix else { return nil }
        return await liveMatrix.mediaFile(sourceHandle: sourceHandle,
                                          filename: filename,
                                          mimetype: mimetype)
    }

    func maximumMediaUploadSize() async -> UInt64 {
        guard let liveMatrix else { return AttachmentPreparer.fallbackUploadLimit }
        return await liveMatrix.maximumMediaUploadSize() ?? AttachmentPreparer.fallbackUploadLimit
    }

    func currentRecoveryKey() -> String? {
        do {
            if let current = context {
                switch stage {
                case .domainRequired, .recoveryRequired, .unavailable:
                    return try recovery.currentInput(installation: current.installation, marker: marker)?.recoveryKey
                default: break
                }
                return try recovery.currentInput(session: current.runtime.ticket,
                                                 sessionStore: current.sessionStore,
                                                 marker: marker)?.recoveryKey
            }
            return try contextlessRecoveryState().input?.recoveryKey
        } catch {
            return nil
        }
    }

    func markRecoveryKeySaved() {
        if let installation = context?.installation, holdsRecoveryKey || currentRecoveryKey() != nil {
            recoverySavedStore.markSaved(installationID: installation.id)
            recoveryKeySavedOnThisPhone = true
            return
        }
        guard let state = try? contextlessRecoveryState(), state.input != nil,
              let installation = state.installation else { return }
        recoverySavedStore.markSaved(installationID: installation.id)
        recoveryKeySavedOnThisPhone = true
    }

    /// A status screen has no live Matrix runtime from which to derive the
    /// usual Account presentation. Offer saving only an attributable key the
    /// sheet can read. The lossless archive also preserves keys it cannot show.
    var statusRequiresRecoverySave: Bool {
        if context != nil {
            return currentRecoveryKey() != nil && !recoveryKeySavedOnThisPhone
        }
        guard let state = try? contextlessRecoveryState() else { return false }
        return StatusRecoverySignOutPolicy.requiresSave(
            hasRecoveryKey: state.input != nil, saved: state.saved
        )
    }

    /// Explicit recovery exit from the pending-key sheet. Both forms of
    /// recovery key and the SDK store stay in their installation's custody.
    func signOutKeepingRecovery(_ pendingSaveID: UUID) async -> Bool {
        if case .signedOut = await signOut(confirmedRecoverySaved: false, preserveHistory: true,
                                          retainingPendingRecovery: pendingSaveID) {
            return true
        }
        return false
    }

    @discardableResult
    func signOut(confirmedRecoverySaved: Bool, allowUnfinishedRecovery: Bool = false) async -> AccountSignOutResult {
        await signOut(confirmedRecoverySaved: confirmedRecoverySaved, allowUnfinishedRecovery: allowUnfinishedRecovery,
                      preserveHistory: false)
    }

    /// S6 local sign-out. The view has already obtained any required explicit
    /// save confirmation. Remote token revocation is deliberately not part of
    /// this local data-loss boundary.
    private func signOut(confirmedRecoverySaved: Bool, allowUnfinishedRecovery: Bool = false,
                         preserveHistory: Bool, retainingPendingRecovery: UUID? = nil,
                         deletingAccount: Bool = false) async -> AccountSignOutResult {
        guard !isBusy, bootstrapTask == nil, !signOutInProgress, let installation = context?.installation else {
            signOutFailureToken &+= 1
            return .failed
        }
        let requiresRecoverySave = preserveHistory ? statusRequiresRecoverySave
            : holdsRecoveryKey && !recoveryKeySavedOnThisPhone
        if requiresRecoverySave && !confirmedRecoverySaved && retainingPendingRecovery == nil {
            signOutFailureToken &+= 1
            return .failed
        }
        beginSignOutPreflight()
        // Recovery can interrupt sign-out before phone cleanup starts. Only
        // restore a still-live account, through a fresh registration read.
        var startedPhoneCleanup = false
        defer {
            if !deletingAccount, !startedPhoneCleanup, context?.installation == installation,
               !signOutInProgress, case .signedIn = stage {
                rebindMobileWorkStore()
                syncCompanyWork(probeCapabilities: true, forceReprobe: true)
            }
        }
        _ = await matrixRenewal.joinIfRunning()
        guard let current = context, current.installation == installation else {
            signOutInProgress = false
            signOutFailureToken &+= 1
            return .failed
        }
        if deletingAccount {
            let owner = CaptureQueue.Owner(
                account: .init(userID: current.runtime.ticket.session.userID, generation: installation.generation),
                deviceID: current.runtime.ticket.session.deviceID
            )
            do { try await purgeCaptureForDeletion(owner: owner) }
            catch {
                Self.captureLog.error("Capture data cleanup after account deletion failed")
                signOutInProgress = false
                signOutFailureToken &+= 1
                return .failed
            }
            // The account and its handle are gone: no handle change answer is
            // owed any more. The file holds no secret, so a failed removal
            // does not hold sign-out.
            do { try handleChanges.forgetAccount(owner.account.userID) }
            catch { Self.captureLog.error("Handle change cleanup after account deletion failed") }
        }
        do {
            try await current.runtime.beginRecoverySignOut(
                allowUnfinishedRecovery: allowUnfinishedRecovery || retainingPendingRecovery != nil
            )
        } catch let interruption as RecoverySignOutInterruption {
            signOutInProgress = false
            if !deletingAccount, let owner = captureSession?.owner, currentCaptureOwner == owner {
                CaptureOwnerCache.save(owner, defaults: captureDefaults)
            }
            return .interrupted(interruption)
        } catch {
            signOutInProgress = false
            signOutFailureToken &+= 1
            return .failed
        }
        defer { current.runtime.endRecoverySignOut() }
        func checkedReceipt() throws -> Bool {
            do {
                return try current.runtime.requireRecoverySignOutReceipt(
                    allowUnfinishedRecovery: allowUnfinishedRecovery,
                    retainingPendingRecovery: retainingPendingRecovery
                )
            } catch let interruption as RecoverySignOutInterruption {
                throw interruption
            } catch where preserveHistory && retainingPendingRecovery == nil {
                // The recovery save receipt is installation-scoped and stays
                // in custody. An unreadable receipt cannot authorize a purge.
                LiveAuthDiagnostics.record(phase: "recovery_archive_receipt", error: error)
                return false
            }
        }
        do {
            guard !Task.isCancelled, context?.runtime === current.runtime else {
                throw LocalSignOutFailure.identityChanged
            }
            _ = try checkedReceipt()
        } catch let interruption as RecoverySignOutInterruption {
            signOutInProgress = false
            if !deletingAccount, let owner = captureSession?.owner, currentCaptureOwner == owner {
                CaptureOwnerCache.save(owner, defaults: captureDefaults)
            }
            return .interrupted(interruption)
        } catch {
            LiveAuthDiagnostics.record(phase: "local_sign_out_preflight", error: error)
            signOutInProgress = false
            if !preserveHistory, !Task.isCancelled {
                launchFailureOutcome = .retryLaunch
                stage = .recoveryRequired
            }
            signOutFailureToken &+= 1
            return .failed
        }
        personalChatRestoreSession.beginSignOut()
        liveMatrix?.clearPersonalChatClaimChecks()
        // Phone approvals: fence any in-flight set-up, revoke this iPhone's
        // registrations while the bearer still works (or record them for the
        // next sign-in) and delete every approval key. Sign-out is held while
        // a usable key could survive it (see PhoneApprovalSignOutResult).
        let combined = current.runtime.ticket.usesCombinedGrant
        let approvalServer = combined
            ? makePhoneApprovalCleanupClient(current) : domainClient ?? makePhoneApprovalCleanupClient(current)
        startedPhoneCleanup = true
        let approvalCleanup = await phoneApprovalCleanup(current.runtime.ticket.session.userID,
                                                         combined || domainClient == nil ? nil : phoneApprovals,
                                                         current.runtime.ticket.session.deviceID, approvalServer)
        guard approvalCleanup.allowsSignOut else {
            personalChatRestoreSession.abortSignOut(installationID: current.installation.id)
            if preserveHistory, domainClient == nil {
                // Keep the Matrix installation available for same-account
                // authorization or another cleanup attempt after unlock.
                stage = combined ? .recoveryRequired : .domainRequired(.phoneApprovalCleanupRequired)
            }
            signOutInProgress = false
            signOutFailureToken &+= 1
            return .failed
        }
        phoneApprovals = nil
        applePurchases.bind(accountID: nil, api: nil)
        clearChatMemoryAccountScope()
        defer {
            if let domainClient, let accountID = context?.runtime.ticket.session.userID {
                applePurchases.bind(accountID: accountID, api: domainClient)
            }
            syncChatMemoryScope()
        }
        retireDisplayScopes(clear: false, clearNative: true)
        if usesLiveAccountCleanup { await withdrawDrive(current, reason: .signOut) }
        try? providerRoomStarts.activate(account: nil)
        invalidateAppAccount(preserveChatList: true)
        closeConversation()
        productTask?.cancel(); productTask = nil
        assistantPlacementTask?.cancel(); assistantPlacementTask = nil
        cancelAssistantLifecycle()
        homeHoldTask?.cancel(); homeHoldTask = nil
        foregroundRefreshTask?.cancel(); foregroundRefreshTask = nil
        sessionAccountDataTask?.cancel(); sessionAccountDataTask = nil
        sessionAccountDataRefreshed = nil
        keepAliveTask?.cancel(); keepAliveTask = nil
        keepAliveSleep = nil
        roomMutationQueue.cancelAll(); pendingRoomMutations = [:]
        // S3: delete the phone's pusher before anything about the session is
        // ended, so the call still authenticates. Best effort: a failure is
        // logged without the token and sign-out proceeds.
        if usesLiveAccountCleanup { await removePushForSignOut(using: current.runtime) }
        // Bump the creation generation before `stop()` yields.
        roomCreation.clear()
        appleSources.beginSignOut()
        appleSources.setFeatureEnabled(AppleSourcesFeatureFlag.isEnabled(betaFeatures: false))
        if let liveMatrix { await liveMatrix.stop() }
        do {
            guard context?.runtime === current.runtime else { throw LocalSignOutFailure.identityChanged }
            // Check again before pausing the runtime so a receipt that arrived
            // while sign-out awaited other work can still be presented for save.
            _ = try checkedReceipt()
            liveMatrix = nil
            await current.runtime.pause()
            guard context?.runtime === current.runtime else { throw LocalSignOutFailure.identityChanged }
            await (domainRefreshForClient ?? current.domainRefresh)?.stopRefreshForLocalTeardown()
            await current.domainStore.stopBindingRefreshForLocalTeardown()
            guard context?.runtime === current.runtime else { throw LocalSignOutFailure.identityChanged }
            if usesLiveAccountCleanup { try await shareIntake.suspendIntake() }
            guard context?.runtime === current.runtime else { throw LocalSignOutFailure.identityChanged }
            // REQ-APPLE-INTEGRATIONS-01 (Sol R1 P1 #4): the Apple ledger and
            // sources state go before the irreversible local purge. A removal
            // failure fails this sign-out (and the next launch retries it), so
            // `.signedOut` never leaves saved titles or destinations on disk.
            try appleSources.purge()
            if usesLiveAccountCleanup {
                try voiceNoteSendJournal.removeAccount(current.runtime.ticket.session.userID)
            }
            let recoverySavePresent = try checkedReceipt()
            if preserveHistory {
                _ = try strandedArchive.archive(revocations: oidcRevocations, expectedInstallation: current.installation)
                try localSignOut?.archiveJournalAfterRecovery()
            } else {
                guard let localSignOut else { throw LocalSignOutFailure.storageUnavailable }
                let receipt = try localSignOut.signOut(
                    installation: current.installation,
                    session: current.runtime.ticket,
                    sessionStore: current.sessionStore,
                    domainStore: current.domainStore,
                    recoveryStore: recovery,
                    confirmedRecoverySaved: confirmedRecoverySaved || recoveryKeySavedOnThisPhone,
                    recoverySavePresent: recoverySavePresent
                )
                LiveFlowLog.session(.continuity, outcome: "sign_out_local_complete",
                                    code: receipt.purgePending ? "purge_pending" : "purged")
            }
            CaptureRegistrationCache.clear(generation: current.installation.generation)
            RetiredCaptureRoomStore.clear(generation: current.installation.generation)
            CapturePrimaryAssistantCache.clear(generation: current.installation.generation, defaults: captureDefaults)
            CaptureOwnerCache.clear(defaults: captureDefaults)
            lockedCaptureOwner = nil
            resetRetiredCaptureState()
            VoiceCaptureTranscriptionConsentCache.clear(for: current.runtime.ticket.session.userID)
            // The only way `BotIdentityCache` entries leave: this account signs out.
            botIdentityCacheStore.clear(Self.botIdentityScope(current.runtime))
            botIdentityCache = nil
            replayPendingOIDCRevocations()
            recoverySavedStore.clear(installationID: current.installation.id)
            context = nil
            sdkMatrixRetryRequiresSignIn = false
            rejectedCombinedBearer = nil
            storeCommerce.reset()
            domainClient = nil
            firstRunMarkerCoordinator?.reset()
            firstRunMarkerCoordinator = nil
            firstRunMarker = .unknown
            firstRunVerifiedRoomID = nil
            firstRunVerificationEpoch &+= 1
            ownerTimeZone.end(clearStoredValue: true)
            agentsRead.clear(); appsRead.clear(); storeCatalogRead.clear(); walletRead.clear()
            assistantLifecycleCapability = nil
            assistantLifecycleStore = nil
            clearCompanyAccountScope()
            routineSnapshots.removeAll()
            holdsRecoveryKey = false
            recoveryKeySavedOnThisPhone = false
            clearChatListSnapshot()
            roomCreation.clear()
            if usesLiveAccountCleanup { await clearAccountCaches(accountID: current.runtime.ticket.session.userID) }
            signOutInProgress = false
            signInRetryUntil = nil
            enterSignedOut(nil)
            LiveAuthDiagnostics.recordSuccess(phase: "local_sign_out")
            return .signedOut
        } catch let failure as LocalSignOutFailure where failure == .rollbackIncomplete {
            LiveAuthDiagnostics.record(phase: "local_sign_out", error: failure)
            // Active and quarantined records may be split. Never reopen a
            // runtime against that uncertain namespace; bootstrap resumes the
            // person's already-authorized transaction forward from its
            // non-secret journal.
            ModelNameMemory.clear(accountID: current.runtime.ticket.session.userID)
            // Already purged before the local sign-out; a failure here stays
            // marked and the next launch retries it (`resumePendingPurge`).
            try? appleSources.purge()
            modelBootstrapStore.reset(clearDurableCache: true, accountID: current.runtime.ticket.session.userID)
            RetiredCaptureRoomStore.clear(generation: current.installation.generation)
            CapturePrimaryAssistantCache.clear(generation: current.installation.generation, defaults: captureDefaults)
            CaptureOwnerCache.clear(defaults: captureDefaults)
            lockedCaptureOwner = nil
            resetRetiredCaptureState()
            clearChatListSnapshot()
            roomCreation.clear()
            context = nil
            storeCommerce.reset()
            domainClient = nil
            assistantLifecycleCapability = nil
            assistantLifecycleStore = nil
            clearCompanyAccountScope()
            signOutInProgress = false
            signOutFailureToken &+= 1
            launchFailureOutcome = .retryLaunch
            stage = .unavailable
            return .failed
        } catch {
            LiveAuthDiagnostics.record(phase: "local_sign_out", error: error)
            // A staging failure rolls the active namespace back. A half-signed-in
            // runtime must be reopened before it can publish a product.
            let remaining = context ?? current
            personalChatRestoreSession.abortSignOut(installationID: remaining.installation.id)
            signOutInProgress = false
            let refusal = error as? LocalSignOutFailure
            if preserveHistory || refusal == .storageUnavailable || refusal == .identityChanged {
                context = nil
                domainClient = nil
                launchFailureOutcome = .retryLaunch
                stage = .unavailable
            } else {
                context = remaining
                publishSignedIn(remaining, clearingCaptureFence: false)
            }
            if let interruption = error as? RecoverySignOutInterruption { return .interrupted(interruption) }
            signOutFailureToken &+= 1
            return .failed
        }
    }

    /// Escape from the domain-required or the quiet can't-connect screen. If
    /// an exact session is open, fence and pause it before archiving. If it
    /// failed before that context existed, clean up approval keys using the
    /// locally bound Matrix identity, then archive the local inventory. The
    /// Matrix store and a surviving recovery key are deliberately retained;
    /// the person reaches Welcome without an unsafe broad delete.
    @discardableResult
    func signOutFromStatus(confirmedRecoverySaved: Bool, allowUnfinishedRecovery: Bool = false) async -> AccountSignOutResult {
        switch stage {
        case .domainRequired, .recoveryRequired, .unavailable:
            break
        default:
            signOutFailureToken &+= 1
            return .failed
        }
        if context != nil {
            return await signOut(confirmedRecoverySaved: confirmedRecoverySaved,
                                 allowUnfinishedRecovery: allowUnfinishedRecovery,
                                 preserveHistory: true)
        }
        guard !signOutInProgress, bootstrapTask == nil else {
            signOutFailureToken &+= 1
            return .failed
        }
        beginSignOutPreflight()
        // Immediately stop and clear any active capture (for example, a locked
        // cold-launch recording that predated a recovery/unavailable stage)
        // before async cleanup or stranded-record archiving begins.
        lockedCaptureOwner = nil
        CaptureOwnerCache.clear(defaults: captureDefaults)
        captureController?.clearForAccountChange()
        retireCaptureWork()
        do {
            let installation = try? marker.load()
            let recoveryState = try? contextlessRecoveryState()
            guard StatusRecoverySignOutPolicy.authorizesArchive(
                hasRecoveryKey: recoveryState?.input != nil,
                saved: recoveryState?.saved == true,
                confirmedSaved: confirmedRecoverySaved
            ) else {
                throw LocalSignOutFailure.confirmationRequired
            }
            if let installation, let identity = try strandedArchive.phoneApprovalIdentity(installation: installation) {
                let cleanup = await phoneApprovalCleanup(identity.owner, nil, identity.deviceID, nil)
                guard cleanup.allowsSignOut else {
                    signOutInProgress = false
                    signOutFailureToken &+= 1
                    return .failed
                }
                phoneApprovals = nil
            }
            retireDisplayScopes(clear: true)
            if usesLiveAccountCleanup {
                await withdrawContextlessDrive(reason: .signOut)
                try await shareIntake.suspendIntake()
            }
            // REQ-APPLE-INTEGRATIONS-01 (Sol R1 P1 #4): no account context,
            // so the whole Apple folder goes; a failure fails this sign-out.
            appleSources.beginSignOut()
            appleSources.setFeatureEnabled(AppleSourcesFeatureFlag.isEnabled(betaFeatures: false))
            try appleSources.purge()
            if usesLiveAccountCleanup { try voiceNoteSendJournal.removeAll() }
            _ = try strandedArchive.archive(revocations: oidcRevocations,
                                             expectedInstallation: installation)
            try localSignOut?.archiveJournalAfterRecovery()
            try sdkMatrixExchanges?.finishSignOut(revocations: oidcRevocations)
            LiveFlowLog.session(.continuity, outcome: "sign_out_local_archived")
            replayPendingOIDCRevocations()
            if let installation {
                CaptureRegistrationCache.clear(generation: installation.generation)
                RetiredCaptureRoomStore.clear(generation: installation.generation)
                CapturePrimaryAssistantCache.clear(generation: installation.generation, defaults: captureDefaults)
                recoverySavedStore.clear(installationID: installation.id)
            }
            CaptureOwnerCache.clear(defaults: captureDefaults)
            lockedCaptureOwner = nil
            resetRetiredCaptureState()
            ownerTimeZone.end(clearStoredValue: true)
            clearAssistantLifecycle()
            clearCompanyAccountScope()
            clearChatMemoryAccountScope()
            launchFailureOutcome = nil
            holdsRecoveryKey = false
            recoveryKeySavedOnThisPhone = false
            clearChatListSnapshot()
            roomCreation.clear()
            if usesLiveAccountCleanup { await clearAccountCaches(accountID: nil) }
            signOutInProgress = false
            signInRetryUntil = nil
            sdkMatrixRetryRequiresSignIn = false
            rejectedCombinedBearer = nil
            enterSignedOut(nil)
            LiveAuthDiagnostics.recordSuccess(phase: "stranded_session_archive")
            return .signedOut
        } catch {
            LiveAuthDiagnostics.record(phase: "stranded_session_archive", error: error)
            signOutInProgress = false
            signOutFailureToken &+= 1
            return .failed
        }
    }

    private func contextlessRecoveryState() throws -> (
        installation: OIDCInstallation?, input: MatrixRecoveryInput?, saved: Bool
    ) {
        guard context == nil else { throw MatrixRecoveryFailure.identityChanged }
        guard let installation = try marker.load() else {
            return (nil, nil, false)
        }
        let input: MatrixRecoveryInput?
        do {
            input = try recovery.currentInput(installation: installation, marker: marker)
        } catch MatrixRecoveryFailure.identityChanged {
            guard try marker.load() == installation else { throw MatrixRecoveryFailure.identityChanged }
            input = nil
        }
        return (installation, input,
                input != nil && recoverySavedStore.isSaved(installationID: installation.id))
    }

    var pushRoutingReady: Bool {
        guard case .signedIn = stage, !isRenewingMatrixSession, !signOutInProgress,
              !rosterAccessWithdrawn, let liveMatrix, let current = context,
              liveMatrix.isReady, !liveMatrix.isLoadingRooms, !current.runtime.isPaused,
              liveMatrix.error != .currentSessionInvalid else { return false }
        return !MobileMatrixSessionKeepAlivePolicy.isExpired(
            expiresAt: current.runtime.ticket.session.expiresAt, now: Date())
    }

    /// Element X parity: tapping a push banner wakes sync & keep-alive
    /// immediately and awaits room remote echo when the room is not yet
    /// openable locally, so a newly pushed chat is never dropped by stale
    /// pre-background roster state.
    func prepareForPushRoomIntent(_ roomID: String, fromTap: Bool = false) {
        guard !signOutInProgress, case .signedIn = stage else { return }
        if fromTap { isSceneActive = true }
        guard isSceneActive else { return }
        if fromTap || widgetRouter.pendingDeepLinkRoomID != nil {
            domainReadScheduler.beginPushHydration(roomID: roomID, at: .now)
        }
        wakeSessionKeepAlive()
        guard let liveMatrix else { return }
        guard pushRoutingReady else {
            liveMatrix.lifecycle?.wakeSyncNow()
            return
        }
        if !canOpenPushedRoom(roomID) {
            liveMatrix.wakeSyncForPushTap(roomID: roomID)
            Task { @MainActor [weak self, weak liveMatrix] in
                guard let self, let liveMatrix, self.liveMatrix === liveMatrix, self.isSceneActive else { return }
                await self.refreshDomainOnForeground()
            }
        } else {
            liveMatrix.cancelPushRoomObservation()
            liveMatrix.lifecycle?.wakeSyncNow()
        }
    }

    var joinedPinnedRoomCount: Int {
        var pinned = Set((liveMatrix?.rooms ?? [])
            .filter { $0.isFavourite && !LiveRosterRows.isRetiredCaptureLiveRoom($0, retiredCaptureRoomIDs: retiredCaptureRoomIDs) }
            .map(\.roomID))
        for (key, mutation) in pendingRoomMutations where key.kind == .pinned {
            guard liveMatrix?.rooms.contains(where: {
                $0.roomID == key.roomID && !LiveRosterRows.isRetiredCaptureLiveRoom($0, retiredCaptureRoomIDs: retiredCaptureRoomIDs)
            }) == true else { continue }
            if mutation.desired { pinned.insert(key.roomID) }
            else { pinned.remove(key.roomID) }
        }
        return pinned.count
    }

    func canOpenPushedRoom(_ roomID: String) -> Bool {
        // A Team Space room without current authority (revoked, or only claiming the type) never opens.
        guard !companyWorkspace.isWithheldTeamSpaceRoom(roomID),
              !companyWorkspace.isAwaitingOwnerDm(roomID),
              let liveMatrix,
              liveMatrix.roomMembership(roomID) == .joined else { return false }
        if liveMatrix.rooms.contains(where: { $0.roomID == roomID }) {
            return cachedProductRooms().contains { $0.id == roomID && $0.canOpen && !$0.isInvitation }
        }
        // Fast path: room already synced locally into SQLite (e.g. by NSE) before Sliding Sync roster finishes.
        guard let sdkRoom = try? liveMatrix.room(id: roomID), !sdkRoom.isSpace(),
              !retiredCaptureRoomIDs.contains(roomID),
              !retiredAssistantRoomIDs.contains(roomID),
              !hiddenRooms.isHidden(roomID: roomID, latestTimestamp: nil) else { return false }
        return true
    }

    /// Whether a notification for this room may be shown in the foreground. A room that only claims
    /// the company conversation type has no directory record behind it, so nothing of it shows.
    func presentsNotification(roomID: String) -> Bool {
        !companyWorkspace.isWithheldTeamSpaceRoom(roomID)
    }

    var canAddFriend: Bool {
        domainClient != nil && context != nil && liveMatrix?.isReady == true
    }

    var canCreateGroup: Bool { canAddFriend }

    /// The platform's lifecycle capability is the only authority for creating
    /// an assistant from the phone. A retained UUID keeps the action available
    /// while its setup is still pending, so Retry never starts a second one.
    var canCreateAssistant: Bool {
        guard canAddFriend, assistantLifecycleStore != nil else { return false }
        return hasPendingAssistantLifecycle || assistantLifecycleCapability?.available == true
            && assistantLifecycleCapability?.disclosureVersion != nil
    }

    var hasPendingAssistantLifecycle: Bool { assistantLifecycleStore?.pending() != nil }

    var groupCandidates: [HomeGroupCandidate] {
        guard let matrix = liveMatrix, let ownUserID = context?.runtime.ticket.session.userID else { return [] }
        let rooms = matrix.rooms.map { room in
            PersonalGroupCandidatesPolicy.DirectRoom(
                roomID: room.roomID,
                displayName: room.displayName,
                isDirect: room.isDirect,
                memberCount: room.memberCount,
                roomType: room.roomType,
                hasCreateState: room.hasCreateState,
                isCaptureRoom: room.isCaptureRoom,
                latestTimestamp: room.latestTimestamp,
                memberUserIDs: room.memberUserIDs,
                memberProfiles: room.memberProfiles.map {
                    PersonalGroupCandidatesPolicy.MemberProfile(
                        userID: $0.userID, displayName: $0.displayName, avatarURL: $0.avatarURL
                    )
                }
            )
        }
        return PersonalGroupCandidatesPolicy.candidates(
            rooms: rooms,
            ownUserID: ownUserID,
            agentUserIDs: agentsRead.value?.agents.compactMap { $0.matrixUser?.rawValue } ?? [],
            appBotUserIDs: appsRead.value?.apps.compactMap { $0.bot?.userID.rawValue } ?? [],
            privateCosAgentUserIDs: companyWorkspace.privateCosBindings.agentUserIDs,
            isPersonalRoom: { companyWorkspace.personalChatRestoreClassification($0) == .personal },
            handle: { handle(for: $0) },
            locale: Locale(identifier: appLanguage)
        ).map {
            HomeGroupCandidate(id: $0.id, name: $0.name, kind: .person,
                               avatarURL: $0.avatarURL, handle: $0.handle)
        }
    }

    /// One owner-account-scoped Unicode request UUID drives begin, retry,
    /// termination and resume. A retry never edits itself into a second
    /// assistant: while a UUID is pending the name is ignored and the same
    /// operation resumes. The phone never paints a synthetic assistant or
    /// room; success is only the authoritative joined room.
    func createAssistant(_ typedName: String) async -> HomeAssistantCreateResult {
        guard canCreateAssistant, let client = domainClient, let session = liveMatrix,
              let current = context, let store = assistantLifecycleStore,
              session.isReady else { return .unavailable }
        guard assistantLifecycleTask == nil,
              assistantLifecycleOperationToken == nil else { return .starting }
        let existing = store.pending()
        let name = typedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard existing != nil || (1...40).contains(name.count)
                && !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { return .failed }
        guard let requestID = existing ?? (try? NativeID(UUID().uuidString.lowercased())) else {
            return .failed
        }
        let begin: AgentLifecycleBegin?
        if existing == nil {
            guard let disclosure = assistantLifecycleCapability?.disclosureVersion else {
                return .unavailable
            }
            do {
                begin = try AgentLifecycleBegin(
                    requestId: requestID, displayName: name,
                    ownerDevice: current.runtime.ticket.session.deviceID,
                    disclosureVersion: disclosure
                )
            } catch { return .failed }
        } else {
            begin = nil
        }
        if existing == nil { store.save(requestID) }
        let generation = assistantLifecycleGeneration
        let operationToken = UUID()
        assistantLifecycleOperationToken = operationToken
        defer {
            if assistantLifecycleOperationToken == operationToken {
                assistantLifecycleOperationToken = nil
            }
        }
        LiveFlowLog.creation(.assistant, outcome: existing == nil ? "begin" : "resume")
        let initial: AgentLifecycleSnapshot
        do {
            if let begin {
                initial = try await client.beginAgentLifecycle(begin)
            } else {
                initial = try await client.resumeAgentLifecycle(AgentLifecycleResume(requestId: requestID))
            }
        } catch let failure as NativeDomainClientFailure {
            guard assistantLifecycleIsCurrent(requestID: requestID, client: client,
                                              session: session, store: store,
                                              generation: generation) else { return .starting }
            switch failure {
            case let .assistantName(reason):
                store.clear(requestID)
                LiveFlowLog.creation(.assistant, outcome: "refused", code: reason.rawValue)
                return .name(reason)
            case let .http(http) where existing != nil && http.response.error == .notFound:
                store.clear(requestID)
                LiveFlowLog.creation(.assistant, outcome: "missing", code: "matrix_404")
                return .failed
            case let .http(http) where ["capacity_unavailable", "entitlement_required",
                                        "consent_required", "unavailable", "limit"].contains(
                                            http.response.details?.reason ?? ""
                                        ):
                store.clear(requestID)
                LiveFlowLog.creation(.assistant, outcome: "unavailable",
                                     code: http.response.details?.reason
                                         ?? http.response.error.rawValue)
                return .unavailable
            default:
                LiveFlowLog.creation(.assistant, outcome: "starting", code: "retry_pending")
                return .starting
            }
        } catch {
            guard assistantLifecycleIsCurrent(requestID: requestID, client: client,
                                              session: session, store: store,
                                              generation: generation) else { return .starting }
            LiveFlowLog.creation(.assistant, outcome: "starting", code: "retry_pending")
            return .starting
        }
        guard assistantLifecycleGeneration == generation,
              domainClient === client, liveMatrix === session,
              context?.runtime === current.runtime else {
            return .starting
        }
        return await finishAssistantLifecycle(initial, requestID: requestID,
                                              client: client, session: session, store: store,
                                              generation: generation)
    }

    // MARK: Open listing hire (desktop PR #100, D9 slice 1)

    /// The open listings this person can hire, read each time the New
    /// assistant sheet opens. Any failure is an empty shelf, and the sheet is
    /// then exactly what it was before (desktop `useOpenListings`).
    func openAgentListings() async -> [OpenAgentListing] {
        guard canCreateAssistant, let client = domainClient else { return [] }
        do {
            let listings = try await client.openAgentListings()
            guard domainClient === client else { return [] }
            return listings
        } catch {
            LiveFlowLog.creation(.assistant, outcome: "listings_unread")
            return []
        }
    }

    /// The signed-in account a listing hire is picked under (its Matrix ID),
    /// or nil when signed out. A hire belongs to this account alone.
    var listingHireAccount: String? { context?.runtime.ticket.session.userID }

    /// The names the catalog's apps go by (desktop `appCatalogNames`): each
    /// app's name in every language, its bot's name and its slug as words.
    var appCatalogNames: [String] {
        var names: [String] = []
        for app in appsRead.value?.apps ?? [] {
            let candidates: [String?] = app.name.values.values.map { Optional($0) }
                + [app.bot?.displayName, app.app.replacingOccurrences(of: "-", with: " ")]
            for name in candidates {
                if let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                   !names.contains(name) { names.append(name) }
            }
        }
        return names
    }

    /// Whether a hired assistant's chat opens from Home: the roster's own
    /// projection (`productRooms`, `LiveRosterRows.rows`) has an openable,
    /// joined row for that assistant, the same test a pushed room uses
    /// (`canOpenPushedRoom`). A room Home suppresses (a duplicate plain room,
    /// a hidden or quarantined one) or the "getting ready" row doesn't count.
    func hiredAssistantChatReady(_ assistantID: NativeID) -> Bool {
        ListingHireChat.opens(assistantID, in: productRooms(),
                              quarantined: { companyWorkspace.isQuarantinedConversation($0) })
    }

    /// Hires an open listing under `name` with `POST /agents` and its
    /// `listingId` (the route desktop's `hireAgent` uses). An unfinished hire
    /// of the same listing resumes under its stored request and name, so a
    /// Retry, a confirmation or a relaunch never hires twice; a confirmation
    /// given now carries over. The platform seeds the persona and skills and
    /// always places it in the cloud, so no definition write follows.
    ///
    /// `account` is the account the hire was picked under: anything else
    /// signed in now is refused before any request is read or sent. A
    /// hire requires beta access. A confirmed request (confirmed now or
    /// stored with it) can spend, so it also requires open Apple checkout
    /// (REL-15). The transport checks both right before each send.
    ///
    /// The request ledger follows the Store journal (`StoreFileJournal`): an
    /// unreadable ledger mints nothing and sends nothing, the request is
    /// written before the POST (a failed write sends nothing), and a sent
    /// request stays until Home opens its assistant's chat. A hire that
    /// succeeded records its assistant there, so a later pick waits for that
    /// chat instead of buying another seat.
    func hireListing(_ listing: OpenAgentListing, name: String,
                     hireConfirmed: Bool, account: String) async -> ListingHireResult {
        guard let current = context, current.runtime.ticket.session.userID == account else {
            LiveFlowLog.creation(.assistant, outcome: "hire_refused", code: "account_changed")
            return .refused(.account)
        }
        guard let client = domainClient, let session = liveMatrix, session.isReady else { return .refused(.retry) }
        let store = LiveListingHireStore(matrixUserID: account)
        var earlier: LiveListingHireStore.Pending?
        do { earlier = try store.pending(listing.listingID) } catch {
            // Unknown, not empty: a request may be in there.
            LiveFlowLog.creation(.assistant, outcome: "hire_refused", code: "ledger_unreadable")
            return .refused(.retry)
        }
        if let stored = earlier, let hired = stored.assistantID.flatMap({ try? NativeID($0) }) {
            // That hire succeeded. Until Home opens its chat, this pick is
            // still that hire; once it does, this pick is a new one.
            guard hiredAssistantChatReady(hired) else { return .settingUp(assistantID: hired) }
            do { try store.clear(listing.listingID, requestID: stored.requestID) } catch {
                LiveFlowLog.creation(.assistant, outcome: "hire_refused", code: "ledger_unwritable")
                return .refused(.retry)
            }
            earlier = nil
        }
        guard betaFeatures else { return .refused(.retry) }
        let plan = ListingHireRequestPlan.make(
            earlier: earlier, name: name, hireConfirmed: hireConfirmed,
            checkoutOpen: applePurchases.checkoutOpen,
            newRequestID: { (try? NativeID(UUID().uuidString.lowercased()))?.rawValue })
        let pending: LiveListingHireStore.Pending
        let fresh: Bool
        switch plan {
        case nil: return .refused(.retry)
        case .checkoutClosed?:
            LiveFlowLog.creation(.assistant, outcome: "hire_refused", code: "checkout_closed")
            return .checkoutClosed
        case let .send(value, fresh: isFresh)?:
            pending = value
            fresh = isFresh
        }
        let request: AgentCreateRequest
        do {
            request = try AgentCreateRequest(
                requestId: NativeID(pending.requestID), displayName: pending.name,
                listingId: listing.listingID, hireConfirmed: pending.hireConfirmed,
                disclosureVersion: assistantLifecycleCapability?.disclosureVersion)
        } catch {
            // Nothing was sent for a new request; a stored one may already
            // have been charged, so it stays for the next try.
            return fresh ? .refused(.name) : .refused(.retry)
        }
        // Written before the POST, so a lost answer or a relaunch resumes
        // this request. A write that fails sends nothing.
        do { try store.save(pending, for: listing.listingID) } catch {
            LiveFlowLog.creation(.assistant, outcome: "hire_refused", code: "ledger_unwritable")
            return .refused(.retry)
        }
        // Asked right before each send (the first and the resend after a 401
        // refresh): the same client and account with beta access, and open
        // checkout for a request that can spend. A blocked request stays stored.
        let confirmed = pending.hireConfirmed
        let gate: NativeDispatchGate = { [weak self] in
            guard let self else { return false }
            return self.domainClient === client
                && self.context?.runtime.ticket.session.userID == account
                && self.betaFeatures
                && ListingHireGate.allowsRequest(confirmed: confirmed,
                                                 checkoutOpen: self.applePurchases.checkoutOpen)
        }
        LiveFlowLog.creation(.assistant, outcome: "hire_begin")
        let created: AgentCreateResponse
        do {
            created = try await client.createAgentPlaced(request, dispatchGate: gate)
        } catch is NativeDispatchBlocked {
            let sameAccount = domainClient === client && context?.runtime.ticket.session.userID == account
            if sameAccount && !betaFeatures { return .refused(.retry) }
            LiveFlowLog.creation(.assistant, outcome: "hire_refused",
                                 code: sameAccount ? "checkout_closed" : "account_changed")
            return sameAccount ? .checkoutClosed : .refused(.retry)
        } catch {
            let refusal = OpenAgentHireRefusal.from(error)
            // The request was sent, so it stays (it may have been charged).
            // A name refusal lets the next try carry another name under it.
            if refusal.letsNameChange {
                var renamable = pending
                renamable.nameRefused = true
                try? store.save(renamable, for: listing.listingID)
            }
            LiveFlowLog.creation(.assistant, outcome: "hire_refused", code: refusal.logCode)
            return .refused(refusal)
        }
        // The seat is bought: the request stays, now naming its assistant,
        // until Home opens that assistant's chat. If this write fails the
        // stored request still resolves to the same hire on its next send.
        var hiredEntry = pending
        hiredEntry.assistantID = created.agent.id.rawValue
        try? store.save(hiredEntry, for: listing.listingID)
        LiveFlowLog.creation(.assistant, outcome: "hired", code: created.placement?.rawValue)
        guard domainClient === client, liveMatrix === session,
              context?.runtime.ticket.session.userID == account else {
            // Replaced mid-POST: nothing here has adopted it yet.
            return .settingUp(assistantID: created.agent.id)
        }
        await adoptHiredAssistant(created.agent, name: pending.name, client: client, session: session)
        // `capacity` and `pending_trust` come back before the room exists,
        // and Home may not list a room it has yet: the sheet waits for an
        // openable Home row instead of saying the chat is there.
        if created.placement == .placed || created.placement == nil,
           hiredAssistantChatReady(created.agent.id) {
            try? store.clear(listing.listingID, requestID: pending.requestID)
            return .hired
        }
        return .settingUp(assistantID: created.agent.id)
    }

    /// The hired assistant joins the roster as a made one does: `/agents` is
    /// read again, its owner room's invite is accepted (an invite that came
    /// before the roster knew the inviter is tried again), and its handle is
    /// claimed in the background. Any failure is left to the assistant's card.
    private func adoptHiredAssistant(_ agent: AgentsResponse.Agent, name: String,
                                     client: NativeDomainClient, session: LiveMatrixSession) async {
        _ = await refreshAgentRoster(using: client)
        guard liveMatrix === session, domainClient === client, !signOutInProgress else { return }
        if let user = agent.matrixUser?.rawValue {
            roomCreation.attemptedInvites.subtract(session.invites.filter { $0.inviterID == user }.map(\.roomID))
        }
        acceptKnownInvites(session.invites, session: session)
        let handles = assistantHandleActions(assistantID: agent.id)
        Task { @MainActor in
            _ = await AgentHandleClaimWalk.run(
                assistantID: handles.assistantID,
                groups: AgentHandleRules.candidates(name: name),
                calls: handles.directoryCalls,
                requestID: { (try? NativeID(UUID().uuidString.lowercased()))! })
        }
    }

    private func finishAssistantLifecycle(_ first: AgentLifecycleSnapshot,
                                          requestID: NativeID,
                                          client: NativeDomainClient,
                                          session: LiveMatrixSession,
                                          store: LiveAssistantLifecycleStore,
                                          generation: UInt64) async -> HomeAssistantCreateResult {
        var snapshot = first
        var authoritativeAgent: AgentsResponse.Agent?
        var didSubmitExactJoin = false
        let deadline = ProcessInfo.processInfo.systemUptime + 90
        while ProcessInfo.processInfo.systemUptime < deadline {
            guard assistantLifecycleIsCurrent(requestID: requestID, client: client,
                                              session: session, store: store,
                                              generation: generation),
                  !Task.isCancelled else { return .starting }
            if let assistant = snapshot.assistant {
                if authoritativeAgent == nil {
                    let response = await refreshAgentRoster(using: client)
                    guard assistantLifecycleIsCurrent(requestID: requestID, client: client,
                                                      session: session, store: store,
                                                      generation: generation),
                          !Task.isCancelled else { return .starting }
                    if let response {
                        authoritativeAgent = HomeAssistantLifecyclePolicy.authoritativeAgent(
                            for: snapshot, in: response.agents
                        )
                    }
                }
                if let roomID = snapshot.roomID,
                   let matrixUser = assistant.matrixUser?.rawValue {
                    if let invite = session.invites.first(where: {
                        $0.roomID == roomID && $0.inviterID == matrixUser
                    }), !didSubmitExactJoin {
                        // A lifecycle invite can arrive before `/agents`
                        // publishes the new assistant. Generic invite handling
                        // may then classify it as human-owned; the exact
                        // lifecycle authority is allowed to reclaim only this
                        // room/inviter pair.
                        roomCreation.attemptedInvites.insert(invite.roomID)
                        let joined = await session.acceptInvite(roomID: invite.roomID)
                        guard assistantLifecycleIsCurrent(requestID: requestID, client: client,
                                                          session: session, store: store,
                                                          generation: generation),
                              !Task.isCancelled else { return .starting }
                        if joined {
                            didSubmitExactJoin = true
                        } else {
                            roomCreation.attemptedInvites.remove(invite.roomID)
                        }
                    }
                    if let joinedRoomID = HomeAssistantLifecyclePolicy.joinedRoomID(
                        for: snapshot, authoritativeAgent: authoritativeAgent,
                        rooms: session.rooms
                    ) {
                        store.clear(requestID)
                        LiveFlowLog.creation(.assistant, outcome: "ready")
                        return .openRoom(joinedRoomID)
                    }
                }
            }
            do { try await Task.sleep(for: .seconds(1)) } catch { return .starting }
            do {
                snapshot = try await client.resumeAgentLifecycle(
                    AgentLifecycleResume(requestId: requestID)
                )
            } catch let failure as NativeDomainClientFailure {
                if case let .http(http) = failure, http.response.error == .notFound {
                    guard assistantLifecycleIsCurrent(requestID: requestID, client: client,
                                                      session: session, store: store,
                                                      generation: generation),
                          !Task.isCancelled else { return .starting }
                    store.clear(requestID)
                    LiveFlowLog.creation(.assistant, outcome: "missing", code: "matrix_404")
                    return .failed
                }
                LiveFlowLog.creation(.assistant, outcome: "starting", code: "resume_pending")
                return .starting
            } catch {
                LiveFlowLog.creation(.assistant, outcome: "starting", code: "resume_pending")
                return .starting
            }
        }
        LiveFlowLog.creation(.assistant, outcome: "starting", code: "room_pending")
        return .starting
    }

    /// A launch or foreground return resumes the one retained UUID when both
    /// account services are ready. A definitive 404 clears it; every transient
    /// outcome keeps it for the next attempt.
    private func startPendingAssistantLifecycleResume() {
        guard assistantLifecycleTask == nil,
              assistantLifecycleOperationToken == nil,
              let requestID = assistantLifecycleStore?.pending(),
              let client = domainClient, let session = liveMatrix,
              let store = assistantLifecycleStore, session.isReady else { return }
        let generation = assistantLifecycleGeneration
        assistantLifecycleTask = Task { @MainActor [weak self, weak session] in
            defer {
                if self?.assistantLifecycleGeneration == generation {
                    self?.assistantLifecycleTask = nil
                }
            }
            guard let self, let session,
                  self.liveMatrix === session,
                  self.assistantLifecycleGeneration == generation else { return }
            do {
                let snapshot = try await client.resumeAgentLifecycle(
                    AgentLifecycleResume(requestId: requestID)
                )
                guard self.assistantLifecycleGeneration == generation,
                      self.liveMatrix === session else { return }
                _ = await self.finishAssistantLifecycle(snapshot, requestID: requestID,
                                                        client: client, session: session,
                                                        store: store, generation: generation)
            } catch let failure as NativeDomainClientFailure {
                if case let .http(http) = failure, http.response.error == .notFound {
                    guard !Task.isCancelled,
                          self.assistantLifecycleIsCurrent(
                            requestID: requestID, client: client, session: session,
                            store: store, generation: generation
                          ) else { return }
                    store.clear(requestID)
                }
            } catch { }
        }
    }

    private func assistantLifecycleIsCurrent(requestID: NativeID,
                                             client: NativeDomainClient,
                                             session: LiveMatrixSession,
                                             store: LiveAssistantLifecycleStore,
                                             generation: UInt64) -> Bool {
        assistantLifecycleGeneration == generation
            && domainClient === client
            && liveMatrix === session
            && store.pending() == requestID
    }

    /// Cancel the in-flight observer and fence everything it may still return.
    /// The retained UUID itself lives in the account-scoped defaults ledger, so
    /// signing out does not lose a pending setup for that same account.
    private func cancelAssistantLifecycle() {
        assistantLifecycleTask?.cancel()
        assistantLifecycleTask = nil
        assistantLifecycleOperationToken = nil
        assistantLifecycleGeneration &+= 1
    }

    private func clearAssistantLifecycle() {
        cancelAssistantLifecycle()
        assistantLifecycleCapability = nil
        assistantLifecycleStore = nil
    }

    /// Find people by exact email, public handle, or Matrix directory name.
    func searchPeople(_ query: String) async -> [HomeGroupCandidate]? {
        guard let session = liveMatrix,
              let ownUserID = context?.runtime.ticket.session.userID else { return nil }
        let client = domainClient
        let nonPeople = Set((agentsRead.value?.agents.compactMap { $0.matrixUser?.rawValue } ?? [])
            + (appsRead.value?.apps.compactMap { $0.bot?.userID.rawValue } ?? []))
        let people = await HomePeopleSearch.search(query, ownUserID: ownUserID, excluded: nonPeople,
            lookup: { handle in try await client?.aliasLookup(handle: handle) },
            emailSearch: { email in try await client?.aliasSearch(email: email) },
            directory: { term in await session.searchPeople(term) })
        guard liveMatrix === session, domainClient === client, !Task.isCancelled else { return nil }
        guard let people else { return nil }
        for person in people {
            if let handle = person.handle { handleStore.remember(userID: person.id, handle: handle) }
        }
        requestHandles(for: people.map(\.id))
        return people.map { person in
            var person = person
            if person.handle == nil { person.handle = handle(for: person.id) }
            return person
        }
    }

    /// A saved contact's profile (name, photo) and verified handle, for the
    /// Contacts list and card. Display only: contacts are keyed by Matrix ID.
    func personalContactProfile(_ userID: String) async -> HomeGroupCandidate? {
        guard let session = liveMatrix, var person = await session.personProfile(userID: userID),
              liveMatrix === session, !Task.isCancelled else { return nil }
        requestHandles(for: [userID])
        if person.handle == nil { person.handle = handle(for: userID) }
        return person
    }

    /// The other person of a one-to-one Personal chat, when the chat may show
    /// "Personal contact": never an assistant, an app bot, a group, a Team
    /// Space room or conversation, a private Chief of Staff, or yourself.
    func personalContactPeer(roomID: String) -> String? {
        guard personalContactsEntryVisible, let session = liveMatrix,
              companyWorkspace.personalChatRestoreClassification(roomID) == .personal,
              let room = session.rooms.first(where: { $0.roomID == roomID }),
              // A cold room whose `m.room.create` has not arrived is not yet
              // known to be Personal (`PersonalChatRestore`).
              room.hasCreateState, room.isDirect, room.memberCount <= 2,
              !TeamSpaceRoomType.isClaimed(room.roomType),
              room.memberUserIDs.count == 1, let peer = room.memberUserIDs.first,
              peer != context?.runtime.ticket.session.userID,
              PersonalContactsContract.isValidMatrixUser(peer) else { return nil }
        let nonPeople = Set((agentsRead.value?.agents.compactMap { $0.matrixUser?.rawValue } ?? [])
            + (appsRead.value?.apps.compactMap { $0.bot?.userID.rawValue } ?? []))
        return nonPeople.contains(peer) ? nil : peer
    }

    func openPerson(_ userID: String) async -> HomeAddFriendResult {
        guard let target = try? NativeMatrixUser(userID), let session = liveMatrix,
              target.rawValue != context?.runtime.ticket.session.userID else { return .notMessageable }
        return await openDirectPerson(target, session: session)
    }

    /// The signed-in Matrix account, for hiding person actions on oneself.
    var signedInMatrixUserID: String? { context?.runtime.ticket.session.userID }

    /// `REQ-A-TALKS-TO-B-BOT-INITIATOR-01` Slice B: starts (or reuses) a chat
    /// with a saved contact's assistant (`POST /public-agents/start`), then
    /// waits for the room or its invite, joins a personal invite and restores
    /// the joined chat. `.started` is returned only once the room can route
    /// to Personal; the caller closes its sheets and
    /// opens it. Every step is fenced on this account scope, client, session
    /// and the caller's own `isCurrent`; a broken fence returns `.cancelled`.
    /// `accepted` fires once the server answered, before the room wait.
    func startContactAssistantChat(ownerMxid: String,
                                   isCurrent: @escaping NativeDispatchGate,
                                   accepted: @MainActor (PublicAgentStartResponse) -> Void = { _ in })
        async -> PublicAgentStartResult {
        guard !Task.isCancelled, !signOutInProgress, isCurrent() else { return .failed(.cancelled) }
        guard let client = domainClient, let session = liveMatrix, session.isReady,
              let ownUserID = signedInMatrixUserID else { return .failed(.unavailable) }
        guard !ownerMxid.isEmpty, ownerMxid != ownUserID else { return .failed(.invalidOwnerMxid) }
        guard let contact = personalContacts.contact(forSubject: ownerMxid),
              contact.subject.state == .active else { return .failed(.cancelled) }
        let generation = accountScopeGeneration
        let current: NativeDispatchGate = { [weak self] in
            guard let self, !Task.isCancelled, isCurrent(),
                  self.personalContacts.owner == ownUserID,
                  let live = self.personalContacts.contact(id: contact.contactId),
                  live.subject == contact.subject else { return false }
            return self.accountScopeGeneration == generation && self.domainClient === client
                && !self.signOutInProgress && self.liveMatrix === session && session.isReady
        }
        let result = await client.startContactAssistant(ownerMxid: ownerMxid, isCurrent: current)
        guard current() else { return .failed(.cancelled) }
        guard case let .started(started) = result else { return result }
        accepted(started)
        let roomID = started.room
        var acceptedInvite = false
        var terminalFailure: PublicAgentStartResult?
        let matched: PublicAgentStartResult? = await session.waitForRoomUpdate(
            timeout: .seconds(10),
            stillCurrent: current
        ) { [self] in
            let classification = companyWorkspace.roomClassification(roomID)
            guard classification == .personal || classification == .unknown else {
                terminalFailure = .failed(.unavailable)
                return terminalFailure
            }
            if let room = session.rooms.first(where: { $0.roomID == roomID }) {
                guard !TeamSpaceRoomType.isClaimed(room.roomType),
                      !MobileRoomTypePolicy.isHiddenFromChats(room.roomType) else {
                    terminalFailure = .failed(.unavailable)
                    return terminalFailure
                }
                if hiddenRooms.unhide(roomID: roomID) { hiddenRoomStore?.save(hiddenRooms) }
                // A new DM can initially project as a group. The root router
                // needs its classification before the sheets can safely close.
                if let row = cachedProductRooms().first(where: { $0.id == roomID && $0.canOpen && !$0.isInvitation }),
                   RoomRootDestination.authoritative(roomKind: row.kind, classification: classification) == .personal {
                    clearPersonalChatExit(roomID)
                    return .started(started)
                }
            } else if !acceptedInvite, let invite = session.invites.first(where: { $0.roomID == roomID }) {
                // A public-agent start is never company-directory authority.
                guard !TeamSpaceRoomType.isClaimed(invite.roomType),
                      !MobileRoomTypePolicy.isHiddenFromChats(invite.roomType),
                      await session.acceptInvite(roomID: roomID) else {
                    terminalFailure = .failed(current() ? .unavailable : .cancelled)
                    return terminalFailure
                }
                acceptedInvite = true
                if let row = cachedProductRooms().first(where: { $0.id == roomID && $0.canOpen && !$0.isInvitation }),
                   RoomRootDestination.authoritative(roomKind: row.kind, classification: classification) == .personal {
                    clearPersonalChatExit(roomID)
                    return .started(started)
                }
            }
            return nil
        }
        return matched ?? terminalFailure ?? .failed(current() ? .unavailable : .cancelled)
    }

    /// Exact handle lookup followed by reuse-or-create. No roster row is
    /// synthesized: success is returned only after the current Matrix room
    /// list publishes the joined room.
    func addFriend(_ rawHandle: String) async -> HomeAddFriendResult {
        guard let handle = HomeAddFriendPolicy.handle(rawHandle),
              let client = domainClient,
              let session = liveMatrix,
              let ownUserID = context?.runtime.ticket.session.userID,
              session.isReady else { return .searchFailed }

        let lookup: AliasLookupResponse
        do {
            lookup = try await client.aliasLookup(handle: handle)
        } catch let failure as NativeDomainClientFailure {
            if case let .http(http) = failure, http.response.error == .rateLimited {
                return .rateLimited(http.retryAfterSeconds.flatMap(Int.init(exactly:)))
            }
            return .searchFailed
        } catch {
            return .searchFailed
        }
        guard liveMatrix === session, domainClient === client, !Task.isCancelled else { return .searchFailed }

        guard case let .assigned(assignment) = lookup else {
            return .notFound(handle.rawValue)
        }
        guard assignment.kind == .human,
              let target = assignment.matrixUser,
              target.rawValue != ownUserID else { return .notMessageable }

        handleStore.remember(userID: target.rawValue, handle: assignment.handle.rawValue)
        return await openDirectPerson(target, session: session)
    }

    private func openDirectPerson(_ target: NativeMatrixUser, session: LiveMatrixSession) async -> HomeAddFriendResult {
        let key = target.rawValue
        if let roomID = HomeAddFriendPolicy.existingRoomID(
            in: session.rooms, matrixUserID: key
        ) {
            roomCreation.direct.clear(key: key)
            return .openRoom(roomID)
        }

        let generation = roomCreation.generation
        guard let roomID = await roomCreation.direct.run(
            key: key,
            uptime: { ProcessInfo.processInfo.systemUptime },
            currentRoomIDs: { session.knownRoomIDs() },
            existingRoom: { _ in
                HomeAddFriendPolicy.existingRoomID(in: session.rooms, matrixUserID: key)
            },
            containsRoom: { id in session.rooms.contains(where: { $0.roomID == id }) },
            isSessionCurrent: { [weak self] in
                self?.liveMatrix === session && self?.roomCreation.generation == generation
            },
            create: {
                await session.createDirectRoom(inviting: target, isCurrent: { [weak self] in
                    self?.liveMatrix === session && self?.roomCreation.generation == generation
                })
            },
            waitForRoom: { [weak self] preferredRoomID, _ in
                guard let self else { return nil }
                return await self.waitForDirectRoom(
                    with: key, preferredRoomID: preferredRoomID, session: session
                )
            }
        ) else { return .startFailed }
        return .openRoom(roomID)
    }

    func lookupGroupPerson(_ rawHandle: String) async -> HomeGroupLookupResult {
        guard let handle = HomeAddFriendPolicy.handle(rawHandle),
              let client = domainClient,
              let session = liveMatrix,
              let ownUserID = context?.runtime.ticket.session.userID,
              session.isReady else { return .failed }
        do {
            let result = try await client.aliasLookup(handle: handle)
            guard liveMatrix === session, !Task.isCancelled else { return .failed }
            guard case let .assigned(assignment) = result else {
                return .notFound(handle.rawValue)
            }
            guard assignment.kind == .human,
                  let matrixUser = assignment.matrixUser,
                  matrixUser.rawValue != ownUserID else { return .notMessageable }
            let known = groupCandidates.first(where: { $0.id == matrixUser.rawValue })
            let profile = await session.personProfile(userID: matrixUser.rawValue)
            guard liveMatrix === session, domainClient === client, !Task.isCancelled else { return .failed }
            handleStore.remember(userID: matrixUser.rawValue, handle: assignment.handle.rawValue)
            var candidate = known ?? profile ?? HomeGroupCandidate(
                id: matrixUser.rawValue, name: "@" + assignment.handle.rawValue, kind: .person)
            candidate.handle = assignment.handle.rawValue
            return .candidate(candidate)
        } catch let failure as NativeDomainClientFailure {
            if case let .http(http) = failure, http.response.error == .rateLimited {
                return .rateLimited(http.retryAfterSeconds.flatMap(Int.init(exactly:)))
            }
            return .failed
        } catch {
            return .failed
        }
    }

    func createGroup(_ typedName: String,
                     selected: [HomeGroupCandidate]) async -> HomeGroupCreateResult {
        guard let session = liveMatrix,
              let ownUserID = context?.runtime.ticket.session.userID,
              session.isReady,
              selected.count <= HomeGroupPolicy.maximumInvites,
              Set(selected.map(\.id)).count == selected.count,
              selected.allSatisfy({ $0.kind == .person }),
              let name = HomeGroupPolicy.name(typed: typedName, selected: selected)
        else { return .failed }
        let targets: [NativeMatrixUser]
        do {
            targets = try selected.map { try NativeMatrixUser($0.id) }
        } catch {
            return .failed
        }
        guard targets.allSatisfy({ $0.rawValue != ownUserID }) else { return .failed }

        let fingerprint = HomeGroupPolicy.fingerprint(name: name, selected: selected)
        let participants = Set(targets.map(\.rawValue))
        let generation = roomCreation.generation
        guard let roomID = await roomCreation.group.run(
            key: fingerprint,
            uptime: { ProcessInfo.processInfo.systemUptime },
            currentRoomIDs: { session.knownRoomIDs() },
            existingRoom: { baseline in
                HomeGroupPolicy.matchingRoomID(
                    in: session.rooms, named: name, participants: participants, excluding: baseline
                )
            },
            unresolvedCandidate: { baseline in
                HomeGroupPolicy.hasUnresolvedCandidate(
                    in: session.rooms, named: name, participants: participants, excluding: baseline
                )
            },
            containsRoom: { id in session.rooms.contains(where: { $0.roomID == id }) },
            isSessionCurrent: { [weak self] in
                self?.liveMatrix === session && self?.roomCreation.generation == generation
            },
            create: { await session.createGroup(name: name, inviting: targets) },
            waitForRoom: { [weak self] preferredRoomID, baseline in
                guard let self else { return nil }
                return await self.waitForGroup(
                    named: name, participants: participants, preferredRoomID: preferredRoomID,
                    excluding: baseline, generation: generation, session: session
                )
            }
        ) else { return .failed }
        return .openRoom(roomID)
    }

    // MARK: ML5 trust UI hooks (coordinator integrates and gates the release)

    /// The live runtime behind `SecurityActions.live`; nil while signed out.
    var securityRuntime: MatrixLiveRuntime? { context?.runtime }

    /// Advisory only: the create calls recheck readiness at dispatch.
    func privateChatReady() async -> Bool {
        guard let runtime = context?.runtime else { return false }
        return (try? await runtime.securitySnapshot())?.canCreatePrivateChat == true
    }

    /// S9 private DM: exact handle lookup, positive human evidence, then the
    /// runtime's private path. Never reuses or converts a plain DM.
    func createPrivateDirect(_ rawHandle: String) async -> PrivateChatCreateResult {
        guard let handle = HomeAddFriendPolicy.handle(rawHandle), let client = domainClient,
              let session = liveMatrix, session.isReady else { return .failed }
        let lookup: AliasLookupResponse
        switch await privateLookup(handle, client: client) {
        case let .found(found): lookup = found
        case let .refused(result): return result
        }
        guard liveMatrix === session, domainClient === client, !Task.isCancelled else { return .failed }
        guard case .assigned = lookup else { return .notFound(handle.rawValue) }
        guard lookup.humanMessageTarget != nil else { return .peopleOnly }
        do {
            let roomID = try await session.createPrivateDirectRoom(inviting: lookup)
            return await waitForRoom(roomID, session: session) ? .openRoom(roomID) : .failed
        } catch {
            return Self.privateCreateResult(error)
        }
    }

    /// S9 private group. Each selected person, including one first inferred
    /// from room membership, needs a fresh lookup naming that exact MXID.
    func createPrivateGroup(_ typedName: String, selected: [HomeGroupCandidate],
                            requestID: UUID) async -> PrivateChatCreateResult {
        guard let client = domainClient, let session = liveMatrix, session.isReady,
              selected.count <= HomeGroupPolicy.maximumInvites,
              Set(selected.map(\.id)).count == selected.count,
              let name = HomeGroupPolicy.name(typed: typedName, selected: selected)
        else { return .failed }
        guard selected.allSatisfy({ $0.kind == .person }) else { return .peopleOnly }
        var lookups = [AliasLookupResponse]()
        for candidate in selected {
            guard let known = candidate.handle ?? handle(for: candidate.id),
                  let exact = HomeAddFriendPolicy.handle(known) else { return .peopleOnly }
            switch await privateLookup(exact, client: client) {
            case let .found(lookup):
                guard lookup.humanMessageTarget?.rawValue == candidate.id else { return .peopleOnly }
                lookups.append(lookup)
            case let .refused(result):
                return result == .notFound(exact.rawValue) ? .peopleOnly : result
            }
            guard liveMatrix === session, domainClient === client, !Task.isCancelled else { return .failed }
        }
        do {
            let roomID = try await session.createPrivateGroup(name: name, inviting: lookups,
                                                              requestID: requestID)
            return await waitForRoom(roomID, session: session) ? .openRoom(roomID) : .failed
        } catch {
            return Self.privateCreateResult(error)
        }
    }

    private func privateLookup(_ handle: NativeHandle,
                               client: NativeDomainClient) async -> PrivateLookup {
        do {
            return .found(try await client.aliasLookup(handle: handle))
        } catch let failure as NativeDomainClientFailure {
            if case let .http(http) = failure, http.response.error == .rateLimited {
                return .refused(.rateLimited(http.retryAfterSeconds.flatMap(Int.init(exactly:))))
            }
            return .refused(.failed)
        } catch {
            return .refused(.failed)
        }
    }

    private static func privateCreateResult(_ error: Error) -> PrivateChatCreateResult {
        switch error as? MatrixSecurityFailure {
        case .notHuman?, .invalidParticipants?: .peopleOnly
        case .recoveryNotReady?, .sessionUnavailable?, .verificationRequired?: .notReady
        default: .failed
        }
    }

    /// With a confirmed `preferredRoomID`, waits for that exact room only: a
    /// newer group with the same name is never opened in its place. Without
    /// one (an ambiguous create), matches a new room by name AND exact
    /// participants.
    /// An unconfirmed candidate (right name and count, no known outsider) has
    /// its full membership requested once, so a lazily loaded room resolves to
    /// a confirmed member list instead of staying a candidate.
    private func waitForGroup(named name: String,
                              participants: Set<String>,
                              preferredRoomID: String? = nil,
                              excluding baseline: Set<String>,
                              generation: UInt64,
                              session: LiveMatrixSession) async -> String? {
        var syncedCandidates = Set<String>()
        return await session.waitForRoomUpdate(
            timeout: .seconds(10),
            stillCurrent: { [weak self, weak session] in
                guard let self, let session else { return false }
                return self.liveMatrix === session && self.roomCreation.generation == generation
            }
        ) { [weak self, weak session] in
            guard let self, let session else { return nil }
            if let preferredRoomID {
                return session.rooms.contains(where: { $0.roomID == preferredRoomID }) ? preferredRoomID : nil
            }
            if let roomID = HomeGroupPolicy.matchingRoomID(
                in: session.rooms, named: name, participants: participants, excluding: baseline
            ) {
                return roomID
            }
            for candidateID in HomeGroupPolicy.unresolvedCandidateIDs(
                in: session.rooms, named: name, participants: participants, excluding: baseline
            ) where syncedCandidates.insert(candidateID).inserted {
                _ = await session.members(roomID: candidateID, enrichRoster: true)
                guard self.liveMatrix === session, self.roomCreation.generation == generation, !Task.isCancelled else {
                    return nil
                }
                if let roomID = HomeGroupPolicy.matchingRoomID(
                    in: session.rooms, named: name, participants: participants, excluding: baseline
                ) {
                    return roomID
                }
            }
            return nil
        }
    }

    /// Waits (at most 10 s) for this exact room to appear in the session's room
    /// list. False when it did not, or the session was replaced.
    private func waitForRoom(_ roomID: String, session: LiveMatrixSession) async -> Bool {
        await session.waitForRoomUpdate(
            timeout: .seconds(10),
            stillCurrent: { [weak self, weak session] in
                guard let self, let session else { return false }
                return self.liveMatrix === session
            },
            match: { [weak session] in
                session?.rooms.contains(where: { $0.roomID == roomID }) == true ? true : nil
            }
        ) ?? false
    }

    /// With a confirmed `preferredRoomID`, waits for that exact room only.
    /// Otherwise matches any direct room with this user.
    private func waitForDirectRoom(with matrixUserID: String,
                                   preferredRoomID: String? = nil,
                                   session: LiveMatrixSession) async -> String? {
        await session.waitForRoomUpdate(
            timeout: .seconds(10),
            stillCurrent: { [weak self, weak session] in
                guard let self, let session else { return false }
                return self.liveMatrix === session
            },
            match: { [weak session] in
                guard let session else { return nil }
                if let preferredRoomID {
                    return session.rooms.contains(where: { $0.roomID == preferredRoomID }) ? preferredRoomID : nil
                }
                return HomeAddFriendPolicy.existingRoomID(in: session.rooms, matrixUserID: matrixUserID)
            }
        )
    }

    /// Waits for a joined, plain, non-retired one-to-one app-bot room to appear
    /// in sync, using the same eligibility selector as `verifiedChat` (never
    /// `HomeAddFriendPolicy`, which accepts encrypted or retired DMs).
    private func waitForAppBotRoom(appID: String, botUserID: String,
                                   session: LiveMatrixSession) async -> String? {
        await session.waitForRoomUpdate(
            timeout: .seconds(10),
            stillCurrent: { [weak self, weak session] in
                guard let self, let session else { return false }
                return self.liveMatrix === session
            },
            match: { [weak self] in
                guard let self, let choice = self.botChatChoice(forBot: botUserID, appID: appID),
                      choice.action == .open else { return nil }
                return choice.roomID
            }
        )
    }

    func scrollConversationToLatest() {
        conversation?.handle(.jumpTapped)
    }

    func setRoomUnread(_ roomID: String, isUnread: Bool) {
        let sharing = shareActivity
        beginRoomMutation(roomID: roomID, kind: .unread, desired: isUnread) { session in
            await session.setUnread(roomID: roomID, isUnread: isUnread, shareActivity: sharing)
        }
    }

    /// The owner changed Settings › Privacy. Optimistic: the switch moves
    /// now and goes back if the account-data write fails.
    func setShareActivity(_ sharing: Bool) async -> Bool {
        let previous = shareActivity
        shareActivity = sharing
        conversation?.setShareActivity(sharing)
        guard let session = liveMatrix, session.isReady else {
            shareActivity = previous
            conversation?.setShareActivity(previous)
            return false
        }
        let succeeded = await session.setShareActivity(sharing)
        guard liveMatrix === session else { return succeeded }
        if !succeeded {
            shareActivity = previous
            conversation?.setShareActivity(previous)
        }
        return succeeded
    }

    private func refreshShareActivity() async {
        guard let session = liveMatrix, session.isReady else { return }
        let value = await session.readShareActivity()
        guard liveMatrix === session else { return }
        shareActivity = value
    }

    func setRoomPinned(_ roomID: String, isPinned: Bool) {
        if isPinned, joinedPinnedRoomCount >= RosterProjection.pinLimit {
            recordRoomActionFailure(roomID)
            return
        }
        beginRoomMutation(roomID: roomID, kind: .pinned, desired: isPinned) { session in
            await session.setPinned(roomID: roomID, isPinned: isPinned)
        }
    }

    func setRoomMuted(_ roomID: String, isMuted: Bool) {
        beginRoomMutation(roomID: roomID, kind: .muted, desired: isMuted) { session in
            await session.setMuted(roomID: roomID, isMuted: isMuted)
        }
    }

    func setRoomLowPriority(_ roomID: String, isLowPriority: Bool) {
        beginRoomMutation(roomID: roomID, kind: .lowPriority, desired: isLowPriority) { session in
            await session.setLowPriority(roomID: roomID, isLowPriority: isLowPriority)
        }
    }

    /// The side panel's facts for a chat (M2): when it began, the
    /// Team Spaces you share with the other person, the ignore list, and the
    /// room's power levels for the Members page. Nil when there's no session.
    func chatPanelDetails(roomID: String) async -> ChatInfoDetails? {
        guard let liveMatrix, let read = await liveMatrix.panelDetails(roomID: roomID),
              self.liveMatrix === liveMatrix else { return nil }
        let ownUserID = conversation?.ownUserID
        var details = ChatInfoDetails(
            startedAt: read.createdAt.map { Date(timeIntervalSince1970: Double($0) / 1_000) },
            ignoredUserIDs: read.ignoredUserIDs,
            members: read.members.map {
                .init(userID: $0.userID, name: $0.displayName, matrixAvatarURI: $0.avatarURL,
                      power: $0.power, membership: $0.membership)
            }
        )
        if let own = read.ownPower, let kick = read.kickLevel, let ban = read.banLevel {
            details.moderation = ChatMemberModeration(ownPower: own, kickLevel: kick, banLevel: ban)
        }
        // A person chat: the Team Spaces whose rooms you are both joined to.
        if conversation?.roomID == roomID, conversation?.kind == .person,
           let peer = read.members.first(where: { $0.userID != ownUserID && $0.membership == .joined }) {
            var names = [String]()
            for company in companyWorkspace.companyRooms()
            where await liveMatrix.isJoined(userID: peer.userID, inAnyOf: company.roomIDs) {
                names.append(company.name)
            }
            guard self.liveMatrix === liveMatrix else { return nil }
            details.teamSpaces = names
        }
        return details
    }

    /// Remove, ban or unban someone in a group's Members page.
    func moderateMember(roomID: String, userID: String, action: ChatMemberAction) async -> Bool {
        guard let liveMatrix else { return false }
        let succeeded = await liveMatrix.moderate(roomID: roomID, userID: userID, action: action)
        return succeeded && self.liveMatrix === liveMatrix
    }

    func declineInvitation(_ roomID: String) {
        Task { @MainActor [weak self] in
            _ = await self?.declineInvitationAndWait(roomID, reportsFailure: true)
        }
    }

    /// REQ-APPLE-INTEGRATIONS-01: binds the engine to this session's account
    /// (nil while the flag is off). Its inputs are read fresh per request, with
    /// cold-launch fallback to the account-scoped cached chat list before the
    /// first `/agents` HTTP read settles so first-turn `io.atum.origin` is never
    /// dropped.
    private func bindAppleSources(for matrix: LiveMatrixSession?) -> AppleSourcesEngine? {
        guard let matrix, let current = context, current.runtime === matrix.runtime else { return nil }
        let session = current.runtime.ticket.session
        guard appleSources.bind(accountID: session.userID, deviceID: session.deviceID,
                                installGeneration: current.installation.generation.uuidString) else { return nil }
        appleSources.ownAssistantIDs = { [weak self] in self?.appleOwnAssistantIDs() ?? [] }
        appleSources.assistantForRoom = { [weak self] in self?.appleAssistantForRoom($0) }
        appleSources.aiConsentGranted = { [weak self] in
            AIProviderConsentPolicy.allowsAssistantContent(self?.aiProviderConsent)
        }
        appleSources.aiConsentDidChange()
        return appleSources
    }

    private func appleOwnAssistantIDs() -> Set<String> {
        if let agents = agentsRead.value?.agents {
            return Set(agents.filter { $0.status == .active }.compactMap { $0.matrixUser?.rawValue })
        }
        guard let context, chatListSnapshotScope?.accountID == context.runtime.ticket.session.userID,
              chatListSnapshotScope?.installationID == context.installation.id else { return [] }
        return Set(cachedChatList.compactMap { row in
            guard row.isAssistantConversation, !row.isFounder,
                  let matrixUserID = row.assistantMatrixUserID, !matrixUserID.isEmpty else { return nil }
            return matrixUserID
        })
    }

    private func appleAssistantForRoom(_ roomID: String) -> String? {
        if let live = agentForRoom(roomID)?.matrixUser?.rawValue { return live }
        guard let context, chatListSnapshotScope?.accountID == context.runtime.ticket.session.userID,
              chatListSnapshotScope?.installationID == context.installation.id,
              agentsRead.value == nil || liveMatrix?.rooms.contains(where: { $0.roomID == roomID }) != true
        else { return nil }
        guard let row = cachedChatList.first(where: { $0.roomID == roomID && $0.isAssistantConversation && !$0.isFounder }),
              let matrixUserID = row.assistantMatrixUserID, !matrixUserID.isEmpty else { return nil }
        return matrixUserID
    }

    private func syncAppleSourcesAvailability() {
        let enabled = AppleSourcesFeatureFlag.isEnabled(betaFeatures: betaFeatures)
        appleSources.setFeatureEnabled(enabled)
        guard let session = liveMatrix else { return }
        session.appleSources = enabled ? bindAppleSources(for: session) : nil
        guard session.appleSources != nil, !session.hasAppleBridge else { return }
        Task { @MainActor [weak self] in
            guard self?.liveMatrix === session else { return }
            await session.syncAppleBridgeAvailability()
        }
    }

    /// Shared protected-account guard for `m.ignored_user_list` writes and the
    /// invite preview's Decline & Block button. Fails closed until agents, apps,
    /// and official accounts have loaded, and refuses self, own assistants,
    /// catalog app bots, and official accounts (including Founder).
    func canBlockUser(_ userID: String?) -> Bool {
        let assistants = agentsRead.value.map { Set($0.agents.compactMap { $0.matrixUser?.rawValue }) }
        let bots = appsRead.value.map { Set($0.apps.compactMap { $0.bot?.userID.rawValue }) }
        let officials = officialAccountsRead.value.map { response in
            var ids = Set(response.accounts.map(\.userID))
            if let founderID = response.founder?.userID { ids.insert(founderID) }
            return ids
        }
        return InvitePreview.canBlock(
            userID: userID,
            ownUserID: context?.runtime.ticket.session.userID,
            ownAssistantUserIDs: assistants,
            catalogBotUserIDs: bots,
            officialAccountUserIDs: officials
        )
    }

    /// Declines an invitation (Matrix leave) and reports the outcome, for the
    /// invite preview, which shows its own failure. With `blocking`, SDK
    /// membership (`.invited`, never `.joined`) and the room's inviter are
    /// verified first, then the inviter is added via guarded `setIgnored`
    /// before leaving: blocking is idempotent, so a retry after a failed leave
    /// succeeds when the SDK already reports `.left` or absent, even if Home's
    /// roster still lags.
    @discardableResult
    func declineInvitationAndWait(_ roomID: String, blocking inviterID: String? = nil,
                                  reportsFailure: Bool = false,
                                  onBlocked: (@MainActor (String) -> Void)? = nil) async -> Bool {
        guard let liveMatrix else { return false }
        return await performDeclineInvitation(
            roomID: roomID,
            blocking: inviterID,
            reportsFailure: reportsFailure,
            onBlocked: onBlocked,
            isCurrentSession: { [weak self, weak liveMatrix] in
                guard let self, let liveMatrix else { return false }
                return self.liveMatrix === liveMatrix
            },
            inviteState: { [weak liveMatrix] in
                await liveMatrix?.inviteDeclineState(roomID: roomID) ?? .unavailable
            },
            setIgnored: { [weak self] in
                await self?.setIgnored(userID: $0, ignored: true) ?? false
            },
            declineInvite: { [weak liveMatrix] in
                await liveMatrix?.declineInvite(roomID: roomID) ?? false
            }
        )
    }

    func performDeclineInvitation(
        roomID: String,
        blocking inviterID: String? = nil,
        reportsFailure: Bool = false,
        onBlocked: (@MainActor (String) -> Void)? = nil,
        isCurrentSession: @MainActor () -> Bool,
        inviteState: @MainActor () async -> LiveMatrixSession.InviteDeclineState,
        setIgnored: @MainActor (String) async -> Bool,
        declineInvite: @MainActor () async -> Bool
    ) async -> Bool {
        guard isCurrentSession() else { return false }
        let state = await inviteState()
        guard isCurrentSession() else { return false }

        let prior = inviteDeclineRetryInviters[roomID]
        switch state {
        case .joined:
            inviteDeclineRetryInviters.removeValue(forKey: roomID)
            return false
        case .unavailable:
            if reportsFailure { recordRoomActionFailure(roomID) }
            return false
        case .leftOrAbsent:
            guard let prior else { return false }
            if let inviterID {
                guard prior == inviterID else { return false }
            }
            suppressedInvitationIDs.insert(roomID)
            inviteDeclineRetryInviters.removeValue(forKey: roomID)
            return true
        case let .invited(resolvedInviterID):
            if let inviterID {
                let alreadyIgnored = prior.flatMap { $0 } == inviterID
                if let resolvedInviterID {
                    guard resolvedInviterID == inviterID else { return false }
                } else {
                    guard alreadyIgnored else { return false }
                }
                if !alreadyIgnored {
                    guard await setIgnored(inviterID), isCurrentSession() else { return false }
                    inviteDeclineRetryInviters[roomID] = inviterID
                    onBlocked?(inviterID)
                }
            } else if prior == nil {
                inviteDeclineRetryInviters.updateValue(nil, forKey: roomID)
            }
        }

        suppressedInvitationIDs.insert(roomID)
        let succeeded = await declineInvite()
        // A replacement session will authoritatively republish invitations;
        // keep the row suppressed until that publication resolves the
        // unknown outcome, and return false so the sheet never pretends
        // the decline succeeded or dismisses prematurely.
        guard isCurrentSession() else {
            invitationDeclinesAwaitingReplacement.insert(roomID)
            return false
        }
        if succeeded {
            inviteDeclineRetryInviters.removeValue(forKey: roomID)
        } else {
            suppressedInvitationIDs.remove(roomID)
            if reportsFailure { recordRoomActionFailure(roomID) }
        }
        return succeeded
    }

    /// The invite preview's read, with homeserver-checked inviter attribution
    /// and fail-closed block eligibility.
    func invitePreview(_ roomID: String) async -> InvitePreview.LoadResult {
        guard let liveMatrix else { return .failure(.unavailable) }
        let result = await liveMatrix.invitePreview(roomID: roomID)
        guard self.liveMatrix === liveMatrix else { return .failure(.unavailable) }
        let ownerUserID = context?.runtime.ticket.session.userID
        return result.map { details in
            var details = details
            details.attribution = InviterAttribution.classify(
                inviterID: details.inviterID,
                ownerUserID: ownerUserID,
                knownAssistantUserIDs: knownAgentAndBotUserIDs
            )
            details.canBlockInviter = canBlockUser(details.inviterID)
            return details
        }
    }

    /// "Delete chat" / "Leave group" (`ChatExitPolicy`). The row disappears once
    /// the room list publishes the leave; a failure says so on the row.
    ///
    /// Plug-and-Play A5 `I-a5`: decided when the action runs, not when the
    /// menu was built (`MobileRoomExitCoordinator`). A one-to-one room is left
    /// or forgotten only when positively resolved as a person's; until then,
    /// and for any room a bot hint names, it is only hidden on this phone.
    func exitRoom(_ roomID: String, _ action: ChatExitAction) {
        guard let liveMatrix, let accountID = context?.runtime.ticket.session.userID else { return }
        let store = LastPersonalChatStore(matrixUserID: accountID)
        let generation = appAccountGeneration
        let epoch = liveMatrix.sessionEpoch
        Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await MobileRoomExitCoordinator.perform(
                roomID: roomID, action: action,
                evidence: { await self.botRoomExitEvidence(roomID, matrix: liveMatrix) },
                session: liveMatrix,
                hide: { self.hideRoomInsteadOfExit($0, matrix: liveMatrix) },
                isCurrent: {
                    self.liveMatrix === liveMatrix && liveMatrix.sessionEpoch == epoch
                        && self.appAccountGeneration == generation && !self.signOutInProgress
                        && self.context?.runtime.ticket.session.userID == accountID
                },
                willExit: { store.beginExit(roomID) }
            )
            guard case let .exited(succeeded) = outcome, self.liveMatrix === liveMatrix,
                  liveMatrix.sessionEpoch == epoch, self.appAccountGeneration == generation else { return }
            if succeeded, action == .deleteChat { store.clearExit(roomID) }
            store.pruneExitedRooms(membership: liveMatrix.roomMembership)
            if !succeeded { self.recordRoomActionFailure(roomID) }
        }
    }

    static func botIdentityScope(_ runtime: MatrixLiveRuntime) -> BotIdentityCacheScope {
        BotIdentityCacheScope(accountUserID: runtime.ticket.session.userID,
                              homeserver: runtime.ticket.session.homeserver)
    }

    /// Everything that could name `roomID` as a bot's, read now.
    private func botRoomExitEvidence(_ roomID: String,
                                     matrix: LiveMatrixSession) async -> MobileBotRoomExitPolicy.Evidence? {
        guard self.liveMatrix === matrix, let current = context,
              let row = matrix.rooms.first(where: { $0.roomID == roomID }) else { return nil }
        let ownUserID = current.runtime.ticket.session.userID
        var hinted = Set(row.memberUserIDs).union(row.sampledMemberUserIDs)
        if let sender = row.latestSenderID, sender != ownUserID { hinted.insert(sender) }
        let marker = await matrix.appBotMarkerState(roomID: roomID)
        guard let others = await matrix.loadedOtherMembers(roomID: roomID),
              self.liveMatrix === matrix, context?.runtime === current.runtime else { return nil }
        hinted.formUnion(others)
        var pointers = MobileBotRoomExitPolicy.PointersState.loading
        if others.count == 1 {
            guard marker == .absent else { return nil }
            guard let read = await appBotPointersExitState(matrix: matrix, runtime: current.runtime)
            else { return nil }
            pointers = read
            // A positive sync can race the 404 or a later membership/pointer read.
            if await matrix.hasCachedAppBotMarker(roomID: roomID) { return nil }
            pointers.namedRoomIDs.formUnion(appBotPointers.values)
        }
        guard self.liveMatrix === matrix, context?.runtime === current.runtime,
              let latest = matrix.cachedJoinedRoomRow(roomID),
              latest.memberCount == row.memberCount,
              matrix.exitMembershipIsCurrent(roomID: roomID, count: latest.memberCount)
        else { return nil }
        hinted.formUnion(latest.memberUserIDs)
        hinted.formUnion(latest.sampledMemberUserIDs)
        if let sender = latest.latestSenderID, sender != ownUserID { hinted.insert(sender) }
        let peer = MobileBotRoomExitPolicy.Evidence.peer(others, memberCount: latest.memberCount)
        return MobileBotRoomExitPolicy.Evidence(
            roomID: roomID, memberCount: latest.memberCount, otherMember: peer,
            hintedUserIDs: hinted,
            liveCatalogBotUserIDs: Set(appsRead.value?.apps.compactMap { $0.bot?.userID.rawValue } ?? []),
            cachedBotUserIDs: botIdentityCache?.members ?? [],
            marker: marker, pointers: pointers
        )
    }

    /// Read keyed account data only after sync. A fresh v1 catalog can
    /// omit an app, so scanning its keys cannot prove *all* pointers absent.
    private func appBotPointersExitState(matrix: LiveMatrixSession,
                                         runtime: MatrixLiveRuntime) async -> MobileBotRoomExitPolicy.PointersState? {
        let serial = appCatalogPublishSerial
        return await MobileBotRoomExitPolicy.PointersState.scanCatalog(
            appIDs: appsRead.value?.apps.map { $0.appID.rawValue } ?? [],
            seen: Set(appBotPointers.values),
            canRead: {
                self.liveMatrix === matrix && self.context?.runtime === runtime
                    && self.appsRead.condition == .fresh && self.appCatalogPublishSerial == serial
                    && FirstRunMarkerReadiness.canRead(sessionReady: matrix.isReady,
                                                      completedInitialSync: matrix.hasCompletedInitialSync)
            },
            read: { try await runtime.appBotPointerNamedRoomID(appID: $0) }
        )
    }

    /// The exit became a hide: a bot room hides with its duplicates, any
    /// other room only on this phone, until a newer message.
    private func hideRoomInsteadOfExit(_ roomID: String, matrix: LiveMatrixSession) {
        guard self.liveMatrix === matrix else { return }
        let room = matrix.rooms.first(where: { $0.roomID == roomID })
        if let room, botUserID(for: room) != nil {
            hideAppRooms(startingAt: roomID, outcome: "hidden_from_exit")
            return
        }
        context.map { LastPersonalChatStore(matrixUserID: $0.runtime.ticket.session.userID) }?.forget(roomID)
        let nowMillis = UInt64(max(0, Date().timeIntervalSince1970 * 1000))
        hiddenRooms.hide(roomID: roomID, latestTimestamp: room?.latestTimestamp, nowMillis: nowMillis)
        discardRoomDrafts(roomID)
        hiddenRoomStore?.save(hiddenRooms)
        LiveFlowLog.botRoom(.hide, outcome: "exit_hidden_unresolved", roomID: roomID)
        if conversation?.roomID == roomID { closeConversation() }
    }

    /// Ignore or unignore a person (Matrix `m.ignored_user_list`).
    func setIgnored(userID: String, ignored: Bool) async -> Bool {
        guard let liveMatrix else { return false }
        return await performSetIgnored(
            userID: userID,
            ignored: ignored,
            isCurrentSession: { [weak self, weak liveMatrix] in
                guard let self, let liveMatrix else { return false }
                return self.liveMatrix === liveMatrix
            },
            canBlock: { [weak self] in self?.canBlockUser($0) ?? false },
            write: { [weak liveMatrix] uid, flag in
                await liveMatrix?.setIgnored(userID: uid, ignored: flag) ?? false
            }
        )
    }

    func performSetIgnored(
        userID: String,
        ignored: Bool,
        isCurrentSession: @MainActor () -> Bool,
        canBlock: @MainActor (String) -> Bool,
        write: @MainActor (String, Bool) async -> Bool
    ) async -> Bool {
        guard isCurrentSession() else { return false }
        if ignored, !canBlock(userID) { return false }
        let succeeded = await write(userID, ignored)
        return succeeded && isCurrentSession()
    }

    func ignoredPeople() async -> [IgnoredPerson]? {
        await liveMatrix?.ignoredPeople()
    }

    /// Hides an app room only in this phone's ledger. The Matrix room and its
    /// history stay intact, and every duplicate room for the same app bot is
    /// hidden with it so the synthetic app row reopens the canonical choice.
    func hideAppRoom(_ roomID: String) {
        hideAppRooms(startingAt: roomID, outcome: "hidden_from_delete")
    }

    /// The phone first run appears only in the real default assistant's open
    /// chat, only while the account-wide marker is still unseen, and only with
    /// a live, current marker owner. It never renames an existing assistant
    /// automatically and never manufactures `Atum Bot`.
    func firstRunContext(roomID: String) -> FirstRunContext? {
        guard firstRunMarker == .unseen,
              firstRunVerifiedRoomID == roomID,
              case let .signedIn(account) = stage,
              let current = context,
              let matrix = liveMatrix,
              FirstRunMarkerReadiness.canRead(sessionReady: matrix.isReady,
                                              completedInitialSync: matrix.hasCompletedInitialSync,
                                              syncHealthy: matrix.isSyncHealthy),
              let owner = firstRunMarkerCoordinator,
              owner.isCurrent,
              let agent = firstRunAgent(roomID: roomID),
              conversation?.roomID == roomID,
              conversation?.kind == .assistant,
              let room = matrix.rooms.first(where: { $0.roomID == roomID }),
              botUserID(for: room) == nil else { return nil }

        let accountID = current.runtime.ticket.session.userID
        let deviceID = current.runtime.ticket.session.deviceID
        let persistedName = agent.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !persistedName.isEmpty else { return nil }

        return FirstRunContext(
            accountID: accountID,
            deviceID: deviceID,
            assistantID: agent.id.rawValue,
            marker: firstRunMarker,
            personDisplayName: account.displayName,
            persistedAssistantName: persistedName,
            assistantIsDefault: agent.isDefault
        )
    }

    private func firstRunAgent(roomID: String) -> AgentsResponse.Agent? {
        guard let agent = agentForRoom(roomID), agent.isDefault, agent.status == .active else { return nil }
        return agent
    }

    private func firstRunMarkerCoordinator(for current: Context,
                                           matrix: LiveMatrixSession) -> FirstRunMarkerCoordinator {
        if let existing = firstRunMarkerCoordinator, existing.isCurrent { return existing }
        let owner = FirstRunMarkerCoordinator(io: .init(
            readV2: { [weak self] in
                try await matrix.fetchFreshGlobalAccountData(
                    eventType: FirstRunMarkerRecord.v2EventType,
                    preferredRoomID: self?.conversation?.roomID
                )
            },
            readLegacyV1: { [weak self] in
                try await matrix.fetchFreshGlobalAccountData(
                    eventType: FirstRunMarkerRecord.legacyV1EventType,
                    preferredRoomID: self?.conversation?.roomID
                )
            },
            writeV2: { payload in
                try await current.runtime.client.setAccountData(
                    eventType: FirstRunMarkerRecord.v2EventType,
                    content: payload
                )
            },
            isCurrent: { [weak self] in
                guard let self, case .signedIn = self.stage,
                      self.context?.runtime === current.runtime,
                      self.liveMatrix === matrix,
                      FirstRunMarkerReadiness.canRead(sessionReady: matrix.isReady,
                                                      completedInitialSync: matrix.hasCompletedInitialSync,
                                                      syncHealthy: matrix.isSyncHealthy) else {
                    return false
                }
                return true
            },
            nowMilliseconds: {
                Int64(Date().timeIntervalSince1970 * 1_000)
            }
        ))
        firstRunMarkerCoordinator = owner
        firstRunMarker = .unknown
        firstRunVerifiedRoomID = nil
        return owner
    }

    /// Reads the account-wide marker from the homeserver on product/foreground
    /// refresh, chat entry, and sync recovery. A failure or offline sync state
    /// leaves an unseen account unknown (never an offer); an existing answer
    /// stays latched. When `forOpenedRoomID` is provided, presenting in that
    /// chat requires this live server read to confirm `.unseen`.
    private func refreshFirstRunMarker(forOpenedRoomID openedRoomID: String? = nil) async {
        guard case .signedIn = stage, let current = context, let matrix = liveMatrix else {
            firstRunMarkerCoordinator?.reset()
            firstRunMarkerCoordinator = nil
            firstRunMarker = .unknown
            firstRunVerifiedRoomID = nil
            firstRunVerificationEpoch &+= 1
            return
        }
        guard FirstRunMarkerReadiness.canRead(sessionReady: matrix.isReady,
                                              completedInitialSync: matrix.hasCompletedInitialSync,
                                              syncHealthy: matrix.isSyncHealthy) else {
            firstRunVerifiedRoomID = nil
            firstRunVerificationEpoch &+= 1
            if firstRunMarker != .answered {
                firstRunMarkerCoordinator?.reset()
                firstRunMarkerCoordinator = nil
                firstRunMarker = .unknown
            }
            return
        }
        let verificationEpoch = firstRunVerificationEpoch
        let owner = firstRunMarkerCoordinator(for: current, matrix: matrix)
        await owner.refresh()
        guard firstRunMarkerCoordinator === owner, owner.isCurrent else { return }
        firstRunMarker = owner.state
        if owner.state == .unseen {
            let targetRoomID = openedRoomID ?? conversation?.roomID
            if let targetRoomID,
               firstRunVerificationEpoch == verificationEpoch,
               conversation?.roomID == targetRoomID {
                firstRunVerifiedRoomID = targetRoomID
            }
        } else {
            firstRunVerifiedRoomID = nil
        }
    }

    func chatHeaderSeed(roomID: String) -> ChatHeaderSeed? {
        guard let conversation, conversation.roomID == roomID,
              let room = conversationOpenedRoom, room.id == roomID,
              companyWorkspace.personalChatRestoreClassification(roomID) == .personal else { return nil }
        let matrixRoom = liveMatrix?.rooms.first { $0.roomID == roomID }
        if let matrixRoom, !PersonalChatRestorePolicy.isLocalPersonalCandidate(matrixRoom) { return nil }
        let subtitle: String? = switch conversation.kind {
        case .assistant: room.isFounder ? founderSubtitle : agentForRoom(roomID)?.title
        case .group: matrixRoom?.topic
        case .person: room.isFounder ? founderSubtitle : nil
        case .appBot: nil
        }
        return ChatHeaderSeed(room: room, subtitle: subtitle)
    }

    private struct ChatInfoMemoKey: Equatable {
        let roomID: String
        let title: String
        let subtitle: String?
        let kind: ChatInfoPresentation.Kind
        let avatar: LiveProductAvatar?
        let matrixAvatarURI: String?
        let avatarSHA256: String?
        let avatarCandidates: [LiveProductRemoteArt]
        let appAccent: String?
        let isPinned: Bool
        let isMuted: Bool
        let roomIsEncrypted: Bool
        let pinLimitReached: Bool
        let profiles: [LiveMatrixMemberRow]
        let knownAssistants: Set<String>
        let appBots: Set<String>
        let ownUserID: String?
        let appLanguage: String
        let actionFailureToken: UInt64
        let company: CompanyChatInfo?
        let isFounder: Bool
        let founderHandle: String?
        let isPrimaryAssistant: Bool
        let botHandle: String?
        let topic: String?
        let isLowPriority: Bool
        let offersLowPriority: Bool
    }

    @ObservationIgnored private var chatInfoCache: (key: ChatInfoMemoKey, value: ChatInfoPresentation)?
    @ObservationIgnored private var cachedThumbnailLoader: (generation: UInt64, loader: ChatThumbnailLoader)?

    /// Account-generation-scoped reference-stable box for `\.chatLoadMatrixThumbnail`
    /// so `LiveChatHost.body` re-renders never defeat `ChatRowView.equatable()`.
    var chatThumbnailLoader: ChatThumbnailLoader {
        if let cached = cachedThumbnailLoader, cached.generation == appAccountGeneration {
            return cached.loader
        }
        let generation = appAccountGeneration
        let loader = ChatThumbnailLoader { [weak self] uri, pixelSide in
            guard let self, self.appAccountGeneration == generation, case .signedIn = self.stage,
                  !self.signOutInProgress else { return nil }
            let data = await self.avatarThumbnail(uri: uri, pixelSide: pixelSide)
            guard self.appAccountGeneration == generation, case .signedIn = self.stage,
                  !self.signOutInProgress, !Task.isCancelled else { return nil }
            return data
        }
        cachedThumbnailLoader = (generation, loader)
        return loader
    }

    func chatInfoPresentation(roomID: String) -> ChatInfoPresentation? {
        // A company conversation has its own header and menu; its people are the platform's.
        guard !companyWorkspace.isConversationRoom(roomID) else { return nil }
        guard conversation?.roomID == roomID,
              let matrixRoom = liveMatrix?.rooms.first(where: { $0.roomID == roomID }) else { return nil }
        guard let room = cachedProductRooms().first(where: { $0.id == roomID })
            ?? conversationOpenedRoom.flatMap({ $0.id == roomID ? $0 : nil }) else { return nil }
        let appVerification = ChatInfoAppTier.presentation(room.appVerification)
        let company = companyChatInfo(roomID: roomID)
        let kind: ChatInfoPresentation.Kind = switch conversation?.kind {
        case .assistant?: .assistant
        case .appBot?: .app(appVerification)
        case .person?: .person
        case .group?:
            .group(memberCount: company.flatMap { $0.members.isEmpty ? nil : $0.members.count }
                   ?? Int(min(matrixRoom.memberCount, UInt64(Int.max))))
        case nil: .person
        }
        let knownAssistants = company == nil ? knownAgentAndBotUserIDs : []
        let appBots = company == nil ? catalogBotUserIDs : []
        let ownUserID = conversation?.ownUserID
        let assistant = kind == .assistant ? agentForRoom(roomID) : nil
        let assistantBotHandle: String? = (assistant?.slug ?? nil).flatMap { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        // Room-list publications carry fresh SDK member profiles too. A newer
        // member record (including a removed avatar) replaces the open-time one.
        let profiles = company == nil
            ? (matrixRoom.memberProfiles.isEmpty ? conversationMembers : matrixRoom.memberProfiles)
            : []
        let privateBot = conversation?.privateBot
        let title = privateBot == nil ? room.title : (conversation?.title ?? room.title)
        let subtitle = privateBot == nil ? (room.isFounder ? founderSubtitle
            : (kind == .assistant ? assistant?.title : nil)) : privateBot?.displayHandle
        let avatar = privateBot == nil ? room.avatar : nil
        let matrixAvatarURI = privateBot == nil ? room.matrixAvatarURL : privateBot?.avatarMxc
        let avatarSHA256 = privateBot == nil ? room.avatarSHA256 : nil
        let avatarCandidates = privateBot == nil ? room.avatarCandidates : []
        let roomIsEncrypted = matrixRoom.isEncrypted != false || conversation?.roomIsEncrypted == true
        let pinLimitReached = !room.isPinned && joinedPinnedRoomCount >= RosterProjection.pinLimit
        let actionFailureToken = roomActionFailure.roomID == roomID ? roomActionFailure.token : 0
        let resolvedFounderHandle = room.isFounder ? founderHandle : nil
        let isPrimaryAssistant = assistant?.isDefault ?? false
        let offersLowPriority = company == nil && Self.offersLowPriority(room, founderRoomID: founderRoomID)
        let key = ChatInfoMemoKey(
            roomID: roomID, title: title, subtitle: subtitle, kind: kind,
            avatar: avatar, matrixAvatarURI: matrixAvatarURI, avatarSHA256: avatarSHA256,
            avatarCandidates: avatarCandidates, appAccent: room.appAccent,
            isPinned: room.isPinned, isMuted: room.isMuted, roomIsEncrypted: roomIsEncrypted,
            pinLimitReached: pinLimitReached, profiles: profiles, knownAssistants: knownAssistants,
            appBots: appBots, ownUserID: ownUserID, appLanguage: appLanguage,
            actionFailureToken: actionFailureToken, company: company, isFounder: room.isFounder,
            founderHandle: resolvedFounderHandle, isPrimaryAssistant: isPrimaryAssistant,
            botHandle: assistantBotHandle, topic: matrixRoom.topic,
            isLowPriority: room.isLowPriority, offersLowPriority: offersLowPriority
        )
        if let cached = chatInfoCache, cached.key == key {
            return cached.value
        }
        let members = profiles.sorted { left, right in
            if (left.userID == ownUserID) != (right.userID == ownUserID) { return left.userID == ownUserID }
            let order = left.displayName.compare(right.displayName, options: [.caseInsensitive, .diacriticInsensitive],
                                                 locale: Locale(identifier: appLanguage))
            return order == .orderedSame ? left.userID < right.userID : order == .orderedAscending
        }.map { member in
            ChatInfoMember(userID: member.userID, name: member.displayName,
                           matrixAvatarURI: member.avatarURL,
                           isAssistant: knownAssistants.contains(member.userID),
                           isCurrentUser: member.userID == ownUserID,
                           isApp: appBots.contains(member.userID))
        }
        let value = ChatInfoPresentation(
            roomID: roomID, title: title, subtitle: subtitle, kind: kind,
            avatar: avatar, matrixAvatarURI: matrixAvatarURI,
            avatarSHA256: avatarSHA256, avatarCandidates: avatarCandidates,
            accent: Self.catalogAccent(room.appAccent),
            isPinned: room.isPinned, isMuted: room.isMuted,
            roomIsEncrypted: roomIsEncrypted, pinLimitReached: pinLimitReached,
            members: members, actionFailureToken: actionFailureToken,
            company: company, isFounder: room.isFounder, founderHandle: resolvedFounderHandle,
            isPrimaryAssistant: isPrimaryAssistant, botHandle: assistantBotHandle,
            topic: matrixRoom.topic, isLowPriority: room.isLowPriority,
            offersLowPriority: offersLowPriority
        )
        chatInfoCache = (key, value)
        return value
    }

    /// `RosterProjection.offersLowPriority` for one chat-list row.
    private static func offersLowPriority(_ room: LiveProductRoom, founderRoomID: String?) -> Bool {
        let kind: RosterProjection.Room.Kind
        switch room.kind {
        case .people: kind = .person
        case .group: kind = .group
        case .agent: return false
        }
        let projected = RosterProjection.Room(id: room.id, kind: kind,
                                              membership: room.isInvitation ? .invited : .joined,
                                              isFavourite: room.isPinned, isLowPriority: room.isLowPriority)
        return RosterProjection.offersLowPriority(roomID: room.id, rooms: [projected],
                                                  founderRoomID: founderRoomID)
    }

    /// What each assistant is for (the one-line title it was given), by agent
    /// ID, for Settings > Assistants.
    var assistantTitles: [String: String] {
        assistantRoster.agents.reduce(into: [:]) { titles, agent in
            guard let title = agent.title, !title.isEmpty,
                  titles[agent.id.rawValue] == nil else { return }
            titles[agent.id.rawValue] = title
        }
    }

    var assistantDisplayRoster: NativeDisplayRefresh.State<[NativeDisplayAssistant]> {
        var roster = nativeDisplay.roster
        if let entry = roster.entry {
            let privatePrincipals = companyWorkspace.privateCosBindings.agentPrincipals
            var seen = Set<NativeID>()
            let rows = assistantRoster.agents.compactMap(NativeDisplayAssistant.init) + entry.value
            roster.entry = .init(value: rows.filter {
                seen.insert($0.id).inserted && !assistantRoster.retiredIDs.contains($0.id)
                    && !privatePrincipals.contains($0.identity.principal.rawValue)
            },
                                 observedAt: entry.observedAt)
        }
        return roster
    }

    func assistantDefinitionActions(roomID: String) -> AssistantDefinitionActions? {
        guard domainClient != nil, agentForRoom(roomID) != nil else { return nil }
        return AssistantDefinitionActions(
            read: { [weak self] in
                guard let self else { return .failed }
                return await self.readAssistantDefinition(roomID: roomID)
            },
            save: { [weak self] snapshot, definition in
                guard let self else { return .failed }
                return await self.saveAssistantDefinition(roomID: roomID,
                                                          snapshot: snapshot,
                                                          definition: definition)
            },
            rename: { [weak self] snapshot, name in
                guard let self else { return .failed }
                return await self.renameAssistantDefinition(roomID: roomID,
                                                            snapshot: snapshot, name: name)
            }
        )
    }

    /// The loaded place for this assistant, suitable for the card, chat title and roster.
    /// Falls back to persisted `NativeDisplaySnapshots` before the first live read
    /// resolves on cold launch; live reads always revalidate and replace it truthfully.
    func assistantPlace(roomID: String) -> AgentPlaceProjection? {
        if let binding = assistantProjectionBinding(roomID: roomID) {
            return assistantProjections.place(for: binding.agent)
        }
        guard case .signedIn = stage, !signOutInProgress, !rosterAccessWithdrawn,
              agentsRead.value == nil || liveMatrix?.rooms.contains(where: { $0.roomID == roomID }) != true,
              let saved = savedChatList?.first(where: { $0.roomID == roomID }),
              let rawID = saved.assistantID, let rawPrincipal = saved.assistantPrincipal,
              let id = try? NativeID(rawID), let principal = try? NativeID(rawPrincipal) else { return nil }
        let key = NativeDisplayAssistantID(id: id, principal: principal)
        guard nativeDisplay.roster.entry?.value.contains(where: { $0.identity == key }) == true else { return nil }
        return assistantProjections.place(forKey: key)
    }

    func loadAssistantPlace(roomID: String, refresh: Bool = false) async {
        guard let binding = assistantProjectionBinding(roomID: roomID) else { return }
        await assistantProjections.loadPlace(for: binding.agent, client: binding.client, accountID: binding.accountID,
                                             isCurrent: binding.isCurrent, refresh: refresh)
    }

    func assistantPlaceBindingID(roomID: String) -> AssistantPlaceBindingID? {
        assistantProjectionBinding(roomID: roomID)?.id
    }

    private typealias AssistantProjectionBinding = (
        agent: AgentsResponse.Agent, client: NativeDomainClient, accountID: String,
        id: AssistantPlaceBindingID, isCurrent: NativeDispatchGate
    )

    private func assistantProjectionBinding(roomID: String) -> AssistantProjectionBinding? {
        guard let agent = agentForRoom(roomID) else { return nil }
        return assistantProjectionBinding(for: agent)
    }

    private func assistantProjectionBinding(for agent: AgentsResponse.Agent) -> AssistantProjectionBinding? {
        guard case .signedIn = stage, !signOutInProgress,
              let accountID = context?.runtime.ticket.session.userID, let generation = nativeDisplay.generation,
              let client = domainClient, agent.status == .active else { return nil }
        let id = AssistantPlaceBindingID(accountID: accountID, generation: generation,
                                        client: ObjectIdentifier(client), agentID: agent.id,
                                        principal: agent.principal)
        return (agent, client, accountID, id, { [weak self] in
            guard let self, case .signedIn = self.stage, !self.signOutInProgress,
                  self.context?.runtime.ticket.session.userID == accountID, self.nativeDisplay.generation == generation,
                  self.domainClient === client else { return false }
            return self.agentsRead.value?.agents.contains {
                $0.id == agent.id && $0.principal == agent.principal && $0.status == .active
            } == true
        })
    }

    private func refreshAssistantPlaceAfterChange(roomID: String, client: NativeDomainClient, principal: NativeID,
                                                 update: LiveAssistantProjections.PlaceUpdate? = nil,
                                                 extraFence: NativeDispatchGate? = nil) {
        guard extraFence?() != false,
              let binding = assistantProjectionBinding(roomID: roomID), binding.client === client,
              binding.agent.principal == principal else { return }
        refreshAssistantPlace(binding, update: update, extraFence: extraFence)
    }

    private func refreshAssistantPlace(_ binding: AssistantProjectionBinding,
                                       update: LiveAssistantProjections.PlaceUpdate? = nil,
                                       extraFence: NativeDispatchGate? = nil) {
        let effectiveCurrent: NativeDispatchGate = if let extraFence {
            { binding.isCurrent() && extraFence() }
        } else {
            binding.isCurrent
        }
        Task { [assistantProjections] in
            await assistantProjections.loadPlace(for: binding.agent, client: binding.client,
                                                 accountID: binding.accountID, isCurrent: effectiveCurrent,
                                                 refresh: true, update: update)
        }
    }

    func assistantModelActions(roomID: String) -> AssistantModelActions? {
        guard let accountID = context?.runtime.ticket.session.userID,
              let client = domainClient, let agent = agentForRoom(roomID) else { return nil }
        let current = modelPickerScope(client: client, roomID: roomID, principal: agent.principal)
        return AssistantModelActions(
            matrixAccountID: accountID,
            read: { [weak self] in
                guard let self, current() else { return .failed }
                return await self.readAssistantModels(roomID: roomID)
            },
            save: { [weak self] snapshot, model, effort, requestID, work, selectionIsCurrent in
                guard let self, current() else { return .failed }
                return await self.saveAssistantModel(roomID: roomID, snapshot: snapshot,
                                                     model: model, effort: effort, requestID: requestID,
                                                     work: work, selectionIsCurrent: selectionIsCurrent)
            },
            faceKey: .init(accountID: accountID, roomID: roomID, principal: agent.principal.rawValue),
            isCurrent: current,
            // REQ-WORK-CONSENT-UX-01: the private assistant chat's consent card
            // and fallback-line Allow; never a company or Chief of Staff room.
            workConsent: admitsWorkConsent(roomID: roomID) ? workConsentActions() : nil,
            // The same chats only: Mac priority and "Answered on" are personal.
            ownMacs: admitsWorkConsent(roomID: roomID)
                ? OwnMacAccess(store: workRelayPriorityStore, agentPrincipal: agent.principal) : nil
        )
    }

    func assistantModelDestinationActions(roomID: String) -> AssistantModelDestinationActions? {
        guard let accountID = context?.runtime.ticket.session.userID,
              let client = domainClient, let agent = agentForRoom(roomID) else { return nil }
        let current = modelPickerScope(client: client, roomID: roomID, principal: agent.principal)
        return AssistantModelDestinationActions(
            matrixAccountID: accountID,
            isCurrent: current,
            read: { [weak self] in
                guard let self, current() else { return .unavailable }
                return await self.readAssistantModelDestinations(roomID: roomID)
            },
            readOffer: { [weak self] in
                guard let self, current() else { return .unavailable }
                return await self.readAssistantModels(roomID: roomID)
            },
            save: { [weak self] snapshot, destination, model, effort, requestID in
                guard let self, current() else { return .refused(nil) }
                return await self.saveAssistantModelDestination(
                    roomID: roomID, snapshot: snapshot, destination: destination,
                    model: model, effort: effort, requestID: requestID
                )
            },
            subscriptions: AssistantSubscriptionActions(
                read: PhoneSubscriptionAccountReads(
                    chatGPT: { try await client.chatGPTRelayStatus() },
                    openCodeGo: { try await client.providerConnectionsStatus() },
                    accountConnections: { try await client.accountConnections() },
                    isCurrent: current
                ),
                save: { [weak self] snapshot, source, model, effort, requestID, consent, isSelectionCurrent in
                    guard isSelectionCurrent() else { return .cancelled }
                    guard let self, current() else { return .refused(nil) }
                    return await self.saveAssistantModelSubscription(
                        roomID: roomID, snapshot: snapshot, source: source,
                        model: model, effort: effort, requestID: requestID, consent: consent,
                        isSelectionCurrent: isSelectionCurrent
                    )
                },
                // Bound to the client and scope this picker opened with: a
                // sign-out, account switch or another assistant never lends
                // its answer to this pick.
                training: ChatGPTTrainingActions(
                    read: { [weak self] in
                        guard let self, current() else { return nil }
                        return await self.readChatGPTTraining(client: client, isCurrent: current)
                    },
                    confirm: { [weak self] connectionID, isSelectionCurrent in
                        guard let self else { return .unavailable }
                        return await self.confirmChatGPTTraining(client: client, connectionID: connectionID) {
                            current() && isSelectionCurrent()
                        }
                    }
                ),
                makeConnectionsPoll: { Self.accountPlanPoll(client: client, isCurrent: current) }
            ),
            makeWorkSelection: { [weak self] in
                guard let self, current(),
                      AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent) else { return nil }
                let principal = agent.principal
                if let shared = self.modelBootstrapStore.sharedWorkSelection(for: principal) {
                    return shared
                }
                let calls = WorkSelectionCalls(
                    read: { targetPrincipal, isCurrent in
                        try await client.workSelection(agentPrincipal: targetPrincipal, isCurrent: isCurrent)
                    },
                    readEligibility: { targetPrincipal, isCurrent in
                        try await client.workPlanEligibility(agentPrincipal: targetPrincipal, isCurrent: isCurrent)
                    },
                    write: { [weak self] targetPrincipal, selection, revision, isCurrent in
                        guard let self, await self.aiConsentFreshAnswer() == .allowed, isCurrent() else {
                            throw NativeDomainClientFailure.cancelled
                        }
                        let consentRevision = self.aiConsentRevision
                        return try await client.setWorkSelection(
                            agentPrincipal: targetPrincipal, selection: selection,
                            expectedRevision: revision,
                            isCurrent: { [weak self] in
                                guard let self else { return false }
                                return isCurrent()
                                    && self.aiConsentRevision == consentRevision
                                    && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
                            }
                        )
                    },
                    readMachines: { plan, isCurrent in
                        try await client.workPlanMachines(plan: plan, isCurrent: isCurrent)
                    }
                )
                let picker = PhoneModelPickerWorkSelection(
                    agentPrincipal: principal,
                    calls: calls,
                    isCurrent: current,
                    onSaveCompleted: { [weak self] reconciled, saveGate in
                        guard let self, current(), saveGate(),
                              AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent) else { return }
                        let consentRevision = self.aiConsentRevision
                        let liveFence: NativeDispatchGate = { [weak self] in
                            guard let self else { return false }
                            return current()
                                && saveGate()
                                && self.aiConsentRevision == consentRevision
                                && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
                        }
                        self.modelBootstrapStore.recordWorkSelection(reconciled, for: principal)
                        self.refreshAssistantPlaceAfterChange(roomID: roomID, client: client, principal: principal,
                                                              update: .work(reconciled), extraFence: liveFence)
                    },
                    onWriteInvalidated: { [weak self] in
                        guard let self, current() else { return }
                        self.modelBootstrapStore.invalidate(agentPrincipal: principal)
                    }
                )
                self.workModelPickers.add(picker)
                return picker
            },
            faceKey: .init(accountID: accountID, roomID: roomID, principal: agent.principal.rawValue),
            bootstrapStore: modelBootstrapStore,
            agentPrincipal: agent.principal
        )
    }

    func assistantHomeActions(roomID: String) -> AssistantHomeActions? {
        guard let accountID = context?.runtime.ticket.session.userID,
              let client = domainClient, agentForRoom(roomID) != nil else { return nil }
        return AssistantHomeActions(
            matrixAccountID: accountID,
            // Owner writes are bearer-authorized on the authenticated phone channel.
            read: { [weak self] in
                guard let self else { return .failed }
                return await self.readAssistantHome(roomID: roomID)
            },
            catalog: { [weak self] deviceID in
                guard let self else { return .failed }
                return await self.readAssistantHomeCatalog(roomID: roomID, deviceID: deviceID)
            },
            preflight: { [weak self] input, requestID in
                guard let self else { return .failure(NativeDomainClientFailure.cancelled) }
                return await self.preflightAssistantHome(roomID: roomID, input: input, requestID: requestID)
            },
            move: { [weak self] input, requestID in
                guard let self else { return .failure(NativeDomainClientFailure.cancelled) }
                return await self.moveAssistantHome(roomID: roomID, input: input, requestID: requestID)
            },
            cancel: { [weak self] input, requestID in
                guard let self else { return .failure(NativeDomainClientFailure.cancelled) }
                return await self.cancelAssistantHomeMove(roomID: roomID, input: input, requestID: requestID)
            },
            progress: { [weak self] moveID in
                guard let self else { return .failure(NativeDomainClientFailure.cancelled) }
                return await self.readAssistantHomeProgress(roomID: roomID, moveID: moveID)
            },
            writeModel: { [weak self] input, requestID in
                guard let self else { return .failure(NativeDomainClientFailure.cancelled) }
                return await self.writeAssistantHomeModel(roomID: roomID, input: input, requestID: requestID)
            },
            application: { [weak self] in
                guard let self else { return nil }
                return await self.readAssistantHomeApplication(roomID: roomID)
            }
        )
    }

    private func assistantTurnStopRoute(roomID: String) -> CloudAssistantTurnStop? {
        guard conversation?.roomID == roomID, conversation?.kind == .assistant,
              liveMatrix?.isReady == true, agentsRead.condition == .fresh,
              let agent = agentForRoom(roomID) else { return nil }
        return CloudAssistantTurnStop(agent: agent, roomID: roomID,
                                      routeAvailable: domainClient != nil)
    }

    func assistantTurnStopActions(roomID: String) -> AssistantTurnStopActions? {
        guard let store = conversation, let client = domainClient,
              let route = assistantTurnStopRoute(roomID: roomID) else { return nil }
        let generation = assistantLifecycleGeneration
        let accountGeneration = appAccountGeneration
        let unavailableTargets = assistantTurnStopUnavailable[route.agentPrincipal] ?? []
        return AssistantTurnStopActions(unavailableTargets: unavailableTargets,
                                        supportsScheduledStop: route.supportsScheduledStop) { [weak self, weak store] intent in
            guard let self, let store, self.conversation === store, self.domainClient === client,
                  self.appAccountGeneration == accountGeneration,
                  self.assistantLifecycleGeneration == generation,
                  self.assistantTurnStopRoute(roomID: roomID) == route else { return .failed }
            if self.appleSources.isFeatureEnabled, case let .turn(eventID) = intent.target {
                self.appleSources.cancelPending(ownerEventID: eventID)
            }
            var unavailableTarget: AssistantTurnStopIntent.Target?
            let result = await route.stop(intent, using: client,
                                          unavailableTargets: self.assistantTurnStopUnavailable[route.agentPrincipal] ?? [],
                                          onRouteUnavailable: { unavailableTarget = $0 })
            // The initiated request belongs to the account and exact target,
            // even when the app has since closed or reopened its room.
            guard self.appAccountGeneration == accountGeneration else { return .failed }
            if let unavailableTarget, self.domainClient === client,
               self.assistantLifecycleGeneration == generation {
                self.assistantTurnStopUnavailable[route.agentPrincipal, default: []].insert(unavailableTarget)
            }
            return result
        }
    }

    func assistantAvatarActions(roomID: String) -> AssistantAvatarActions? {
        guard domainClient != nil, agentForRoom(roomID) != nil else { return nil }
        return AssistantAvatarActions(save: { [weak self] image in
            guard let self else { return .failed }
            return await self.saveAssistantAvatar(roomID: roomID, image: image)
        })
    }

    // MARK: AS-4 retire, AS-5 handle, AS-3 create follow-ups

    /// Desktop's "Delete {name}…" (AS-4): non-primary only. Retiring is one
    /// platform transaction; only after it succeeds does the phone take this
    /// chat off the list (desktop `retired-agent-rooms.ts`: leave + forget, an
    /// account-wide Delete chat that keeps history on the server). A failure
    /// changes nothing here.
    func assistantRetireActions(roomID: String) -> AssistantRetireActions? {
        guard domainClient != nil, let agent = agentForRoom(roomID), !agent.isDefault else { return nil }
        let assistantID = agent.id
        return AssistantRetireActions(retire: { [weak self] in
            guard let self else { return .failed }
            return await self.retireAssistant(roomID: roomID, assistantID: assistantID)
        })
    }

    private func retireAssistant(roomID: String, assistantID: NativeID) async -> AssistantRetireResult {
        guard let current = context, !signOutInProgress, let client = domainClient, let agent = agentForRoom(roomID),
              agent.id == assistantID, !agent.isDefault else { return .failed }
        let installation = current.installation
        guard await aiConsentFreshAnswer() == .allowed,
              context?.installation == installation, !signOutInProgress,
              domainClient === client, agentForRoom(roomID)?.id == assistantID else { return .failed }
        let consentRevision = aiConsentRevision
        let oneToOne = (liveMatrix?.rooms.first(where: { $0.roomID == roomID })?.memberCount ?? 3) <= 2
            || cachedChatList.contains { $0.roomID == roomID && $0.isAssistantConversation }
        do {
            _ = try await client.retireAgent(assistantID: assistantID) { [weak self] in
                guard let self else { return false }
                return self.context?.installation == installation && !self.signOutInProgress
                    && self.domainClient === client && self.agentForRoom(roomID)?.id == assistantID
                    && self.aiConsentRevision == consentRevision
                    && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
            }
        } catch {
            LiveFlowLog.creation(.assistant, outcome: "retire_failed")
            return .failed
        }
        LiveFlowLog.creation(.assistant, outcome: "retired")
        guard context?.installation == current.installation, !signOutInProgress else { return .retired }
        let identity = NativeDisplayAssistantID(agent)
        nativeDisplay.removeAssistant(identity)
        assistantProjections.removeAssistant(identity)
        assistantRoster.retire(agent)
        if oneToOne { retiredAssistantRoomIDs.insert(roomID) }
        if let liveMatrix { invalidateCachedRosterPreviews(using: liveMatrix, rooms: liveMatrix.rooms) }
        if let response = agentsRead.value {
            let condition = agentsRead.condition
            agentsRead.receive(response.retiring(assistantRoster.retiredIDs))
            if condition != .fresh { agentsRead.fail(condition) }
        }
        if let domainClient {
            configureCommerceTargets(client: domainClient, accountID: current.runtime.ticket.session.userID)
        }
        if oneToOne {
            LastPersonalChatStore(matrixUserID: current.runtime.ticket.session.userID).beginExit(roomID)
        } else {
            refreshConversationIdentity()
        }
        if let domainClient { _ = await refreshAgentRoster(using: domainClient) }
        // Only the owner's one-to-one chat with it leaves the list; a room
        // with anyone else in it stays, as on desktop.
        if oneToOne, context?.installation == current.installation, !signOutInProgress, let matrix = liveMatrix {
            if await matrix.exit(roomID: roomID, forget: true) == false, liveMatrix === matrix {
                _ = await matrix.exit(roomID: roomID, forget: true)
            }
        }
        return .retired
    }

    /// Settings › Account › Public handle: the signed-in person's own
    /// directory calls (no `assistantId`; the bearer names the person). Each
    /// call is bound to this account and this domain client: after sign-out,
    /// an account switch or a replaced session it refuses (`cancelled`)
    /// before sending, and a claim or rename stops at dispatch. Reads and
    /// changes run in order on `handleChanges`, whichever editor asked, so an
    /// older answer never lands over a newer one; answers update the
    /// verified-handle cache, so the header, the account menu and Settings
    /// show the new handle at once. A replayed change publishes a fresh
    /// `current`, never its historical answer.
    func accountHandleActions() -> AccountHandleActions? {
        guard let liveClient = domainClient, let owner = context?.runtime.ticket.session.userID else { return nil }
        let isCurrent: NativeDispatchGate = { [weak self] in
            guard let self else { return false }
            return self.domainClient === liveClient && self.context?.runtime.ticket.session.userID == owner
        }
        let bound: @MainActor () throws -> NativeDomainClient = {
            guard isCurrent() else { throw NativeDomainClientFailure.cancelled }
            return liveClient
        }
        let directory = AccountHandleDirectory(
            current: { try await bound().aliasCurrent() },
            claim: { try await bound().aliasClaim($0, isCurrent: isCurrent) },
            rename: { try await bound().aliasRename($0, isCurrent: isCurrent) },
            isCurrent: isCurrent,
            adopt: { [weak self] handle in self?.handleStore.adoptOwnHandle(handle, for: owner) },
            changeStarted: { [weak self] in self?.handleStore.ownChangeStarted(for: owner) },
            changeEnded: { [weak self] in self?.handleStore.ownChangeEnded(for: owner) })
        return AccountHandleActions(
            accountID: owner,
            changes: handleChanges,
            directory: directory,
            check: { try await bound().aliasCheck(handle: $0) })
    }

    /// The card's bot handle editor (AS-5): the directory calls for this
    /// assistant, by its directory ID. Every call goes through the current
    /// domain client; a replaced session refuses rather than writing as the
    /// old one.
    func assistantHandleActions(roomID: String) -> AssistantHandleActions? {
        guard domainClient != nil, let agent = agentForRoom(roomID) else { return nil }
        return assistantHandleActions(assistantID: agent.id)
    }

    private func assistantHandleActions(assistantID: NativeID) -> AssistantHandleActions {
        let client: @MainActor () throws -> NativeDomainClient = { [weak self] in
            guard let client = self?.domainClient else { throw NativeDomainClientFailure.transportUnavailable }
            return client
        }
        return AssistantHandleActions(
            assistantID: assistantID,
            current: { try await client().aliasCurrent(assistantID: assistantID) },
            check: { try await client().aliasCheck(handle: $0, assistantID: assistantID) },
            claim: { [weak self] input in
                guard let self else { throw NativeDomainClientFailure.cancelled }
                let liveClient = try client()
                guard await self.aiConsentFreshAnswer() == .allowed, self.domainClient === liveClient else {
                    throw NativeDomainClientFailure.cancelled
                }
                let consentRevision = self.aiConsentRevision
                return try await liveClient.aliasClaim(input) { [weak self] in
                    guard let self else { return false }
                    return self.domainClient === liveClient
                        && self.aiConsentRevision == consentRevision
                        && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
                }
            },
            rename: { [weak self] input in
                guard let self else { throw NativeDomainClientFailure.cancelled }
                let liveClient = try client()
                guard await self.aiConsentFreshAnswer() == .allowed, self.domainClient === liveClient else {
                    throw NativeDomainClientFailure.cancelled
                }
                let consentRevision = self.aiConsentRevision
                return try await liveClient.aliasRename(input) { [weak self] in
                    guard let self else { return false }
                    return self.domainClient === liveClient
                        && self.aiConsentRevision == consentRevision
                        && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
                }
            }
        )
    }

    /// Checks a handle before the new assistant exists: the directory answers
    /// for "an assistant of this account", so the primary (or any of the
    /// owner's assistants) asks, as desktop's create sheet does. The platform
    /// checks again at claim time.
    var newAssistantHandleCheck: (@MainActor (NativeHandle) async throws -> AgentAliasCheck)? {
        let agents = agentsRead.value?.agents.filter { $0.status == .active } ?? []
        guard domainClient != nil,
              let checker = agents.first(where: \.isDefault) ?? agents.first else { return nil }
        let actions = assistantHandleActions(assistantID: checker.id)
        return { try await actions.check($0) }
    }

    /// The owner's assistants' names, for the create sheet's duplicate check.
    var assistantNames: [String] {
        (agentsRead.value?.agents ?? []).filter { $0.status == .active }.map(\.displayName)
    }

    /// What the create sheet finishes once the new assistant's room is open:
    /// its persona, its handle and its photo, each retried on its own.
    func assistantCreateFollowUp(roomID: String) -> AssistantCreateFollowUp? {
        guard agentForRoom(roomID) != nil else { return nil }
        return AssistantCreateFollowUp(definition: assistantDefinitionActions(roomID: roomID),
                                       avatar: assistantAvatarActions(roomID: roomID),
                                       handles: assistantHandleActions(roomID: roomID))
    }

    func assistantPresentationActions(roomID: String) -> AssistantPresentationActions? {
        guard domainClient != nil, agentForRoom(roomID) != nil else { return nil }
        return AssistantPresentationActions(
            read: { [weak self] in
                guard let self else { return .failed }
                return await self.readAssistantPresentation(roomID: roomID)
            },
            save: { [weak self] snapshot, title, mark in
                guard let self else { return .failed }
                return await self.saveAssistantPresentation(roomID: roomID, snapshot: snapshot,
                                                            title: title, mark: mark)
            }
        )
    }

    func assistantRoutineActions(roomID: String) -> AssistantRoutineActions? {
        guard domainClient != nil, let agent = agentForRoom(roomID) else { return nil }
        return AssistantRoutineActions(
            scope: agent.id.rawValue,
            read: { [weak self] in
                guard let self else { return .failed }
                return await self.readAssistantRoutines(roomID: roomID)
            },
            create: { [weak self] value in
                guard let self else { return .failed }
                return await self.createAssistantRoutine(roomID: roomID, value: value)
            },
            update: { [weak self] value in
                guard let self else { return .failed }
                return await self.updateAssistantRoutine(roomID: roomID, value: value)
            },
            run: { [weak self] value in
                guard let self else { return .failed }
                return await self.runAssistantRoutine(roomID: roomID, value: value)
            },
            delete: { [weak self] value in
                guard let self else { return .failed }
                return await self.deleteAssistantRoutine(roomID: roomID, value: value)
            },
            runs: { [weak self] routineID in
                guard let self else { return .failed }
                return await self.readAssistantRoutineRuns(roomID: roomID, routineID: routineID)
            }
        )
    }

    private func readAssistantDefinition(roomID: String) async -> AssistantDefinitionLoadResult {
        guard let client = domainClient, let agent = agentForRoom(roomID) else { return .failed }
        do {
            let value = try await client.agentDefinition(assistantID: agent.id)
            guard domainClient === client, agentForRoom(roomID)?.id == agent.id else { return .failed }
            return .value(value)
        } catch {
            return .failed
        }
    }

    private func saveAssistantDefinition(roomID: String,
                                         snapshot: AgentDefinitionSnapshot,
                                         definition: PortableAssistantDefinition)
        async -> AssistantDefinitionSaveResult {
        guard let client = domainClient, let agent = agentForRoom(roomID),
              snapshot.assistant.id == agent.id else { return .failed }
        let agentID = agent.id
        guard await aiConsentFreshAnswer() == .allowed,
              domainClient === client, agentForRoom(roomID)?.id == agentID else { return .failed }
        let consentRevision = aiConsentRevision
        do {
            let write = try AgentDefinitionWrite(snapshot: snapshot, definition: definition)
            let value = try await client.writeAgentDefinition(assistantID: agentID, value: write) { [weak self] in
                guard let self else { return false }
                return self.domainClient === client && self.agentForRoom(roomID)?.id == agentID
                    && self.aiConsentRevision == consentRevision
                    && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
            }
            guard domainClient === client, agentForRoom(roomID)?.id == agentID else { return .failed }
            return .saved(value)
        } catch let failure as NativeDomainClientFailure {
            guard case let .http(http) = failure, http.response.error == .conflict else { return .failed }
            let latest = try? await client.agentDefinition(assistantID: agentID)
            guard domainClient === client, agentForRoom(roomID)?.id == agentID else { return .failed }
            return .conflict(latest)
        } catch {
            return .failed
        }
    }

    private func renameAssistantDefinition(roomID: String,
                                           snapshot: AgentDefinitionSnapshot,
                                           name: String) async -> AssistantRenameResult {
        guard let client = domainClient, let agent = agentForRoom(roomID),
              snapshot.assistant.id == agent.id,
              let definition = snapshot.definition else { return .failed }
        let agentID = agent.id
        guard await aiConsentFreshAnswer() == .allowed,
              domainClient === client, agentForRoom(roomID)?.id == agentID else { return .failed }
        let consentRevision = aiConsentRevision
        do {
            let write = try AgentDefinitionWrite(snapshot: snapshot, displayName: name,
                                                 definition: definition)
            let value = try await client.writeAgentDefinition(assistantID: agentID, value: write) { [weak self] in
                guard let self else { return false }
                return self.domainClient === client && self.agentForRoom(roomID)?.id == agentID
                    && self.aiConsentRevision == consentRevision
                    && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
            }
            guard domainClient === client, agentForRoom(roomID)?.id == agentID else { return .failed }
            return .renamed(value)
        } catch let failure as NativeDomainClientFailure {
            switch failure {
            case let .assistantName(reason):
                return .refused(reason)
            case let .http(http) where http.response.error == .conflict:
                let latest = try? await client.agentDefinition(assistantID: agentID)
                guard domainClient === client, agentForRoom(roomID)?.id == agentID else {
                    return .failed
                }
                return .conflict(latest)
            default:
                return .failed
            }
        } catch {
            return .failed
        }
    }

    private func readAssistantModels(roomID: String) async -> AssistantModelLoadResult {
        guard let client = domainClient, let agent = agentForRoom(roomID) else { return .failed }
        let current = modelPickerScope(client: client, roomID: roomID, principal: agent.principal)
        return await readAssistantModels(for: agent.principal, client: client, isCurrent: current)
    }

    private func readAssistantModels(for principal: NativeID,
                                     client: NativeDomainClient,
                                     isCurrent: @escaping NativeDispatchGate) async -> AssistantModelLoadResult {
        do {
            let value = try await modelOfferState(for: principal).read(isCurrent: isCurrent) {
                try await client.managedModels(agentPrincipal: principal)
            }
            return .value(value)
        } catch let failure as NativeDomainClientFailure {
            if case let .http(http) = failure,
               http.response.error == .unavailable || http.response.error == .denied {
                return .unavailable
            }
            return .failed
        } catch {
            return .failed
        }
    }

    private func saveAssistantModel(roomID: String,
                                    snapshot: ManagedModelSnapshot,
                                    model: String,
                                    effort: ManagedModelEffort,
                                    requestID: NativeID, work: WorkModelSelectionSnapshot?,
                                    selectionIsCurrent: @escaping NativeDispatchGate) async -> AssistantModelSaveResult {
        guard let client = domainClient, let agent = agentForRoom(roomID),
              snapshot.agentPrincipal == agent.principal else { return .failed }
        let current = modelPickerScope(client: client, roomID: roomID, principal: agent.principal)
        guard await aiConsentFreshAnswer() == .allowed, current() else { return .failed }
        let consentRevision = aiConsentRevision
        let consentGatedSelection: NativeDispatchGate = { [weak self] in
            guard let self else { return false }
            return selectionIsCurrent()
                && self.aiConsentRevision == consentRevision
                && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
        }
        let result = await modelOfferState(for: agent.principal).save(
            from: snapshot, choice: .offer(model: model, effort: effort), requestID: requestID,
            refreshAfterSecondConflict: false,
            isCurrent: current, fetch: { try await client.managedModels(agentPrincipal: agent.principal) },
            isSelectionCurrent: consentGatedSelection
        ) { fence, id, isCurrent in
            let write = try ManagedModelWrite(requestId: id, snapshot: fence, model: model, effort: effort)
            if let work {
                return try await client.writeManagedModelEffort(
                    agentPrincipal: agent.principal, value: write, work: work,
                    isCurrent: isCurrent
                )
            }
            return try await client.writeManagedModel(agentPrincipal: agent.principal, value: write, isCurrent: isCurrent)
        }
        switch result {
        case let .saved(value):
            modelBootstrapStore.recordOffer(value, for: agent.principal)
            modelBootstrapStore.recordWorkSelection(.init(revision: value.revision, selection: nil),
                                                    for: agent.principal)
            refreshAssistantPlaceAfterChange(roomID: roomID, client: client, principal: agent.principal,
                                             update: .work(.init(revision: value.revision, selection: nil)))
            return .saved(value)
        case let .refused(latest), let .preconditionChanged(latest): return .conflict(latest)
        case .failed, .cancelled: return .failed
        }
    }

    private func readAssistantModelDestinations(roomID: String) async
        -> AssistantModelDestinationLoadResult {
        guard let client = domainClient, let agent = agentForRoom(roomID) else { return .failed }
        let current = modelPickerScope(client: client, roomID: roomID, principal: agent.principal)
        return await readAssistantModelDestinations(for: agent.principal, client: client, isCurrent: current)
    }

    private func readAssistantModelDestinations(for principal: NativeID,
                                                client: NativeDomainClient,
                                                isCurrent: @escaping NativeDispatchGate) async
        -> AssistantModelDestinationLoadResult {
        let destinationState = modelDestinationState(for: principal)
        do {
            let snapshot = try await destinationState.read(isCurrent: isCurrent) {
                try await client.managedModelDestinations(agentPrincipal: principal)
            }
            return .value(snapshot)
        } catch let failure as NativeDomainClientFailure {
            if case let .http(http) = failure,
               [.notFound, .denied, .unavailable].contains(http.response.error) {
                return .unavailable
            }
            return .failed
        } catch {
            return .failed
        }
    }

    private func readAssistantHome(roomID: String) async -> AssistantHomeLoadResult {
        guard let client = domainClient, let agent = agentForRoom(roomID) else { return .failed }
        do {
            let snapshot = try await client.agentHome(agentPrincipal: agent.principal)
            async let destinationsRead = client.managedModelDestinations(agentPrincipal: agent.principal)
            async let cloudRead = client.managedModels(agentPrincipal: agent.principal)
            let application: AgentHomeModelApplication?
            if snapshot.placement.location.deviceID != nil {
                application = try? await client.agentHomeModelApplication(agentPrincipal: agent.principal)
            } else { application = nil }
            let destinations = try await destinationsRead
            let cloud = try await cloudRead
            guard domainClient === client, agentForRoom(roomID)?.principal == agent.principal,
                  snapshot.placement.agentPrincipal == agent.principal,
                  application.map({ $0.homeID == snapshot.placement.homeID
                      && $0.homeEpoch == snapshot.placement.homeEpoch }) ?? true else { return .failed }
            return .value(AssistantHomeValue(snapshot: snapshot, destinations: destinations,
                                             cloudModels: cloud, application: application,
                                             choiceOverride: nil, pendingNextTurn: false))
        } catch let failure as NativeDomainClientFailure {
            if case let .http(http) = failure,
               [.notFound, .denied, .unavailable].contains(http.response.error) { return .unavailable }
            return .failed
        } catch { return .failed }
    }

    private func readAssistantHomeCatalog(roomID: String, deviceID: NativeID) async
        -> AssistantHomeCatalogResult {
        guard let client = domainClient, let agent = agentForRoom(roomID) else { return .failed }
        do {
            let catalog = try await client.agentHomeCatalog(agentPrincipal: agent.principal,
                                                            deviceServiceID: deviceID)
            guard domainClient === client, agentForRoom(roomID)?.principal == agent.principal else { return .failed }
            return .value(catalog)
        } catch let failure as NativeDomainClientFailure {
            if case let .http(http) = failure,
               [.notFound, .denied, .unavailable].contains(http.response.error) { return .unavailable }
            return .failed
        } catch { return .failed }
    }

    private func preflightAssistantHome(roomID: String, input: AgentHomePreflightInput,
                                        requestID: NativeID) async
        -> Result<AgentHomeMovePreflight, Error> {
        guard let client = domainClient, let agent = agentForRoom(roomID),
              input.agentPrincipal == agent.principal else {
            return .failure(NativeDomainClientFailure.invalidRequest)
        }
        guard await aiConsentFreshAnswer() == .allowed,
              domainClient === client, agentForRoom(roomID)?.principal == agent.principal else {
            return .failure(NativeDomainClientFailure.cancelled)
        }
        let consentRevision = aiConsentRevision
        do {
            let result = try await client.preflightAgentHomeMove(input, requestID: requestID) { [weak self] in
                guard let self else { return false }
                return self.domainClient === client && self.agentForRoom(roomID)?.principal == agent.principal
                    && self.aiConsentRevision == consentRevision
                    && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
            }
            guard domainClient === client, agentForRoom(roomID)?.principal == agent.principal,
                  result.common.agentPrincipal == agent.principal else {
                return .failure(NativeDomainClientFailure.invalidResponse)
            }
            guard aiConsentRevision == consentRevision,
                  AIProviderConsentPolicy.allowsAssistantContent(aiProviderConsent) else {
                return .failure(NativeDomainClientFailure.cancelled)
            }
            return .success(result)
        } catch { return .failure(error) }
    }

    private func moveAssistantHome(roomID: String, input: AgentHomeMoveInput,
                                   requestID: NativeID) async
        -> Result<AgentHomeMoveCommandResult, Error> {
        guard let client = domainClient, let agent = agentForRoom(roomID),
              input.agentPrincipal == agent.principal else {
            return .failure(NativeDomainClientFailure.invalidRequest)
        }
        guard await aiConsentFreshAnswer() == .allowed,
              domainClient === client, agentForRoom(roomID)?.principal == agent.principal else {
            return .failure(NativeDomainClientFailure.cancelled)
        }
        let consentRevision = aiConsentRevision
        do {
            let result = try await client.moveAgentHome(input, requestID: requestID) { [weak self] in
                guard let self else { return false }
                return self.domainClient === client && self.agentForRoom(roomID)?.principal == agent.principal
                    && self.aiConsentRevision == consentRevision
                    && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
            }
            guard domainClient === client, agentForRoom(roomID)?.principal == agent.principal else {
                return .failure(NativeDomainClientFailure.invalidResponse)
            }
            if case let .progress(progress) = result {
                if progress.baseStatus == .committed {
                    refreshAssistantPlaceAfterChange(roomID: roomID, client: client, principal: agent.principal,
                                                     update: .moved(progress))
                }
                return .success(result)
            }
            guard aiConsentRevision == consentRevision,
                  AIProviderConsentPolicy.allowsAssistantContent(aiProviderConsent) else {
                return .failure(NativeDomainClientFailure.cancelled)
            }
            return .success(result)
        } catch { return .failure(error) }
    }

    private func cancelAssistantHomeMove(roomID: String, input: AgentHomeCancelInput,
                                         requestID: NativeID) async
        -> Result<AgentHomeMoveCommandResult, Error> {
        guard let client = domainClient, let agent = agentForRoom(roomID),
              input.agentPrincipal == agent.principal else {
            return .failure(NativeDomainClientFailure.invalidRequest)
        }
        do {
            let result = try await client.cancelAgentHomeMove(input, requestID: requestID)
            guard domainClient === client, agentForRoom(roomID)?.principal == agent.principal else {
                return .failure(NativeDomainClientFailure.invalidResponse)
            }
            if case let .progress(progress) = result, progress.baseStatus == .committed {
                refreshAssistantPlaceAfterChange(roomID: roomID, client: client, principal: agent.principal,
                                                 update: .moved(progress))
            }
            return .success(result)
        } catch { return .failure(error) }
    }

    private func readAssistantHomeProgress(roomID: String, moveID: NativeID) async
        -> Result<AgentHomeMoveProgress, Error> {
        guard let client = domainClient, let agent = agentForRoom(roomID) else {
            return .failure(NativeDomainClientFailure.invalidRequest)
        }
        do {
            let result = try await client.agentHomeMoveProgress(agentPrincipal: agent.principal,
                                                                moveID: moveID)
            guard domainClient === client, agentForRoom(roomID)?.principal == agent.principal else {
                return .failure(NativeDomainClientFailure.invalidResponse)
            }
            if result.baseStatus == .committed {
                refreshAssistantPlaceAfterChange(roomID: roomID, client: client, principal: agent.principal,
                                                 update: .moved(result))
            }
            return .success(result)
        } catch { return .failure(error) }
    }

    private func writeAssistantHomeModel(roomID: String, input: AgentHomeModelChoiceInput,
                                         requestID: NativeID) async
        -> Result<AgentHomeModelChoiceResult, Error> {
        guard let client = domainClient, let agent = agentForRoom(roomID),
              input.agentPrincipal == agent.principal else {
            return .failure(NativeDomainClientFailure.invalidRequest)
        }
        guard await aiConsentFreshAnswer() == .allowed,
              domainClient === client, agentForRoom(roomID)?.principal == agent.principal else {
            return .failure(NativeDomainClientFailure.cancelled)
        }
        let consentRevision = aiConsentRevision
        do {
            let result = try await client.writeAgentHomeModelChoice(input, requestID: requestID) { [weak self] in
                guard let self else { return false }
                return self.domainClient === client && self.agentForRoom(roomID)?.principal == agent.principal
                    && self.aiConsentRevision == consentRevision
                    && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
            }
            guard domainClient === client, agentForRoom(roomID)?.principal == agent.principal else {
                return .failure(NativeDomainClientFailure.invalidResponse)
            }
            guard aiConsentRevision == consentRevision,
                  AIProviderConsentPolicy.allowsAssistantContent(aiProviderConsent) else {
                return .failure(NativeDomainClientFailure.cancelled)
            }
            return .success(result)
        } catch { return .failure(error) }
    }

    private func readAssistantHomeApplication(roomID: String) async -> AgentHomeModelApplication? {
        guard let client = domainClient, let agent = agentForRoom(roomID) else { return nil }
        let result = try? await client.agentHomeModelApplication(agentPrincipal: agent.principal)
        guard domainClient === client, agentForRoom(roomID)?.principal == agent.principal else { return nil }
        return result
    }

    private func saveAssistantModelDestination(roomID: String,
                                               snapshot: ManagedModelDestinationSnapshot,
                                               destination: ManagedModelDestinationID,
                                               model: String,
                                               effort: ManagedModelEffort?,
                                               requestID: NativeID) async
        -> AssistantModelDestinationSaveResult {
        let result = await saveAssistantDestinationChoice(roomID: roomID, snapshot: snapshot,
                                                          choice: .destination(destination, model: model, effort: effort),
                                                          requestID: requestID) {
            client, principal, fence, id, isCurrent in
            let write = try ManagedModelDestinationWrite(
                requestId: id, snapshot: fence, destination: destination, model: model, effort: effort
            )
            return try await client.writeManagedModelDestination(agentPrincipal: principal, value: write,
                                                                 isCurrent: isCurrent)
        }
        switch result {
        case let .saved(value): return .saved(value)
        case let .refused(latest), let .preconditionChanged(latest): return .refused(latest)
        case .cancelled: return .cancelled
        case .failed: return .refused(nil)
        }
    }

    private static func accountPlanPoll(client: NativeDomainClient?, isCurrent: @escaping @MainActor () -> Bool)
        -> AccountPlanPoll {
        AccountPlanPoll(isCurrent: isCurrent,
                        readReadiness: { await client?.workPlanReadiness() ?? .unavailable },
                        readRegistry: { try? await client?.accountConnections(.poll) })
    }

    /// Settings reads and sheet polls are bound to this account and client.
    func accountConnectionsActions() -> AccountConnectionsActions {
        let client = domainClient
        let generation = accountScopeGeneration
        let current: @MainActor () -> Bool = { [weak self] in
            self?.accountScopeGeneration == generation && self?.domainClient === client
        }
        return AccountConnectionsActions(
            scope: .init(generation: generation, client: client.map { ObjectIdentifier($0) }),
            isCurrent: current,
            read: { try? await client?.accountConnections() },
            readReadiness: { await client?.workPlanReadiness() ?? .unavailable },
            makePoll: { Self.accountPlanPoll(client: client, isCurrent: current) },
            readConsent: { plan in
                guard let client, current() else { return nil }
                return try? await client.workPlanConsent(plan: plan, isCurrent: current)
            },
            revokeConsent: { [weak self] plan in
                guard let client, current() else { return false }
                do {
                    try await client.revokeWorkPlanConsent(plan: plan, isCurrent: current)
                    self?.modelBootstrapStore.invalidateAccount()
                    return true
                } catch {
                    return false
                }
            },
            readAccountConsent: { [weak self] in
                guard let client, current() else { return nil }
                let record = try? await client.readWorkAccountConsent(isCurrent: current)
                guard current() else { return nil }
                return self?.noteWorkAccountConsent(record, generation: generation)
            },
            setAccountConsent: { [weak self] alsoWhenScheduled, resumePlan in
                guard let client, current() else { return nil }
                let record = try? await client.setWorkAccountConsent(alsoWhenScheduled: alsoWhenScheduled,
                                                                     resumePlan: resumePlan, isCurrent: current)
                guard current() else { return nil }
                if record != nil { self?.modelBootstrapStore.invalidateAccount() }
                return self?.noteWorkAccountConsent(record, generation: generation)
            },
            revokeAccountConsent: { [weak self] in
                guard let client, current() else { return nil }
                let record = try? await client.revokeWorkAccountConsent(isCurrent: current)
                guard current() else { return nil }
                if record != nil {
                    self?.modelBootstrapStore.invalidateAccount()
                    self?.modelBootstrapStore.clearDurableWorkFaces()
                }
                return self?.noteWorkAccountConsent(record, generation: generation)
            }
        )
    }

    // MARK: Work account consent (REQ-WORK-CONSENT-UX-01)

    /// This account scope's last Work consent record (from any read, Allow or
    /// switch change) and the consent notices answered or dismissed in this
    /// session. Both end with the account scope.
    private struct WorkConsentSession {
        var generation: UInt64
        var record: WorkAccountConsentRecord?
        var resolved: Set<String> = []
    }

    private var workConsentSession = WorkConsentSession(generation: 0)

    private func currentWorkConsentSession(_ generation: UInt64) -> WorkConsentSession {
        guard generation == accountScopeGeneration else { return WorkConsentSession(generation: generation) }
        return workConsentSession.generation == generation ? workConsentSession
            : WorkConsentSession(generation: generation)
    }

    /// Keeps a server record for this scope and hands it back (nil stays nil:
    /// a failure never replaces the last record).
    private func noteWorkAccountConsent(_ record: WorkAccountConsentRecord?,
                                        generation: UInt64) -> WorkAccountConsentRecord? {
        guard let record, generation == accountScopeGeneration else { return record }
        var session = currentWorkConsentSession(generation)
        session.record = record
        workConsentSession = session
        return record
    }

    /// The chat's consent card and the fallback line's Allow, bound to this
    /// account and client. Allow always also covers scheduled routines
    /// (blueprint §2.3 Flow 2).
    func workConsentActions() -> WorkConsentActions? {
        guard let client = domainClient else { return nil }
        let generation = accountScopeGeneration
        let current: @MainActor () -> Bool = { [weak self] in
            self?.accountScopeGeneration == generation && self?.domainClient === client
        }
        return WorkConsentActions(
            read: { [weak self] in
                guard current() else { return nil }
                let record = try? await client.readWorkAccountConsent(isCurrent: current)
                guard current() else { return nil }
                return self?.noteWorkAccountConsent(record, generation: generation)
            },
            allow: { [weak self] resumePlan in
                guard current() else { return nil }
                let record = try? await client.setWorkAccountConsent(alsoWhenScheduled: true, resumePlan: resumePlan,
                                                                     isCurrent: current)
                guard current() else { return nil }
                if record != nil { self?.modelBootstrapStore.invalidateAccount() }
                return self?.noteWorkAccountConsent(record, generation: generation)
            },
            known: { [weak self] in self?.currentWorkConsentSession(generation).record },
            isResolved: { [weak self] eventID in
                self?.currentWorkConsentSession(generation).resolved.contains(eventID) == true
            },
            resolve: { [weak self] eventID in
                guard let self, current() else { return }
                var session = self.currentWorkConsentSession(generation)
                session.resolved.insert(eventID)
                self.workConsentSession = session
            }
        )
    }

    /// The account's ChatGPT-with-Google training-off confirmation, read from
    /// the platform each time a ChatGPT pick asks, with the client and scope
    /// the pick was made in. nil is "could not read", which the picker never
    /// treats as confirmed.
    private func readChatGPTTraining(client: NativeDomainClient,
                                     isCurrent: () -> Bool) async -> ChatGPTTrainingStatus? {
        guard isCurrent() else { return nil }
        let status = try? await client.chatGPTTraining()
        guard isCurrent() else { return nil }
        return status
    }

    /// Sends the person's explicit confirmation for the connection the card
    /// read. A sign-out, account switch or scope change mid-flight is "unavailable".
    private func confirmChatGPTTraining(client: NativeDomainClient, connectionID: String,
                                        isCurrent: @MainActor () -> Bool) async -> ChatGPTTrainingConfirmResult {
        guard isCurrent(), await aiConsentFreshAnswer() == .allowed, isCurrent() else { return .unavailable }
        let consentRevision = aiConsentRevision
        let result = await client.confirmChatGPTTraining(connectionID: connectionID) {
            isCurrent()
                && self.aiConsentRevision == consentRevision
                && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
        }
        guard isCurrent(), aiConsentRevision == consentRevision,
              AIProviderConsentPolicy.allowsAssistantContent(aiProviderConsent) else { return .unavailable }
        if case .confirmed = result {
            modelBootstrapStore.invalidateAccount()
        }
        return result
    }

    /// The cloud destination switched to a subscription model (1.4 / 1.5),
    /// with the same conflict readback as the Atum destination write. A
    /// ChatGPT write carries the consent decision the gate or card read; it
    /// is re-read before the automatic retry after a revision conflict and
    /// after any refusal, and a changed decision returns to the card instead
    /// of retrying. The PUT itself takes no consent precondition (platform
    /// 0336 closed key set); the atomic server check is a platform follow-up
    /// (`docs/ports/w4-e2-google-training-off.md`).
    private func saveAssistantModelSubscription(roomID: String,
                                                snapshot: ManagedModelDestinationSnapshot,
                                                source: ManagedModelDestinationSource,
                                                model: String,
                                                effort: ManagedModelEffort,
                                                requestID: NativeID,
                                                consent: ChatGPTTrainingConsent?,
                                                isSelectionCurrent: @escaping NativeDispatchGate) async
        -> AssistantModelDestinationSaveResult {
        var recheck: ChatGPTTrainingRecheck?
        if source == .chatGPTPlan {
            // Never a ChatGPT write without the decision it is made under.
            guard let consent, let client = domainClient, let agent = agentForRoom(roomID) else {
                return .refused(nil)
            }
            let current = modelPickerScope(client: client, roomID: roomID, principal: agent.principal)
            recheck = ChatGPTTrainingRecheck(consent: consent) { [weak self] in
                await self?.readChatGPTTraining(client: client, isCurrent: current)
            }
        }
        let revalidate: (() async -> Bool)? = recheck.map { check in { await check.stillCurrent() } }
        let result = await saveAssistantDestinationChoice(
            roomID: roomID, snapshot: snapshot, choice: .subscription(source, model: model, effort: effort),
            requestID: requestID, isSelectionCurrent: isSelectionCurrent, revalidate: revalidate
        ) { client, principal, fence, id, isCurrent in
            let write = try ManagedModelSubscriptionWrite(
                requestId: id, snapshot: fence, source: source, model: model, effort: effort
            )
            return try await client.writeManagedModelSubscription(agentPrincipal: principal, value: write,
                                                                  isCurrent: isCurrent)
        }
        switch result {
        case let .saved(value): return .saved(value)
        case let .refused(latest): return .refused(latest)
        case let .preconditionChanged(latest):
            // Ask again only when the platform says the confirmation is not
            // current; an unread or re-confirmed status is a plain refusal the
            // person retries through the gate.
            if let status = recheck?.latest, !status.current { return .consentRequired(status, latest: latest) }
            return .refused(latest)
        case .cancelled: return .cancelled
        case .failed: return .refused(nil)
        }
    }

    private func saveAssistantDestinationChoice(
        roomID: String, snapshot: ManagedModelDestinationSnapshot, choice: ManagedModelPickerChoice,
        requestID: NativeID, isSelectionCurrent: @escaping NativeDispatchGate = { true },
        revalidate: (() async -> Bool)? = nil,
        write: @MainActor (NativeDomainClient, NativeID, ManagedModelDestinationSnapshot, NativeID,
                           @escaping NativeDispatchGate) async throws -> ManagedModelDestinationSnapshot
    ) async -> ManagedModelPickerState<ManagedModelDestinationSnapshot>.SaveResult {
        guard let client = domainClient, let agent = agentForRoom(roomID),
              snapshot.agentPrincipal == agent.principal else { return .failed }
        let current = modelPickerScope(client: client, roomID: roomID, principal: agent.principal)
        guard await aiConsentFreshAnswer() == .allowed, current() else { return .cancelled }
        let consentRevision = aiConsentRevision
        let consentGatedSelection: NativeDispatchGate = { [weak self] in
            guard let self else { return false }
            return isSelectionCurrent()
                && self.aiConsentRevision == consentRevision
                && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
        }
        let result = await modelDestinationState(for: agent.principal).save(
            from: snapshot, choice: choice, requestID: requestID, refreshAfterSecondConflict: true,
            isCurrent: current, fetch: { try await client.managedModelDestinations(agentPrincipal: agent.principal) },
            isSelectionCurrent: consentGatedSelection, revalidate: revalidate
        ) { fence, id, isCurrent in
            try await write(client, agent.principal, fence, id, isCurrent)
        }
        if case let .saved(saved) = result {
            modelBootstrapStore.recordDestination(saved, for: agent.principal)
            let affectsCloudRoute: Bool = switch choice {
            case .subscription: true
            case let .destination(destination, _, _): destination.isCloud
            case .offer: false
            }
            if affectsCloudRoute {
                refreshAssistantPlaceAfterChange(roomID: roomID, client: client, principal: agent.principal)
            }
        }
        return result
    }

    private func saveAssistantAvatar(roomID: String,
                                     image: AgentAvatarImage?) async -> AssistantAvatarSaveResult {
        guard let client = domainClient, let agent = agentForRoom(roomID) else { return .failed }
        let agentID = agent.id
        let agentPrincipal = agent.principal
        guard await aiConsentFreshAnswer() == .allowed,
              domainClient === client, agentForRoom(roomID)?.id == agentID else { return .failed }
        let consentRevision = aiConsentRevision
        do {
            _ = try await client.writeAgentAvatar(
                assistantID: agentID,
                value: AgentAvatarWrite(targetPrincipal: agentPrincipal, avatar: image)
            ) { [weak self] in
                guard let self else { return false }
                return self.domainClient === client && self.agentForRoom(roomID)?.id == agentID
                    && self.aiConsentRevision == consentRevision
                    && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
            }
            guard domainClient === client, agentForRoom(roomID)?.id == agentID else { return .failed }
            await refreshProduct()
            return .saved
        } catch {
            return .failed
        }
    }

    private func readAssistantPresentation(roomID: String) async -> AssistantPresentationLoadResult {
        guard let client = domainClient, let agent = agentForRoom(roomID) else { return .failed }
        do {
            let value = try await client.agentPresentation(assistantID: agent.id)
            guard domainClient === client, agentForRoom(roomID)?.id == agent.id,
                  value.assistantPrincipal == agent.principal else { return .failed }
            return .value(value)
        } catch {
            return .failed
        }
    }

    private func saveAssistantPresentation(roomID: String,
                                           snapshot: AgentPresentationSnapshot,
                                           title: String?, mark: AgentMark)
        async -> AssistantPresentationSaveResult {
        guard let client = domainClient, let agent = agentForRoom(roomID),
              snapshot.assistantID == agent.id,
              snapshot.assistantPrincipal == agent.principal else { return .failed }
        let agentID = agent.id
        let agentPrincipal = agent.principal
        guard await aiConsentFreshAnswer() == .allowed,
              domainClient === client, agentForRoom(roomID)?.id == agentID else { return .failed }
        let consentRevision = aiConsentRevision
        do {
            let write = try AgentPresentationWrite(snapshot: snapshot, title: title, mark: mark)
            let value = try await client.writeAgentPresentation(assistantID: agentID, value: write) { [weak self] in
                guard let self else { return false }
                return self.domainClient === client && self.agentForRoom(roomID)?.id == agentID
                    && self.aiConsentRevision == consentRevision
                    && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
            }
            guard domainClient === client, agentForRoom(roomID)?.id == agentID,
                  value.assistantPrincipal == agentPrincipal else { return .failed }
            await refreshProduct()
            return .saved(value)
        } catch let failure as NativeDomainClientFailure {
            guard case let .http(http) = failure, http.response.error == .conflict else { return .failed }
            let latest = try? await client.agentPresentation(assistantID: agentID)
            guard domainClient === client, agentForRoom(roomID)?.id == agentID else { return .failed }
            return .conflict(latest)
        } catch {
            return .failed
        }
    }

    private func readAssistantRoutines(roomID: String) async -> AssistantRoutineLoadResult {
        guard let client = domainClient, let agent = agentForRoom(roomID) else { return .failed }
        do {
            let value = try await client.agentRoutines(assistantID: agent.id)
            guard domainClient === client, agentForRoom(roomID)?.id == agent.id,
                  value.assistantPrincipal == agent.principal else { return .failed }
            routineSnapshots[agent.id] = value
            return .value(value)
        } catch { return .failed }
    }

    private func createAssistantRoutine(roomID: String, value: AgentRoutineCreate)
        async -> AssistantRoutineMutationResult {
        await mutateAssistantRoutine(roomID: roomID) { client, assistantID, isCurrent in
            .upsert(try await client.createAgentRoutine(assistantID: assistantID, value: value, isCurrent: isCurrent))
        }
    }

    private func updateAssistantRoutine(roomID: String, value: AgentRoutineUpdate)
        async -> AssistantRoutineMutationResult {
        await mutateAssistantRoutine(roomID: roomID) { client, assistantID, isCurrent in
            .upsert(try await client.updateAgentRoutine(assistantID: assistantID, value: value, isCurrent: isCurrent))
        }
    }

    private func runAssistantRoutine(roomID: String, value: AgentRoutineAction)
        async -> AssistantRoutineMutationResult {
        guard value.operation == .run else { return .failed }
        return await mutateAssistantRoutine(roomID: roomID) { client, assistantID, isCurrent in
            .upsert(try await client.runAgentRoutine(assistantID: assistantID, value: value, isCurrent: isCurrent))
        }
    }

    private func deleteAssistantRoutine(roomID: String, value: AgentRoutineAction)
        async -> AssistantRoutineMutationResult {
        guard value.operation == .delete else { return .failed }
        return await mutateAssistantRoutine(roomID: roomID, requiresAIConsent: false) { client, assistantID, isCurrent in
            try await client.deleteAgentRoutine(assistantID: assistantID, value: value, isCurrent: isCurrent)
            return .delete(value.routineId)
        }
    }

    private enum RoutineCacheChange { case upsert(AgentRoutine), delete(NativeID) }

    private func mutateAssistantRoutine(
        roomID: String,
        requiresAIConsent: Bool = true,
        operation: (NativeDomainClient, NativeID, @escaping NativeDispatchGate) async throws -> RoutineCacheChange
    ) async -> AssistantRoutineMutationResult {
        guard let client = domainClient, let agent = agentForRoom(roomID) else { return .failed }
        let agentID = agent.id
        let canDispatch: NativeDispatchGate
        if requiresAIConsent {
            guard await aiConsentFreshAnswer() == .allowed,
                  domainClient === client, agentForRoom(roomID)?.id == agentID else { return .failed }
            let consentRevision = aiConsentRevision
            canDispatch = { [weak self] in
                guard let self else { return false }
                return self.domainClient === client && self.agentForRoom(roomID)?.id == agentID
                    && self.aiConsentRevision == consentRevision
                    && AIProviderConsentPolicy.allowsAssistantContent(self.aiProviderConsent)
            }
        } else {
            canDispatch = { [weak self] in
                guard let self else { return false }
                return self.domainClient === client && self.agentForRoom(roomID)?.id == agentID
            }
        }
        do {
            let change = try await operation(client, agentID, canDispatch)
            let latest: AgentRoutinesSnapshot
            do {
                latest = try await client.agentRoutines(assistantID: agent.id)
            } catch {
                let current = routineSnapshots[agent.id]
                var rows = current?.routines ?? []
                switch change {
                case let .upsert(routine):
                    if let index = rows.firstIndex(where: { $0.id == routine.id }) { rows[index] = routine }
                    else { rows.append(routine) }
                case let .delete(id): rows.removeAll { $0.id == id }
                }
                latest = try AgentRoutinesSnapshot(
                    assistantID: agent.id, assistantPrincipal: agent.principal,
                    serverTime: Int64(Date().timeIntervalSince1970 * 1_000),
                    legacyState: current?.legacyState ?? .clear, routines: rows
                )
            }
            guard domainClient === client, agentForRoom(roomID)?.id == agent.id,
                  latest.assistantPrincipal == agent.principal else { return .failed }
            routineSnapshots[agent.id] = latest
            return .saved(latest)
        } catch let failure as NativeDomainClientFailure {
            guard case let .http(http) = failure, http.response.error == .conflict else { return .failed }
            let latest = try? await client.agentRoutines(assistantID: agent.id)
            guard domainClient === client, agentForRoom(roomID)?.id == agent.id else { return .failed }
            if let latest { routineSnapshots[agent.id] = latest }
            return .conflict(latest)
        } catch { return .failed }
    }

    private func readAssistantRoutineRuns(roomID: String, routineID: NativeID)
        async -> AssistantRoutineRunsResult {
        guard let client = domainClient, let agent = agentForRoom(roomID) else { return .failed }
        do {
            let value = try await client.agentRoutineRuns(assistantID: agent.id, routineID: routineID)
            guard domainClient === client, agentForRoom(roomID)?.id == agent.id else { return .failed }
            return .value(value)
        } catch { return .failed }
    }

    /// W4-E3 read-only seam for the agent's desk (`Chat/AgentDeskLive.swift`):
    /// the signed-in domain client and the roster agent of this room, if any.
    func agentDeskContext(roomID: String) -> (client: NativeDomainClient, agent: AgentsResponse.Agent)? {
        guard let client = domainClient, case .signedIn = stage,
              let agent = agentForRoom(roomID), agent.canOpenChat else { return nil }
        return (client, agent)
    }

    private func agentForRoom(_ roomID: String) -> AgentsResponse.Agent? {
        guard let room = liveMatrix?.rooms.first(where: { $0.roomID == roomID }),
              !ConversationTypeGuard.excludedFromBotAndAgent(roomType: room.roomType) else { return nil }
        let candidates = MobileAgentRoomPolicy.candidateUserIDs(
            memberCount: room.memberCount,
            heroes: room.memberUserIDs,
            latestSenderID: room.latestSenderID
        )
        return (agentsRead.value?.agents ?? []).first { agent in
            agent.status == .active
                && agent.matrixUser.map { candidates.contains($0.rawValue) } == true
        }
    }

    /// Whether the open conversation takes voice notes now. No side effects:
    /// the composer reads it on every render (R17 VN2 fix r2).
    func admitsVoiceNotes(for store: LiveConversationStore) -> Bool {
        voiceNoteDestination(for: store) != nil
    }

    /// On attach, restore only an interrupted submission. Record also checks
    /// here in case room admission was still loading when the chat opened.
    func voiceNoteEngine(for store: LiveConversationStore, restoringOnly: Bool = false) -> VoiceNoteEngine? {
        guard let destination = voiceNoteDestination(for: store),
              let context, context.runtime.ticket.session.userID == store.ownUserID,
              liveMatrix?.runtime === context.runtime,
              (try? context.runtime.requireCurrent()) != nil else { return nil }
        if let engine = store.voiceNoteEngine { return engine }
        let assistantID: String? = switch destination {
        case .people: nil
        case let .assistant(userID): userID
        }
        let scope = VoiceNoteRecoveryScope(installationID: context.installation.id, assistantID: assistantID)
        let journal = voiceNoteSendJournal
        let accountID = store.ownUserID, roomID = store.roomID
        let recovered: (draft: VoiceNoteDraft, protectedGeneration: Int64?)?
        do { recovered = try journal.recover(accountID: accountID, roomID: roomID, scope: scope) }
        catch { return nil }
        if restoringOnly && recovered == nil { return nil }
        let accountGeneration = appAccountGeneration
        // The same recording can return for transcription consent or retry.
        // An intervening GET may already have moved the room back to included.
        var protectedRecording: (url: URL, generation: Int64?)?
        let engine = VoiceNoteEngine(
            canStart: { [weak self, weak store] in
                guard let self, let store else { return false }
                return self.appAccountGeneration == accountGeneration && self.voiceNoteDestination(for: store) == destination
            },
            send: { [weak self, weak store] draft, confirmed in
                guard let self, let store, let matrix = self.liveMatrix else {
                    throw VoiceNoteMatrixError.unavailable
                }
                let isCurrent: @MainActor @Sendable () -> Bool = { [weak self, weak store, weak matrix] in
                    guard let self, let store, let matrix else { return false }
                    return self.appAccountGeneration == accountGeneration && self.liveMatrix === matrix
                        && self.context?.runtime === matrix.runtime && self.context?.installation.id == scope.installationID
                        && self.voiceNoteDestination(for: store) == destination
                        && (try? matrix.runtime.requireCurrent()) != nil
                }
                guard isCurrent(), draft.outgoing(filename: "Voice note.ogg") != nil else {
                    throw VoiceNoteMatrixError.unavailable
                }
                let room = try matrix.room(id: store.roomID)
                var memoryGate: NativeDispatchGate?
                // REQ-VOICE-RETRY-LOST-ACK-01: every attempt, including a retry
                // that only reconciles a lost acknowledgement, passes this first.
                var assistantAdmitted = false
                let admit: @MainActor (@escaping @MainActor () -> Bool) async throws -> VoiceNoteDeliveryAdmission = {
                    [weak self, weak store] current in
                    guard let self, let store, current() else { throw VoiceNoteMatrixError.unavailable }
                    let provider: VoiceNoteProvider?
                    let verifiedEncrypted: Bool
                    switch destination {
                    case .people:
                        memoryGate = nil
                        let nonPeople = self.knownAgentAndBotUserIDs
                        try await matrix.requireVoiceNotePeopleRoom(room, knownNonPeople: nonPeople)
                        guard current() else { throw VoiceNoteMatrixError.unavailable }
                        verifiedEncrypted = try await matrix.voiceNoteEncryption(room)
                        guard current(), self.knownAgentAndBotUserIDs == nonPeople else { throw VoiceNoteMatrixError.unavailable }
                        provider = nil
                    case let .assistant(userID):
                        let memory = self.chatMemoryStore
                        let epoch = memory.accountEpoch
                        let key = ChatMemoryRoomKey(accountID: store.ownUserID, roomID: store.roomID)
                        guard self.context?.runtime.ticket.session.userID == key.accountID else {
                            throw VoiceNoteMatrixError.unavailable
                        }
                        if protectedRecording?.url != draft.preview.url { protectedRecording = nil }
                        if memory.requiresProtectedSendAuthorization(roomID: key.roomID) {
                            if protectedRecording?.generation == nil {
                                let generation = memory.isComposerHeld(roomID: key.roomID)
                                    || memory.pendingReplay(for: key.roomID) != nil
                                    ? nil : memory.roomSnapshot(for: key.roomID)?.generation
                                protectedRecording = (draft.preview.url, generation)
                            }
                        }
                        guard !memory.isComposerHeld(roomID: key.roomID),
                              memory.pendingReplay(for: key.roomID) == nil else {
                            throw VoiceNoteMatrixError.unavailable
                        }
                        let consent = try await Self.assistantVoiceNoteConsent(admitsDispatch: {
                            await self.aiConsentAdmitsDispatch(roomID: store.roomID, context: store.aiConsentContext)
                        }, isCurrent: {
                            current() && memory.accountEpoch == epoch && self.aiProviderConsent == .allowed
                        }, load: { current in
                            try await matrix.voiceNoteConsent(room: room, assistantID: userID,
                                                              confirmed: confirmed, isCurrent: current)
                        })
                        guard current(), memory.accountEpoch == epoch, self.aiProviderConsent == .allowed else {
                            throw VoiceNoteMatrixError.unavailable
                        }
                        assistantAdmitted = true
                        switch consent {
                        case .unavailable: return .transcriptionUnavailable
                        case let .required(value): return .transcriptionRequired(value)
                        case let .allowed(value): provider = value
                        }
                        verifiedEncrypted = try await matrix.requireVoiceNoteAssistantRoom(room, assistantID: userID)
                        guard current(), memory.accountEpoch == epoch else { throw VoiceNoteMatrixError.unavailable }
                        if let recording = protectedRecording {
                            guard memory.activeAccountID == key.accountID, let intended = recording.generation,
                                  case .allow = await memory.authorizeProtectedSend(
                                      roomID: key.roomID, intendedGeneration: intended),
                                  current(), memory.accountEpoch == epoch else {
                                throw VoiceNoteMatrixError.unavailable
                            }
                            memoryGate = memory.releaseStillCurrent(for: key)
                        } else {
                            memoryGate = store.allowsOrdinarySend
                        }
                    }
                    guard current(), memoryGate?() != false else { throw VoiceNoteMatrixError.unavailable }
                    return .admitted(provider: provider, verifiedEncrypted: verifiedEncrypted)
                }
                let result = try await store.sendVoiceNote(draft, journal: self.voiceNoteSendJournal, room: room,
                                                           matrix: matrix, recoveryScope: scope,
                                                           protectedGeneration: { protectedRecording?.generation },
                                                           admit: admit) {
                    isCurrent() && memoryGate?() != false && (!assistantAdmitted || self.aiProviderConsent == .allowed)
                }
                if result == .sent { protectedRecording = nil }
                return result
            }
        )
        if let recovered {
            if let intended = recovered.protectedGeneration {
                protectedRecording = (recovered.draft.preview.url, intended)
            }
            engine.restore(recovered.draft)
        }
        engine.onDiscard = { draft in
            VoiceNoteDeliveryCoordinator(journal: journal)
                .discard(VoiceNoteSendKey(accountID: accountID, roomID: roomID, draftID: draft.id))
        }
        store.voiceNoteEngine = engine
        return engine
    }

    static func assistantVoiceNoteConsent(
        admitsDispatch: @MainActor () async -> Bool,
        isCurrent: @escaping @MainActor () -> Bool,
        load: @MainActor (@MainActor () -> Bool) async throws -> VoiceNoteTranscription.Decision
    ) async throws -> VoiceNoteTranscription.Decision {
        guard await admitsDispatch(), isCurrent() else { throw VoiceNoteMatrixError.unavailable }
        return try await load(isCurrent)
    }

    private func voiceNoteDestination(for store: LiveConversationStore) -> VoiceNoteDestination? {
        guard isSceneActive, !signOutInProgress, case .signedIn = stage,
              conversation === store, store.allowsVoiceNoteComposer, let liveMatrix,
              let row = liveMatrix.cachedJoinedRoomRow(store.roomID) else { return nil }
        switch companyWorkspace.roomClassification(store.roomID) {
        case .personal, .unknown: break
        default: return nil
        }
        switch store.kind {
        case .person, .group:
            guard case .personal = companyWorkspace.personalChatRestoreClassification(store.roomID),
                  row.roomType == nil, agentsRead.value != nil, appsRead.value != nil,
                  knownAgentAndBotUserIDs.isDisjoint(with: row.memberUserIDs) else { return nil }
            return .people
        case .assistant:
            guard row.roomType == "io.atum.assistant", agentsRead.condition == .fresh,
                  let agent = agentForRoom(store.roomID), agent.answering == .cloud,
                  let userID = agent.matrixUser?.rawValue else { return nil }
            return .assistant(userID: userID)
        case .appBot:
            return nil
        }
    }

    func appBotPresentation(roomID: String) -> AppBotPresentation? {
        guard conversation?.roomID == roomID,
              let room = liveMatrix?.rooms.first(where: { $0.roomID == roomID }),
              let botUserID = botUserID(for: room),
              let app = appsRead.value?.apps.first(where: { $0.bot?.userID.rawValue == botUserID })
        else { return nil }
        return appBotPresentation(app)
    }

    func chatAttachmentCapability(roomID: String, kind: RoomKind) -> ChatAttachmentCapability {
        let transport: AppChatTransport? = switch appBotPresentation(roomID: roomID)?.transportMode {
        case .botAPI: .botAPI
        case .legacyTurn: .legacyTurn
        case nil: nil
        }
        return ChatAttachmentCapability.resolve(
            kind: kind,
            isConversation: conversationChat(roomID: roomID) != nil,
            appTransport: transport
        )
    }

    private struct AppBotCatalogMemoKey: Equatable {
        let apps: [AppDescriptor]
        let appLanguage: String
        let workspaces: [AppWorkspaceSnapshot?]
        let roomIDBySlug: [String: String]
        let fulfilledSetupNotices: Set<AppBotSetupNotice>
    }

    @ObservationIgnored private var appBotCatalogCache: (key: AppBotCatalogMemoKey, value: AppBotCatalogPresentation)?
    @ObservationIgnored private lazy var appBotCatalogMemo = ObservedMemo<AppBotCatalogPresentation> { [weak self] in
        self?.computeAppBotCatalogPresentation() ?? .empty
    }

    func appBotCatalogPresentation() -> AppBotCatalogPresentation {
        appBotCatalogMemo.value
    }

    private func computeAppBotCatalogPresentation() -> AppBotCatalogPresentation {
        let apps = appsRead.value?.apps ?? []
        let fulfilled = providerNoticeHistory.suppressed
        var roomsBySlug = [String: String]()
        var workspaces = [AppWorkspaceSnapshot?]()
        workspaces.reserveCapacity(apps.count)
        for app in apps {
            workspaces.append(appWorkspaceReads.workspace(for: app))
            guard let bot = app.bot else { continue }
            if let choice = botChatChoice(forBot: bot.userID.rawValue, appID: app.appID.rawValue) {
                roomsBySlug[app.app] = choice.roomID
            }
        }
        let key = AppBotCatalogMemoKey(
            apps: apps, appLanguage: appLanguage, workspaces: workspaces,
            roomIDBySlug: roomsBySlug, fulfilledSetupNotices: fulfilled
        )
        if let cached = appBotCatalogCache, cached.key == key {
            return cached.value
        }
        var byUserID = [String: AppBotPresentation]()
        for app in apps {
            guard let bot = app.bot,
                  let presentation = appBotPresentation(app) else { continue }
            byUserID[bot.userID.rawValue] = presentation
        }
        let value = AppBotCatalogPresentation(appsByBotUserID: byUserID,
                                              roomIDBySlug: roomsBySlug,
                                              fulfilledSetupNotices: fulfilled)
        appBotCatalogCache = (key, value)
        return value
    }

    private func appCopyTermsState(for slug: String) -> AppCopyTermsState {
        guard let catalog = copyCatalog else { return .absent }
        let locale = catalog.locales.contains(appLanguage) ? appLanguage : "en"
        return AppOnboardingCopy.exportTermsState(catalog: catalog, slug: slug, locale: locale)
    }

    private func appCopyTermsStates(for apps: [AppDescriptor]) -> [String: AppCopyTermsState] {
        guard let copyCatalog else { return [:] }
        let locale = copyCatalog.locales.contains(appLanguage) ? appLanguage : "en"
        var states = [String: AppCopyTermsState]()
        for app in apps {
            states[app.app] = AppOnboardingCopy.exportTermsState(catalog: copyCatalog, slug: app.app,
                                                                 locale: locale)
        }
        return states
    }

    private func appBotPresentation(_ app: AppDescriptor) -> AppBotPresentation? {
        let name = app.name.localized(locale: appLanguage, fallback: app.bot?.displayName ?? app.app)
        let copyTerms = appCopyTermsState(for: app.app)
        let onboardingCopy: AppOnboardingCopy?
        if let bot = app.bot,
           AppOnboardingPolicy.supports(disclosureVersion: bot.disclosureVersion, for: app.app),
           AppOnboardingPolicy.hasRequiredLegalURL(for: app, copyTerms: copyTerms) {
            onboardingCopy = copyCatalog.flatMap {
                AppOnboardingCopy(catalog: $0, locale: appLanguage, slug: app.app, appName: name,
                                  usesLegacyIntake: app.intakeProfile == nil,
                                  catalogTermsURL: app.legalURL,
                                  hasMalformedCatalogLegalURL: app.hasMalformedLegalURL)
            }
        } else {
            onboardingCopy = nil
        }
        return AppBotPresentation(app: app, locale: appLanguage,
                                  workspace: appWorkspaceReads.workspace(for: app),
                                  onboardingCopy: onboardingCopy)
    }

    /// The slug of the catalog app a roster row (`app:<id>`) stands for when it
    /// has no chat yet and the phone can start it; nil for every other row.
    func startableAppSlug(forRowID rowID: String) -> String? {
        guard rowID.hasPrefix("app:"),
              productRooms().first(where: { $0.id == rowID })?.awaitsStart == true else { return nil }
        let appID = String(rowID.dropFirst("app:".count))
        return appsRead.value?.apps.first(where: { $0.appID.rawValue == appID })?.app
    }

    func appBotPresentation(slug: String) -> AppBotPresentation? {
        guard let app = appsRead.value?.apps.first(where: { $0.app == slug }) else { return nil }
        return appBotPresentation(app)
    }

    /// Returns false only when the exact P1 reader/copy/API capability is not
    /// present, so the caller can retain the existing P0 continue-on-computer
    /// sheet. A supported attempt owns all later transient failures itself.
    func beginAppOnboarding(_ requested: AppBotPresentation, notice: AppBotSetupNotice? = nil) -> Bool {
        if let notice, notice.appID != requested.appID || notice.roomID != conversation?.roomID { return false }
        return prepareAppOnboarding(requested, notice: notice)
    }

    /// Everything `prepareAppOnboarding` checks before it starts, and nothing
    /// it does: the panel's slice 5 reachability reads the same guard
    /// (`appOnboardingReachable`), so the panel offers exactly the flow that runs.
    private struct AppOnboardingStart {
        let client: NativeDomainClient
        let descriptor: AppDescriptor
        let bot: AppBotDescriptor
        let legalURL: URL
        let app: AppBotPresentation
        let copy: AppOnboardingCopy
        let locale: AppBotConsentLocale
    }

    private func appOnboardingStart(_ requested: AppBotPresentation,
                                    requireDirectIntake: Bool = false) -> AppOnboardingStart? {
        guard let client = domainClient,
              let descriptor = appsRead.value?.apps.first(where: {
                  $0.appID.rawValue == requested.appID && $0.app == requested.slug
              }), let bot = descriptor.bot else { return nil }
        if requireDirectIntake {
            guard appsRead.condition == .fresh,
                  descriptor.intakeProfile == ProviderDirectIntake.profile else { return nil }
        }
        let copyTerms = appCopyTermsState(for: descriptor.app)
        guard descriptor.intakeProfile == nil
                || AppStartPolicy.action(for: descriptor, existingRoomID: nil,
                                         copyTerms: copyTerms) == .startChat,
              AppOnboardingPolicy.supports(disclosureVersion: bot.disclosureVersion,
                                           for: descriptor.app),
              AppOnboardingPolicy.hasRequiredLegalURL(for: descriptor, copyTerms: copyTerms),
              let resolvedLegalURL = AppOnboardingPolicy.resolvedLegalURL(for: descriptor,
                                                                          copyTerms: copyTerms),
              let app = appBotPresentation(descriptor),
              let copy = copyCatalog.flatMap({
                  AppOnboardingCopy(catalog: $0, locale: appLanguage,
                                    slug: descriptor.app, appName: app.name,
                                    usesLegacyIntake: descriptor.intakeProfile == nil,
                                    catalogTermsURL: descriptor.legalURL,
                                    hasMalformedCatalogLegalURL: descriptor.hasMalformedLegalURL)
              }),
              copy.termsURL == resolvedLegalURL,
              let locale = AppBotConsentLocale(designLocale: appLanguage),
              case .signedIn = stage else { return nil }
        return AppOnboardingStart(client: client, descriptor: descriptor, bot: bot, legalURL: resolvedLegalURL,
                                  app: app, copy: copy, locale: locale)
    }

    private func prepareAppOnboarding(_ requested: AppBotPresentation,
                                      notice: AppBotSetupNotice? = nil,
                                      requireDirectIntake: Bool = false,
                                      requiresExplicitDisclosure: Bool = false) -> Bool {
        guard let start = appOnboardingStart(requested, requireDirectIntake: requireDirectIntake) else { return false }
        let app = start.app
        var knownSetupNotices = Set<AppBotSetupNotice>()
        if app.hasProviderDirectIntake {
            if let store = conversation {
                knownSetupNotices = AppBotNoticeProjection.knownSetupNotices(
                    rows: store.snapshot.rows, app: app, roomID: store.roomID, roomIsEncrypted: store.roomIsEncrypted
                )
            }
            if let notice { knownSetupNotices.insert(notice) }
        }
        startAppOnboarding(app: app, descriptor: start.descriptor, legalURL: start.legalURL,
                           copy: start.copy, locale: start.locale,
                           disclosureVersion: start.bot.disclosureVersion,
                           knownSetupNotices: knownSetupNotices, client: start.client,
                           automaticallyContinue: false,
                           requiresExplicitDisclosure: requireDirectIntake || requiresExplicitDisclosure)
        return true
    }

    /// Account-settings slice 5 (plan §4.4): the panel offers Connect,
    /// Reconnect or Agree again only when the phone's one onboarding flow can
    /// run for the app: the declared-facts gate (`AppManageReachability`) and
    /// everything `prepareAppOnboarding` checks, side-effect free.
    private func appOnboardingReachable(slug: String, appID: AppCatalogID) -> Bool {
        guard let descriptor = appsRead.value?.apps.first(where: { $0.app == slug }), descriptor.appID == appID,
              AppManageReachability.onboardingReachable(descriptor, copyTerms: appCopyTermsState(for: slug)),
              let app = appBotPresentation(descriptor) else { return false }
        return appOnboardingStart(app) != nil
    }

    @discardableResult
    func beginRoomlessAppOnboarding(_ slug: String) -> Bool {
        guard let descriptor = appsRead.value?.apps.first(where: { $0.app == slug }),
              let app = appBotPresentation(descriptor) else { return false }
        if descriptor.intakeProfile == nil, descriptor.bot?.transportMode == .botAPI {
            return beginBotAPIDirectChat(descriptor)
        }
        return prepareAppOnboarding(app)
    }

    private func isEligibleForBotAPIDirectStart(
        pinned: AppDescriptor,
        session: LiveMatrixSession,
        generation: UInt64
    ) -> Bool {
        guard liveMatrix === session,
              appAccountGeneration == generation,
              case .signedIn = stage,
              !signOutInProgress,
              appsRead.condition == .fresh,
              let live = appsRead.value?.apps.first(where: {
                  $0.appID == pinned.appID && $0.app == pinned.app
              }) else {
            return false
        }
        let copyTerms = appCopyTermsState(for: live.app)
        return live.appVersionID == pinned.appVersionID
            && live.intakeProfile == nil
            && live.bot?.userID == pinned.bot?.userID
            && live.bot?.transportMode == .botAPI
            && !live.hasMalformedLegalURL
            && !pinned.hasMalformedLegalURL
            && live.termsURL == pinned.termsURL
            && live.privacyURL == pinned.privacyURL
            && live.legalURL == pinned.legalURL
            && AppOnboardingPolicy.hasRequiredLegalURL(for: live, copyTerms: copyTerms)
            && AppStartPolicy.action(for: live, existingRoomID: nil, copyTerms: copyTerms) == .startDirect
    }

    /// Catalog-selected Bot API entry deliberately bypasses every legacy
    /// platform setup call. The existing Matrix port joins a known direct
    /// room or creates the same plain direct room the phone already uses for
    /// app bots, then hands it to AppRoot to open.
    private func beginBotAPIDirectChat(_ descriptor: AppDescriptor) -> Bool {
        let generation = appAccountGeneration
        guard let session = liveMatrix,
              isEligibleForBotAPIDirectStart(pinned: descriptor, session: session,
                                             generation: generation) else { return false }
        cancelAppOnboarding()
        appOnboardingReadyRoomID = nil
        let directAttemptID = UUID()
        let creationGeneration = roomCreation.generation
        let copyTerms = appCopyTermsState(for: descriptor.app)
        activeBotAPIDirectStart = BotAPIDirectStartAttempt(
            id: directAttemptID, app: descriptor, session: session, generation: generation
        )
        appOnboardingTaskID = directAttemptID
        appOnboardingTask = Task { @MainActor [weak self, weak session] in
            guard let self, let session else { return }
            let isEligible: @MainActor @Sendable () -> Bool = { [weak self, weak session] in
                guard let self, let session, !Task.isCancelled,
                      self.appOnboardingTaskID == directAttemptID,
                      self.activeBotAPIDirectStart?.id == directAttemptID else { return false }
                return self.isEligibleForBotAPIDirectStart(
                    pinned: descriptor, session: session, generation: generation
                )
            }
            do {
                let roomID = try await AppBotDirectStart.run(
                    app: descriptor,
                    chats: AppStartChatPort(model: self, session: session, generation: creationGeneration,
                                            isAttemptCurrent: isEligible),
                    copyTerms: copyTerms,
                    isEligible: isEligible
                )
                guard isEligible() else {
                    if self.activeBotAPIDirectStart?.id == directAttemptID {
                        self.activeBotAPIDirectStart = nil
                    }
                    if self.appOnboardingTaskID == directAttemptID {
                        self.appOnboardingTask = nil
                        self.appOnboardingTaskID = nil
                    }
                    return
                }
                self.activeBotAPIDirectStart = nil
                self.appOnboardingTask = nil
                self.appOnboardingTaskID = nil
                self.appOnboardingReadyRoomID = roomID
            } catch is CancellationError {
                if self.activeBotAPIDirectStart?.id == directAttemptID {
                    self.activeBotAPIDirectStart = nil
                }
                if self.appOnboardingTaskID == directAttemptID {
                    self.appOnboardingTask = nil
                    self.appOnboardingTaskID = nil
                }
                return
            } catch {
                guard self.appOnboardingTaskID == directAttemptID,
                      self.activeBotAPIDirectStart?.id == directAttemptID else { return }
                self.activeBotAPIDirectStart = nil
                self.appOnboardingTask = nil
                self.appOnboardingTaskID = nil
                guard self.liveMatrix === session,
                      self.appAccountGeneration == generation else { return }
                LiveFlowLog.botRoom(.open, outcome: "bot_api_direct_failed", roomID: nil)
            }
        }
        return true
    }

    func continueAppOnboarding() {
        guard let attempt = appOnboardingAttempt,
              appOnboarding?.id == attempt.id,
              appOnboarding?.phase == .consent,
              let client = domainClient,
              appOnboardingAttempt?.gate.startPressed() == true else { return }
        appOnboardingTask?.cancel()
        appOnboardingTaskID = nil
        appOnboardingTask = Task { @MainActor [weak self] in
            await self?.runAppConnection(client: client, attemptID: attempt.id, acceptConsent: true)
        }
    }

    func retryAppOnboarding() {
        guard let current = appOnboarding, current.phase == .failed,
              let client = domainClient, let attempt = appOnboardingAttempt else { return }
        let live = appsRead.value?.apps.first(where: {
            $0.appID == attempt.app.appID && $0.app == attempt.app.app
        })
        let copyTerms = appCopyTermsState(for: live?.app ?? attempt.app.app)
        switch AppOnboardingPolicy.retryDecision(
            pinned: attempt.app,
            pinnedLegalURL: attempt.legalURL,
            legacyIntakeRefused: attempt.legacyIntakeRefused,
            providerIntakeStarted: attempt.providerIntakeStarted,
            consentStarted: attempt.gate.retried().consentStarted,
            catalogIsFresh: appsRead.condition == .fresh,
            live: live,
            copyTerms: copyTerms
        ) {
        case .resumeProviderIntake:
            // A response may have been lost after the provider saved answers
            // or after Atum accepted a receipt. Resume this link from status.
            appOnboarding?.phase = .providerConnecting
            appOnboardingTask?.cancel()
            appOnboardingTaskID = nil
            appOnboardingTask = Task { @MainActor [weak self] in
                await self?.runAppConnection(client: client, attemptID: attempt.id, acceptConsent: false)
            }
        case .retryPinned(let resumes):
            // Only a person who already pressed Start gets the flow resumed for
            // them; a failure while the disclosure was still loading comes back to
            // the disclosure and accepts nothing.
            startAppOnboarding(app: current.app, descriptor: attempt.app, legalURL: attempt.legalURL,
                               copy: current.copy, locale: current.locale,
                               disclosureVersion: current.disclosureVersion,
                               knownSetupNotices: attempt.knownSetupNotices,
                               client: client, automaticallyContinue: resumes,
                               requiresExplicitDisclosure: attempt.requiresExplicitDisclosure && !resumes)
        case .restartFromDisclosure:
            _ = prepareAppOnboarding(
                current.app,
                requireDirectIntake: attempt.legacyIntakeRefused,
                requiresExplicitDisclosure: attempt.legacyIntakeRefused || attempt.requiresExplicitDisclosure
            )
        case .stayFailed(let refreshCatalog):
            if refreshCatalog {
                requestCatalogRefreshForOnboardingRetry()
            }
        }
    }

    private func requestCatalogRefreshForOnboardingRetry() {
        guard appCatalogRetryRefreshTask == nil else { return }
        let generation = appAccountGeneration
        appCatalogRetryRefreshTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.appAccountGeneration == generation {
                    self.appCatalogRetryRefreshTask = nil
                }
            }
            await self?.refreshDomainReads()
        }
    }

    func updateAppIntake(name: String, value: String) {
        guard var presentation = appOnboarding, let client = domainClient,
              isCurrentAppAttempt(presentation.id, client: client) else { return }
        switch presentation.phase {
        case .intake(let fields) where fields.contains(where: { $0.name == name }): break
        case .providerIntake(let form) where form.fields.contains(where: { $0.name == name }): break
        default: return
        }
        presentation.values[name] = value
        presentation.fieldErrors.remove(name)
        presentation.formFailed = false
        appOnboarding = presentation
    }

    func submitAppIntake() {
        guard var presentation = appOnboarding,
              let attempt = appOnboardingAttempt,
              attempt.id == presentation.id,
              let client = domainClient, isCurrentAppAttempt(attempt.id, client: client) else { return }
        if case .providerIntake(let form) = presentation.phase,
           let session = attempt.providerIntakeSession {
            submitProviderIntake(form: form, session: session, presentation: presentation, client: client)
            return
        }
        guard case let .intake(fields) = presentation.phase,
              attempt.app.intakeProfile == nil,
              !attempt.legacyIntakeRefused else { return }
        let blanks = Set(fields.compactMap { field in
            (presentation.values[field.name] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? field.name : nil
        })
        guard blanks.isEmpty else {
            presentation.fieldErrors = blanks
            appOnboarding = presentation
            return
        }
        let submission: AppIntakeSubmission
        do { submission = try AppIntakeSubmission(values: presentation.values, fields: fields) }
        catch {
            presentation.formFailed = true
            appOnboarding = presentation
            return
        }
        appOnboardingTask?.cancel()
        appOnboardingTaskID = nil
        let dispatchGate = appOnboardingDispatchGate(attempt.id, client: client)
        appOnboardingTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let result = try await client.submitAppIntake(
                    slug: attempt.slug, value: submission, dispatchGate: dispatchGate
                )
                guard self.isCurrentAppAttempt(attempt.id, client: client) else { return }
                guard AppOnboardingPolicy.acceptsIntake(result, for: attempt.slug) else {
                    throw AppOnboardingFlowFailure.failed
                }
                if result.complete {
                    try await self.finishAppOnboarding(client: client, attemptID: attempt.id)
                } else {
                    try self.presentAppIntake(result, attemptID: attempt.id)
                }
            } catch let AppIntakeSubmissionFailure.invalid(field) {
                guard self.isCurrentAppAttempt(attempt.id, client: client),
                      var current = self.appOnboarding else { return }
                if let field, fields.contains(where: { $0.name == field }) {
                    current.fieldErrors = [field]
                } else {
                    current.formFailed = true
                }
                self.appOnboarding = current
            } catch AppIntakeSubmissionFailure.directIntakeRequired {
                guard self.appOnboardingAttempt?.id == attempt.id,
                      self.appOnboarding?.id == attempt.id else { return }
                self.appOnboardingAttempt?.legacyIntakeRefused = true
                self.failAppOnboarding(attempt.id)
                self.requestCatalogRefreshForOnboardingRetry()
            } catch is CancellationError {
                return
            } catch {
                self.failAppOnboarding(attempt.id)
            }
        }
    }

    private func submitProviderIntake(form: ProviderIntakeForm, session: ProviderIntakeSession,
                                      presentation: AppOnboardingPresentation, client: NativeDomainClient) {
        let invalid = form.invalidFields(in: presentation.values)
        guard invalid.isEmpty else {
            appOnboarding?.fieldErrors = invalid
            return
        }
        let id = presentation.id
        let isCurrent = appOnboardingDispatchGate(id, client: client)
        appOnboarding?.phase = .providerConnecting
        appOnboarding?.values = [:]
        appOnboardingTask?.cancel()
        appOnboardingTaskID = nil
        appOnboardingTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let state = try await client.submitProviderIntake(
                    session, form: form, values: presentation.values, isCurrent: isCurrent
                )
                try await self.applyProviderIntake(state, session: session, client: client, attemptID: id)
            } catch let AppIntakeSubmissionFailure.invalid(field) {
                guard isCurrent() else { self.failAppOnboarding(id); return }
                var rejected = presentation
                rejected.fieldErrors = field.map { [$0] } ?? []
                rejected.formFailed = field == nil
                self.appOnboarding = rejected
                self.appOnboardingTask = nil
                self.appOnboardingTaskID = nil
            } catch {
                self.failAppOnboarding(id)
            }
        }
    }

    func cancelAppOnboarding() {
        appOnboardingTask?.cancel()
        appOnboardingTask = nil
        appOnboardingTaskID = nil
        activeBotAPIDirectStart = nil
        appLinkPresenter?.cancel()
        appLinkPresenter = nil
        appOnboardingAttempt = nil
        appOnboarding = nil
    }

    func consumeAppOnboardingReadyRoom() -> String? {
        defer { appOnboardingReadyRoomID = nil }
        return appOnboardingReadyRoomID
    }

    /// REQ-APP-PAGE-UNIFIED-LAUNCH-01: a route opened from the chat (the
    /// composer's `+`, a chip, a Bot API route button, a notice) opens in the
    /// side panel's browser sheet: presented at once, minting its own fresh
    /// signed launch, on the app's panel look, with the app's `⋯` pages and
    /// Stage A4-S2I container reuse. The gate is the composer route's
    /// (`AppPanelPagesPolicy.opensChatRoute`: accepted consent, linked,
    /// launchable manifest, a declared session route, never commerce or the
    /// purchase route, `AppOnboardingPolicy.allowsLaunch`), checked here and
    /// again on every mint. Nil when it cannot open here.
    ///
    /// `startParam` (a Bot API 1.2 route button's) is appended to the
    /// validated signed launch URL as `#atum_start_param=…` by the sheet, for
    /// this route's launches only (`AppContentStartParamScope`): a fragment, so
    /// it never reaches a server, never alters the signed query and never
    /// travels to another origin or another route.
    func appRoutePage(_ requested: AppBotPresentation, routeID: String,
                      startParam: String?) -> AppBotPageRequest? {
        guard domainClient != nil,
              let descriptor = appsRead.value?.apps.first(where: {
                  $0.appID.rawValue == requested.appID && $0.app == requested.slug
              }),
              AppPanelPagesPolicy.opensChatRoute(routeID, workspace: appWorkspaceReads.workspace(for: descriptor),
                                                 app: descriptor),
              (try? AppLaunchRequest(appVersionID: descriptor.appVersionID, routeID: routeID)) != nil,
              case .signedIn = stage,
              // The sheet mints only under a live container authority (ready,
              // linked, consented): without one the caller falls back now
              // instead of presenting a sheet that can only fail.
              appContentAuthority(slug: descriptor.app) != nil else { return nil }
        // The signed launch belongs to the chat that asked: a slow response
        // never opens over the next conversation.
        let actions = appPanelActions(descriptor: descriptor, roomID: conversation?.roomID,
                                      chatRouteID: routeID)
        let appID = descriptor.appID
        let slug = descriptor.app
        return AppBotPageRequest(routeID: routeID, startParam: startParam, actions: actions) { [weak self] appearance in
            guard let self, case .signedIn = self.stage,
                  let app = self.appsRead.value?.apps.first(where: { $0.appID == appID && $0.app == slug })
            else { return nil }
            return LookResolver.appPanel(pack: self.appWorkspaceReads.look(for: app), appearance: appearance)
        }
    }

    // MARK: Bot API 1.3 composer chips (`atum.chat-chips/1`)

    /// Per-`(accountGeneration, slug)` cache of canonical `appBotStatus.roomID`
    /// values so repeated chips reads avoid issuing a serial `GET /bot/status`
    /// before every `GET /bot/chips`. Invalidated on account change, catalog
    /// refresh, room-list membership/encryption change, pointer update,
    /// mismatch, or downstream error.
    @ObservationIgnored private var appBotCanonicalRoomCache = AppBotCanonicalRoomCache()
    private struct CanonicalRoomFacts: Equatable {
        let encrypted: Bool?
        let members: [String]
        let confirmed: Bool
        let count: UInt64
        let retired: Bool
    }
    @ObservationIgnored private var lastCanonicalRoomListSignature = [String: CanonicalRoomFacts]()

    private func chipsBot(for scope: AppBotChatChipsController.Scope, client: NativeDomainClient) -> String? {
        guard case .signedIn = stage, !signOutInProgress, domainClient === client,
              appAccountGeneration == scope.accountGeneration,
              let descriptor = appDescriptor(roomID: scope.roomID), descriptor.app == scope.slug,
              let bot = descriptor.bot?.userID.rawValue else { return nil }
        if conversation?.roomID == scope.roomID {
            guard conversation?.chatChipsRoomEvidence(expectedBotUserID: bot) == .verified else { return nil }
        } else {
            // Background reconciliation of an offline dismissal.
            guard let room = liveMatrix?.rooms.first(where: { $0.roomID == scope.roomID }),
                  room.isEncrypted == false, room.membersConfirmed, room.memberUserIDs == [bot],
                  appBotChatChips.verifiedBots[scope] == bot else { return nil }
        }
        return bot
    }

    // Shell can re-provision a bot without changing Matrix membership. The
    // cached room permits a concurrent GET, never an unchecked result or POST.
    private func verifyChipsRoom(_ scope: AppBotChatChipsController.Scope,
                                 client: NativeDomainClient, bot: String) async throws {
        let revision = appBotCanonicalRoomCache.revision
        let status = try await client.appBotStatus(slug: scope.slug)
        guard !Task.isCancelled, chipsBot(for: scope, client: client) == bot else {
            throw NativeDomainClientFailure.cancelled
        }
        guard revision == appBotCanonicalRoomCache.revision else { throw ChipsReadInvalidated() }
        guard status.roomID?.rawValue == scope.roomID, status.bot?.userID.rawValue == bot else {
            appBotCanonicalRoomCache.invalidate(accountGeneration: scope.accountGeneration, slug: scope.slug)
            appBotChatChips.invalidate(scope)
            throw NativeDomainClientFailure.cancelled
        }
        appBotCanonicalRoomCache.store(scope.roomID, accountGeneration: scope.accountGeneration, slug: scope.slug)
    }

    private struct ChipsReadInvalidated: Error {}

    private func fetchChips(_ scope: AppBotChatChipsController.Scope, client: NativeDomainClient,
                            bot: String) async throws -> AppBotChatChipsResponse {
        let locale = appLanguage
        let revision = appBotCanonicalRoomCache.revision
        let response: AppBotChatChipsResponse
        if appBotCanonicalRoomCache.roomID(accountGeneration: scope.accountGeneration, slug: scope.slug) == scope.roomID {
            async let read = client.appBotChatChips(slug: scope.slug, roomID: scope.roomID, locale: locale)
            try await verifyChipsRoom(scope, client: client, bot: bot)
            response = try await read
        } else {
            try await verifyChipsRoom(scope, client: client, bot: bot)
            response = try await client.appBotChatChips(slug: scope.slug, roomID: scope.roomID, locale: locale)
        }
        guard !Task.isCancelled, chipsBot(for: scope, client: client) == bot else {
            throw NativeDomainClientFailure.cancelled
        }
        guard revision == appBotCanonicalRoomCache.revision else { throw ChipsReadInvalidated() }
        if appBotChatChips.verifiedBots[scope] != bot { appBotChatChips.confirmRoom(scope, botUserID: bot) }
        return response
    }

    private func chipsFailure(_ error: Error, scope: AppBotChatChipsController.Scope) {
        guard !Task.isCancelled, appAccountGeneration == scope.accountGeneration else { return }
        if let failure = error as? NativeDomainClientFailure, failure == .cancelled { return }
        if error is ChipsReadInvalidated {
            // A roster/catalog publication raced the initial fetch. Coalesce
            // a fresh read only while this exact live room is still eligible.
            if conversation?.roomID == scope.roomID, let client = domainClient,
               chipsBot(for: scope, client: client) != nil {
                appBotChatChips.scheduleRefresh(scope)
            }
            return
        }
        appBotCanonicalRoomCache.invalidate(accountGeneration: scope.accountGeneration, slug: scope.slug)
        if case let NativeDomainClientFailure.http(http) = error, [403, 404].contains(http.response.error.status) {
            appBotChatChips.invalidate(scope)
        }
    }

    /// One chips state for the app run, purged with every account change
    /// (`beginAccount` beside `appAccountGeneration &+= 1`). The last read
    /// of each verified room is cached on disk per account installation
    /// (`AppBotChatChipsDiskCache`, Caches, no secrets) so a chat shows its
    /// chips the moment it opens; switching account or signing out deletes
    /// every other account's file. Reads and dismissals check the canonical
    /// room with Shell and invalidate noncanonical scopes.
    @ObservationIgnored private(set) lazy var appBotChatChips: AppBotChatChipsController = AppBotChatChipsController(
        accountGeneration: appAccountGeneration,
        transport: .init(
            fetch: { [weak self] scope in
                guard let self, let client = self.domainClient, let bot = self.chipsBot(for: scope, client: client)
                else { throw NativeDomainClientFailure.cancelled }
                do {
                    return try await self.fetchChips(scope, client: client, bot: bot)
                } catch {
                    self.chipsFailure(error, scope: scope)
                    throw error
                }
            },
            dismiss: { [weak self] scope, request in
                guard let self, let client = self.domainClient, let bot = self.chipsBot(for: scope, client: client)
                else { throw NativeDomainClientFailure.cancelled }
                do {
                    try await self.verifyChipsRoom(scope, client: client, bot: bot)
                    return try await client.dismissAppBotChatChip(slug: scope.slug, value: request)
                } catch {
                    self.chipsFailure(error, scope: scope)
                    throw error
                }
            }
        ),
        cache: AppBotChatChipsDiskCache()
    )

    /// Every path to `.signedOut` goes through here, including the
    /// contextless sign-out from the recovery and status screens and the
    /// launch paths that find no account: no app chat chip text stays in
    /// memory or on disk (`AppBotChatChipsDiskCache`, every account's file).
    private func enterSignedOut(_ notice: LiveSignInNotice?) {
        appBotCanonicalRoomCache.invalidateAll()
        lastCanonicalRoomListSignature.removeAll()
        appBotChatChips.beginAccount(appAccountGeneration, accountKey: nil)
        stage = .signedOut(notice)
    }

    /// The open app chat's chips context: its scope, its catalog bot, its
    /// starter chips, and the routes a chip may open, which are exactly the
    /// routes `appRoutePage` opens (a linked app with accepted consent, a
    /// declared session route, no commerce or purchase route). Nil outside
    /// an app chat. The room's one-to-one and encryption checks are the
    /// store's (`AppBotChatChipsLifecycle`, `AppBotChatChipsPolicy`).
    func appBotChatChipsContext(roomID: String) -> AppBotChatChipsContext? {
        guard case .signedIn = stage, conversation?.roomID == roomID,
              let descriptor = appDescriptor(roomID: roomID), let bot = descriptor.bot else { return nil }
        let workspace = appWorkspaceReads.workspace(for: descriptor)
        let launches = bot.consent == .accepted && descriptor.link.state == .linked
        let gate = launches
            ? AppBotChatChipsRouteGate(workspace: workspace, purchaseRouteID: bot.purchaseRouteID) : .closed
        return AppBotChatChipsContext(
            scope: .init(accountGeneration: appAccountGeneration, slug: descriptor.app, roomID: roomID),
            botUserID: bot.userID.rawValue, gate: gate, starters: workspace?.starterChips ?? [],
            controller: appBotChatChips)
    }

    // MARK: App side panel (AS-11; desktop `matrix/app-bots/panel.tsx`)

    /// Engine seams for the transcript, picker and app side panel.
    func chatLookChoices(atumTitle: String) -> [LookPickerChoice] {
        guard case .signedIn = stage else { return [] }
        return LookResolver.pickerChoices(gallery: lookGallery, appPacks: appLookPacks(),
                                          locale: appLanguage, atumTitle: atumTitle)
    }

    func conversationLook(roomID: String, appearance: LookAppearance,
                          selection: RoomLookSelection? = nil) -> ResolvedConversationLook? {
        guard case .signedIn(let account) = stage, conversation?.roomID == roomID else { return nil }
        let room = liveMatrix?.rooms.first { $0.roomID == roomID }
        let app = room.flatMap { room -> AppDescriptor? in
            guard room.memberCount == 2 else { return nil }
            return LookResolver.identityApp(in: appsRead.value?.apps ?? [], direct: room.isDirect,
                joined: true, ownUserID: account.matrixUserID,
                activeMemberIDs: Set(room.memberProfiles.map(\.userID)))
        }
        return LookResolver.conversation(selection: selection ?? openRoomLook,
                                         identity: app.flatMap { appWorkspaceReads.look(for: $0) },
                                         available: lookGallery + appLookPacks().map(\.pack),
                                         appearance: appearance)
    }

    func appPanelLook(roomID: String, appearance: LookAppearance) -> ResolvedAppPanelLook? {
        guard case .signedIn = stage, let app = appDescriptor(roomID: roomID) else { return nil }
        return LookResolver.appPanel(pack: appWorkspaceReads.look(for: app), appearance: appearance)
    }

    func materializeLookGround(_ ground: ResolvedLookGround, viewportPixels: CGSize) async -> MaterializedLookGround? {
        guard case .signedIn = stage, !signOutInProgress, let account = appAccountInstallationID else { return nil }
        let scope = lookAssets.beginAccountScope(account)
        return await lookAssets.materialize(ground, viewportPixels: viewportPixels, scope: scope)
    }

    func warmLookGround(_ ground: ResolvedLookGround, roomID: String, reduceTransparency: Bool) async {
        guard case .signedIn = stage, !signOutInProgress, conversation?.roomID == roomID,
              let account = appAccountInstallationID, nativeDisplay.generation != nil else { return }
        let scope = lookAssets.beginAccountScope(account)
        await lookAssets.warm(ground, scope: scope, reduceTransparency: reduceTransparency)
    }

    private func appLookPacks() -> [(app: AppDescriptor, pack: LookPack)] {
        (appsRead.value?.apps ?? []).compactMap { app in
            appWorkspaceReads.look(for: app).map { (app, $0) }
        }
    }

    func setConversationLook(roomID: String, selection: RoomLookSelection) async -> Bool {
        guard case .signedIn = stage, conversation?.roomID == roomID, let liveMatrix,
              roomLookWrites[roomID] == nil else { return false }
        let operation = UUID()
        roomLookWrites[roomID] = operation
        defer {
            if roomLookWrites[roomID] == operation { roomLookWrites[roomID] = nil }
        }
        do {
            try await liveMatrix.setRoomLook(roomID: roomID, selection: selection)
            // The sync echo is authoritative and also carries edits from desktop.
            return roomLookWrites[roomID] == operation && self.liveMatrix === liveMatrix
        } catch {
            return false
        }
    }

    /// After a successful save: the room's look as the homeserver holds it,
    /// read once with a bound (review r1). It becomes the open chat's look at
    /// once, so a desktop write that conflicted with ours wins over the
    /// phone's preview. Nil when the read failed or the chat moved on.
    func confirmConversationLook(roomID: String) async -> RoomLookSelection? {
        guard case .signedIn = stage, conversation?.roomID == roomID, let liveMatrix else { return nil }
        guard let value = try? await liveMatrix.readRoomLookFromServer(roomID: roomID),
              self.liveMatrix === liveMatrix, conversation?.roomID == roomID else { return nil }
        openRoomLook = value
        return value
    }

    /// The catalog app behind a chat, by the room's bot.
    private func appDescriptor(roomID: String) -> AppDescriptor? {
        guard let room = liveMatrix?.rooms.first(where: { $0.roomID == roomID }),
              let botUserID = botUserID(for: room) else { return nil }
        return appsRead.value?.apps.first { $0.bot?.userID.rawValue == botUserID }
    }

    /// The catalog app a Home row stands for: `app:<id>` before its chat
    /// exists, otherwise the room's bot.
    private func appDescriptor(rowID: String) -> AppDescriptor? {
        if rowID.hasPrefix("app:") {
            let appID = String(rowID.dropFirst("app:".count))
            return appsRead.value?.apps.first { $0.appID.rawValue == appID }
        }
        return appDescriptor(roomID: rowID)
    }

    /// The app chat's panel pages: what the phone holds now, a fresh manifest
    /// read when the panel opens, and each page's signed launch.
    func appPanelActions(roomID: String) -> AppPanelActions? {
        guard let descriptor = appDescriptor(roomID: roomID) else { return nil }
        return appPanelActions(descriptor: descriptor, roomID: roomID)
    }

    /// The one set of page actions the side panel and a chat route's sheet
    /// share (REQ-APP-PAGE-UNIFIED-LAUNCH-01). `chatRouteID` is the route a
    /// chat opened, which launches behind the composer route's gate; every
    /// other route (the `⋯` pages) behind the panel page's.
    private func appPanelActions(descriptor: AppDescriptor, roomID: String?,
                                 chatRouteID: String? = nil) -> AppPanelActions {
        let slug = descriptor.app
        let appID = descriptor.appID
        return AppPanelActions(
            current: { [weak self] failed in
                guard let self,
                      let app = self.appsRead.value?.apps.first(where: { $0.app == slug }) else {
                    return .unavailable(retry: false)
                }
                let state = AppPanelPagesPolicy.state(app: app,
                                                      workspace: self.appWorkspaceReads.workspace(for: app),
                                                      readFailed: failed)
                return self.appManagePending(app) ? AppManagePolicy.closingPages(state) : state
            },
            refresh: { [weak self] in await self?.refreshAppWorkspace(slug: slug) ?? false },
            launch: { [weak self] routeID in
                await self?.launchAppPage(slug: slug, appID: appID, routeID: routeID, roomID: roomID,
                                          menuOnly: routeID != chatRouteID)
            },
            defaultPage: { [weak self] failed in
                guard let self,
                      let app = self.appsRead.value?.apps.first(where: { $0.app == slug }),
                      !self.appManagePending(app) else { return nil }
                return AppPanelPagesPolicy.defaultPage(app: app,
                                                       workspace: self.appWorkspaceReads.workspace(for: app),
                                                       readFailed: failed)
            },
            authority: { [weak self] in
                self?.appContentAuthority(slug: slug)
            },
            withdrawn: { [weak self] in
                guard let self,
                      let app = self.appsRead.value?.apps.first(where: { $0.app == slug }) else { return false }
                return self.appManagePending(app)
            }
        )
    }

    /// Stage A4-S2I: opaque continuity keys only (installation UUID, account
    /// generation, catalog app ID, version + link/availability/consent state);
    /// compared in memory, never logged. Nil whenever signed out, disconnected,
    /// withdrawn from the catalog, unavailable, unstartable, unlinked, or
    /// missing accepted consent.
    private func appContentAuthority(slug: String) -> AppContentContainerAuthority? {
        guard case .signedIn = stage, domainClient != nil,
              let accountKey = appAccountInstallationID?.uuidString,
              let app = appsRead.value?.apps.first(where: { $0.app == slug }),
              AppPanelPagesPolicy.isReady(app),
              app.bot?.consent == .accepted,
              app.link.state == .linked,
              !appManagePending(app) else { return nil }
        return AppContentContainerAuthority(
            accountKey: accountKey,
            accountGeneration: appAccountGeneration,
            appID: app.appID.rawValue,
            bindingKey: app.appVersionID.rawValue + "|" + app.link.state.rawValue + "|" + app.availability.rawValue
        )
    }

    /// Account-settings slice 1: the app's pages stay closed on this phone
    /// while a Disconnect or Withdraw may have reached the platform and no
    /// fresh catalog and status read has settled it.
    private func appManagePending(_ app: AppDescriptor) -> Bool {
        guard let accountKey = appAccountInstallationID?.uuidString else { return false }
        return appManageMemory.isWithdrawalPending(
            AppManageBinding(accountGeneration: appAccountGeneration, accountKey: accountKey,
                             appID: app.appID.rawValue, appVersionID: app.appVersionID.rawValue, roomID: nil))
    }

    /// The standard Account and Settings sections of an app chat's panel
    /// (account-settings plan slice 1): live reads of the Atum connection and
    /// the chat permission, Disconnect and Withdraw. Nothing here names an app;
    /// the binding is the account generation and installation, the app, its
    /// version and this room.
    func appManageActions(roomID: String) -> AppManagePort? {
        guard let descriptor = appDescriptor(roomID: roomID) else { return nil }
        let slug = descriptor.app
        let appID = descriptor.appID
        let live: @MainActor () -> AppDescriptor? = { [weak self] in
            guard let self, let app = self.appsRead.value?.apps.first(where: { $0.app == slug }),
                  app.appID == appID else { return nil }
            return app
        }
        return AppManagePort(
            facts: { live().map(AppManageFacts.init(app:)) },
            binding: { [weak self] in
                guard let self, case .signedIn = self.stage, self.domainClient != nil,
                      let accountKey = self.appAccountInstallationID?.uuidString,
                      let app = live(), self.appDescriptor(roomID: roomID)?.appID == appID else { return nil }
                return AppManageBinding(accountGeneration: self.appAccountGeneration, accountKey: accountKey,
                                        appID: appID.rawValue, appVersionID: app.appVersionID.rawValue,
                                        roomID: roomID)
            },
            // The chat open now: a confirmation from a room the person left is
            // dropped even while that room still maps to the app (review R1 P1-2).
            activeRoomID: { [weak self] in self?.conversation?.roomID },
            readConnection: { [weak self] in
                guard let client = self?.domainClient else { return nil }
                return try? await client.appConnection(slug: slug).connection
            },
            readStatus: { [weak self] in
                guard let client = self?.domainClient else { return nil }
                return try? await client.appBotStatus(slug: slug)
            },
            disconnect: { [weak self] gate in
                guard let client = self?.domainClient else { return .failed }
                do { return .answered(try await client.disconnectApp(slug: slug, dispatchGate: gate)) }
                catch { return .failed }
            },
            withdraw: { [weak self] gate in
                guard let client = self?.domainClient else { return .failed }
                do { return .answered(try await client.revokeAppBotConsent(slug: slug, dispatchGate: gate)) }
                catch { return .failed }
            },
            closeLocalAuthority: { [weak self] _ in
                // The page closure itself is the memory's mark (read by
                // `appContentAuthority`); a Connect attempt for this app stops.
                guard let self, self.appOnboardingAttempt?.slug == slug else { return }
                self.cancelAppOnboarding()
            },
            refreshCatalog: { [weak self] in
                guard let self else { return false }
                // The catalog alone (review R1 P2-3): its own revision fencing,
                // without waiting on the roster, store, wallet or other reads.
                return await self.refreshAppCatalogOnly()
            },
            memory: appManageMemory,
            onboardingReachable: { [weak self] in
                self?.appOnboardingReachable(slug: slug, appID: appID) == true
            },
            beginOnboarding: { [weak self] in
                guard let self, self.appOnboardingReachable(slug: slug, appID: appID),
                      let app = self.appBotPresentation(slug: slug) else { return }
                _ = self.prepareAppOnboarding(app)
            },
            onboardingRevision: { [weak self] in self?.appOnboardingRevision ?? 0 },
            about: { live().flatMap(AppAboutPresentation.init(app:)) }
        )
    }

    /// R19 fix round: the `+` manifest read's task key. The presentation alone
    /// omitted readiness and the manifest version, so a chat opened before
    /// the app or the account was ready never started the read.
    func appComposerReadKey(roomID: String) -> AppComposerReadKey? {
        guard let slug = appDescriptor(roomID: roomID)?.app,
              let app = appsRead.value?.apps.first(where: { $0.app == slug }) else { return nil }
        var signedIn = false
        if case .signedIn = stage { signedIn = true }
        return AppComposerReadKey(
            roomID: roomID, slug: slug, appVersionID: app.appVersionID.rawValue,
            needsWorkspace: AppComposerActionsPolicy.needsWorkspace(app, workspace: appWorkspaceReads.workspace(for: app)),
            canRead: signedIn && domainClient != nil)
    }

    /// An app chat's `+` needs its app's manifest (desktop
    /// `useAppBotComposerActions`). While the chat is open and the app is
    /// ready without a manifest for its current version, read it; after a
    /// failed read, try again at 3, 10 and 30 s, then wait for the chat to
    /// change. The open chat and the panel share the versioned manifest.
    func loadAppComposerActions(roomID: String) async {
        guard let slug = appDescriptor(roomID: roomID)?.app else { return }
        var retries = AppComposerActionsPolicy.readRetryDelays[...]
        while !Task.isCancelled {
            guard let app = appsRead.value?.apps.first(where: { $0.app == slug }),
                  AppComposerActionsPolicy.needsWorkspace(app, workspace: appWorkspaceReads.workspace(for: app))
            else { return }
            if await refreshAppWorkspace(slug: slug) { return }
            guard let delay = retries.popFirst() else { return }
            try? await Task.sleep(for: delay)
        }
    }

    /// Panel opens and onboarding can await this app's manifest. A failed
    /// refresh leaves any matching last good workspace available.
    private func refreshAppWorkspace(slug: String) async -> Bool {
        guard canLoadDomains, let client = domainClient,
              let descriptor = appsRead.value?.apps.first(where: { $0.app == slug }) else { return false }
        return await appWorkspaceReads.refresh(descriptor, fetch: client.appWorkspace(slug:))
    }

    /// One panel page's signed launch URL, behind the same gate as the
    /// composer's route (`AppPanelPagesPolicy.opens`). Nil when it cannot open.
    /// A chat-opened route (`menuOnly == false`) need not be a menu page; it
    /// still needs every other gate, here and after the launch returns.
    private func launchAppPage(slug: String, appID: AppCatalogID, routeID: String, roomID: String?,
                               menuOnly: Bool = true) async -> URL? {
        guard let client = domainClient, case .signedIn = stage,
              let descriptor = appsRead.value?.apps.first(where: { $0.app == slug }),
              descriptor.appID == appID,
              AppPanelPagesPolicy.isReady(descriptor),
              !appManagePending(descriptor),
              let workspace = appWorkspaceReads.workspace(for: descriptor),
              let route = workspace.routes.first(where: { $0.id == routeID }),
              !menuOnly || route.placements.contains(.menu),
              AppPanelPagesPolicy.opens(route, workspace: workspace, app: descriptor),
              let request = try? AppLaunchRequest(appVersionID: descriptor.appVersionID,
                                                  routeID: routeID) else { return nil }
        let generation = appAccountGeneration
        let requestedAuthority = appContentAuthority(slug: slug)
        let requestedAppID = descriptor.appID
        let requestedVersionID = descriptor.appVersionID
        let requestedLinkState = descriptor.link.state
        do {
            let response = try await client.launchApp(slug: slug, value: request)
            // A slow launch never opens over the next conversation, or after
            // the catalog withdrew the app, revoked availability/consent/link,
            // rolled its version, or removed route eligibility.
            guard domainClient === client, appAccountGeneration == generation,
                  case .signedIn = stage, conversation?.roomID == roomID,
                  let liveDescriptor = appsRead.value?.apps.first(where: { $0.app == slug }),
                  liveDescriptor.appID == requestedAppID,
                  liveDescriptor.appVersionID == requestedVersionID,
                  liveDescriptor.link.state == requestedLinkState,
                  AppPanelPagesPolicy.isReady(liveDescriptor),
                  let liveWorkspace = appWorkspaceReads.workspace(for: liveDescriptor),
                  let liveRoute = liveWorkspace.routes.first(where: { $0.id == routeID }),
                  !menuOnly || liveRoute.placements.contains(.menu),
                  AppPanelPagesPolicy.opens(liveRoute, workspace: liveWorkspace, app: liveDescriptor),
                  // A launch still minting when Disconnect or Withdraw left
                  // the phone never opens (account-settings plan §4.2 step 2).
                  !appManagePending(liveDescriptor),
                  appContentAuthority(slug: slug) == requestedAuthority else { return nil }
            return response.launchURL
        } catch {
            return nil
        }
    }

    /// An official app's read-only card for a Home row's "Info" (desktop
    /// `assistant-card/app-card.tsx`); nil for a row that is not an app.
    func appCardPresentation(rowID: String) -> AppCardPresentation? {
        guard let descriptor = appDescriptor(rowID: rowID) else { return nil }
        let room = productRooms().first { $0.id == rowID }
        return AppCardPresentation(app: descriptor, rowID: rowID, locale: appLanguage,
                                   avatar: room?.avatar, matrixAvatarURI: room?.matrixAvatarURL,
                                   avatarSHA256: room?.avatarSHA256,
                                   avatarCandidates: room?.avatarCandidates ?? [])
    }

    func dismissAppContent() { appContentPage = nil }
    func openAppTerms(_ url: URL) { appContentPage = AppContentPage(url: url) }

    private func startAppOnboarding(app: AppBotPresentation, descriptor: AppDescriptor, legalURL: URL,
                                    copy: AppOnboardingCopy,
                                    locale: AppBotConsentLocale, disclosureVersion: Int64,
                                    knownSetupNotices: Set<AppBotSetupNotice>,
                                    client: NativeDomainClient,
                                    automaticallyContinue: Bool,
                                    requiresExplicitDisclosure: Bool = false) {
        cancelAppOnboarding()
        appOnboardingReadyRoomID = nil
        let id = UUID()
        appOnboardingAttempt = AppOnboardingAttempt(
            id: id, app: descriptor, legalURL: legalURL, accountGeneration: appAccountGeneration,
            disclosureVersion: disclosureVersion, knownSetupNotices: knownSetupNotices,
            requiresExplicitDisclosure: requiresExplicitDisclosure,
            gate: AppOnboardingGate(automaticallyContinue: automaticallyContinue)
        )
        appOnboarding = AppOnboardingPresentation(
            id: id, app: app, disclosureVersion: disclosureVersion,
            locale: locale, copy: copy, phase: .loading
        )
        appOnboardingTaskID = nil
        appOnboardingTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let status = try await client.appBotStatus(slug: app.slug)
                guard self.isCurrentAppAttempt(id, client: client),
                      status.bot?.userID == descriptor.bot?.userID,
                      status.consent.disclosureVersion == disclosureVersion,
                      AppOnboardingPolicy.supports(disclosureVersion: disclosureVersion,
                                                   for: app.slug) else {
                    throw AppOnboardingFlowFailure.stale
                }
                let isDirect = descriptor.intakeProfile == ProviderDirectIntake.profile
                let mode: AppStartPolicy.Mode? = isDirect ? .linked : AppStartPolicy.mode(for: descriptor, status: status)
                guard let mode else { throw AppOnboardingFlowFailure.failed }
                self.appOnboardingAttempt?.mode = mode
                self.appOnboarding?.phase = .consent
                let resumeAcceptedConsent = AppOnboardingPolicy.shouldResumeAcceptedConsent(
                    isDirectIntake: isDirect,
                    requiresExplicitDisclosure: self.appOnboardingAttempt?.requiresExplicitDisclosure ?? false,
                    consentState: status.consent.state
                )
                if self.appOnboardingAttempt?.gate.statusLoaded(consentAlreadyAccepted: resumeAcceptedConsent) == true {
                    await self.runAppConnection(client: client, attemptID: id, acceptConsent: !resumeAcceptedConsent)
                }
            } catch is CancellationError {
                return
            } catch {
                self.failAppOnboarding(id)
            }
        }
    }

    private func runAppConnection(client: NativeDomainClient, attemptID: UUID, acceptConsent: Bool) async {
        guard let attempt = appOnboardingAttempt, attempt.id == attemptID,
              let presentation = appOnboarding else { return }
        do {
            try requireCurrentAppAttempt(attemptID, client: client)
            let consent = try AppBotConsentRequest(disclosureVersion: attempt.disclosureVersion,
                                                   locale: presentation.locale)
            if attempt.mode == .guest {
                try await runGuestStart(client: client, attemptID: attemptID, consent: consent)
                return
            }
            let direct = attempt.app.intakeProfile == ProviderDirectIntake.profile
            appOnboarding?.phase = direct ? .providerConnecting : .authenticating
            let gate = appOnboardingDispatchGate(attemptID, client: client)
            if acceptConsent {
                guard attempt.gate.consentStarted else { throw AppOnboardingFlowFailure.failed }
                _ = try await client.acceptAppBotConsent(slug: attempt.slug, value: consent, dispatchGate: gate)
            } else if direct, attempt.providerIntakeStarted {
                // A retry may outlive consent withdrawn on another device.
                guard try await hasCurrentProviderConsent(attempt, client: client) else { return }
            }
            try requireCurrentAppAttempt(attemptID, client: client)
            if direct {
                appOnboardingAttempt?.providerIntakeStarted = true
                try await awaitProviderSetup(client: client, attemptID: attemptID)
            } else {
                try await connectAppAccount(attempt, client: client)
                try await awaitAppProvider(client: client, attemptID: attemptID)
            }
        } catch let failure as AppLinkWebAuthFailure where failure == .cancelled {
            if isCurrentAppAttempt(attemptID, client: client) { cancelAppOnboarding() }
        } catch is CancellationError {
            return
        } catch let failure as NativeDomainClientFailure where failure == .cancelled {
            return
        } catch {
            failAppOnboarding(attemptID)
        }
    }

    private func connectAppAccount(_ attempt: AppOnboardingAttempt, client: NativeDomainClient) async throws {
        let gate = appOnboardingDispatchGate(attempt.id, client: client)
        let direct = attempt.app.intakeProfile == ProviderDirectIntake.profile
        appOnboarding?.phase = direct ? .providerAuthenticating : .authenticating
        let nonce = try AppLinkNonce.random()
        let connection = try await client.beginAppConnection(
            slug: attempt.slug, value: AppLinkConnectRequest(nonce: nonce), dispatchGate: gate
        )
        try requireCurrentAppAttempt(attempt.id, client: client)
        let presenter = try makeAppLinkPresenter()
        appLinkPresenter = presenter
        let proof = try await presenter.authorize(
            at: connection.authorizationURL, nonce: nonce, initiationID: connection.initiationID
        )
        try requireCurrentAppAttempt(attempt.id, client: client)
        appLinkPresenter = nil
        appOnboarding?.phase = direct ? .providerConnecting : .connecting
        if direct {
            appOnboardingAttempt?.providerLink.beganConfirming(connection.initiationID)
        } else {
            appOnboardingAttempt?.initiationID = connection.initiationID
        }
        let confirmation = try AppLinkConfirmRequest(proof: proof, disclosureVersion: attempt.disclosureVersion)
        if direct {
            try await client.confirmAppConnectionForIntake(slug: attempt.slug, value: confirmation, isCurrent: gate)
        } else {
            _ = try await client.confirmAppConnection(slug: attempt.slug, value: confirmation, dispatchGate: gate)
        }
    }

    private func awaitProviderSetup(client: NativeDomainClient, attemptID: UUID) async throws {
        let isCurrent = appOnboardingDispatchGate(attemptID, client: client)
        guard let pinned = appOnboardingAttempt, pinned.id == attemptID, let account = appAccountInstallationID else {
            throw AppOnboardingFlowFailure.stale
        }
        let delays: [Duration] = [.zero, .seconds(1), .seconds(2), .seconds(4),
                                  .seconds(6), .seconds(8), .seconds(10), .seconds(10)]
        for delay in delays {
            if delay != .zero { try await Task.sleep(for: delay) }
            let setup = try await client.providerIntakeSetup(
                app: pinned.app,
                copyTerms: appCopyTermsState(for: pinned.app.app),
                isCurrent: isCurrent
            )
            try requireCurrentAppAttempt(attemptID, client: client)
            providerNoticeHistory.reconcile(app: pinned.app, setup: setup)
            try providerRoomStarts.reconcile(account: account, app: pinned.app, setup: setup)
            guard let next = appOnboardingAttempt?.providerLink.observe(setup),
                  let attempt = appOnboardingAttempt else { throw AppOnboardingFlowFailure.stale }
            switch next {
            case .connect:
                try await connectAppAccount(attempt, client: client)
            case .waiting:
                continue
            case .retryConnect:
                throw AppOnboardingFlowFailure.failed
            case .linkChanged:
                appOnboardingAttempt?.providerLink = ProviderIntakeLinkProgress()
                appOnboardingAttempt?.providerIntakeSession = nil
                throw AppOnboardingFlowFailure.stale
            case .intake:
                guard try await hasCurrentProviderConsent(attempt, client: client) else { return }
                try await loadProviderIntake(client: client, attemptID: attemptID)
                return
            }
        }
        throw AppOnboardingFlowFailure.failed
    }

    private func hasCurrentProviderConsent(_ attempt: AppOnboardingAttempt, client: NativeDomainClient) async throws -> Bool {
        let status = try await client.appBotStatus(slug: attempt.slug)
        try requireCurrentAppAttempt(attempt.id, client: client)
        guard status.bot?.userID == attempt.app.bot?.userID,
              status.consent.disclosureVersion == attempt.disclosureVersion else {
            throw AppOnboardingFlowFailure.stale
        }
        guard status.consent.state == .accepted else {
            var gate = AppOnboardingGate(automaticallyContinue: false)
            _ = gate.statusLoaded()
            appOnboardingAttempt?.gate = gate
            appOnboardingAttempt?.providerLink = ProviderIntakeLinkProgress()
            appOnboardingAttempt?.providerIntakeSession = nil
            appOnboardingAttempt?.providerIntakeStarted = false
            appOnboardingTask = nil
            appOnboardingTaskID = nil
            appOnboarding?.phase = .consent
            return false
        }
        return true
    }

    private func awaitAppProvider(client: NativeDomainClient, attemptID: UUID) async throws {
        let delays: [Duration] = [.zero, .seconds(1), .seconds(2), .seconds(4),
                                  .seconds(6), .seconds(8), .seconds(10), .seconds(10)]
        for delay in delays {
            if delay != .zero { try await Task.sleep(for: delay) }
            try requireCurrentAppAttempt(attemptID, client: client)
            guard let attempt = appOnboardingAttempt,
                  let initiationID = attempt.initiationID else { throw AppOnboardingFlowFailure.stale }
            let connection = try await client.appConnection(slug: attempt.slug)
            let status = try await client.appBotStatus(slug: attempt.slug)
            try requireCurrentAppAttempt(attemptID, client: client)
            guard connection.initiation.initiationID == initiationID,
                  status.consent.disclosureVersion == attempt.disclosureVersion,
                  status.consent.state == .accepted else { throw AppOnboardingFlowFailure.stale }
            if connection.connection.readiness == .unavailable { throw AppOnboardingFlowFailure.failed }
            guard connection.connection.state == .linked,
                  connection.connection.available,
                  connection.connection.readiness == .ready,
                  status.link.state == .linked, status.link.available, status.link.ready,
                  status.roomID != nil else { continue }
            let intake = try await client.appIntake(
                slug: attempt.slug, dispatchGate: appOnboardingDispatchGate(attemptID, client: client)
            )
            try requireCurrentAppAttempt(attemptID, client: client)
            guard AppOnboardingPolicy.acceptsIntake(intake, for: attempt.slug) else {
                throw AppOnboardingFlowFailure.failed
            }
            if intake.complete {
                try await finishAppOnboarding(client: client, attemptID: attemptID)
            } else {
                try presentAppIntake(intake, attemptID: attemptID)
            }
            return
        }
        throw AppOnboardingFlowFailure.failed
    }

    private func loadProviderIntake(client: NativeDomainClient, attemptID: UUID) async throws {
        let isCurrent = appOnboardingDispatchGate(attemptID, client: client)
        guard isCurrent(), let attempt = appOnboardingAttempt, let initiationID = attempt.providerLink.readyID,
              let account = appAccountInstallationID,
              let locale = appOnboarding?.locale else { throw AppOnboardingFlowFailure.stale }
        let session = try await client.beginProviderIntake(
            app: attempt.app, initiationID: initiationID, locale: locale,
            copyTerms: appCopyTermsState(for: attempt.app.app),
            resuming: attempt.providerIntakeSession, isCurrent: isCurrent
        )
        guard isCurrent() else { throw AppOnboardingFlowFailure.stale }
        try providerRoomStarts.reconcile(account: account, app: attempt.app, session: session)
        appOnboardingAttempt?.providerIntakeSession = session
        let state = try await client.providerIntake(session, isCurrent: isCurrent)
        try await applyProviderIntake(state, session: session, client: client, attemptID: attemptID)
    }

    private func applyProviderIntake(_ state: ProviderIntakeState, session: ProviderIntakeSession,
                                     client: NativeDomainClient, attemptID: UUID) async throws {
        let isCurrent = appOnboardingDispatchGate(attemptID, client: client)
        guard isCurrent(), var presentation = appOnboarding else { throw AppOnboardingFlowFailure.stale }
        switch state {
        case .form(let form):
            presentation.phase = .providerIntake(form)
            presentation.values = [:]
            presentation.fieldErrors = []
            presentation.formFailed = false
            appOnboarding = presentation
            appOnboardingTask = nil
            appOnboardingTaskID = nil
        case .complete(let receipt):
            guard let attempt = appOnboardingAttempt, let account = appAccountInstallationID,
                  let initiationID = attempt.providerLink.readyID, let matrix = liveMatrix else {
                throw AppOnboardingFlowFailure.stale
            }
            let chats = AppStartChatPort(model: self, session: matrix, generation: roomCreation.generation,
                                         isAttemptCurrent: isCurrent)
            let roomID = try await client.redeemProviderIntake(
                session, receipt: receipt, app: attempt.app, chats: chats,
                account: account, journal: providerRoomStarts, isCurrent: isCurrent
            )
            guard isCurrent() else { throw AppOnboardingFlowFailure.stale }
            providerNoticeHistory.fulfill(attempt.knownSetupNotices, app: attempt.app,
                                          initiationID: initiationID, account: account)
            if !matrix.rooms.contains(where: { $0.roomID == roomID.rawValue }) {
                guard await chats.open(roomID: roomID.rawValue), isCurrent() else {
                    throw AppOnboardingFlowFailure.failed
                }
            }
            try await completeAppOnboarding(roomID: roomID.rawValue, client: client, attemptID: attemptID)
        }
    }

    private func appOnboardingDispatchGate(_ id: UUID, client: NativeDomainClient) -> NativeDispatchGate {
        { [weak self] in
            self?.isCurrentAppAttempt(id, client: client) == true
        }
    }

    private func presentAppIntake(_ intake: AppIntakeStatus, attemptID: UUID) throws {
        guard appOnboardingAttempt?.id == attemptID, !intake.complete else {
            throw AppOnboardingFlowFailure.failed
        }
        let fields = intake.missingFields
        guard !fields.isEmpty,
              var presentation = appOnboarding else { throw AppOnboardingFlowFailure.failed }
        presentation.phase = .intake(fields)
        presentation.values = presentation.values.filter { key, _ in
            fields.contains(where: { $0.name == key })
        }
        presentation.fieldErrors = []
        presentation.formFailed = false
        appOnboarding = presentation
    }

    private func finishAppOnboarding(client: NativeDomainClient, attemptID: UUID) async throws {
        try requireCurrentAppAttempt(attemptID, client: client)
        guard let attempt = appOnboardingAttempt,
              let expectedInitiation = attempt.initiationID else { throw AppOnboardingFlowFailure.stale }
        let connection = try await client.appConnection(slug: attempt.slug)
        let status = try await client.appBotStatus(slug: attempt.slug)
        try requireCurrentAppAttempt(attemptID, client: client)
        guard connection.initiation.initiationID == expectedInitiation,
              connection.connection.state == .linked,
              connection.connection.readiness == .ready,
              connection.connection.available,
              status.consent.state == .accepted,
              status.consent.disclosureVersion == attempt.disclosureVersion,
              status.link.state == .linked, status.link.ready, status.link.available,
              let roomID = status.roomID?.rawValue else { throw AppOnboardingFlowFailure.failed }
        try await completeAppOnboarding(roomID: roomID, client: client, attemptID: attemptID)
    }

    /// Guest entry: the disclosure, the platform's `ready` guest state, then the
    /// person's one chat with the bot (found, or created once). No provider
    /// account and no browser. Everything app-specific came from the catalog.
    private func runGuestStart(client: NativeDomainClient, attemptID: UUID,
                               consent: AppBotConsentRequest) async throws {
        guard let attempt = appOnboardingAttempt, attempt.id == attemptID,
              let descriptor = appsRead.value?.apps.first(where: { $0.app == attempt.slug }),
              let session = liveMatrix else { throw AppOnboardingFlowFailure.failed }
        appOnboarding?.phase = .connecting
        let roomID = try await AppGuestStart.run(
            app: descriptor, consent: consent, backend: client,
            chats: AppStartChatPort(model: self, session: session, generation: roomCreation.generation,
                                    isAttemptCurrent: { [weak self] in
                                        self?.isCurrentAppAttempt(attemptID, client: client) == true
                                    }),
            copyTerms: appCopyTermsState(for: descriptor.app)
        )
        try requireCurrentAppAttempt(attemptID, client: client)
        try await completeAppOnboarding(roomID: roomID, client: client, attemptID: attemptID)
    }

    /// Both entries end here: the chat is refreshed into the roster, awaited in
    /// the room list, and handed to the root to open.
    private func completeAppOnboarding(roomID: String, client: NativeDomainClient,
                                       attemptID: UUID) async throws {
        try requireCurrentAppAttempt(attemptID, client: client)
        await refreshDomainReads(prioritizingWorkspace: appOnboardingAttempt?.slug)
        await refreshAppBotPointers()
        await refreshAppShortcuts()
        for _ in 0..<30 {
            try requireCurrentAppAttempt(attemptID, client: client)
            if liveMatrix?.rooms.contains(where: { $0.roomID == roomID }) == true { break }
            try await Task.sleep(for: .seconds(1))
        }
        try requireCurrentAppAttempt(attemptID, client: client)
        guard liveMatrix?.rooms.contains(where: { $0.roomID == roomID }) == true else {
            throw AppOnboardingFlowFailure.failed
        }
        appOnboardingTask = nil
        appOnboardingTaskID = nil
        appOnboardingAttempt = nil
        appOnboarding = nil
        appOnboardingReadyRoomID = roomID
        // An open app panel reads its connection and permission again (slice 5, R1 P2-1).
        appOnboardingRevision &+= 1
    }

    private func makeAppLinkPresenter() throws -> AppLinkWebAuthPresenter {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let anchor = scenes.first(where: { $0.activationState == .foregroundActive })?.keyWindow,
              anchor.isKeyWindow else { throw AppLinkWebAuthFailure.browserUnavailable }
        return AppLinkWebAuthPresenter(anchor: anchor)
    }

    private func isCurrentAppAttempt(_ id: UUID, client: NativeDomainClient) -> Bool {
        guard let attempt = appOnboardingAttempt, attempt.id == id,
              attempt.accountGeneration == appAccountGeneration, domainClient === client,
              appOnboarding?.id == id, case .signedIn = stage, !signOutInProgress else { return false }
        return appsRead.condition == .fresh && appOnboardingCatalogMatches(attempt)
    }

    private func appOnboardingCatalogMatches(_ attempt: AppOnboardingAttempt) -> Bool {
        let pinned = attempt.app
        guard let live = appsRead.value?.apps.first(where: { $0.appID == pinned.appID && $0.app == pinned.app }) else {
            return false
        }
        let copyTerms = appCopyTermsState(for: live.app)
        guard AppOnboardingPolicy.catalogEntryMatchesAttempt(
            live: live,
            pinned: pinned,
            pinnedLegalURL: attempt.legalURL,
            copyTerms: copyTerms
        ) else {
            return false
        }
        if let presentation = appOnboarding, presentation.id == attempt.id,
           presentation.copy.termsURL != attempt.legalURL {
            return false
        }
        return true
    }

    /// A linked catalog row can survive a relink. Keep the last confirmed
    /// suppression while a refresh is unavailable, then reconcile fresh setup.
    private func refreshFulfilledProviderNotices(catalog: AppCatalogResponse, client: NativeDomainClient,
                                                 catalogRevision: UInt64) {
        providerNoticeRefresh?.cancel()
        providerNoticeHistory.reconcile(catalog: catalog)
        let records = providerNoticeHistory.records
        guard !records.isEmpty else { return }
        let generation = appAccountGeneration
        providerNoticeRefresh = Task { @MainActor [weak self] in
            guard let self else { return }
            let isCurrent: NativeDispatchGate = { [weak self] in
                guard let self else { return false }
                return self.domainClient === client && self.appAccountGeneration == generation
                    && self.appCatalogRefresh.canPublish(catalogRevision)
            }
            for (appID, record) in records {
                guard isCurrent(), !Task.isCancelled else { return }
                guard self.providerNoticeHistory.records[appID] == record,
                      let app = catalog.apps.first(where: { $0.appID.rawValue == appID }) else { continue }
                guard let setup = try? await client.providerIntakeSetup(
                          app: app,
                          copyTerms: self.appCopyTermsState(for: app.app),
                          isCurrent: isCurrent
                      ),
                      isCurrent(), self.providerNoticeHistory.records[appID] == record else { continue }
                self.providerNoticeHistory.reconcile(app: app, setup: setup)
                if let account = self.appAccountInstallationID {
                    try? self.providerRoomStarts.reconcile(account: account, app: app, setup: setup)
                }
            }
        }
    }

    private func requireCurrentAppAttempt(_ id: UUID,
                                          client: NativeDomainClient) throws {
        try Task.checkCancellation()
        guard isCurrentAppAttempt(id, client: client) else { throw AppOnboardingFlowFailure.stale }
    }

    private func failAppOnboarding(_ id: UUID) {
        guard appOnboardingAttempt?.id == id, appOnboarding?.id == id else { return }
        appOnboardingAttempt?.gate.failed()
        appOnboarding?.values = [:]
        appLinkPresenter = nil
        appOnboardingTask = nil
        appOnboardingTaskID = nil
        appOnboarding?.phase = .failed
    }

    private enum AppOnboardingFlowFailure: Error { case stale, failed }

    /// A synced room that can never be an app bot's chat: encrypted, a
    /// conversation-type room, retired for this bot (and app, when known),
    /// more than two members, or members other than the bot. A room whose
    /// encryption state or direct flag has not arrived yet is not disqualified,
    /// so a freshly created plain room is not rejected while sync catches up.
    static func isSyncedAppBotRoomDisqualified(
        _ room: LiveMatrixRoomRow,
        appID: String?,
        botUserID: String
    ) -> Bool {
        if room.isEncrypted == true { return true }
        if TeamSpaceRoomType.isClaimed(room.roomType) { return true }
        if let move = room.legacyAppBotMove,
           move.botUserID == botUserID,
           appID == nil || move.appID == appID {
            return true
        }
        if room.memberCount > 2 { return true }
        if !room.memberUserIDs.isEmpty && room.memberUserIDs != [botUserID] { return true }
        return false
    }

    /// `AppStartChatPort.createChat`'s cached-room branch: the bot room this
    /// session already made, unless sync shows it can never be the bot's chat.
    /// Its missing records are written before it is returned.
    static func repairCachedAppBotChat(
        made: String,
        appID: String,
        botUserID: String,
        roomCreation: RoomCreationSessionState,
        generation: UInt64,
        isCurrent: @MainActor () -> Bool,
        syncedRoom: @MainActor (String) -> LiveMatrixRoomRow?,
        writeRecords: @MainActor (String) async -> Bool
    ) async -> String? {
        guard isCurrent() else { return nil }
        if let synced = syncedRoom(made),
           isSyncedAppBotRoomDisqualified(synced, appID: appID, botUserID: botUserID) {
            return nil
        }
        if !roomCreation.recordedAppBotChatRecords.contains(made), await writeRecords(made) {
            roomCreation.noteAppBotRecordsWritten(made, generation: generation)
        }
        return isCurrent() ? made : nil
    }

    /// The existing-chat decision of a bot start (`AppStartChatPort.existingChat`),
    /// with every effect passed in so tests drive the real code path.
    ///
    /// Without an earlier or in-flight create for this bot, the resolver's
    /// answer is returned as before (unhidden, no record writes). With one
    /// (a remembered room, a latched ambiguous create, or a dispatched create),
    /// the resolved room must be the room the `verifiedChat` selector would
    /// open (joined, plain, not retired); a joined invitation is first awaited
    /// in the room list. Only then are its missing records written and the
    /// room returned. A pointer fallback to an encrypted or retired room, or a
    /// room other than the one this session made, is never repaired or
    /// returned: the caller goes on to the guarded create path instead.
    static func resolveExistingAppBotChat(
        botUserID: String,
        roomCreation: RoomCreationSessionState,
        generation: UInt64,
        isCurrent: @MainActor () -> Bool,
        refreshPointer: @MainActor () async -> Void,
        currentChoice: @MainActor () -> MobileAppBotChatChoice?,
        pointerRoomID: @MainActor () -> String?,
        join: @MainActor (String) async -> Bool,
        appears: @MainActor (String) async -> Bool,
        writeRecords: @MainActor (String) async -> Bool,
        unhide: @MainActor (String) -> Void
    ) async -> String? {
        guard isCurrent() else { return nil }
        await refreshPointer()
        guard isCurrent() else { return nil }
        let localChoice = currentChoice()
        guard let roomID = await AppBotChatResolver.resolve(
            localChoice: localChoice,
            pointerRoomID: pointerRoomID(),
            join: { await join($0) },
            appears: { await appears($0) }
        ), isCurrent() else { return nil }
        let hasPriorOrActiveCreate =
            roomCreation.createdAppBotChats[botUserID] != nil
            || roomCreation.attemptedAppBotChatTargets.contains(botUserID)
            || roomCreation.dispatchedAppBotChatTargets.contains(botUserID)
        if hasPriorOrActiveCreate {
            if localChoice?.action == .join, localChoice?.roomID == roomID {
                guard await appears(roomID), isCurrent() else { return nil }
            }
            guard let choice = currentChoice(),
                  choice.action == .open,
                  choice.roomID == roomID else { return nil }
            if !roomCreation.recordedAppBotChatRecords.contains(roomID) {
                if await writeRecords(roomID) {
                    roomCreation.noteAppBotRecordsWritten(roomID, generation: generation)
                }
                guard isCurrent() else { return nil }
            }
        }
        unhide(roomID)
        return roomID
    }

    /// The Matrix side of a guest start: the chat this phone already holds
    /// with the bot, or the one chat it makes (once per bot and session).
    @MainActor private struct AppStartChatPort: AppBotChatPort {
        let model: LiveAppModel
        let session: LiveMatrixSession
        /// The `RoomCreationSessionState` generation this port was made in.
        /// A port that outlives a sign-out, a stranded session or a new
        /// product session does nothing and writes nothing back.
        let generation: UInt64
        /// The start attempt (guest start or Bot API direct start) that owns
        /// this port; nil when there is no narrower owner than the session.
        var isAttemptCurrent: (@MainActor () -> Bool)? = nil

        private var isCurrent: Bool {
            !Task.isCancelled && model.liveMatrix === session && model.roomCreation.generation == generation
                && (isAttemptCurrent?() ?? true)
        }

        func existingChat(appID: String, botUserID: String) async -> String? {
            let port = self
            return await LiveAppModel.resolveExistingAppBotChat(
                botUserID: botUserID,
                roomCreation: model.roomCreation,
                generation: generation,
                isCurrent: { port.isCurrent },
                // The account pointer is read again first: a room another device
                // made and named counts even before it reaches this phone's list.
                refreshPointer: { await model.refreshAppBotPointer(appID: appID, botUserID: botUserID) },
                currentChoice: { model.botChatChoice(forBot: botUserID, appID: appID) },
                pointerRoomID: { model.appBotPointers[appID] },
                join: { roomID in
                    guard port.isCurrent else { return false }
                    return await session.join(roomID: roomID, isCurrent: { port.isCurrent })
                },
                appears: { roomID in
                    guard port.isCurrent else { return false }
                    return await model.waitForRoom(roomID, session: session)
                },
                writeRecords: { roomID in
                    guard let bot = try? NativeMatrixUser(botUserID) else { return false }
                    return await session.writeAppBotChatRecords(roomID: roomID, appID: appID, bot: bot,
                                                                isCurrent: { port.isCurrent })
                },
                unhide: { roomID in
                    if model.hiddenRooms.unhide(roomID: roomID) {
                        model.hiddenRoomStore?.save(model.hiddenRooms)
                    }
                }
            )
        }

        // The platform's canonical-room arbitration (`AppBotRoomArbitration`).

        func verifiedChat(appID: String, botUserID: String) async -> String? {
            guard isCurrent else { return nil }
            // A room this session made counts once it shows in the room list,
            // unless sync shows it can never be the bot's chat.
            if let made = model.roomCreation.createdAppBotChats[botUserID],
               let synced = session.rooms.first(where: { $0.roomID == made }),
               !LiveAppModel.isSyncedAppBotRoomDisqualified(synced, appID: appID, botUserID: botUserID) {
                return made
            }
            // Only an open, joined, plain one-to-one chat is offered: the
            // candidate choice already refuses encrypted, group and invited rooms.
            guard let choice = model.botChatChoice(forBot: botUserID, appID: appID),
                  choice.action == .open else { return nil }
            return choice.roomID
        }

        /// Only a room the create call itself confirmed is ever handed to
        /// arbitration: an unconfirmed room is never recovered from sync,
        /// because arbitration may leave the room it is given and nothing on
        /// the phone can prove an unconfirmed room is not an older
        /// conversation. The gate still keeps an ambiguous create from being
        /// re-sent for `ambiguousCooldown`; after that a fresh room is made
        /// and arbitration settles the extra one.
        func createPlainChat(botUserID: String) async -> String? {
            guard isCurrent else { return nil }
            // A retry of this attempt names the room already made, not a second
            // one, unless sync shows it can never be the bot's chat.
            if let made = model.roomCreation.createdAppBotChats[botUserID] {
                if let synced = session.rooms.first(where: { $0.roomID == made }),
                   LiveAppModel.isSyncedAppBotRoomDisqualified(synced, appID: nil, botUserID: botUserID) {
                    return nil
                }
                return made
            }
            guard let bot = try? NativeMatrixUser(botUserID) else { return nil }
            let port = self
            guard let roomID = await model.roomCreation.appBot.run(
                key: botUserID,
                uptime: { ProcessInfo.processInfo.systemUptime },
                currentRoomIDs: { [] },
                existingRoom: { _ in nil },
                containsRoom: { id in session.rooms.contains(where: { $0.roomID == id }) },
                isSessionCurrent: { port.isCurrent },
                // Always a new room: an older DM is never handed to arbitration.
                create: {
                    guard port.isCurrent else { return .definiteFailure }
                    return await session.createDirectRoom(inviting: bot, reuseExisting: false,
                                                          isCurrent: { port.isCurrent })
                },
                waitForRoom: { preferredRoomID, _ in preferredRoomID }
            ) else { return nil }
            guard isCurrent, model.roomCreation.recordAppBotChat(
                roomID, for: botUserID, generation: generation, confirmedCreated: true
            ) else { return nil }
            return roomID
        }

        func writeChatRecords(roomID: String, appID: String, botUserID: String) async {
            guard isCurrent, let bot = try? NativeMatrixUser(botUserID) else { return }
            let port = self
            if await session.writeAppBotChatRecords(roomID: roomID, appID: appID, bot: bot,
                                                    isCurrent: { port.isCurrent }) {
                model.roomCreation.noteAppBotRecordsWritten(roomID, generation: generation)
            }
        }

        /// Arbitration's leave of the losing room. Refused unless this port
        /// is current and the room is one this session confirmed it created.
        func leave(roomID: String) async {
            guard isCurrent, model.roomCreation.mayLeaveAppBotRoom(roomID) else { return }
            _ = await session.leave(roomID: roomID)
            guard isCurrent else { return }
            model.roomCreation.forgetAppBotRoom(roomID)
        }

        func open(roomID: String) async -> Bool {
            let port = self
            guard isCurrent,
                  await session.join(roomID: roomID, isCurrent: { port.isCurrent }), isCurrent,
                  await model.waitForRoom(roomID, session: session), isCurrent else { return false }
            if model.hiddenRooms.unhide(roomID: roomID) {
                model.hiddenRoomStore?.save(model.hiddenRooms)
            }
            return true
        }

        func createChat(appID: String, botUserID: String) async -> String? {
            guard isCurrent, let bot = try? NativeMatrixUser(botUserID) else { return nil }
            let port = self
            let roomCreation = model.roomCreation
            let creationGeneration = generation
            if let made = roomCreation.createdAppBotChats[botUserID] {
                // A retry while (or after) the first call wrote the records:
                // the room exists, so finish its records instead of creating,
                // unless sync shows it can never be the bot's chat.
                return await LiveAppModel.repairCachedAppBotChat(
                    made: made, appID: appID, botUserID: botUserID,
                    roomCreation: roomCreation, generation: creationGeneration,
                    isCurrent: { port.isCurrent },
                    syncedRoom: { roomID in session.rooms.first { $0.roomID == roomID } },
                    writeRecords: { roomID in
                        await session.writeAppBotChatRecords(roomID: roomID, appID: appID, bot: bot,
                                                             isCurrent: { port.isCurrent })
                    }
                )
            }
            // A room an ambiguous create may have made: once an eligible one
            // (joined, plain, not retired) shows in sync, write both records
            // until they are recorded, even if the pointer already names it
            // (the marker may have failed while the pointer succeeded).
            let repairObserved: @MainActor (String?) async -> String? = { observed in
                guard port.isCurrent, let observed,
                      let choice = model.botChatChoice(forBot: botUserID, appID: appID),
                      choice.action == .open, choice.roomID == observed else { return nil }
                if !roomCreation.recordedAppBotChatRecords.contains(observed),
                   await session.writeAppBotChatRecords(roomID: observed, appID: appID, bot: bot,
                                                        isCurrent: { port.isCurrent }) {
                    roomCreation.noteAppBotRecordsWritten(observed, generation: creationGeneration)
                }
                return port.isCurrent ? observed : nil
            }
            if model.roomCreation.attemptedAppBotChatTargets.contains(botUserID) {
                // An earlier create's outcome was ambiguous and may still be
                // landing; observe sync, never re-issue.
                return await repairObserved(
                    await model.waitForAppBotRoom(appID: appID, botUserID: botUserID, session: session)
                )
            }
            let outcome = await session.createAppBotChat(
                appID: appID, bot: bot, isCurrent: { port.isCurrent },
                // Remember the room the moment it exists, before the records
                // are written, so a retry in between never creates a second one.
                onCreated: { roomID in
                    guard model.liveMatrix === session else { return }
                    roomCreation.noteLegacyAppBotCreate(.created(roomID), for: botUserID,
                                                        generation: creationGeneration)
                },
                onRecordsWritten: { roomID in
                    guard model.liveMatrix === session else { return }
                    roomCreation.noteAppBotRecordsWritten(roomID, generation: creationGeneration)
                },
                onDispatchCreateRoom: {
                    guard model.liveMatrix === session else { return }
                    roomCreation.noteAppBotCreateDispatched(for: botUserID, generation: creationGeneration)
                }
            )
            // Created: remember it. Ambiguous: latch so a retry observes sync.
            // Definite (including a stop before dispatch): no room, no latch.
            if model.liveMatrix === session {
                model.roomCreation.noteLegacyAppBotCreate(outcome, for: botUserID, generation: generation)
            }
            switch outcome {
            case let .created(roomID):
                return isCurrent ? roomID : nil
            case .definiteFailure:
                return nil
            case .ambiguousFailure:
                guard isCurrent else { return nil }
                return await repairObserved(
                    await model.waitForAppBotRoom(appID: appID, botUserID: botUserID, session: session)
                )
            }
        }
    }

    /// Existing-room open stays unchanged. AppRoot may separately start the
    /// typed room-less setup path when this returns nil; neither path creates
    /// or discovers a room locally.
    func openExistingAppBot(_ slug: String,
                            stillCurrent: @escaping @MainActor () -> Bool = { true }) async -> String? {
        guard let app = appsRead.value?.apps.first(where: { $0.app == slug && $0.bot != nil }),
              let choice = await botChatToOpen(forAppRow: "app:" + app.appID.rawValue),
              stillCurrent() else { return nil }
        if hiddenRooms.unhide(roomID: choice.roomID) { hiddenRoomStore?.save(hiddenRooms) }
        if choice.action == .join {
            guard let session = liveMatrix,
                  let presentation = AppBotPresentation(app: app, locale: appLanguage) else { return nil }
            startAppBotJoin(roomID: choice.roomID, app: presentation, session: session)
            return choice.roomID
        }
        let rows = productRooms()
        guard let row = rows.first(where: { $0.id == choice.roomID })
                ?? rows.first(where: { $0.id == "app:" + app.appID.rawValue }),
              stillCurrent() else { return nil }
        openConversation(roomID: choice.roomID, row: row)
        return conversation?.roomID
    }

    private func beginRoomMutation(
        roomID: String,
        kind: RoomMutationKind,
        desired: Bool,
        perform: @escaping @MainActor (LiveMatrixSession) async -> Bool
    ) {
        guard let liveMatrix,
              productRooms().contains(where: { $0.id == roomID && !$0.isInvitation }) else {
            recordRoomActionFailure(roomID)
            return
        }
        nextRoomMutationGeneration &+= 1
        let generation = nextRoomMutationGeneration
        let key = RoomMutationKey(roomID: roomID, kind: kind)
        pendingRoomMutations[key] = PendingRoomMutation(
            desired: desired, generation: generation, settleAfterRoomRevision: nil
        )
        if let opened = conversationOpenedRoom, opened.id == roomID {
            conversationOpenedRoom = opened.withRosterState(
                unreadOverride: kind == .unread ? desired : nil,
                pinnedOverride: kind == .pinned ? desired : nil,
                mutedOverride: kind == .muted ? desired : nil,
                lowPriorityOverride: kind == .lowPriority ? desired : nil
            )
        }
        roomMutationQueue.enqueue(for: key) { @MainActor [weak self] in
            guard let self else { return }
            guard self.liveMatrix === liveMatrix else {
                if self.pendingRoomMutations[key]?.generation == generation {
                    self.pendingRoomMutations[key] = nil
                    self.restoreOpenedRoomState(roomID: roomID)
                    self.recordRoomActionFailure(roomID)
                }
                return
            }
            let succeeded = await perform(liveMatrix)
            guard self.pendingRoomMutations[key]?.generation == generation else { return }
            guard self.liveMatrix === liveMatrix else {
                self.pendingRoomMutations[key] = nil
                self.restoreOpenedRoomState(roomID: roomID)
                self.recordRoomActionFailure(roomID)
                return
            }
            if !succeeded {
                self.pendingRoomMutations[key] = nil
                self.restoreOpenedRoomState(roomID: roomID)
                self.recordRoomActionFailure(roomID)
            } else {
                self.pendingRoomMutations[key]?.settleAfterRoomRevision = self.roomPublicationRevision
                self.reconcileRoomMutations(with: liveMatrix.rooms,
                                            revision: self.roomPublicationRevision)
                liveMatrix.refreshRoomAfterMutation(roomID)
            }
        }
    }

    private func recordRoomActionFailure(_ roomID: String) {
        roomActionFailure.token &+= 1
        roomActionFailure.roomID = roomID
    }

    private func restoreOpenedRoomState(roomID: String) {
        guard let opened = conversationOpenedRoom, opened.id == roomID,
              let live = liveMatrix?.rooms.first(where: { $0.roomID == roomID }) else { return }
        syncOpenedRoomState(opened, with: live)
    }

    /// Accepts an invitation and waits for the joined room to publish before
    /// any navigation or sheet dismissal occurs, so a failed join stays inline
    /// in the invite preview with Retry.
    func acceptInvitationAndWait(_ roomID: String,
                                 stillCurrent: @escaping @MainActor () -> Bool = { true }) async -> Bool {
        guard !signOutInProgress, stillCurrent(),
              !companyWorkspace.isWithheldTeamSpaceRoom(roomID),
              let session = liveMatrix else { return false }
        let rows = productRooms()
        guard let row = rows.first(where: { $0.id == roomID && $0.canOpen }) else { return false }
        if !row.isInvitation { return true }
        guard await session.acceptInvite(roomID: roomID),
              liveMatrix === session, !signOutInProgress, stillCurrent() else { return false }
        clearPersonalChatExit(roomID)
        return await waitForJoinedRoom(roomID, session: session, stillCurrent: stillCurrent)
    }

    /// Opens a chat from a roster row and pushes it (B31). An app row opens
    /// the bot room this phone already has (the same room as the Mac); a
    /// Moon or Andy row without a room is not listed at all (§4.2 item 1).
    @discardableResult
    func openRoom(_ roomID: String,
                  stillCurrent: @escaping @MainActor () -> Bool = { true }) async -> String? {
        // Claiming the conversation type is not authority: such a room has no transcript here.
        guard !signOutInProgress, stillCurrent(),
              !companyWorkspace.isAwaitingOwnerDm(roomID),
              !companyWorkspace.isWithheldTeamSpaceRoom(roomID) else { return nil }
        discardPreparedChatRestore(keeping: nil)
        let row: LiveProductRoom
        if let cached = cachedProductRooms().first(where: { $0.id == roomID && $0.canOpen }) {
            row = cached
        } else if !roomID.hasPrefix("app:"), let session = liveMatrix,
                  let local = await session.localPushedRoomSummary(roomID) {
            guard stillCurrent(), !signOutInProgress, liveMatrix === session,
                  !companyWorkspace.isWithheldTeamSpaceRoom(roomID),
                  !companyWorkspace.isAwaitingOwnerDm(roomID),
                  !MobileRoomTypePolicy.isHiddenFromChats(local.roomType),
                  !retiredCaptureRoomIDs.contains(roomID),
                  !retiredAssistantRoomIDs.contains(roomID),
                  !TeamSpaceRoomType.isClaimed(local.roomType)
                      || companyWorkspace.claim(roomID: roomID) != nil
                      || companyWorkspace.conversationClaim(roomID: roomID) != nil else { return nil }
            row = LiveProductRoom(id: roomID, kind: local.isDirect ? .people : .group, title: local.title)
        } else {
            return nil
        }
        if row.isInvitation {
            guard await acceptInvitationAndWait(roomID, stillCurrent: stillCurrent) else { return nil }
            let joinedRow = productRooms().first(where: { $0.id == roomID }) ?? row
            guard stillCurrent() else { return nil }
            openConversation(roomID: roomID, row: joinedRow)
            return conversation?.roomID
        }
        if roomID.hasPrefix("app:") {
            guard let choice = await botChatToOpen(forAppRow: roomID) else {
                LiveFlowLog.botRoom(.open, outcome: "no_room", roomID: nil)
                return nil
            }
            // Opening the bot again brings back the same room; the phone
            // never creates a replacement.
            if hiddenRooms.unhide(roomID: choice.roomID) {
                hiddenRoomStore?.save(hiddenRooms)
                LiveFlowLog.botRoom(.unhide, outcome: "opened_from_app_row", roomID: choice.roomID)
            }
            if choice.action == .join {
                guard let session = liveMatrix,
                      let appID = roomID.split(separator: ":", maxSplits: 1).last.map(String.init),
                      let descriptor = appsRead.value?.apps.first(where: { $0.appID.rawValue == appID }),
                      let app = AppBotPresentation(app: descriptor, locale: appLanguage) else { return nil }
                startAppBotJoin(roomID: choice.roomID, app: app, session: session)
                return choice.roomID
            } else {
                LiveFlowLog.botRoom(.open, outcome: "reused_" + choice.reason.rawValue, roomID: choice.roomID)
            }
            guard stillCurrent() else { return nil }
            openConversation(roomID: choice.roomID, row: row)
            return conversation?.roomID == choice.roomID ? choice.roomID : nil
        }
        if let room = liveMatrix?.rooms.first(where: { $0.roomID == roomID }), botUserID(for: room) != nil {
            LiveFlowLog.botRoom(.open, outcome: "reused", roomID: roomID)
        }
        guard stillCurrent() else { return nil }
        let trace = cachedPersonalRoom(roomID) != nil ? ChatOpenTrace() : nil
        openConversation(roomID: roomID, row: row, trace: trace)
        return conversation?.roomID == roomID ? roomID : nil
    }

    /// Each app-row tap that has to wait for a joined room; a later tap or
    /// an opened chat supersedes it.
    @ObservationIgnored private var appRowOpenGeneration: UInt64 = 0

    private func beginAppRowOpen() -> UInt64 {
        appRowOpenGeneration &+= 1
        return appRowOpenGeneration
    }

    func retryAppBotJoin(roomID: String) {
        guard let opening = appBotRoomOpening, opening.roomID == roomID,
              let session = liveMatrix else { return }
        startAppBotJoin(roomID: roomID, app: opening.app, session: session)
    }

    private func startAppBotJoin(roomID: String, app: AppBotPresentation,
                                 session: LiveMatrixSession) {
        closeConversation()
        // A room that claims the conversation type is never a bot's chat, joined or not.
        let claimed = session.rooms.first(where: { $0.roomID == roomID })?.roomType
            ?? session.invites.first(where: { $0.roomID == roomID })?.roomType
        guard !ConversationTypeGuard.excludedFromBotAndAgent(roomType: claimed) else {
            appBotRoomOpening = AppBotRoomOpening(roomID: roomID, app: app, phase: .failed)
            return
        }
        appBotRoomOpening = AppBotRoomOpening(roomID: roomID, app: app, phase: .joining)
        let tap = beginAppRowOpen()
        Task { @MainActor [weak self, weak session] in
            guard let self, let session else { return }
            let joined: Bool
            if session.rooms.contains(where: { $0.roomID == roomID }) {
                joined = true
            } else {
                joined = await session.acceptInvite(roomID: roomID)
                if joined, self.liveMatrix === session { self.clearPersonalChatExit(roomID) }
            }
            guard self.liveMatrix === session, self.appRowOpenGeneration == tap,
                  self.appBotRoomOpening?.roomID == roomID else { return }
            LiveFlowLog.botRoom(.open, outcome: joined ? "joined_invited" : "join_failed",
                                roomID: roomID)
            guard joined else {
                if self.appBotRoomOpening?.roomID == roomID {
                    self.appBotRoomOpening?.phase = .failed
                }
                return
            }
            guard await self.waitForJoinedRoom(roomID, session: session, tap: tap),
                  let row = self.productRooms().first(where: { $0.id == roomID }) else {
                LiveFlowLog.botRoom(.open, outcome: "joined_not_listed", roomID: roomID)
                if self.appBotRoomOpening?.roomID == roomID {
                    self.appBotRoomOpening?.phase = .failed
                }
                return
            }
            self.openConversation(roomID: roomID, row: row)
        }
    }

    /// Waits (at most 10 s) for a just-joined room to appear in the room list
    /// of the same session. False when it did not, or when the person moved
    /// on (another tap, a chat opened, the session replaced).
    private func waitForJoinedRoom(_ roomID: String, session: LiveMatrixSession, tap: UInt64) async -> Bool {
        await waitForJoinedRoom(roomID, session: session, stillCurrent: { [weak self] in
            self?.appRowOpenGeneration == tap
        })
    }

    private func waitForJoinedRoom(_ roomID: String, session: LiveMatrixSession,
                                   stillCurrent: @escaping @MainActor () -> Bool) async -> Bool {
        await session.waitForRoomUpdate(
            timeout: .seconds(10),
            stillCurrent: { [weak self, weak session] in
                guard let self, let session else { return false }
                return self.liveMatrix === session && stillCurrent() && self.conversation == nil
            },
            match: { [weak session] in
                session?.rooms.contains(where: { $0.roomID == roomID }) == true ? true : nil
            }
        ) ?? false
    }

    /// Leaves the open chat: its draft is kept (with any send held during a
    /// session renewal, which `close` puts back into it), `.fullyRead`
    /// goes out if the person reached the bottom, and the timeline is freed
    /// once sends already tapped reach the SDK (§2.3 rule 8).
    func closeConversation() {
        preparedChatRestore = nil
        stopConversationAttach()
        liveMatrix?.stopObservingRoomLook()
        openRoomLook = .default
        stopAgentScreen()
        conversationMembersTask?.cancel()
        conversationMembersTask = nil
        conversationMembers = []
        firstRunVerifiedRoomID = nil
        firstRunVerificationEpoch &+= 1
        privateCosTurnLease.reset()
        privateCosTurnProof = nil
        if let conversation {
            conversation.close()
            drafts[conversation.roomID] = conversation.draft
        }
        conversation = nil
        if appBotRoomOpening != nil { appRowOpenGeneration &+= 1 }
        appBotRoomOpening = nil
        conversationAvatar = nil
        conversationOpenedRoom = nil
    }

    /// The chat info sheet's Shared section (`SharedCollectionsSection`):
    /// each call opens a new data-layer scope on the current session, with
    /// the transcript's room context, names and language. The section closes it.
    func sharedCollectionsOpener(roomID: String) -> SharedCollectionsOpener? {
        guard conversation?.roomID == roomID else { return nil }
        return { [weak self] in
            guard let self, let session = self.liveMatrix, let current = self.context,
                  let info = self.conversationInfo(roomID: roomID, title: "",
                                                   ownUserID: current.runtime.ticket.session.userID)
            else { throw SharedCollectionFailure.unavailable }
            return try await session.openSharedCollections(roomID: roomID, context: info.context,
                                                           knownNames: info.knownNames,
                                                           catalogBotUserIDs: info.catalogBotUserIDs,
                                                           languageCode: info.languageCode)
        }
    }

    func turnStopController(roomID: String, ownUserID: String) -> AssistantTurnStopController {
        let scope = TurnStopScope(ownUserID: ownUserID, roomID: roomID)
        if let controller = roomTurnStops[scope] { return controller }
        let controller = AssistantTurnStopController()
        roomTurnStops[scope] = controller
        return controller
    }

    private func openConversation(roomID: String, row: LiveProductRoom, isRestore: Bool = false,
                                  trace: ChatOpenTrace? = nil) {
        // A conversation is named for the other people, from the platform's record, never
        // from the Matrix room name. The person's own Chief of Staff is "Private Chief of
        // Staff" in its header and composer (desktop #114).
        var privateCos: String?
        if case let .privateCos(companyID) = companyWorkspace.roomClassification(roomID),
           let design = companyWorkspace.copy?.design {
            // S5: name the chat for the canonical Company Bot (owner-set or server-supplied).
            privateCos = DirectMessagesCopy(design: design).companyBotName(
                bot: companyWorkspace.botIdentity(companyID: companyID),
                platformName: companyWorkspace.privateCosPlatformName,
                onboardingDisplayName: companyWorkspace.ownerDmAgentDisplayName(companyID: companyID)
            )
        }
        let title = privateCos ?? companyWorkspace.claim(roomID: roomID).map { claim in
            companyWorkspace.copy?.channelName(claim.displayName, isDefault: claim.isDefault)
                ?? claim.displayName
        } ?? companyWorkspace.conversationClaim(roomID: roomID)?.title ?? row.title
        guard !signOutInProgress, let current = context, let liveMatrix,
              liveMatrix.roomMembership(roomID) == .joined,
              let info = conversationInfo(roomID: roomID, title: title,
                                                                 ownUserID: current.runtime.ticket.session.userID)
        else { return }
        reconcileAppBotChatChips(info)
        loadOpenRoomDomains(roomID)
        let lastChat = LastPersonalChatStore(matrixUserID: info.context.ownUserID)
        if !isRestore { lastChat.clearExit(roomID) }
        if conversation?.roomID == roomID {
            return
        }
        closeConversation()
        // B5: `ChatScreen`'s transcript holds the row being read when older
        // rows are added above it, so history loads as the person scrolls up.
        let mediaComposer = mediaDrafts[roomID] ?? ChatMediaComposerState()
        mediaDrafts[roomID] = mediaComposer
        let localMediaDraft = localMediaDrafts[roomID] ?? ConversationLocalMediaDraft()
        localMediaDrafts[roomID] = localMediaDraft
        let store = LiveConversationStore(info: info, draft: savedDraft(for: roomID), history: .onScroll,
                                          mediaComposer: mediaComposer,
                                          localMediaDraft: localMediaDraft,
                                          turnStop: turnStopController(roomID: roomID, ownUserID: info.context.ownUserID),
                                          makeTyping: typingFactory(for: info))
        store.onUnsentAfterClose = unsentRestorer(for: roomID)
        store.attachmentCapability = { [weak self, weak store] in
            guard let self, let store else { return .all }
            return self.chatAttachmentCapability(roomID: roomID, kind: store.kind)
        }
        bindCompanyBot(store, roomID: roomID)
        registerAIConsentFence(store, roomID: roomID)
        if let reply = unsentReplies.removeValue(forKey: roomID) {
            store.restoreUnsent(.init(text: "", replyToEventID: reply))
        }
        let outgoingShareAccount = shareAccount
        store.onMessageSent = { [weak self] in
            LiveReporting.shared.messageSent()
            if let outgoingShareAccount { self?.shareIntake.sent(roomID: roomID, account: outgoingShareAccount) }
        }
        store.openTrace = trace
        conversation = store
        conversationAvatar = row.avatar
        conversationOpenedRoom = row.id == roomID ? row : productRooms().first { $0.id == roomID }
        let cachedRoom = cachedPersonalRoom(roomID)
        conversationMembers = cachedRoom?.memberProfiles ?? []
        attachConversation()
        if !isRestore { rememberOpenedPersonalChat(roomID, store: lastChat) }
        firstRunVerifiedRoomID = nil
        firstRunVerificationEpoch &+= 1
        if firstRunMarker != .answered {
            Task { @MainActor [weak self] in
                await self?.refreshFirstRunMarker(forOpenedRoomID: roomID)
            }
        }
        let ownUserID = info.context.ownUserID
        let sessionEpoch = liveMatrix.sessionEpoch
        let localeIdentifier = appLanguage
        let roster = companyWorkspace.mentionRoster(roomID: roomID)
        conversationMembersTask = Task { @MainActor [weak self, weak liveMatrix, weak store] in
            guard let self, let liveMatrix, let store,
                  let members = await liveMatrix.members(roomID: roomID, enrichRoster: true) else { return }
            let ordered = await Task.detached(priority: .userInitiated) {
                let locale = Locale(identifier: localeIdentifier)
                return members.sorted { left, right in
                    if (left.userID == ownUserID) != (right.userID == ownUserID) {
                        return left.userID == ownUserID
                    }
                    let order = left.displayName.compare(
                        right.displayName,
                        options: [.caseInsensitive, .diacriticInsensitive],
                        range: nil,
                        locale: locale
                    )
                    if order != .orderedSame { return order == .orderedAscending }
                    return left.userID < right.userID
                }
            }.value
            guard !Task.isCancelled, self.liveMatrix === liveMatrix, liveMatrix.sessionEpoch == sessionEpoch,
                  self.conversation === store, liveMatrix.roomMembership(roomID) == .joined else { return }
            // Seen faces and the mention picker also use these profiles in rooms without a Members panel.
            self.conversationMembers = ordered
            self.requestHandles(for: ordered.map(\.userID))
            store.setMentionCandidates(MentionRules.candidates(
                members: ordered.map { (userID: $0.userID, displayName: $0.displayName) },
                roster: roster, ownUserID: ownUserID))
        }
    }

    /// B10–B12: WS3's `TypingController` on each session's room, naming
    /// typers with the chat's own label rule. Real signals only.
    private func typingFactory(for info: ConversationRoomInfo) -> ConversationTypingFactory {
        return { [weak self] room in
            TypingController(room: room, kind: info.context.kind, roomTitle: info.title,
                             shareActivity: info.shareActivity, client: self?.liveMatrix?.runtime.client,
                             knownNames: info.knownNames, agentUserIDs: info.context.transientAgentUserIDs)
        }
    }

    /// Attaches the open chat to the current session's room, when there is
    /// one. Called on open and each time a session is established (start,
    /// restart, renewal).
    private func attachConversation() {
        guard let conversation, let liveMatrix, !signOutInProgress,
              conversationAttachSession !== liveMatrix || conversationAttachEpoch != liveMatrix.sessionEpoch else { return }
        let roomID = conversation.roomID
        let localJoin = cachedPersonalRoom(roomID) != nil
        guard localJoin || liveMatrix.isReady else { return }
        stopConversationAttach()
        conversationAttachSession = liveMatrix
        let epoch = liveMatrix.sessionEpoch
        conversationAttachEpoch = epoch
        conversationAttachTask = Task { @MainActor [weak self, weak liveMatrix, weak conversation] in
            guard let self, let liveMatrix, let conversation, !Task.isCancelled,
                  self.liveMatrix === liveMatrix, liveMatrix.sessionEpoch == epoch,
                  self.conversation === conversation else { return }
            await liveMatrix.attachJoinedConversation(conversation) { [weak self, weak liveMatrix, weak conversation] in
                guard let self, let liveMatrix, let conversation else { return false }
                return self.liveMatrix === liveMatrix && self.conversation === conversation
            }
            guard !Task.isCancelled, self.conversation === conversation, self.liveMatrix === liveMatrix,
                  liveMatrix.sessionEpoch == epoch else { return }
            if conversation.initialTimelineState == .unavailable {
                self.conversationAttachSession = nil
            } else {
                _ = self.voiceNoteEngine(for: conversation, restoringOnly: true)
                if self.widgetRouter.pendingDeepLinkRoomID == nil {
                    self.domainReadScheduler.endPushHydration(roomID: roomID)
                }
            }
        }
        if liveMatrix.isReady { observeConversationLook(on: liveMatrix, roomID: roomID) }
    }

    private func loadOpenRoomDomains(_ roomID: String) {
        guard canLoadDomains, let client = domainClient else { return }
        let fence = domainReadScheduler.fence
        let app = appDescriptor(roomID: roomID)
        let selection = conversation?.roomID == roomID ? openRoomLook : .default
        guard app?.hasSurface == true || selection != .default else { return }
        Task { @MainActor [weak self] in
            guard let self, self.canLoadDomains, self.domainReadScheduler.isCurrent(fence), self.domainClient === client,
                  self.conversation?.roomID == roomID else { return }
            if let app, app.hasSurface {
                _ = await self.refreshAppWorkspace(slug: app.app)
            }
            guard self.domainReadScheduler.isCurrent(fence), self.conversation?.roomID == roomID,
                  case let .pack(id) = self.openRoomLook,
                  !self.appLookPacks().contains(where: { $0.pack.id == id }) else { return }
            await self.ensureLookGalleryLoaded(includeLegacyAppWorkspaces: false)
            if self.domainReadScheduler.isCurrent(fence), self.conversation?.roomID == roomID,
               self.openRoomLook == .pack(id), !self.lookGallery.contains(where: { $0.id == id }) {
                await self.ensureLegacyRoomLook()
            }
        }
    }

    private func observeConversationLook(on liveMatrix: LiveMatrixSession, roomID: String) {
        liveMatrix.observeRoomLook(roomID: roomID) { [weak self, weak liveMatrix] value in
            guard let self, let liveMatrix, self.liveMatrix === liveMatrix,
                  self.conversation?.roomID == roomID else { return }
            self.openRoomLook = value
            if case .pack = value { self.loadOpenRoomDomains(roomID) }
        }
    }

    private func stopConversationAttach() {
        conversationAttachSession?.clearOpenRosterTimeline()
        conversationAttachTask?.cancel()
        conversationAttachTask = nil
        conversationAttachSession = nil
        conversationAttachEpoch = nil
    }

    private func detachConversationForReplacement() {
        stopConversationAttach()
        conversation?.detach()
    }

    private func cachedPersonalRoom(_ roomID: String) -> LiveMatrixRoomRow? {
        guard case let .signedIn(account) = stage, !signOutInProgress, let context,
              account.matrixUserID == context.runtime.ticket.session.userID,
              context.installation.id == appAccountInstallationID,
              companyWorkspace.personalChatRestoreClassification(roomID) == .personal,
              let room = liveMatrix?.cachedJoinedRoomRow(roomID),
              PersonalChatRestorePolicy.isLocalPersonalCandidate(room) else { return nil }
        return room
    }

    func savedDraft(for roomID: String) -> String { drafts[roomID] ?? "" }

    /// A send can be refused after Back, even after its account has retired.
    func unsentRestorer(for roomID: String) -> @MainActor (LiveConversationStore.UnsentSend) -> Void {
        let generation = accountScopeGeneration
        return { [weak self] item in
            guard let self, self.accountScopeGeneration == generation else {
                item.discardAttachments()
                return
            }
            self.keepUnsent(item, roomID: roomID)
        }
    }

    /// F6: an item refused (or held) after its chat closed goes to the
    /// room's open composer, or waits whole for the next one: text in the
    /// room's draft, media in its media composer, the reply target for the
    /// next open. Nothing is restored twice.
    private func keepUnsent(_ item: LiveConversationStore.UnsentSend, roomID: String) {
        if let conversation, conversation.roomID == roomID, !conversation.isClosed {
            conversation.restoreUnsent(item)
            return
        }
        if !item.text.isEmpty {
            drafts[roomID] = MobileComposerDraftPolicy.draftAfterRefusedSend(currentDraft: drafts[roomID] ?? "",
                                                                             sentBody: item.text,
                                                                             sameRoomOpen: true).draft
        }
        if let reply = item.replyToEventID, unsentReplies[roomID] == nil { unsentReplies[roomID] = reply }
        if !item.attachments.isEmpty {
            localMediaDrafts[roomID]?.removePending(ids: Set(item.attachments.map(\.id)))
            let composer = mediaDrafts[roomID] ?? ChatMediaComposerState()
            mediaDrafts[roomID] = composer
            composer.restore(item.attachments)
        }
    }

    /// Bot API 1.3 chips: a room now known to be encrypted, or whose
    /// confirmed members are no longer me plus its verified bot, loses its
    /// chips under every scope at once, here and on disk. By room ID, so it
    /// works even after a third member made the app chat context disappear.
    private func reconcileAppBotChatChips(_ info: ConversationRoomInfo) {
        appBotChatChips.reconcileRoomFacts(roomID: info.roomID, ownUserID: info.context.ownUserID,
                                           confirmedMemberUserIDs: info.confirmedMemberUserIDs,
                                           roomIsEncrypted: info.roomIsEncrypted)
    }

    /// `/agents` and room membership can arrive after a deep link opened the
    /// chat. Rebuild only when that identity changes what the SDK mapped.
    @discardableResult
    private func refreshConversationIdentity() -> Bool {
        guard let conversation, let current = context else { return false }
        guard let info = conversationInfo(roomID: conversation.roomID, title: conversation.title,
                                          ownUserID: current.runtime.ticket.session.userID) else {
            if privateCosTurnProof != nil {
                privateCosTurnProof = nil
                privateCosTurnLease.reset()
                conversation.withdrawPrivateCosTurnBinding()
            }
            return false
        }
        reconcileAppBotChatChips(info)
        guard conversation.updateRoomInfo(info, makeTyping: typingFactory(for: info)) else { return false }
        stopConversationAttach()
        attachConversation()
        return true
    }

    /// The chat's kind and who is who in it (§2.7), from the same tested
    /// policies the roster uses: the owner's agent → my assistant; a catalog
    /// bot → app bot; otherwise a 1:1 person or a group by member count.
    /// Internal (not private) for TS-6b: a thread's store is built from the same facts
    /// (`CompanyThreadsReads.swift`).
    func conversationInfo(roomID: String, title: String, ownUserID: String) -> ConversationRoomInfo? {
        guard let room = liveMatrix?.rooms.first(where: { $0.roomID == roomID }) else { return nil }
        var agentByUser = [String: AgentsResponse.Agent]()
        for agent in agentsRead.value?.agents ?? [] where agent.status == .active {
            if let user = agent.matrixUser?.rawValue { agentByUser[user] = agent }
        }
        let candidates = room.conversationCandidates(ownUserID: ownUserID)
        var context: RoomContext
        if let conversation = companyWorkspace.conversationClaim(roomID: roomID) {
            // A company DM is a conversation between people (a group DM a group), whatever the
            // room's size says; never an assistant's or a bot's, and never from `m.room.create.type`.
            context = RoomContext(kind: conversation.kind == .dm ? .person : .group, ownUserID: ownUserID)
        } else if companyWorkspace.isCompanyChannel(roomID) {
            context = RoomContext(kind: .group, ownUserID: ownUserID)
            context.companyTurnScope = .channel(threadRoot: nil, binding: nil)
        } else if let agent = candidates.first(where: { agentByUser[$0] != nil }) {
            context = RoomContext(kind: .assistant, ownUserID: ownUserID, agentUserIDs: [agent])
        } else if room.memberCount <= 2,
                  let bot = MobileAppBotRoomPolicy.botUserID(
            heroes: room.memberUserIDs, latestSenderID: room.provisionalPeer(ownUserID: ownUserID),
            isDirect: room.isDirect, memberCount: room.memberCount, catalogBotUserIDs: catalogBotUserIDs
        ) ?? candidates.first(where: { catalogBotUserIDs.contains($0) }) {
            context = RoomContext(kind: .appBot, ownUserID: ownUserID, agentUserIDs: [bot])
        } else {
            context = RoomContext(kind: room.memberCount > 2 ? .group : .person, ownUserID: ownUserID)
        }
        // Desktop knows all account agents even in a shared room. Keep this
        // separate from the selected private-chat agent and catalog bots.
        context.knownAgentUserIDs = Set(agentByUser.keys)
        if case .privateCos = companyWorkspace.roomClassification(roomID) {
            context.isCompanyPrivateCos = true
            let binding = privateCosTurnProof.flatMap { key, binding in
                privateCosTurnLease.isLive && key == privateCosTurnKey(roomID: roomID) ? binding : nil
            }
            context.companyTurnScope = .privateCos(binding: binding)
        }
        context.showsGroupThreads = peopleChatActions(in: room, kind: context.kind) == .peopleGroup
        var info = ConversationRoomInfo(roomID: roomID, title: title, context: context,
                                        knownNames: knownAgentAndBotNames,
                                        catalogBotUserIDs: catalogBotUserIDs,
                                        languageCode: appLanguage,
                                        roomIsEncrypted: room.isEncrypted,
                                        isMarkedUnread: room.isMarkedUnread,
                                        shareActivity: shareActivity,
                                        confirmedMemberUserIDs: room.membersConfirmed ? Set(room.memberUserIDs) : nil)
        if case .channel = context.companyTurnScope {
            info.roomMentionAuthority = companyWorkspace.viewerMayMentionChannel(roomID: roomID)
        }
        return info
    }

    struct PrivateCosTurnKey: Equatable {
        let membership: CompanyTurnMembershipKey
        let store: ObjectIdentifier
        let binding: CompanyPrivateCosView.Binding
    }

    func privateCosTurnKey(roomID: String) -> PrivateCosTurnKey? {
        guard let conversation, conversation.roomID == roomID,
              case let .privateCos(companyID) = companyWorkspace.roomClassification(roomID),
              let state = companyWorkspace.privateCosStates[companyID],
              state.view.state == "ready", state.availability != .unavailable,
              let binding = state.view.binding, binding.roomId == roomID,
              liveMatrix?.rooms.first(where: { $0.roomID == roomID })?.isEncrypted == false,
              let membership = companyTurnMembershipKey(roomID: roomID) else { return nil }
        return PrivateCosTurnKey(membership: membership, store: ObjectIdentifier(conversation), binding: binding)
    }

    func refreshPrivateCosTurnPresentation(roomID: String) async {
        guard !Task.isCancelled, conversation?.roomID == roomID else { return }
        let generation = privateCosTurnLease.reset()
        privateCosTurnProof = nil
        refreshConversationIdentity()
        guard let key = privateCosTurnKey(roomID: roomID), let session = liveMatrix,
              let ownUserID = conversation?.ownUserID else { return }
        defer {
            if privateCosTurnLease.isCurrent(generation) {
                privateCosTurnLease.reset()
                privateCosTurnProof = nil
                refreshConversationIdentity()
            }
        }
        while !Task.isCancelled, privateCosTurnKey(roomID: roomID) == key {
            let started = ContinuousClock.now
            let members = await session.members(roomID: roomID)
            guard !Task.isCancelled, privateCosTurnLease.isCurrent(generation),
                  privateCosTurnKey(roomID: roomID) == key else { return }
            let pair = key.binding.scope.pair
            let joined = Set(members?.map(\.userID) ?? [])
            let nextRefresh = started.advanced(by: CompanyTurnProofLease.refreshInterval)
            if ContinuousClock.now < nextRefresh, ownUserID != key.binding.agentUserId,
               joined == [ownUserID, key.binding.agentUserId],
               privateCosTurnLease.arm(from: started, onExpiry: { [weak self] in
                   self?.privateCosTurnProof = nil
                   self?.refreshConversationIdentity()
               }) {
                privateCosTurnProof = (key, CompanyTurnBinding(
                    companyID: pair.companyPrincipal.rawValue, agentPrincipal: key.binding.agentPrincipal.rawValue,
                    agentUserID: key.binding.agentUserId, roomID: roomID,
                    audience: .privateCos(memberPrincipal: pair.memberPrincipal.rawValue,
                                          membershipIncarnation: pair.membershipIncarnation.rawValue)))
            } else {
                privateCosTurnLease.clearDeadline()
                privateCosTurnProof = nil
            }
            refreshConversationIdentity()
            do { try await Task.sleep(until: nextRefresh, clock: .continuous) } catch { return }
        }
    }

    func readCompanyChannelTurnBinding(_ claim: CompanyRoomClaim, session: LiveMatrixSession,
                                       ownUserID: String) async -> CompanyTurnBinding? {
        let epoch = session.sessionEpoch
        guard liveMatrix === session, let client = domainClient, let companyID = try? NativeID(claim.companyID),
              let agent = try? await client.companyChannelAgent(companyID: companyID),
              agent.userID != ownUserID,
              let members = await session.members(roomID: claim.roomID),
              members.contains(where: { $0.userID == ownUserID }),
              members.contains(where: { $0.userID == agent.userID }),
              !Task.isCancelled, domainClient === client, liveMatrix === session, session.sessionEpoch == epoch,
              companyWorkspace.claim(roomID: claim.roomID) == claim else { return nil }
        return CompanyTurnBinding(companyID: claim.companyID, agentPrincipal: agent.principal.rawValue,
                                  agentUserID: agent.userID, roomID: claim.roomID,
                                  audience: .channel(id: claim.channelID))
    }

    /// Leave and Delete chat on an app bot room hide it on this phone only.
    /// The phone never leaves or forgets a bot room: leaving makes the next
    /// open elsewhere create a new, empty room. Other rooms are unchanged.
    private func hideAppRooms(startingAt roomID: String, outcome: String) {
        guard let liveMatrix,
              let room = liveMatrix.rooms.first(where: { $0.roomID == roomID }) else {
            LiveFlowLog.botRoom(.hideRefused, outcome: "room_not_found", roomID: roomID)
            return
        }
        guard let bot = botUserID(for: room) else {
            LiveFlowLog.botRoom(.hideRefused, outcome: "not_bot_room", roomID: roomID)
            return
        }
        let lastChat = context.map { LastPersonalChatStore(matrixUserID: $0.runtime.ticket.session.userID) }
        lastChat?.forget(roomID)
        let nowMillis = UInt64(max(0, Date().timeIntervalSince1970 * 1000))
        hiddenRooms.hide(roomID: roomID, latestTimestamp: room.latestTimestamp, nowMillis: nowMillis)
        discardRoomDrafts(roomID)
        LiveFlowLog.botRoom(.hide, outcome: outcome, roomID: roomID)
        // A person has one conversation with each app. Rooms 0.19.3 duplicated
        // for the same bot are hidden with it, so the app row comes back and
        // reopening picks the desktop's room.
        for other in liveMatrix.rooms where other.roomID != roomID
            && botUserID(for: other) == bot
            && !hiddenRooms.isHidden(roomID: other.roomID, latestTimestamp: other.latestTimestamp) {
            lastChat?.forget(other.roomID)
            hiddenRooms.hide(roomID: other.roomID, latestTimestamp: other.latestTimestamp, nowMillis: nowMillis)
            discardRoomDrafts(other.roomID)
            LiveFlowLog.botRoom(.hide, outcome: "duplicate_hidden", roomID: other.roomID)
        }
        hiddenRoomStore?.save(hiddenRooms)
        if conversation?.roomID == roomID { closeConversation() }
    }

    private func discardRoomDrafts(_ roomID: String) {
        drafts[roomID] = nil
        unsentReplies[roomID] = nil
        threadDrafts.discard(roomID: roomID)
        mediaDrafts.removeValue(forKey: roomID)?.discardAll()
        localMediaDrafts[roomID] = nil
    }

    // MARK: Foreground session keep-alive

    /// Follows the app's scene phase through `LiveScenePhaseRelay`, so the
    /// root view's body never depends on it. Idempotent.
    func observeScenePhase() {
        applePurchases.start()
        guard scenePhaseToken == nil else { return }
        scenePhaseToken = LiveScenePhaseRelay.shared.observe { [weak self] phase in
            switch phase {
            case .active: self?.sceneBecameActive()
            case .background: self?.sceneEnteredBackground()
            default: break
            }
        }
        willEnterForegroundToken = LiveScenePhaseRelay.shared.observeWillEnterForeground { [weak self] in
            self?.sceneWillEnterForeground()
        }
        observeTimeZoneChanges()
    }

    /// Runs on `UIApplication.willEnterForegroundNotification` (~300–500 ms
    /// before SwiftUI's `scenePhase == .active`, matching Element X's
    /// `applicationWillEnterForeground`), waking keep-alive token renewal and
    /// foreground domain refresh during the app-switch animation.
    func sceneWillEnterForeground() {
        isSceneActive = true
        guard !signOutInProgress else { return }
        // Reset transient renewal backoff on foreground return so sync never stays stuck offline.
        renewalRetry = MobileSessionContinuityPolicy.RenewalRetry()
        startSessionKeepAlive()
        if returningFromBackground, !didRefreshDomainOnForegroundEntry {
            didRefreshDomainOnForegroundEntry = true
            let account = accountScopeGeneration
            Task { @MainActor [weak self] in
                guard let self, self.isSceneActive, self.accountScopeGeneration == account else { return }
                await self.refreshDomainOnForeground()
            }
        }
    }

    /// A38: the only new trigger. A system time-zone change (travel, or a
    /// manual change in Settings) runs the same refresh as a return to the
    /// foreground; there is no timer, retry loop or second read path.
    private func observeTimeZoneChanges() {
        guard timeZoneObserver == nil else { return }
        let observer = OwnerTimeZoneChangeObserver()
        observer.start { [weak self] in
            // A background delivery waits for the next foreground refresh:
            // no renewal spends a token while suspended.
            guard let self, self.isSceneActive else { return }
            Task { @MainActor [weak self] in await self?.refreshDomainOnForeground() }
        }
        timeZoneObserver = observer
    }

    /// The scene became active (launch, unlock, return from another app).
    /// Renews a token that is expired or about to expire. Sync and every
    /// send queue are the session's `SessionLifecycle` (B9): it starts sync
    /// and wakes the queues on the same phase change, while the session is
    /// current.
    func sceneBecameActive() {
        isSceneActive = true
        let returnedFromBackground = returningFromBackground
        let isFirstActivation = !didFirstActivation
        didFirstActivation = true
        let companyWorkExpired = companyWorkStore.enforceViewFreshness()
        shareIntake.setForeground(true)
        activeAgentScreen?.resume()
        startSessionKeepAlive()
        let alreadyRefreshedOnEntry = didRefreshDomainOnForegroundEntry
        didRefreshDomainOnForegroundEntry = false
        if returnedFromBackground {
            returningFromBackground = false
            domainLoadRevision &+= 1
            scheduleTier1DomainReads()
            if let session = captureSession, session.isCurrent() {
                session.delivery.resumeStatusPolling()
                _ = session.delivery.recoverStuckUploads()
                if session.roomUnavailable {
                    session.roomUnavailable = false
                    session.checkedRegistration = false
                }
            }
            if let clients, let metadata { replayDomainQuarantine(clients: clients, metadata: metadata) }
            // B30 fallback if the early UIKit notification was missed.
            if !alreadyRefreshedOnEntry {
                Task { @MainActor [weak self] in await self?.refreshDomainOnForeground() }
            }
            // The network may be back: an open chat stops backing off.
            conversation?.resumeAfterReconnect()
        }
        if returnedFromBackground || isFirstActivation {
            Task { [weak self] in await self?.applePurchases.replayUnfinished() }
            replayPendingOIDCRevocations()
            scheduleArchivedSDKExchangeRecovery()
            wakeCaptureWork()
            retryLaunchOnForeground()
        }
        if returnedFromBackground || isFirstActivation || companyWorkExpired {
            syncCompanyWork(probeCapabilities: true, forceReprobe: returnedFromBackground || companyWorkExpired)
        }
    }

    /// No renewals run in the background: a refresh-token spend cut short by
    /// suspension would strand custody. The next activation renews instead.
    func sceneEnteredBackground() {
        isSceneActive = false
        cancelScheduledDomainReads(background: true)
        mobileWorkStore.handleEnterBackground()
        handleCompanyWorkDidEnterBackground()
        flushChatListSnapshot()
        captureWake?.cancel()
        captureWake = nil
        if let flush = widgetPublisher?.sceneEnteredBackground() {
            let assertion = LiveBackgroundAssertion(name: "atum.widget-publish")
            Task {
                await flush.value
                assertion.end()
            }
        }
        shareIntake.setForeground(false)
        if let cleanup = activeAgentScreen?.suspend() {
            let assertion = LiveBackgroundAssertion(name: "atum.screen-release")
            Task {
                await cleanup.value
                assertion.end()
            }
        }
        returningFromBackground = true
        didRefreshDomainOnForegroundEntry = false
        liveMatrix?.cancelPushRoomObservation()
        // B13: nothing is marked read in the background.
        conversation?.bottomVisible = false
        keepAliveGeneration &+= 1
        keepAliveTask?.cancel()
        keepAliveTask = nil
        keepAliveSleep = nil
    }

    /// W4 E3: a launch that could not open a Matrix session is tried again
    /// on a return to the foreground, spaced, never by a lock screen. A
    /// custody refusal is not retried automatically (nothing can change it).
    private func retryLaunchOnForeground() {
        guard !sdkMatrixRetryRequiresSignIn, rejectedCombinedBearer == nil,
              stage == .recoveryRequired || stage == .unavailable, !isBusy,
              MobileSessionContinuityPolicy.retriesLaunch(launchFailureOutcome ?? .retryLaunch, now: Date(),
                                                          lastAttemptAt: lastLaunchAttemptAt) else {
            return
        }
        do { guard try sdkMatrixExchanges?.pending() == nil else { return } }
        catch { return }
        LiveFlowLog.session(.continuity, outcome: "launch_retry_foreground")
        Task { @MainActor [weak self] in await self?.retryBootstrap() }
    }

    /// W4 E3: the session can no longer be renewed on this phone (custody
    /// refused, or records survived without their installation), so the root
    /// shows the sign-in screen with the expired-session notice (decision
    /// 11), never "check your connection".
    var launchSessionExpired: Bool { launchFailureOutcome == .sessionExpired }

    /// Custody's grant, read without spending (W4 E3).
    private func custodyGrant(_ store: MatrixSessionKeychain) -> MobileSessionContinuityPolicy.CustodyGrant {
        MobileSessionContinuityPolicy.custodyGrant { try store.renewalExpiry(marker: marker) }
    }

    private func startSessionKeepAlive() {
        guard isSceneActive, keepAliveTask == nil else { return }
        keepAliveGeneration &+= 1
        let generation = keepAliveGeneration
        keepAliveTask = Task { @MainActor [weak self] in
            await self?.runSessionKeepAlive()
            guard let self, self.keepAliveGeneration == generation else { return }
            self.keepAliveTask = nil
        }
    }

    private func wakeSessionKeepAlive() {
        // Interrupt only the wait. An in-flight runtime replacement owns the
        // SDK store and must be allowed to finish.
        keepAliveSleep?.cancel()
        startSessionKeepAlive()
    }

    private func waitForSessionKeepAlive(seconds: TimeInterval) async {
        let sleep = Task { try await Task.sleep(for: .seconds(seconds)) }
        keepAliveSleep = sleep
        await withTaskCancellationHandler {
            _ = await sleep.result
        } onCancel: {
            sleep.cancel()
        }
        if !Task.isCancelled { keepAliveSleep = nil }
    }

    /// Wakes about 60 s before the access token expires and renews it through
    /// the same runtime replacement pull-to-refresh uses; a session that is
    /// no longer current is rebuilt the same way (W4 E3: custody decides
    /// whether anything is spent). After failed renewals it backs off (30 s,
    /// 2 min, 10 min) and after a custody refusal it stops
    /// (`MobileSessionContinuityPolicy.RenewalRetry`). Exits when signed out;
    /// `beginProduct` and the next activation restart it.
    private func runSessionKeepAlive() async {
        while !Task.isCancelled, isSceneActive {
            guard !signOutInProgress, case .signedIn = stage, let current = context, let session = liveMatrix else { return }
            let now = Date()
            let hasReadySuccessor = current.sessionStore.hasReadyCombinedSuccessor(to: current.runtime.ticket,
                                                                                   marker: marker, now: now)
            if hasReadySuccessor, renewalRetry.custodyRefused { renewalRetry = .init() }
            guard let backoff = renewalRetry.automaticWait(now: now) else {
                LiveFlowLog.session(.keepAlive, outcome: "stopped_custody_refused")
                // Decision 11: the working session runs until its token
                // expires; then nothing can sync or send on it, so the
                // sign-in screen replaces the chats.
                let wait = MobileSessionContinuityPolicy.secondsUntilSignIn(
                    custodyRefused: true, sessionExpiresAt: current.runtime.ticket.session.expiresAt, now: now
                ) ?? 0
                if wait > 0 {
                    await waitForSessionKeepAlive(seconds: wait)
                    continue
                }
                await endStrandedSession()
                return
            }
            if backoff > 0 {
                let seconds = max(MobileMatrixSessionKeepAlivePolicy.minimumWaitSeconds, backoff)
                await waitForSessionKeepAlive(seconds: seconds)
                continue
            }
            let expiresAt = current.runtime.ticket.session.expiresAt
            // A session that is no longer current (a renewed one that came up
            // invalid, or one an SDK update flagged) is due now, under the
            // same 30 s spacing between attempts.
            let invalid = session.error == .currentSessionInvalid
            let step = MobileMatrixSessionKeepAlivePolicy.nextStep(expiresAt: invalid ? now : expiresAt, now: now,
                lastAttemptAt: lastRenewalAttemptAt, hasReadySuccessor: hasReadySuccessor)
            switch step {
            case .renewNow, .rebuildStored:
                if let deferral = AppleSessionRenewalPolicy.deferralWaitSeconds(
                    hasActiveAppleWork: appleSources.isFeatureEnabled
                        && (appleSources.prompts.hasPrompts || session.hasPendingAppleRequests),
                    sessionInvalid: invalid || hasReadySuccessor || session.rosterAuthorizationWithdrawn
                        || current.runtime.isPaused || (try? current.runtime.requireCurrent()) == nil,
                    expiresAt: expiresAt,
                    now: now
                ) {
                    await waitForSessionKeepAlive(seconds: deferral)
                    continue
                }
                let rebuild = invalid || hasReadySuccessor
                LiveFlowLog.session(.keepAlive, outcome: rebuild ? "rebuild_started" : "renew_started")
                let result = await renewMatrixRuntime(current: current, session: session, now: now,
                    rebuildStoredOnly: step == .rebuildStored, reason: rebuild ? "keep_alive_rebuild" : "keep_alive")
                LiveFlowLog.session(.keepAlive, outcome: result.rawValue)
            case let .wait(seconds):
                await waitForSessionKeepAlive(seconds: seconds)
            }
        }
    }

    /// An SDK update or a send found the custody ticket no longer current.
    /// In the foreground the runtime is rebuilt instead of leaving the chat
    /// silently frozen. Custody decides whether a refresh token is spent
    /// (only when its own grant is inside the renewal lead), so this is safe
    /// for any reason a session goes invalid, not only expiry (W4 E3). Same
    /// spacing, backoff and custody stop as the keep-alive.
    private func matrixSessionBecameInvalid(_ matrix: LiveMatrixSession) {
        guard liveMatrix === matrix, case .signedIn = stage,
              isSceneActive, let current = context else { return }
        if current.runtime.ticket.usesCombinedGrant {
            wakeSessionKeepAlive()
            return
        }
        let now = Date()
        guard !matrixRenewal.isRunning, renewalRetry.automaticWait(now: now) == 0,
              MobileMatrixSessionKeepAlivePolicy.nextStep(expiresAt: now, now: now,
                                                          lastAttemptAt: lastRenewalAttemptAt) == .renewNow
        else { return }
        LiveFlowLog.session(.keepAlive, outcome: "renew_after_invalid")
        Task { @MainActor [weak self] in
            guard let self, case .signedIn = stage, liveMatrix === matrix else { return }
            await renewMatrixRuntime(current: current, session: matrix, now: now, reason: "session_invalid")
        }
    }

    /// Single flight around `replaceMatrixRuntimeAfterRefresh`: a second
    /// concurrent replacement would spend the refresh token while the first
    /// spend is pending and strand custody. Every attempt's result feeds the
    /// automatic-retry backoff and one continuity log line with the failure
    /// class (W4 E3). A caller that joins a run in progress gets that run's
    /// result.
    @discardableResult
    private func renewMatrixRuntime(current: Context, session: LiveMatrixSession, now: Date,
                                    rebuildStoredOnly: Bool = false,
                                    reason: String) async -> MobileSessionContinuityPolicy.RenewalResult {
        guard !signOutInProgress else { return .superseded }
        await matrixRenewal.run { [weak self] in
            guard let self else { return }
            self.lastRenewalAttemptAt = now
            // The refresh-token spend is journaled; if iOS suspended the app
            // mid-spend, the next launch would find custody stranded. Ask for
            // background time so a renewal that has started can finish.
            let assertion = LiveBackgroundAssertion(name: "atum.matrix-renewal")
            defer { assertion.end() }
            self.isRenewingMatrixSession = true
            let attempt = await self.replaceMatrixRuntimeAfterRefresh(
                current: current, session: session, rebuildStoredOnly: rebuildStoredOnly
            )
            self.isRenewingMatrixSession = false
            self.renewalRetry.record(attempt.result, at: Date())
            if attempt.result != .renewed || attempt.code != nil {
                LiveFlowLog.session(.continuity, outcome: reason + "_" + attempt.result.rawValue,
                                    code: attempt.code ?? "none")
            }
            self.lastRenewalResult = attempt.result
            if attempt.result == .renewed { self.retryDomainReadsAfterAuthRecovery(reason: "matrix_renewed") }
        }
        return lastRenewalResult
    }

    /// Domain reads on foreground (B30), consolidated into a single-flight task.
    /// Foreground entry, push taps and auth recovery share one in-flight refresh.
    private func refreshDomainOnForeground() async {
        guard case .signedIn = stage, !signOutInProgress, !isRefreshingProduct else { return }
        if let existing = foregroundRefreshTask {
            await existing.value
            return
        }
        let account = accountScopeGeneration
        let startingMatrix = liveMatrix
        let startingEpoch = startingMatrix?.sessionEpoch
        let startingUserID = context?.runtime.ticket.session.userID
        isRefreshingDomainOnForeground = true
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.isRefreshingDomainOnForeground = false
                self.foregroundRefreshTask = nil
            }
            async let domainReads: Void = self.refreshDomainReads()
            async let companyRefresh: Void = self.refreshCompanyWorkspace()
            _ = await (domainReads, companyRefresh)
            guard account == self.accountScopeGeneration, !self.signOutInProgress,
                  case .signedIn = self.stage else { return }
            let shouldRecoverModels: [NativeID]? = {
                guard let startingMatrix, self.liveMatrix === startingMatrix,
                      startingMatrix.sessionEpoch == startingEpoch,
                      let startingUserID,
                      self.context?.runtime.ticket.session.userID == startingUserID,
                      self.modelBootstrapStore.accountID == startingUserID else { return nil }
                let pushHydrating = self.domainReadScheduler.isPushHydrationActive(
                    pendingDeepLink: self.widgetRouter.pendingDeepLinkRoomID != nil,
                    at: .now
                )
                guard self.canLoadDomains, !pushHydrating else { return nil }
                let activePrincipal = self.conversation.flatMap { self.agentForRoom($0.roomID)?.principal }
                return activePrincipal.map { [$0] } ?? []
            }()
            for agent in self.agentsRead.value?.agents ?? [] where self.assistantProjections.didRequestPlace(for: agent) {
                if let binding = self.assistantProjectionBinding(for: agent) { self.refreshAssistantPlace(binding) }
            }
            if let phoneApprovals = self.phoneApprovals { Task { await phoneApprovals.refresh() } }
            self.refreshPersonalContactsQuietly()
            if let liveMatrix = self.liveMatrix { self.acceptKnownInvites(liveMatrix.invites, session: liveMatrix) }
            async let modelRecovery: Void = {
                if let principals = shouldRecoverModels {
                    await self.modelBootstrapStore.recoverOnReconnect(
                        activeAgentPrincipals: principals,
                        warmAccountIfCold: false
                    )
                }
            }()
            async let pointers = self.refreshAppBotPointers()
            async let shortcuts = self.refreshAppShortcuts()
            async let firstRun = self.refreshFirstRunMarker()
            _ = await (modelRecovery, pointers, shortcuts, firstRun)
            guard account == self.accountScopeGeneration, !self.signOutInProgress,
                  case .signedIn = self.stage else { return }
            self.startPendingAssistantLifecycleResume()
        }
        foregroundRefreshTask = task
        await task.value
    }

    func configureCompanyWorkspace(copy: CompanyCopy) {
        configureCompanyWorkspaceIfNeeded()
        companyWorkspace.copy = copy
    }

    private func configureCompanyWorkspaceIfNeeded() {
        guard !companyConfigured else { return }
        companyConfigured = true
        companyWorkspace.clientProvider = { [weak self] in self?.domainClient }
        companyWorkspace.privateCosProvider = { [weak self] in self?.domainClient }
        companyWorkspace.onboardingProvider = { [weak self] in self?.domainClient }
        companyWorkspace.privateCosRoomTitle = { [weak self] roomID in
            self?.liveMatrix?.rooms.first(where: { $0.roomID == roomID })?.displayName
                ?? self?.liveMatrix?.invites.first(where: { $0.roomID == roomID })?.displayName
        }
        companyWorkspace.conversationsProvider = { [weak self] in self?.domainClient }
        companyWorkspace.invitesProvider = { [weak self] in self?.domainClient }
        companyWorkspace.channelAdmissionProvider = { [weak self] in self?.domainClient }
        companyWorkspace.presence = { [weak self] roomID in
            guard let self, let matrix = self.liveMatrix else { return .unknown }
            if matrix.rooms.contains(where: { $0.roomID == roomID }) { return .joined }
            if matrix.invites.contains(where: { $0.roomID == roomID }) { return .invited }
            return .absent
        }
        companyWorkspace.join = { [weak self] roomID in
            guard let self, let matrix = self.liveMatrix else { return false }
            return await matrix.acceptInvite(roomID: roomID)
        }
        // Only the directory-confirmed conversation convergence may join a conversation-type room.
        companyWorkspace.conversationJoin = { [weak self] roomID in
            guard let self, let matrix = self.liveMatrix else { return false }
            return await matrix.acceptInvite(roomID: roomID, directoryConfirmedConversation: true)
        }
        // Selection, list reads and leaves re-bind People & roles, Company Bot Profile, and Company Work at once.
        widgetRouter.onTeamSpaceChange = { [weak self] in self?.syncCompanyBotProfile() }
        companyWorkspace.onActiveCompanyMayChange = { [weak self] in
            self?.syncCompanyPeopleRoles()
            self?.syncCompanyWork(probeCapabilities: true)
        }
        companyWorkspace.onLeft = { [weak self] rooms in
            guard let self else { return }
            self.companyLeftRooms = rooms
            self.companyLeftToken &+= 1
            if let roomID = self.conversation?.roomID, rooms.contains(roomID) {
                self.closeConversation()
            }
        }
    }

    private func beginCompanyAccountScope(_ accountID: String) {
        // Decoded faces (Matrix photos read with this account's session)
        // belong to the account; another account's are dropped here.
        AtumAvatarArtMemo.shared.beginAccountScope(accountID)
        guard companyAccountID != accountID else { return }
        threadDrafts.clear()
        unsentReplies.removeAll()
        retireWorkModelPickers()
        companyWorkspace.beginAccountScope(accountID)
        companyAccountID = accountID
        companyLeftRooms.removeAll()
        companyLeftToken &+= 1
        accountScopeGeneration &+= 1
        cancelScheduledDomainReads()
        syncCompanyPeopleRoles()
        resetCompanyWorkForAccountSwitch()
        syncCompanyWork(probeCapabilities: true)
    }

    private func clearCompanyAccountScope() {
        threadDrafts.clear()
        unsentReplies.removeAll()
        retireWorkModelPickers()
        // Retire both avatar caches together on every account-ending route.
        MatrixAvatarThumbnailCache.shared.endAccountScope()
        AtumAvatarArtMemo.shared.endAccountScope()
        companyWorkspace.clear()
        companyAccountID = nil
        companyLeftRooms.removeAll()
        companyLeftToken &+= 1
        accountScopeGeneration &+= 1
        cancelScheduledDomainReads()
        syncCompanyPeopleRoles()
        resetCompanyWorkForSignOut()
    }

    /// The non-E2EE line above the composer: company channels only, until
    /// this phone has sent something in the open chat.
    func companyChatNotice(roomID: String) -> String? {
        guard let claim = companyWorkspace.claim(roomID: roomID),
              conversation?.roomID == roomID,
              let copy = companyWorkspace.copy else { return nil }
        let required = CompanyChannelNotice.isRequired(isCompanyChannel: true,
                                                       roomEncrypted: conversation?.roomIsEncrypted)
        let hasOwn = conversation?.snapshot.rows.contains(where: { $0.item.isOwn }) ?? false
        guard CompanyChannelNotice.showsAboveComposer(required: required,
                                                      hasOwnMessage: hasOwn) else { return nil }
        _ = claim
        return copy.notEncrypted
    }

    /// What the open chat shows for a company DM or group DM: the platform's
    /// name for it, the privacy note until the first message, the read-only
    /// banner in place of the composer, and who is already in (for Add people).
    func conversationChat(roomID: String) -> ConversationChatPresentation? {
        guard conversation?.roomID == roomID,
              let claim = companyWorkspace.conversationClaim(roomID: roomID),
              let record = companyWorkspace.conversations.conversation(roomID: roomID),
              let kept = companyWorkspace.conversations.kept(roomID: roomID),
              let copy = companyWorkspace.copy else { return nil }
        let text = ConversationCopy(design: copy.design)
        let readOnly = record.isReadOnly
        let required = CompanyChannelNotice.isRequired(isCompanyChannel: true,
                                                       roomEncrypted: conversation?.roomIsEncrypted)
        let hasOwn = conversation?.snapshot.rows.contains(where: { $0.item.isOwn }) ?? false
        // A stale list (the last read failed) keeps the transcript readable and closes the composer
        // and every write until a read succeeds.
        let stale = !companyWorkspace.conversations.isFresh(roomID: roomID)
        let showsNote = !readOnly && !stale
            && CompanyChannelNotice.showsAboveComposer(required: required, hasOwnMessage: hasOwn)
        return ConversationChatPresentation(
            companyID: claim.companyID, conversationID: claim.conversationID, title: claim.title,
            isReadOnly: readOnly, isStale: stale,
            canAddPeople: !readOnly && !stale
                && companyWorkspace.conversations.addPeopleMode(roomID: roomID) != .none,
            addPeopleMode: companyWorkspace.conversations.addPeopleMode(roomID: roomID),
            canHide: !stale,
            note: showsNote ? text.note : nil,
            banner: stale ? text.failed : (readOnly ? text.readOnlyBanner : nil),
            kept: kept)
    }

    /// The info sheet's company block: the platform roster, never the Matrix
    /// member list, plus the leave path.
    func companyChatInfo(roomID: String) -> CompanyChatInfo? {
        guard let claim = companyWorkspace.claim(roomID: roomID) else { return nil }
        return CompanyChatInfo(
            companyID: claim.companyID,
            companyName: companyWorkspace.companyName(claim.companyID) ?? claim.displayName,
            channelName: companyWorkspace.copy?.channelName(claim.displayName, isDefault: claim.isDefault)
                ?? claim.displayName,
            members: companyWorkspace.members(companyID: claim.companyID),
            membersLoading: companyWorkspace.membersLoading.contains(claim.companyID),
            leavePending: companyWorkspace.isLeavePending(companyID: claim.companyID),
            notice: companyWorkspace.copy?.notEncrypted ?? "",
            memberCount: companyWorkspace.channelMemberCount(roomID: roomID),
            isDefaultChannel: claim.isDefault)
    }

    /// Both a full product refresh and Team Space pull-to-refresh can change
    /// the company logo without changing the selected company.
    private func refreshCompanyDirectory() async {
        let theme = companyWorkspaceTheme
        let generation = theme.generation
        let companyID = theme.activeCompanyID
        let marketplace = companyMarketplace
        let marketplaceGeneration = marketplace.generation
        let marketplaceCompanyID = marketplace.activeCompanyID
        let board = companyBoard
        let boardGeneration = board.generation
        let boardCompanyID = board.activeCompanyID
        await companyWorkspace.refresh()
        // A refresh can change or remove the open company (left, removed).
        syncCompanyPeopleRoles()
        // A new binding already scheduled its own read.
        if generation == theme.generation, companyID == theme.activeCompanyID {
            theme.scheduleRefresh()
        }
        // Start the board alongside the Store so one slow read cannot delay the other.
        let boardRead = boardGeneration == board.generation && boardCompanyID == board.activeCompanyID
            ? board.scheduleRefresh() : nil
        // P-4b: the company Store can change (a hire, a visit ending) without a company switch.
        if marketplaceGeneration == marketplace.generation, marketplaceCompanyID == marketplace.activeCompanyID {
            await marketplace.refreshNow()
        }
        await boardRead?.value
    }

    func refreshCompanyWorkspace() async {
        configureCompanyWorkspaceIfNeeded()
        await refreshCompanyDirectory()
        // REQ-TEAMSPACE-BOT-PROFILE-HEADER-CLICK-01: any bound company re-reads its
        // bot (a failed first read too), so a server rename reaches Team Space
        // without a visit to Settings › AI.
        if companyBotProfile.companyID != nil {
            let generation = companyBotProfile.currentGeneration
            Task { @MainActor [weak self] in
                guard let self, self.companyBotProfile.currentGeneration == generation else { return }
                await self.companyBotProfile.refresh()
            }
        }
        syncCompanyWork(probeCapabilities: true, forceReprobe: true)
        await refreshCompanyNotesSelf()
    }

    // MARK: Team Space People & roles (REQ-CONTACT-MANAGEMENT-01 Slice 3B)

    /// The open company's People & roles (`company-people-roles` v1): roles,
    /// channel leads, job titles and reporting lines. Team Space only; bound to
    /// (account scope, open company, domain client) by `syncCompanyPeopleRoles`.
    @ObservationIgnored let companyPeopleRoles = CompanyPeopleRolesStore()
    /// The client last handed to the store (nil after a rebind wiped it).
    @ObservationIgnored private var companyPeopleRolesClient: NativeDomainClient?

    /// Binds the People & roles store to this account scope, its domain client
    /// and the open company. A new account (or sign-out) wipes it; a new
    /// client retires in-flight work and keeps the roster; another or no open
    /// company wipes it. Idempotent: called on every scope, client and company
    /// change and before every People & roles read.
    func syncCompanyPeopleRoles() {
        if companyPeopleRoles.externalScopeCheck == nil {
            // Checked by the store at every dispatch and adoption, so a read or
            // save for a company the app has just left or switched away from
            // (room routing, a leave) never goes out or lands, even before
            // this re-bind runs.
            companyPeopleRoles.externalScopeCheck = { [weak self] owner, companyID in
                guard let self else { return false }
                return self.companyAccountID == owner && self.companyPeopleRolesLiveCompanyID == companyID.rawValue
            }
        }
        let owner = companyAccountID
        if companyPeopleRoles.owner != owner {
            companyPeopleRoles.bind(owner: owner)
            companyPeopleRolesClient = nil
        }
        let client = owner == nil ? nil : domainClient
        if companyPeopleRolesClient !== client {
            companyPeopleRolesClient = client
            companyPeopleRoles.setAPI(client)
        }
        companyPeopleRoles.selectCompany(owner == nil ? nil
            : companyPeopleRolesLiveCompanyID.flatMap { try? NativeID($0) })
        syncCompanyBotProfile()
    }

    // MARK: Team Space company bot profile (REQ-TEAMSPACE-SLACK-UX-NAMED-BOT-01 M2b)

    /// The open company's canonical bot profile (`atum.company-bot-profile/1`):
    /// name, `@*_bot` handle, `mxc://` portrait, and for the owner only the
    /// definition. Bound with People & roles to (account, domain client, open
    /// company), so an account switch, sign-out, company switch or Personal
    /// space wipes it before anything else can read it.
    @ObservationIgnored let companyBotProfile = CompanyBotProfileStore()
    /// The client last handed to the bot profile store (nil after a rebind wiped it).
    @ObservationIgnored private var companyBotProfileClient: NativeDomainClient?

    private var botCompanyID: String? {
        guard !signOutInProgress, !accountAccessFenced, !widgetRouter.hidesTeamSpace,
              let companyID = companyPeopleRolesLiveCompanyID else { return nil }
        if companyPeopleRoles.activeCompanyID?.rawValue == companyID, companyPeopleRoles.membershipDenied {
            return nil
        }
        if widgetRouter.spaceSwitchEnabled {
            return activeSpaceScope.companyID == companyID ? companyID : nil
        }
        return widgetRouter.selectedTab == .teamSpace ? companyID : nil
    }

    /// Binds the bot profile store like `syncCompanyPeopleRoles` (and is called
    /// from it), then reads the open company's profile once when nothing is held.
    func syncCompanyBotProfile() {
        let store = companyBotProfile
        if store.externalScopeCheck == nil {
            store.externalScopeCheck = { [weak self] owner, companyID in
                guard let self else { return false }
                return self.companyAccountID == owner && self.botCompanyID == companyID.rawValue
            }
            // People & roles can report removal or demotion before the next
            // profile GET. Retire the old editor and any outstanding owner work.
            companyPeopleRoles.onChange = { [weak self] state in
                guard let self, self.companyPeopleRoles.owner == self.companyAccountID,
                      self.companyPeopleRoles.activeCompanyID?.rawValue == self.companyPeopleRolesLiveCompanyID else { return }
                if case let .loaded(company, viewer, _, _) = state,
                   !self.companyPeopleRoles.isStale, viewer.role != .owner,
                   self.companyBotProfile.companyID == company, self.companyBotProfile.canEdit {
                    self.companyBotProfile.selectCompany(nil)
                }
                self.syncCompanyBotProfile()
            }
            // Every state change (wipe included) re-projects the Team Space identity.
            store.onChange = { [weak self] _ in self?.publishCompanyBotIdentity() }
        }
        let owner = signOutInProgress || accountAccessFenced ? nil : companyAccountID
        if store.accountID != owner {
            store.bind(accountID: owner)
            companyBotProfileClient = nil
        }
        let client = owner == nil ? nil : domainClient
        if companyBotProfileClient !== client {
            companyBotProfileClient = client
            store.setAPI(client)
        }
        store.selectCompany(owner == nil ? nil : botCompanyID.flatMap { try? NativeID($0) })
        publishCompanyBotIdentity()
        syncCompanyWorkspaceTheme(owner: owner, client: client)
        syncCompanyWorkspaceAdmin(owner: owner, client: client)
        syncCompanyMarketplace(owner: owner, client: client)
        syncCompanyBoard(owner: owner, client: client)
        if store.state == .idle, store.companyID != nil, client != nil {
            let generation = store.currentGeneration
            Task { @MainActor [weak store] in
                guard let store, store.currentGeneration == generation, store.state == .idle else { return }
                await store.refresh()
            }
        }
    }

    // MARK: Team Space workspace theme (Slice T, `T-M`, render only)

    /// The open company's logo-derived theme, cached per company for this account.
    /// Bound with the bot profile to (account, domain client, open Team Space
    /// company); Personal space selects nil, so it always paints neutral.
    @ObservationIgnored let companyWorkspaceTheme = CompanyWorkspaceThemeStore()

    private func syncCompanyWorkspaceTheme(owner: String?, client: NativeDomainClient?) {
        let theme = companyWorkspaceTheme
        theme.bind(accountID: owner, api: client)
        let companyID = owner == nil ? nil : botCompanyID.flatMap { try? NativeID($0) }
        guard theme.activeCompanyID != companyID else { return }
        theme.select(companyID: companyID)
        // Opening or switching to a company re-reads its theme; the cached one paints meanwhile.
        theme.scheduleRefresh()
    }

    // MARK: Team Space Workspace settings (REQ-TEAMSPACE-WORKSPACE-LOGO-POLICY-01)

    /// Owners' and admins' channel creation policy and saved company logos, per
    /// company for this account. Bound with the workspace theme to (account,
    /// domain client); sign-out (owner nil) or a new client wipes it.
    @ObservationIgnored let companyWorkspaceAdmin = CompanyWorkspaceAdminStore()

    private func syncCompanyWorkspaceAdmin(owner: String?, client: NativeDomainClient?) {
        companyWorkspaceAdmin.bind(accountID: owner, api: client)
    }

    /// A prepared company logo (JPEG or PNG), uploaded to this account's Matrix
    /// media. Only an `mxc://` answer the company wire accepts is returned, and
    /// only while the same session and admin scope hold.
    func uploadCompanyLogo(_ data: Data, mimeType: String) async -> String? {
        let admin = companyWorkspaceAdmin
        guard let matrix = liveMatrix, admin.accountID == matrix.runtime.ticket.session.userID,
              ["image/jpeg", "image/png"].contains(mimeType), !data.isEmpty else { return nil }
        let generation = admin.generation
        let session = matrix.sessionEpoch
        do {
            try matrix.runtime.requireCurrent()
            let uri = try await matrix.runtime.client.uploadMedia(mimeType: mimeType, data: data,
                                                                  progressWatcher: nil)
            guard !Task.isCancelled, liveMatrix === matrix, matrix.sessionEpoch == session,
                  admin.isCurrent(generation: generation),
                  CompanyWorkspaceAdminContract.isValidAvatarURI(uri) else { return nil }
            return uri
        } catch {
            return nil
        }
    }

    /// A saved logo moves the company's avatar revision: re-read the open
    /// company's workspace accent so Match company logo writes against it.
    func companyLogoUpdated(companyID: String) {
        let theme = companyWorkspaceTheme
        guard theme.activeCompanyID?.rawValue == companyID else { return }
        // The new logo is a new URI, so its swatches are a new cache entry.
        theme.scheduleRefresh()
    }

    // MARK: Team Space Marketplace (P-4b, `atum.company-store/1`, browse only)

    /// The open company's Marketplace, cached per company for this account. Bound
    /// with the workspace theme to (account, domain client, open Team Space
    /// company); Personal space selects nil, and sign-out (owner nil) wipes it.
    @ObservationIgnored let companyMarketplace = CompanyMarketplaceStore()

    private func syncCompanyMarketplace(owner: String?, client: NativeDomainClient?) {
        let marketplace = companyMarketplace
        marketplace.bind(accountID: owner, api: client)
        let companyID = owner == nil ? nil : botCompanyID.flatMap { try? NativeID($0) }
        guard marketplace.activeCompanyID != companyID else { return }
        marketplace.select(companyID: companyID)
        // Opening or switching to a company re-reads its Marketplace; the cached one shows meanwhile.
        marketplace.scheduleRefresh()
    }

    // MARK: Team Space Board (`atum.company-board/1.1`)

    /// The open company's Board, cached per company for this account. Bound with
    /// the Marketplace to (account, domain client, open Team Space company);
    /// Personal space selects nil, and sign-out (owner nil) wipes it.
    @ObservationIgnored let companyBoard = CompanyBoardStore()

    private func syncCompanyBoard(owner: String?, client: NativeDomainClient?) {
        let board = companyBoard
        board.bind(accountID: owner, api: client)
        let companyID = owner == nil ? nil : botCompanyID.flatMap { try? NativeID($0) }
        guard board.activeCompanyID != companyID else { return }
        board.select(companyID: companyID)
        // Opening or switching to a company re-reads its Board; the cached one shows meanwhile.
        board.scheduleRefresh()
    }

    func bindCompanyBot(_ store: LiveConversationStore, roomID: String) {
        let account = accountScopeGeneration
        store.companyBotProvider = { [weak self] in
            guard let self, self.accountScopeGeneration == account else { return .legacyFallback }
            return self.companyWorkspace.botIdentity(roomID: roomID)
        }
    }

    /// Hands the store's identity for its own company to the Team Space model;
    /// every other company reads the legacy fallback.
    private func publishCompanyBotIdentity() {
        let companyID = companyBotProfile.companyID?.rawValue
        companyWorkspace.setBotIdentity(CompanyBotIdentity.resolve(companyBotProfile.profile, companyID: companyID),
                                        companyID: companyID)
    }

    /// A preset portrait's PNG, uploaded to this account's Matrix media. Only an
    /// `mxc://` answer is returned; the profile write never carries anything else.
    func uploadCompanyBotPortrait(_ png: Data) async -> String? {
        guard let matrix = liveMatrix, companyBotProfile.canEdit else { return nil }
        let generation = companyBotProfile.currentGeneration
        let session = matrix.sessionEpoch
        do {
            try matrix.runtime.requireCurrent()
            let uri = try await matrix.runtime.client.uploadMedia(mimeType: "image/png", data: png,
                                                                  progressWatcher: nil)
            guard !Task.isCancelled, liveMatrix === matrix, matrix.sessionEpoch == session,
                  companyBotProfile.currentGeneration == generation, companyBotProfile.canEdit,
                  CompanyBotProfileContract.isValidMxc(uri) else { return nil }
            return uri
        } catch {
            return nil
        }
    }

    /// The open company for People & roles: none while a leave of it is in
    /// flight or acknowledged (the company list refresh that drops it is
    /// asynchronous).
    private var companyPeopleRolesLiveCompanyID: String? {
        CompanyPeopleRolesScope.liveCompanyID(activeCompanyID: companyWorkspace.activeCompanyID,
                                              leaving: companyWorkspace.leavePending,
                                              departed: companyWorkspace.departedCompanies)
    }

    /// The scope for `companyID` when the store is already bound to it as the
    /// open company, without re-binding (safe while a view draws).
    func currentCompanyPeopleRolesScope(companyID: String) -> CompanyPeopleRolesScope? {
        guard companyAccountID != nil, companyPeopleRolesLiveCompanyID == companyID,
              let id = companyPeopleRoles.activeCompanyID, id.rawValue == companyID,
              companyPeopleRoles.owner == companyAccountID else { return nil }
        return CompanyPeopleRolesScope(accountGeneration: accountScopeGeneration, companyID: id)
    }

    /// The fence for a People & roles sheet, read or save started now for
    /// `companyID`: nil unless it is the open company of this account scope.
    func companyPeopleRolesScope(companyID: String) -> CompanyPeopleRolesScope? {
        syncCompanyPeopleRoles()
        return currentCompanyPeopleRolesScope(companyID: companyID)
    }

    /// Still the account scope and open company `scope` was taken in (and
    /// that company is not being left).
    func isCompanyPeopleRolesScopeCurrent(_ scope: CompanyPeopleRolesScope) -> Bool {
        scope.isCurrent(accountGeneration: accountScopeGeneration,
                        activeCompanyID: companyPeopleRolesLiveCompanyID,
                        storeCompanyID: companyPeopleRoles.activeCompanyID)
    }

    // MARK: Team Space › Work (`atum.company-work/1`, Mobile M1c)

    private func configureCompanyWorkIfNeeded() {
        guard !companyWorkConfigured else { return }
        companyWorkConfigured = true
        companyWorkBinding.clientBridge.provider = { [weak self] in
            guard let self, self.companyWorkScopeIsCurrent else { return nil }
            return self.companyWorkClient
        }
        companyWorkBinding.signerBridge.credentialsProvider = { [weak self] in
            await self?.resolveCompanyWorkSignerCredentials()
        }
    }

    /// Registers the shell router's active Team Space company reader (nil in
    /// Personal space or when Team Space is hidden) so `companyWorkStore`
    /// switches companies and wipes memory immediately on space changes.
    func bindCompanyWorkContextProvider(_ provider: @escaping @MainActor () -> String?) {
        companyWorkShellCompanyProvider = provider
        syncCompanyWork(probeCapabilities: true)
    }

    /// Active Team Space company eligible for Company Work, or `nil` in Personal
    /// space, while signed out/fenced, or while leaving/departed from the company.
    private var companyWorkLiveCompanyID: String? {
        guard !signOutInProgress, !accountAccessFenced,
              case let .signedIn(account) = stage, let context,
              appAccountInstallationID == context.installation.id,
              account.matrixUserID == context.runtime.ticket.session.userID,
              companyAccountID == account.matrixUserID,
              domainClient != nil else { return nil }
        let raw = companyWorkShellCompanyProvider?()
        return CompanyPeopleRolesScope.liveCompanyID(
            activeCompanyID: raw,
            leaving: companyWorkspace.leavePending,
            departed: companyWorkspace.departedCompanies
        )
    }

    private var companyWorkScopeIsCurrent: Bool {
        guard isSceneActive, let companyID = companyWorkStore.activeCompanyID else { return false }
        return companyID.rawValue == companyWorkLiveCompanyID
    }

    /// Actor attribution roster for `companyID` (§6.6): `.loaded(members)` only
    /// when the company snapshot loaded cleanly; `.unavailable` on failed or
    /// absent reads so UI renders "Unknown member", never "Former member".
    func companyWorkRoster(companyID: String) -> CompanyWorkRosterLookup {
        guard !companyWorkspace.isSnapshotStale(companyID: companyID),
              let snapshot = companyWorkspace.snapshotsByCompany[companyID] else {
            return .unavailable
        }
        return .loaded(snapshot.members)
    }

    func syncCompanyWork(probeCapabilities: Bool, forceReprobe: Bool = false) {
        configureCompanyWorkIfNeeded()
        let owner = (!signOutInProgress && !accountAccessFenced) ? companyAccountID : nil
        let client = (owner != nil) ? domainClient : nil
        var clientChanged = false
        if let client, let owner {
            if companyWorkDomainClient !== client || companyWorkBoundAccountID != owner {
                companyWorkDomainClient = client
                companyWorkBoundAccountID = owner
                companyWorkClient = CompanyWorkClient(
                    domainClient: client,
                    isOffline: { [weak self] in self?.accountConnection == .offline },
                    isCurrent: { [weak self] in
                        guard let self else { return false }
                        return self.companyWorkScopeIsCurrent
                            && self.domainClient === client
                            && self.companyAccountID == owner
                    }
                )
                clientChanged = true
            }
        } else {
            if companyWorkClient != nil { clientChanged = true }
            companyWorkDomainClient = nil
            companyWorkBoundAccountID = nil
            companyWorkClient = nil
        }

        let targetCompanyID: NativeID? = (client != nil)
            ? companyWorkLiveCompanyID.flatMap { try? NativeID($0) }
            : nil
        let previousCompanyID = companyWorkStore.activeCompanyID
        if previousCompanyID != targetCompanyID {
            companyWorkCapabilityGeneration &+= 1
            companyWorkCapabilityTask?.cancel()
            companyWorkCapabilityTask = nil
            companyWorkProbedCompanyID = nil
            companyWorkProbedClientID = nil
            companyWorkStore.switchCompany(to: targetCompanyID)
        }

        guard let targetCompanyID, let client, isSceneActive else { return }
        let clientID = ObjectIdentifier(client)
        let alreadyProbed = !forceReprobe && !clientChanged
            && companyWorkProbedCompanyID == targetCompanyID
            && companyWorkProbedClientID == clientID
        guard probeCapabilities, !alreadyProbed else { return }

        companyWorkProbedCompanyID = targetCompanyID
        companyWorkProbedClientID = clientID
        companyWorkCapabilityGeneration &+= 1
        let generation = companyWorkCapabilityGeneration
        companyWorkCapabilityTask?.cancel()
        companyWorkCapabilityTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            await self.companyWorkStore.loadCapabilities(for: targetCompanyID)
            guard !Task.isCancelled, self.companyWorkCapabilityGeneration == generation else { return }
        }
    }

    private func handleCompanyWorkDidEnterBackground() {
        companyWorkCapabilityGeneration &+= 1
        companyWorkCapabilityTask?.cancel()
        companyWorkCapabilityTask = nil
        companyWorkProbedCompanyID = nil
        companyWorkProbedClientID = nil
        companyWorkStore.handleDidEnterBackground()
    }

    private func resetCompanyWorkForAccountSwitch() {
        companyWorkCapabilityGeneration &+= 1
        companyWorkCapabilityTask?.cancel()
        companyWorkCapabilityTask = nil
        companyWorkProbedCompanyID = nil
        companyWorkProbedClientID = nil
        companyWorkDomainClient = nil
        companyWorkBoundAccountID = nil
        companyWorkClient = nil
        companyWorkStore.handleAccountSwitch()
    }

    private func resetCompanyWorkForSignOut() {
        companyWorkCapabilityGeneration &+= 1
        companyWorkCapabilityTask?.cancel()
        companyWorkCapabilityTask = nil
        companyWorkProbedCompanyID = nil
        companyWorkProbedClientID = nil
        companyWorkDomainClient = nil
        companyWorkBoundAccountID = nil
        companyWorkClient = nil
        companyWorkStore.handleSignOut()
    }

    private func handleCompanyWorkPhoneApprovalChanged() {
        // Any enrollment change, removal, or active setup/removal mutation
        // immediately invalidates in-memory read assertions and reply drafts.
        companyWorkStore.invalidateSignerSession()
    }

    /// Resolves active, verified phone-approval credentials for Team Space › Work
    /// (`MintRequest`, `Reply`, `Deny` — strictly `.identity` key only). Fails
    /// closed (`nil`) if phone approval is not enrolled/verified, busy, fenced,
    /// signing out, in Personal space, or missing the Secure Enclave identity key.
    private func resolveCompanyWorkSignerCredentials() async -> CompanyWorkPhoneApprovalCredentials? {
        guard isSceneActive, !Task.isCancelled, !signOutInProgress, !accountAccessFenced,
              case let .signedIn(account) = stage,
              let current = context,
              appAccountInstallationID == current.installation.id,
              account.matrixUserID == current.runtime.ticket.session.userID,
              let owner = companyAccountID, owner == account.matrixUserID,
              let activeCompanyID = companyWorkStore.activeCompanyID,
              activeCompanyID.rawValue == companyWorkLiveCompanyID,
              let approvals = phoneApprovals,
              approvals.owner == owner,
              approvals.busy == nil,
              case .on = approvals.status else {
            return nil
        }
        let installation = current.installation
        let generation = companyWorkStore.generation
        let registration = await PhoneApprovalLive.registration(owner: owner)
        guard isSceneActive, !Task.isCancelled, companyWorkStore.generation == generation,
              !signOutInProgress, !accountAccessFenced,
              case let .signedIn(stillActive) = stage,
              stillActive.matrixUserID == owner,
              appAccountInstallationID == installation.id,
              context?.installation == installation,
              context?.runtime.ticket.session.userID == owner,
              companyAccountID == owner,
              companyWorkStore.activeCompanyID == activeCompanyID,
              activeCompanyID.rawValue == companyWorkLiveCompanyID,
              let currentApprovals = phoneApprovals, currentApprovals === approvals,
              currentApprovals.owner == owner,
              currentApprovals.busy == nil,
              case let .on(since) = currentApprovals.status,
              let registration,
              registration.owner == owner, registration.since == since,
              let deviceID = try? NativeID(registration.deviceServiceId.uuidString.lowercased()) else {
            return nil
        }
        let keyStore = SecureEnclavePhoneKeyStore(namespace: registration.namespace)
        guard keyStore.exists(.identity), let publicKey = try? keyStore.publicKey(.identity),
              PhoneEnrollment.keyID(spki: publicKey) == registration.identityKeyId else {
            return nil
        }
        return CompanyWorkPhoneApprovalCredentials(
            deviceID: deviceID,
            enrollmentEpoch: registration.enrollmentEpoch,
            keyStore: keyStore
        )
    }

    // MARK: Company notes to self ("You")

    /// Create content is immutable: each notes-typed room's facts are read once.
    @ObservationIgnored private var notesSelfCreates = [String: CompanyNotesSelfCreateFacts]()
    @ObservationIgnored private var notesSelfOpens = [String: Task<String?, Never>]()
    @ObservationIgnored private var notesSelfRoomSet = Set<String>()

    private func notesSelfCandidates(_ matrix: LiveMatrixSession) async -> [CompanyNotesSelf.Candidate] {
        var candidates = [CompanyNotesSelf.Candidate]()
        for row in matrix.rooms where MobileRoomTypePolicy.isNotesSelf(row.roomType) {
            var facts = notesSelfCreates[row.roomID]
            if facts == nil {
                facts = await matrix.notesSelfCreateFacts(roomID: row.roomID)
                if let facts { notesSelfCreates[row.roomID] = facts }
            }
            guard let facts, liveMatrix === matrix else { continue }
            candidates.append(CompanyNotesSelf.Candidate(
                roomID: row.roomID, createContentJSON: facts.contentJSON, creatorUserID: facts.sender,
                createdAtMilliseconds: facts.timestamp, isJoined: true,
                activeMemberCount: row.memberCount, otherMemberUserIDs: row.memberUserIDs))
        }
        return candidates
    }

    /// Names each listed company's notes room from the rooms this device has synced.
    private func refreshCompanyNotesSelf() async {
        guard let matrix = liveMatrix, let owner = context?.runtime.ticket.session.userID else { return }
        let candidates = await notesSelfCandidates(matrix)
        guard liveMatrix === matrix else { return }
        var rooms = [String: String]()
        for company in companyWorkspace.list?.companies ?? [] {
            let id = company.id.rawValue
            if let winner = CompanyNotesSelf.inspect(candidates, ownerUserID: owner, companyID: id).winner {
                rooms[id] = winner
            }
        }
        companyWorkspace.reconcileNotesSelf(rooms)
    }

    /// A notes-typed room appeared or went: name the companies' rooms again.
    private func notesSelfRoomsChanged(_ rooms: [LiveMatrixRoomRow]) {
        let next = Set(rooms.filter { MobileRoomTypePolicy.isNotesSelf($0.roomType) }.map(\.roomID))
        guard next != notesSelfRoomSet else { return }
        notesSelfRoomSet = next
        Task { @MainActor [weak self] in await self?.refreshCompanyNotesSelf() }
    }

    /// "You": the company's notes room, made on this device only when no device has one
    /// (`CompanyNotesSelf.openDecision`). One open per company at a time.
    func companyNotesSelfRoom(companyID: String) async -> String? {
        if let running = notesSelfOpens[companyID] { return await running.value }
        let task = Task { @MainActor [weak self] () -> String? in
            await self?.resolveCompanyNotesSelf(companyID: companyID)
        }
        notesSelfOpens[companyID] = task
        let room = await task.value
        notesSelfOpens[companyID] = nil
        return room
    }

    private func resolveCompanyNotesSelf(companyID: String) async -> String? {
        guard CompanyNotesSelf.isCompanyID(companyID), let matrix = liveMatrix,
              let owner = context?.runtime.ticket.session.userID else { return nil }
        let eventType = CompanyNotesSelf.accountDataType(companyID: companyID)
        func inspection() async -> CompanyNotesSelf.Inspection {
            CompanyNotesSelf.inspect(await notesSelfCandidates(matrix), ownerUserID: owner, companyID: companyID)
        }
        var found = await inspection()
        let pointer: CompanyNotesSelf.PointerRead
        if found.winner != nil {
            pointer = .absent
        } else {
            do { pointer = CompanyNotesSelf.readPointer(json: try await matrix.freshGlobalAccountData(eventType: eventType)) }
            catch { return nil }
        }
        guard liveMatrix === matrix else { return nil }
        switch CompanyNotesSelf.openDecision(inspection: found, pointer: pointer,
                                             initialSyncComplete: matrix.hasCompletedInitialSync) {
        case let .open(roomID):
            await repairNotesSelfPointer(matrix, eventType: eventType, roomID: roomID)
            await refreshCompanyNotesSelf()
            return roomID
        case .refuse:
            return nil
        case .wait:
            break
        case .create:
            guard let created = try? await matrix.createCompanyNotesSelfRoom(companyID: companyID),
                  liveMatrix === matrix else { return nil }
            // The pointer goes up at once so another device that reads it waits instead of creating.
            if let json = CompanyNotesSelf.pointerJSON(roomID: created) {
                try? await matrix.writeGlobalAccountData(eventType: eventType, content: json)
            }
        }
        // Wait, bounded, for the room to arrive by sync and prove itself by its create content.
        for _ in 0..<30 {
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return nil }
            guard liveMatrix === matrix else { return nil }
            found = await inspection()
            if let winner = found.winner {
                await refreshCompanyNotesSelf()
                return winner
            }
        }
        return nil
    }

    /// A known v1 pointer naming another room is repaired; unknown data is never overwritten.
    private func repairNotesSelfPointer(_ matrix: LiveMatrixSession, eventType: String, roomID: String) async {
        guard let raw = try? await matrix.freshGlobalAccountData(eventType: eventType) else { return }
        switch CompanyNotesSelf.readPointer(json: raw) {
        case let .known(current) where current == roomID: return
        case .readonly: return
        case .absent, .known: break
        }
        if let json = CompanyNotesSelf.pointerJSON(roomID: roomID) {
            try? await matrix.writeGlobalAccountData(eventType: eventType, content: json)
        }
    }

    /// REQ-WORK-CONSENT-UX-01: Work consent actions belong to a personal
    /// room only: none of the rooms without personal exits
    /// (`offersPersonalExits`: the Chief of Staff and notes rooms), and no
    /// company room, conversation or quarantined room. A room the directory
    /// has not classified yet keeps them; `ChatScreen` gates on the room's
    /// own context (`RoomContext.admitsWorkConsent`) too.
    func admitsWorkConsent(roomID: String) -> Bool {
        guard offersPersonalExits(roomID: roomID) else { return false }
        switch companyWorkspace.roomClassification(roomID) {
        case .personal, .unknown: return true
        case .company, .conversation, .quarantined, .privateCos, .notesSelf: return false
        }
    }

    /// Private-CoS and notes rooms keep no personal exits (desktop `private-cos-chrome.tsx`:
    /// no leave, delete or block; the notes room is the owner's alone).
    func offersPersonalExits(roomID: String) -> Bool {
        switch companyWorkspace.roomClassification(roomID) {
        case .privateCos, .notesSelf: return false
        case .company, .conversation, .quarantined, .personal, .unknown: return true
        }
    }

    func refreshProduct() async {
        guard !isRefreshingProduct else { return }
        isRefreshingProduct = true
        defer { isRefreshingProduct = false }

        configureCompanyWorkspaceIfNeeded()
        Task { @MainActor [weak self] in await self?.loadOwnHandle() }
        refreshPersonalContactsQuietly()
        async let matrixRefresh: Void = refreshMatrix()
        async let domainRefresh: Void = refreshDomainReads()
        async let recoveryRefresh: Void = refreshRecoveryState()
        async let firstRunRefresh: Void = refreshFirstRunMarker()
        async let companyRefresh: Void = refreshCompanyDirectory()
        _ = await (matrixRefresh, domainRefresh, recoveryRefresh, firstRunRefresh, companyRefresh)
        pruneRevealedHiddenRooms()
        requestHandles(for: liveMatrix?.rooms.filter { $0.isDirect }.flatMap(\.memberUserIDs) ?? [])
        // Agents and apps may load after the invites arrived.
        if let liveMatrix { acceptKnownInvites(liveMatrix.invites, session: liveMatrix) }
        await refreshAppBotPointers()
        await refreshAppShortcuts()
        startPendingAssistantLifecycleResume()
    }

    // MARK: Push notifications

    /// Called once the chat list is on screen with rooms: the sensible moment
    /// to ask, after the person has seen what Atum is. Asked once per install.
    func chatListDidAppear() async {
        guard case .signedIn = stage, !pushConsidered else { return }
        pushConsidered = true
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            LiveFlowLog.push(.permission, outcome: "already_granted")
            UIApplication.shared.registerForRemoteNotifications()
        case .denied:
            LiveFlowLog.push(.permission, outcome: "denied_before")
        case .notDetermined:
            if pushPromptStore.wasShown {
                LiveFlowLog.push(.permission, outcome: "asked_before")
            } else {
                notificationPromptVisible = true
                LiveFlowLog.push(.permission, outcome: "prompt_shown")
            }
        @unknown default:
            LiveFlowLog.push(.permission, outcome: "unknown_status")
        }
    }

    func answerNotificationPrompt(allow: Bool) async {
        guard notificationPromptVisible else { return }
        notificationPromptVisible = false
        pushPromptStore.markShown()
        guard allow else {
            LiveFlowLog.push(.permission, outcome: "not_now")
            return
        }
        do {
            let granted = try await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .badge, .sound])
            LiveFlowLog.push(.permission, outcome: granted ? "granted" : "declined")
            if granted { UIApplication.shared.registerForRemoteNotifications() }
        } catch {
            LiveFlowLog.push(.permission, outcome: "request_failed", code: LiveAuthDiagnostics.code(error))
        }
    }

    /// APNs gave this phone a token: register the Matrix pusher for it. The
    /// APNs environment comes from the signed `aps-environment` in the
    /// embedded profile, cross-checked against the build flag; a mismatch
    /// (for example a development-signed Release build) registers nothing.
    /// A rotated token sets the new pusher first and then deletes the old.
    func receiveRemoteNotificationToken(_ data: Data) async {
        guard let current = context else {
            LiveFlowLog.push(.pusher, outcome: "skipped_signed_out")
            return
        }
        LiveFlowLog.push(.apnsRegister, outcome: "token_received")
        let device: MobilePushDevice = UIDevice.current.userInterfaceIdiom == .pad ? .iPad : .iPhone
        let outcome = await push.receive(
            tokenBytes: data,
            build: LivePushEnvironment.build,
            signed: LivePushEnvironment.signed(),
            device: device,
            locale: MobilePushLocale(languageTag: Locale.preferredLanguages.first ?? "vi"),
            using: current.runtime
        )
        switch outcome {
        case let .set(environment, _, previous):
            LiveFlowLog.push(.pusher,
                             outcome: previous == .removalFailed ? "set_previous_remove_failed" : "set",
                             code: environment == .sandbox ? "dev" : "prod")
        case .unchanged:
            break
        case let .refused(reason):
            LiveFlowLog.push(.pusher, outcome: "refused", code: reason.rawValue)
        case .invalidToken:
            LiveFlowLog.push(.pusher, outcome: "failed", code: "invalid_token")
        case .failed:
            LiveFlowLog.push(.pusher, outcome: "failed", code: "transport")
        }
    }

    /// S3: the pusher must not outlive the session it was created for.
    /// Best effort, while the client still authenticates; a failure is a
    /// closed log code and never blocks the sign-out itself.
    private func removePushForSignOut(using runtime: MatrixLiveRuntime) async {
        switch await push.signOut(using: runtime) {
        case .removed: LiveFlowLog.push(.pusher, outcome: "removed_on_sign_out")
        case .nothingRegistered: break
        case .removalFailed: LiveFlowLog.push(.pusher, outcome: "sign_out_removal_failed")
        }
    }

    func remoteNotificationRegistrationFailed(_ error: any Error) {
        LiveFlowLog.push(.apnsRegister, outcome: "failed", code: LiveAuthDiagnostics.code(error))
    }

    private func observeInvites(on matrix: LiveMatrixSession) {
        matrix.onInvitesChanged = { [weak self, weak matrix] invites in
            guard let self, let matrix, self.liveMatrix === matrix, !self.signOutInProgress else { return }
            let published = Set(invites.map(\.roomID))
            for roomID in self.invitationDeclinesAwaitingReplacement {
                if published.contains(roomID) {
                    self.suppressedInvitationIDs.remove(roomID)
                    self.recordRoomActionFailure(roomID)
                }
            }
            self.invitationDeclinesAwaitingReplacement.removeAll()
            self.suppressedInvitationIDs.formIntersection(published)
            self.acceptKnownInvites(invites, session: matrix)
        }
        matrix.onRoomsChanged = { [weak self, weak matrix] rooms in
            guard let self, let matrix, self.liveMatrix === matrix else { return }
            var roomSignature = [String: CanonicalRoomFacts]()
            for room in rooms {
                roomSignature[room.roomID] = CanonicalRoomFacts(encrypted: room.isEncrypted,
                    members: room.memberUserIDs, confirmed: room.membersConfirmed, count: room.memberCount,
                    retired: room.legacyAppBotMove != nil)
            }
            if roomSignature != self.lastCanonicalRoomListSignature {
                self.lastCanonicalRoomListSignature = roomSignature
                self.appBotCanonicalRoomCache.invalidateAll()
            }
            self.invalidateCachedRosterPreviews(using: matrix, rooms: rooms)
            if matrix.roomRosterProvenance == .synced {
                self.roomPublicationRevision &+= 1
                if let accountID = self.context?.runtime.ticket.session.userID {
                    LastPersonalChatStore(matrixUserID: accountID).pruneExitedRooms(membership: matrix.roomMembership)
                }
                self.reconcileRoomMutations(with: rooms, revision: self.roomPublicationRevision)
            }
            self.requestHandles(for: rooms.filter { $0.isDirect }.flatMap(\.memberUserIDs))
            self.reconcileFounderBindingFromKnownMarker()
            self.notesSelfRoomsChanged(rooms)
            self.reconcileRetiredCaptureRooms(rooms: rooms, matrix: matrix)
            self.refreshConversationIdentity()
            self.aiConsentInputsChanged()
        }
        matrix.onRoomMutationAcknowledged = { [weak self, weak matrix] id in
            guard let self, let matrix, self.liveMatrix === matrix else { return }
            self.roomPublicationRevision &+= 1
            self.reconcileRoomMutations(with: matrix.rooms, revision: self.roomPublicationRevision, acknowledgedRoomID: id)
        }
        matrix.sendQueueWakeScope = { [weak self, weak matrix] readsServer in
            guard let self, let matrix, self.liveMatrix === matrix else { return .rooms([]) }
            return await self.aiConsentSendQueueScope(readsServer: readsServer)
        }
        matrix.onSessionInvalid = { [weak self, weak matrix] in
            guard let self, let matrix else { return }
            self.matrixSessionBecameInvalid(matrix)
        }
        matrix.onRosterAuthorizationWithdrawn = { [weak self, weak matrix] in
            guard let self, let matrix, self.liveMatrix === matrix else { return }
            self.withdrawRosterDisplay()
        }
        matrix.onSessionReady = { [weak self, weak matrix] in
            guard let self, let matrix, self.liveMatrix === matrix else { return }
            self.wakeCaptureWork()
            if self.conversationAttachSession === matrix, self.conversationAttachEpoch == matrix.sessionEpoch,
               let roomID = self.conversation?.roomID {
                self.observeConversationLook(on: matrix, roomID: roomID)
            } else {
                self.attachConversation()
            }
            self.scheduleSessionAccountDataRefresh(for: matrix, includeFullBootstrap: true)
        }
        matrix.onInitialSyncCompleted = { [weak self, weak matrix] in
            guard let self, let matrix, self.liveMatrix === matrix else { return }
            self.captureSyncObserved(matrix)
            // Once per Matrix session (sign-in or launch), after the first
            // sync: the account's silent rule for the chips signal. Off the
            // main actor and best effort; a failure retries next session.
            let client = matrix.runtime.client
            Task.detached(priority: .utility) {
                let outcome = await ChatChipsPushRuleSetup.ensure(client: client)
                await MainActor.run { LiveFlowLog.push(.chipsRule, outcome: outcome.rawValue) }
            }
            let key = (session: ObjectIdentifier(matrix), epoch: matrix.sessionEpoch)
            if self.sessionAccountDataRefreshed?.session != key.session
                || self.sessionAccountDataRefreshed?.epoch != key.epoch {
                self.scheduleSessionAccountDataRefresh(for: matrix, includeFullBootstrap: false)
            }
        }
        matrix.onSyncHealthChanged = { [weak self, weak matrix] healthy in
            guard let self, let matrix, self.liveMatrix === matrix else { return }
            self.modelBootstrapStore.isOffline = !healthy
            if !healthy {
                self.firstRunVerifiedRoomID = nil
                self.firstRunVerificationEpoch &+= 1
                if self.firstRunMarker != .answered {
                    self.firstRunMarkerCoordinator?.reset()
                    self.firstRunMarkerCoordinator = nil
                    self.firstRunMarker = .unknown
                }
            } else {
                let openRoomID = self.conversation?.roomID
                Task { @MainActor [weak self] in
                    await self?.refreshFirstRunMarker(forOpenedRoomID: openRoomID)
                }
            }
        }
        matrix.onSyncRecovered = { [weak self, weak matrix] in
            guard let self, let matrix, self.liveMatrix === matrix else { return }
            self.captureSyncObserved(matrix)
            self.retiredCaptureRoomCache.clearRetryCooldowns()
            self.reconcileRetiredCaptureRooms(rooms: matrix.rooms, matrix: matrix)
            self.conversation?.resumeAfterReconnect()
            // RD-9: the network is back; Drive uploads paused offline resume
            // once Drive confirms the connection for this same account.
            let drive = self.drive
            Task { @MainActor in await drive.networkRecovered() }
            let startingEpoch = matrix.sessionEpoch
            let startingUserID = self.context?.runtime.ticket.session.userID
            let openRoomID = self.conversation?.roomID
            Task { @MainActor [weak self, weak matrix] in
                await self?.refreshFirstRunMarker(forOpenedRoomID: openRoomID)
                await self?.refreshFounderChat()
                // REL-B2: another device may have answered while offline.
                await self?.reconcileAIProviderConsent()
                // REQ-MOBILE-RELAY-10X-FULL-01: recheck live Matrix session, account identity,
                // and active room AFTER awaits before recovering stale/degraded model state.
                guard let self, let matrix,
                      self.liveMatrix === matrix,
                      matrix.sessionEpoch == startingEpoch,
                      case .signedIn = self.stage,
                      let startingUserID,
                      self.context?.runtime.ticket.session.userID == startingUserID,
                      self.modelBootstrapStore.accountID == startingUserID else { return }
                guard self.canLoadDomains else { return }
                if self.domainReadScheduler.isPushHydrationActive(
                    pendingDeepLink: self.widgetRouter.pendingDeepLinkRoomID != nil, at: .now
                ) {
                    self.scheduleTier1DomainReads()
                    return
                }
                let activePrincipal = self.conversation.flatMap { self.agentForRoom($0.roomID)?.principal }
                await self.modelBootstrapStore.recoverOnReconnect(
                    activeAgentPrincipals: activePrincipal.map { [$0] } ?? []
                )
            }
        }
        matrix.onResetRenewalBackoff = { [weak self, weak matrix] in
            guard let self, let matrix, self.liveMatrix === matrix, !self.signOutInProgress,
                  !self.renewalRetry.custodyRefused, self.renewalRetry.consecutiveFailures > 0 else { return }
            // Keep lastRenewalAttemptAt so rapid foreground trips still respect the minimum spacing.
            self.renewalRetry = .init()
            self.wakeSessionKeepAlive()
        }
        matrix.onForegroundReturn = { [weak self, weak matrix] in
            guard let self, let matrix, self.liveMatrix === matrix else { return }
            // RD-9: Drive uploads paused offline resume once Drive confirms
            // the connection for this same account.
            let drive = self.drive
            Task { @MainActor in await drive.networkRecovered() }
            // The scene relay owns the domain refresh, even when it finishes
            // before this lifecycle's active event. Only reconcile consent here.
            Task { @MainActor [weak self] in
                guard let self, self.liveMatrix === matrix, !self.signOutInProgress else { return }
                await self.reconcileAIProviderConsent()
            }
        }
    }

    private func scheduleSessionAccountDataRefresh(for matrix: LiveMatrixSession, includeFullBootstrap: Bool) {
        sessionAccountDataTask?.cancel()
        let key = (session: ObjectIdentifier(matrix), epoch: matrix.sessionEpoch)
        sessionAccountDataRefreshed = key
        sessionAccountDataTask = Task { @MainActor [weak self, weak matrix] in
            guard let self, let matrix, self.liveMatrix === matrix,
                  matrix.sessionEpoch == key.epoch, !Task.isCancelled else { return }
            if includeFullBootstrap {
                async let share = self.refreshShareActivity()
                async let pointers = self.refreshAppBotPointers()
                async let shortcuts = self.refreshAppShortcuts()
                async let firstRun = self.refreshFirstRunMarker()
                async let founder = self.refreshFounderChat()
                async let consent = self.reconcileAIProviderConsent()
                async let retired = self.refreshRetiredCaptureRoomAccountData(matrix: matrix)
                _ = await (share, pointers, shortcuts, firstRun, founder, consent, retired)
            } else {
                async let shortcuts = self.refreshAppShortcuts()
                async let firstRun = self.refreshFirstRunMarker()
                async let founder = self.refreshFounderChat()
                async let consent = self.reconcileAIProviderConsent()
                async let retired = self.refreshRetiredCaptureRoomAccountData(matrix: matrix)
                _ = await (shortcuts, firstRun, founder, consent, retired)
            }
        }
    }

    /// 0.20 agent and bot rooms arrive as invites. Accept those whose inviter
    /// is one of the owner's agents or a catalog bot; leave every other
    /// invite alone. Each invite is tried once per session.
    private func acceptKnownInvites(_ invites: [LiveMatrixInvite], session: LiveMatrixSession) {
        guard liveMatrix === session, !signOutInProgress, session.isReady, !invites.isEmpty else { return }
        var known = catalogBotUserIDs
        for agent in agentsRead.value?.agents ?? [] {
            if let user = agent.matrixUser?.rawValue { known.insert(user) }
        }
        for invite in invites where !roomCreation.attemptedInvites.contains(invite.roomID) {
            guard MobileInvitePolicy.shouldAutoAccept(inviterID: invite.inviterID,
                                                      knownAgentAndBotUserIDs: known,
                                                      roomType: invite.roomType) else {
                // Never insert unattempted invites into `attemptedInvites`:
                // stale pre-background `/agents` or `/apps` may not include a
                // newly created assistant yet, so later refreshes must still
                // auto-accept it once the catalog updates.
                if agentsRead.value != nil, appsRead.value != nil,
                   roomCreation.loggedPersonInvites.insert(invite.roomID).inserted {
                    LiveFlowLog.roster(.invite, outcome: "left_for_person", roomID: invite.roomID)
                }
                continue
            }
            roomCreation.attemptedInvites.insert(invite.roomID)
            Task { @MainActor [weak self, weak session] in
                guard let self, let session, self.liveMatrix === session, !self.signOutInProgress else { return }
                guard session.isReady, session.roomMembership(invite.roomID) == .invited,
                      session.invites.contains(where: { $0.roomID == invite.roomID && $0.inviterID == invite.inviterID })
                else {
                    self.roomCreation.attemptedInvites.remove(invite.roomID)
                    return
                }
                let joined = await session.acceptInvite(roomID: invite.roomID)
                guard self.liveMatrix === session, !self.signOutInProgress else { return }
                LiveFlowLog.roster(.invite, outcome: joined ? "auto_joined" : "join_failed",
                                   roomID: invite.roomID)
                if !joined { self.roomCreation.attemptedInvites.remove(invite.roomID) }
            }
        }
    }

    private func pruneRevealedHiddenRooms() {
        guard let rooms = liveMatrix?.rooms, !rooms.isEmpty else { return }
        var timestamps = [String: UInt64?]()
        for room in rooms { timestamps[room.roomID] = room.latestTimestamp }
        let revealed = hiddenRooms.pruneRevealed(latestTimestamps: timestamps)
        guard !revealed.isEmpty else { return }
        hiddenRoomStore?.save(hiddenRooms)
        for roomID in revealed {
            LiveFlowLog.botRoom(.unhide, outcome: "new_message", roomID: roomID)
        }
    }

    func restoreMessages(using recoveryKey: String) async -> RecoveryRestoreResult {
        guard let current = context, !recoveryInProgress else { return .failed }
        recoveryInProgress = true
        defer { recoveryInProgress = false }
        do {
            let snapshot = try await current.runtime.recover(using: recoveryKey)
            guard context?.runtime === current.runtime else { return .failed }
            matrixRecoverySnapshot = snapshot
            await conversation?.reloadAfterRecovery()
            guard context?.runtime === current.runtime, snapshot.recovery == .ready else { return .failed }
            refreshLocalRecoveryKeyState(current)
            return .restored
        } catch {
            guard context?.runtime === current.runtime else { return .failed }
            let code = LiveAuthDiagnostics.code(error)
            switch MobileManualRecoveryKeyPolicy.presentation(forFailureCode: code) {
            case .retryKey:
                return .rejected
            case .stillRestoring:
                for _ in 0..<Int(MobileManualRecoveryKeyPolicy.pendingWaitSeconds) {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return .failed }
                    guard context?.runtime === current.runtime else { return .failed }
                    guard let snapshot = try? await current.runtime.recoverySnapshot() else { continue }
                    matrixRecoverySnapshot = snapshot
                    if snapshot.recovery == .ready {
                        await conversation?.reloadAfterRecovery()
                        refreshLocalRecoveryKeyState(current)
                        return .restored
                    }
                }
                return .failed
            case .genericRetry:
                return .failed
            }
        }
    }

    func bootstrap() async {
        if let bootstrapTask { await bootstrapTask.value; return }
        guard stage == .booting, !signOutInProgress else { return }
        await runBootstrap(retryingFrom: nil)
    }

    private func runBootstrap(retryingFrom previousStage: LiveAppStage?) async {
        stage = .booting
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            #if DEBUG
            if let statusFixtureRetry {
                stage = statusFixtureRetry()
                return
            }
            #endif
            if previousStage == .recoveryRequired { await prepareRecoveryBootstrapRetry() }
            await performBootstrap()
        }
        bootstrapTask = task
        await task.value
        bootstrapTask = nil
    }

    /// A new sign-in is an explicit lossless escape. Retry is the separate
    /// action for reopening the current installation after storage unlocks.
    func signInAgain() async {
        guard stage == .recoveryRequired, launchFailureOutcome == .sessionExpired,
              !signOutInProgress, !statusRequiresRecoverySave else { return }
        switch await signOutFromStatus(confirmedRecoverySaved: false) {
        case .signedOut:
            await signIn()
        case .interrupted, .failed:
            launchFailureOutcome = .retryLaunch
            stage = .unavailable
        }
    }

    /// Decision 11, in the product: custody refused and the working token has
    /// expired, so nothing can sync or send on this session. The chat closes
    /// (its draft is kept for this run) and the sign-in screen with the
    /// expired-session notice shows. Matrix/domain custody is untouched;
    /// account-scoped Drive access and cached bytes are withdrawn.
    private func endStrandedSession() async {
        guard case .signedIn = stage else { return }
        let combined = context?.runtime.ticket.usesCombinedGrant == true
        LiveFlowLog.session(.continuity, outcome: "product_custody_refused_sign_in")
        fenceCaptureAccessForRevokedOrDeletedAccount()
        invalidateAppAccount()
        clearAssistantLifecycle()
        closeConversation()
        productTask?.cancel()
        productTask = nil
        assistantPlacementTask?.cancel()
        assistantPlacementTask = nil
        homeHoldTask?.cancel()
        homeHoldTask = nil
        roomMutationQueue.cancelAll()
        pendingRoomMutations = [:]
        // Detach the session and bump the creation generation before
        // `stop()` yields, so nothing that resumes meanwhile counts as current.
        let stoppingMatrix = liveMatrix
        liveMatrix = nil
        roomCreation.clear()
        if let stoppingMatrix { await stoppingMatrix.stop() }
        if let runtime = context?.runtime { await runtime.pause() }
        if usesLiveAccountCleanup {
            if let current = context { await withdrawDrive(current, reason: .forcedSessionEnd) }
            else { await withdrawContextlessDrive(reason: .forcedSessionEnd) }
            try? await shareIntake.suspendIntake()
        }
        context = nil
        domainClient = nil
        clearCompanyAccountScope()
        clearChatMemoryAccountScope()
        ownerTimeZone.end(clearStoredValue: false)
        routineSnapshots.removeAll()
        sdkMatrixRetryRequiresSignIn = combined
        launchFailureOutcome = combined ? .retryLaunch : .sessionExpired
        stage = .recoveryRequired
    }

    /// Returns true when the fresh sign-in behind Try again needs the status sign-out
    /// confirmation first (an unsaved recovery key), so the screen can show it instead of
    /// silently doing nothing (AUTH-A3b review r1 P3-2).
    @discardableResult
    func retryFromStatus() async -> Bool {
        if !sdkMatrixRetryRequiresSignIn {
            let retryingRejectedBearer = rejectedCombinedBearer != nil
            await retryBootstrap()
            guard retryingRejectedBearer, sdkMatrixRetryRequiresSignIn else { return false }
        }
        guard !isBusy, !signOutInProgress, bootstrapTask == nil,
              signInRetryUntil.map({ Date() >= $0 }) ?? true else { return false }
        switch await signOutFromStatus(confirmedRecoverySaved: false) {
        case .signedOut: await signIn(); return false
        case .failed: return true
        case .interrupted: return false
        }
    }

    func retryBootstrap() async {
        guard !isBusy, !signOutInProgress, bootstrapTask == nil else { return }
        guard !sdkMatrixRetryRequiresSignIn else { return }
        lastLaunchAttemptAt = Date()
        await runBootstrap(retryingFrom: stage)
    }

    private func prepareRecoveryBootstrapRetry() async {
        LiveFlowLog.session(.blockedRetry, outcome: "started")
        if context?.runtime.ticket.usesCombinedGrant == true { _ = await matrixRenewal.joinIfRunning() }
        productTask?.cancel()
        productTask = nil
        clearAssistantLifecycle()
        assistantPlacementTask?.cancel()
        assistantPlacementTask = nil
        homeHoldTask?.cancel()
        homeHoldTask = nil
        roomMutationQueue.cancelAll()
        pendingRoomMutations = [:]
        // Detach the session and bump the creation generation before
        // `stop()` yields, so nothing that resumes meanwhile counts as current.
        cancelRetiredCaptureProbes(clearInFlight: true)
        let stoppingMatrix = liveMatrix
        liveMatrix = nil
        roomCreation.clear()
        if let stoppingMatrix { await stoppingMatrix.stop() }
        if let runtime = context?.runtime { await runtime.pause() }
        context = nil
        ownerTimeZone.end(clearStoredValue: false)
    }

    private func authenticationConfiguration() async throws -> (MASPublicClients, MASMetadata) {
        let clients = try self.clients ?? MASProduction.clients()
        self.clients = clients
        if let metadata {
            replayPendingOIDCRevocations()
            return (clients, metadata)
        }
        let metadata = try await MASProduction.metadata(using: transport)
        self.metadata = metadata
        replayPendingOIDCRevocations()
        return (clients, metadata)
    }

    private func replayDomainQuarantine(clients: MASPublicClients, metadata: MASMetadata) {
        #if DEBUG
        if authFixture != nil { return }
        #endif
        guard domainQuarantineReplayTask == nil,
              domainQuarantineRetryUntil.map({ Date() >= $0 }) ?? true else { return }
        let transport = transport
        domainQuarantineReplayTask = Task { @MainActor [weak self] in
            defer { self?.domainQuarantineReplayTask = nil }
            do {
                try await OIDCDomainKeychain.replayQuarantine(using: transport, clients: clients, metadata: metadata)
                self?.domainQuarantineRetryUntil = nil
            } catch let failure as MASHTTPFailure {
                if case let .rateLimited(seconds) = failure {
                    self?.domainQuarantineRetryUntil = Date().addingTimeInterval(Double(seconds))
                }
                LiveAuthDiagnostics.record(phase: "domain_quarantine_replay", error: failure)
            } catch {
                LiveAuthDiagnostics.record(phase: "domain_quarantine_replay", error: error)
            }
        }
    }

    private func requireCleanSignInNamespace() throws {
        try localSignOut?.requireReadyForExplicitSignIn()
        do { guard try sdkMatrixExchanges?.pending() == nil else { throw MatrixCustodyFailure.recoveryRequired } }
        catch { throw MatrixCustodyFailure.recoveryRequired }
        guard try !strandedArchive.requiresRecovery(allowRetainedRecovery: true) else {
            throw MatrixCustodyFailure.recoveryRequired
        }
    }

    private func signInReader(clients: MASPublicClients, metadata: MASMetadata) -> MatrixSessionReader {
        #if DEBUG
        if let authFixture { return authFixture.reader(clients, metadata) }
        #endif
        return MatrixSessionReader(clients: clients, metadata: metadata)
    }

    private func signInStores(generation: UUID, clients: MASPublicClients, metadata: MASMetadata)
        -> (MatrixSessionKeychain, OIDCDomainKeychain) {
        #if DEBUG
        if let authFixture { return authFixture.stores(generation, clients, metadata) }
        #endif
        return (MatrixSessionKeychain(generation: generation, clients: clients, metadata: metadata),
                OIDCDomainKeychain(generation: generation, clients: clients, metadata: metadata))
    }

    private func prepareMatrixRuntime(_ prepared: MatrixCustodyTicket, store: MatrixSessionKeychain,
                                      reader: MatrixSessionReader,
                                      onReadyWrite: @escaping () -> Void) async throws -> MatrixLiveRuntime {
        #if DEBUG
        if let authFixture { return try await authFixture.prepare(prepared, store, reader, onReadyWrite) }
        #endif
        return try await MatrixLiveRuntime.create(prepared: prepared, store: store, marker: marker,
                                                 recoveryStore: recovery, directories: MatrixStoreDirectory(),
                                                 reader: reader, onReadyWrite: onReadyWrite)
    }

    private func resumeMatrixRuntime(_ ticket: MatrixCustodyTicket, store: MatrixSessionKeychain,
                                     reader: MatrixSessionReader,
                                     recoveryOperations: MatrixRecoveryOperationGate = MatrixRecoveryOperationGate()
    ) async throws -> MatrixLiveRuntime {
        #if DEBUG
        if let authFixture { return try await authFixture.resume(ticket, store, reader, recoveryOperations) }
        #endif
        return try await MatrixLiveRuntime.resume(ticket: ticket, store: store, marker: marker,
                                                 recoveryStore: recovery, directories: MatrixStoreDirectory(),
                                                 reader: reader, recoveryOperations: recoveryOperations)
    }

    /// `entry`: the Welcome screen's chosen way in (`atum_entry`). Nil from
    /// every re-authentication path (sign in again, retry, domain sign-in).
    func signIn(entry: SignInEntry? = nil) async {
        guard case .signedOut = stage, !signOutInProgress, bootstrapTask == nil,
              signInRetryUntil.map({ Date() >= $0 }) ?? true else { return }
        if sdkMatrixLoginEnabled {
            await signInWithSDK(entry: entry)
            return
        }
        stage = .authorizingMatrix
        LiveAuthDiagnostics.clear()
        var failurePhase: StaticString = "matrix_preflight"
        let generation = UUID()
        var durableIdentityStarted = false
        var preparingMatrixGrant: OIDCRevocationGrant?
        var preparation: (store: MatrixSessionKeychain, ticket: MatrixCustodyTicket)?
        do {
            _ = try localSignOut?.resumePending()
            // An offline discovery must not hide local custody, including an
            // installation that appeared after the original launch inventory.
            try requireCleanSignInNamespace()
            failurePhase = "matrix_discovery"
            let (clients, metadata) = try await authenticationConfiguration()
            failurePhase = "matrix_preflight"
            try requireCleanSignInNamespace()
            let reader = signInReader(clients: clients, metadata: metadata)
            let signIn = try makeSignIn(clients: clients, metadata: metadata)
            failurePhase = "matrix_authorization"
            let matrix = try await signIn.matrix(deviceID: Self.newDeviceID(),
                                                 sessionReader: reader, entry: entry)
            preparingMatrixGrant = OIDCRevocationGrant(delivery: matrix.delivery)

            LiveAuthDiagnostics.recordSuccess(phase: "matrix_authorization")
            failurePhase = "matrix_preflight"
            try requireCleanSignInNamespace()
            stage = .preparingDevice
            failurePhase = "device_preparation"
            let installation = try marker.createForExplicitSignIn(generation: generation)
            durableIdentityStarted = true
            let (sessionStore, domainStore) = signInStores(generation: generation, clients: clients, metadata: metadata)
            let prepared = try sessionStore.prepare(device: matrix.device,
                                                    marker: marker,
                                                    requestStartedAt: matrix.delivery.requestStartedAt)
            preparation = (sessionStore, prepared)
            let runtime = try await prepareMatrixRuntime(prepared, store: sessionStore, reader: reader) {
                preparingMatrixGrant = nil
            }
            // 0.20 (E3): sign-in never prepares a recovery key. Old history
            // is opened later, only if the person chooses to, from Account.
            LiveFlowLog.session(.signInRecovery, outcome: "skipped")

            let current = Context(installation: installation,
                                  sessionStore: sessionStore,
                                  domainStore: domainStore,
                                  runtime: runtime,
                                  domainRefresh: nil)
            context = current
            stage = .authorizingDomain
            failurePhase = "domain_authorization"
            do {
                let domain = try await signIn.domain(matrix: runtime.ticket,
                                                     installation: installation,
                                                     store: domainStore) {
                    try self.requireCurrentDomainAuthorization(current)
                }
                try requireCurrentDomainAuthorization(current)
                let signedIn = Context(installation: installation,
                                       sessionStore: sessionStore,
                                       domainStore: domainStore,
                                       runtime: runtime,
                                       domainRefresh: domain.refresh)
                context = signedIn
                publishSignedIn(signedIn, betaFeatures: domain.betaFeatures)
                LiveReporting.shared.signInCompleted()
                LiveAuthDiagnostics.recordSuccess(phase: "domain_authorization")
            } catch {
                LiveAuthDiagnostics.record(phase: failurePhase, error: error)
                let notice = rememberRetryWindow(Self.domainNotice(error))
                if notice == .cancelled {
                    LiveReporting.shared.signInCancelled()
                } else {
                    LiveReporting.shared.signInFailed()
                }
                stage = .domainRequired(notice)
            }
        } catch {
            if let preparingMatrixGrant, let metadata, let oidcRevocations,
               preparation.map({ $0.store.stillOwnsUncommittedGrant($0.ticket, marker: marker) }) ?? true {
                await oidcRevocations.cleanUp(preparingMatrixGrant, metadata: metadata, using: transport)
            }
            LiveAuthDiagnostics.record(phase: failurePhase, error: error)
            let notice = rememberRetryWindow(Self.initialNotice(error) ?? .failed)
            if notice == .cancelled {
                LiveReporting.shared.signInCancelled()
            } else {
                LiveReporting.shared.signInFailed()
            }
            let needsRecovery = durableIdentityStarted ? nil : try? strandedArchive.requiresRecovery(allowRetainedRecovery: true)
            if durableIdentityStarted || needsRecovery == nil {
                launchFailureOutcome = .retryLaunch
                stage = .recoveryRequired
            } else if needsRecovery == true {
                launchFailureOutcome = .sessionExpired
                stage = .recoveryRequired
            } else {
                do {
                    try localSignOut?.requireReadyForExplicitSignIn()
                    enterSignedOut(notice)
                } catch {
                    launchFailureOutcome = .retryLaunch
                    stage = .unavailable
                }
            }
        }
    }

    private func signInWithSDK(entry: SignInEntry?) async {
        stage = .authorizingMatrix
        LiveAuthDiagnostics.clear()
        sdkMatrixRetryRequiresSignIn = false
        var phase: StaticString = "sdk_matrix_preflight"
        var custodyOwnsGrant = false
        var unadmittedInstallation: (installation: OIDCInstallation, reader: MatrixSessionReader)?
        sdkMatrixAdmissionInProgress = true
        defer {
            sdkMatrixAdmissionInProgress = false
            replayPendingOIDCRevocations()
        }
        do {
            #if DEBUG
            if let sdkMatrixLoginFixture {
                try await sdkMatrixLoginFixture { custodyOwnsGrant = true }
            }
            #endif
            _ = try localSignOut?.resumePending()
            try requireCleanSignInNamespace()
            let (_, metadata) = try await authenticationConfiguration()
            phase = "sdk_matrix_metadata"
            try await transport.requireMatrixOAuthMetadata(metadata)
            try Task.checkCancellation()
            phase = "sdk_matrix_preflight"
            let clients = try MASProduction.clients(combinedMatrixGrant: true)
            try requireCleanSignInNamespace()
            let reader = signInReader(clients: clients, metadata: metadata)
            try reader.requireAbsent()
            guard let oidcRevocations, let sdkMatrixExchanges else { throw MatrixCustodyFailure.storageUnavailable }
            let installation = try marker.createForExplicitSignIn(generation: UUID())
            unadmittedInstallation = (installation, reader)
            let (sessionStore, domainStore) = signInStores(generation: installation.generation,
                                                          clients: clients, metadata: metadata)
            let request = CombinedSDKAuthorization(deviceID: Self.newDeviceID(), clientID: clients.matrix,
                                                   entry: entry)
            phase = "sdk_matrix_authorization"
            let prepareGrant: MatrixLiveRuntime.CombinedGrantPreparation = { grant, verified, passphrase in
                phase = "sdk_matrix_account_binding"
                self.stage = .preparingDevice
                return try await sessionStore.prepareCombinedSDKGrant(grant, verified: verified, deviceID: request.deviceID,
                    passphrase: passphrase, marker: self.marker, using: self.transport)
            }
            func createRuntime() async throws -> (MatrixLiveRuntime, OIDCRestoredAccount, Bool) {
                try await MatrixLiveRuntime.createFromSDK(request: request, clients: clients, metadata: metadata,
                    transport: transport, presenter: makeMASPresenter(), installation: installation, store: sessionStore, marker: marker,
                    recoveryStore: recovery, directories: MatrixStoreDirectory(), reader: reader,
                    revocations: oidcRevocations, exchanges: sdkMatrixExchanges,
                    onCustodyOwnsGrant: { custodyOwnsGrant = true }, prepareGrant: prepareGrant)
            }
            let (runtime, account, betaFeatures): (MatrixLiveRuntime, OIDCRestoredAccount, Bool)
            #if DEBUG
            if let combinedSDKGrantFixture {
                let passphrase = try sessionStore.reserveSDKStore(marker: marker)
                let custody = MatrixSDKTokenCustody(journal: oidcRevocations, exchanges: sdkMatrixExchanges,
                    installation: installation, marker: marker, clients: clients, metadata: metadata)
                let (grant, verified) = try await combinedSDKGrantFixture(request, custody)
                let prepared = try await prepareGrant(grant, verified, passphrase)
                runtime = try await prepareMatrixRuntime(prepared.ticket, store: sessionStore, reader: reader) {
                    custodyOwnsGrant = true
                }
                account = prepared.account
                betaFeatures = prepared.betaFeatures
            } else {
                (runtime, account, betaFeatures) = try await createRuntime()
            }
            #else
            (runtime, account, betaFeatures) = try await createRuntime()
            #endif
            let signedIn = Context(installation: installation, sessionStore: sessionStore, domainStore: domainStore,
                                   runtime: runtime, domainRefresh: nil, combinedAccount: account)
            context = signedIn
            publishSignedIn(signedIn, betaFeatures: betaFeatures)
            LiveReporting.shared.signInCompleted()
            LiveAuthDiagnostics.recordSuccess(phase: "sdk_matrix_authorization")
        } catch {
            LiveAuthDiagnostics.record(phase: phase, error: error)
            let notice = rememberRetryWindow(Self.initialNotice(error) ?? .failed)
            if notice == .cancelled { LiveReporting.shared.signInCancelled() }
            else { LiveReporting.shared.signInFailed() }
            // Discovery and authorization can fail before custody owns a grant.
            // Only a clean namespace can return directly to Welcome.
            if !custodyOwnsGrant {
                do {
                    guard try sdkMatrixExchanges?.pending() == nil else {
                        throw MatrixCustodyFailure.recoveryRequired
                    }
                    if let unadmittedInstallation {
                        try unadmittedInstallation.reader.requireAbsent()
                        try marker.remove(unadmittedInstallation.installation)
                    }
                    try requireCleanSignInNamespace()
                    launchFailureOutcome = nil
                    enterSignedOut(notice)
                    return
                } catch {
                    LiveAuthDiagnostics.record(phase: "sdk_matrix_pre_custody_cleanup", error: error)
                }
            }
            if !custodyOwnsGrant {
                do { sdkMatrixRetryRequiresSignIn = try sdkMatrixExchanges?.pending() == nil }
                catch { sdkMatrixRetryRequiresSignIn = false }
            }
            launchFailureOutcome = .retryLaunch
            stage = .unavailable
        }
    }

    private func requireDomainInstallation(_ current: Context) throws {
        guard !signOutInProgress, context?.installation == current.installation,
              context?.runtime === current.runtime else { throw CancellationError() }
        guard try marker.load() == current.installation else {
            throw MatrixCustodyFailure.recoveryRequired
        }
    }

    private func requireCurrentDomainAuthorization(_ current: Context) throws {
        try requireDomainInstallation(current)
        try current.runtime.requireCurrent()
    }

    private func restoreMatrixForDomainAuthorization(_ current: Context, clients: MASPublicClients,
                                                     metadata: MASMetadata) async throws -> Context {
        try requireDomainInstallation(current)
        if !current.runtime.isPaused, (try? current.runtime.requireCurrent()) != nil { return current }

        let store = current.sessionStore
        try store.validateLocalTeardown(current.runtime.ticket, marker: marker)
        _ = try await store.refreshAccessToken(marker: marker, using: transport)
        try requireDomainInstallation(current)
        await current.runtime.pause()
        // The SDK's store lease can outlive pause, as in foreground renewal.
        try await Task.sleep(for: .milliseconds(MobileMatrixLeasePolicy.reopenDelayMilliseconds))
        try requireDomainInstallation(current)
        try store.validateLocalTeardown(current.runtime.ticket, marker: marker)
        let ticket = try store.resume(marker: marker)
        let reader = signInReader(clients: clients, metadata: metadata)
        let runtime = try await resumeMatrixRuntime(ticket, store: store, reader: reader,
                                                    recoveryOperations: current.runtime.recoveryOperations)
        do {
            try requireDomainInstallation(current)
            try runtime.requireCurrent()
        } catch {
            await runtime.pause()
            throw error
        }
        let restored = Context(installation: current.installation, sessionStore: store,
                               domainStore: current.domainStore, runtime: runtime, domainRefresh: nil)
        context = restored
        return restored
    }

    @discardableResult
    private func rememberRetryWindow(_ notice: LiveSignInNotice) -> LiveSignInNotice {
        if case let .rateLimited(seconds) = notice {
            signInRetryUntil = Date().addingTimeInterval(Double(seconds))
        }
        return notice
    }

    func continueDomainSignIn() async {
        guard case .domainRequired = stage, !signOutInProgress, let current = context,
              !current.runtime.ticket.usesCombinedGrant,
              signInRetryUntil.map({ Date() >= $0 }) ?? true else { return }
        stage = .authorizingDomain
        LiveAuthDiagnostics.clear()
        var phase: StaticString = "domain_discovery"
        do {
            let (clients, metadata) = try await authenticationConfiguration()
            phase = "domain_matrix_resume"
            let context = try await restoreMatrixForDomainAuthorization(current, clients: clients, metadata: metadata)
            phase = "domain_quarantine"
            try quarantineDomainUnlessBindingPending(context)
            try requireCurrentDomainAuthorization(context)
            phase = "domain_authorization"
            let signIn = try makeSignIn(clients: clients, metadata: metadata)
            let domain = try await signIn.domain(matrix: context.runtime.ticket,
                                                 installation: context.installation,
                                                 store: context.domainStore) {
                try self.requireCurrentDomainAuthorization(context)
            }
            try requireCurrentDomainAuthorization(context)
            let signedIn = Context(installation: context.installation,
                                   sessionStore: context.sessionStore,
                                   domainStore: context.domainStore,
                                   runtime: context.runtime,
                                   domainRefresh: domain.refresh)
            self.context = signedIn
            publishSignedIn(signedIn, betaFeatures: domain.betaFeatures)
            LiveReporting.shared.signInCompleted()
            LiveAuthDiagnostics.recordSuccess(phase: "domain_authorization")
        } catch {
            LiveAuthDiagnostics.record(phase: phase, error: error)
            let notice = rememberRetryWindow(Self.domainNotice(error))
            if notice == .cancelled {
                LiveReporting.shared.signInCancelled()
            } else {
                LiveReporting.shared.signInFailed()
            }
            stage = .domainRequired(notice)
        }
    }

    private func quarantineDomainUnlessBindingPending(_ current: Context) throws {
        let pending = try? current.domainStore.hasPendingBinding(matrix: current.runtime.ticket,
                                                                installation: current.installation)
        if pending != true {
            try current.domainStore.quarantineActiveGeneration(revocations: oidcRevocations)
        }
    }

    /// Drive's "Sign in again" (Drive's state line and a failed upload row):
    /// Drive's bearer is the account/domain grant, so when that grant is
    /// what needs signing in again it is repaired here first. Returns `true`
    /// only when OIDC domain reauthentication actually succeeded and issued a
    /// fresh domain client for this same installation; otherwise the Drive
    /// model does not requeue `.failed(.unauthenticated)` rows.
    func renewDriveAccountGrant() async -> Bool {
        guard domainRecoveryState == .reauthenticationRequired,
              let beforeInstallation = context?.installation else { return false }
        let beforeClient = domainClient
        await reauthenticateDomain()
        return context?.installation == beforeInstallation
            && domainRecoveryState == .available
            && domainClient != nil
            && domainClient !== beforeClient
    }

    /// Repairs only the independent account/domain grant while the Matrix
    /// session, rooms and drafts stay live. A refresh has already been tried
    /// before this action is offered. The unresolved record is preserved under
    /// the archive service, then the existing domain-only OIDC flow creates a
    /// new grant for this same installation.
    func reauthenticateDomain() async {
        guard case .signedIn = stage,
              domainRecoveryState == .reauthenticationRequired,
              !domainReauthenticationInProgress, !signOutInProgress,
              signInRetryUntil.map({ Date() >= $0 }) ?? true,
              let current = context, !current.runtime.ticket.usesCombinedGrant else { return }
        domainReauthenticationInProgress = true
        defer { domainReauthenticationInProgress = false }

        var phase: StaticString = "domain_quarantine"
        do {
            try requireCurrentDomainAuthorization(current)
            await (domainRefreshForClient ?? current.domainRefresh)?.stopRefreshForLocalTeardown()
            try requireCurrentDomainAuthorization(current)
            try quarantineDomainUnlessBindingPending(current)
            phase = "domain_discovery"
            let (clients, metadata) = try await authenticationConfiguration()
            try requireCurrentDomainAuthorization(current)
            phase = "domain_reauthorization"
            let signIn = try makeSignIn(clients: clients, metadata: metadata)
            let domain = try await signIn.domain(matrix: current.runtime.ticket,
                                                 installation: current.installation,
                                                 store: current.domainStore) {
                try self.requireCurrentDomainAuthorization(current)
            }
            try requireCurrentDomainAuthorization(current)
            let repaired = Context(installation: current.installation,
                                   sessionStore: current.sessionStore,
                                   domainStore: current.domainStore,
                                   runtime: current.runtime,
                                   domainRefresh: domain.refresh)
            context = repaired
            domainClient = makeDomainClient(refresh: domain.refresh, metadata: metadata)
            betaFeatureState.record(domain.betaFeatures)
            syncAppleSourcesAvailability()
            domainRecoveryState = .available
            LiveAuthDiagnostics.recordSuccess(phase: "domain_reauthorization")
            await refreshDomainReads()
            guard context?.installation == current.installation else { return }
            if let liveMatrix { acceptKnownInvites(liveMatrix.invites, session: liveMatrix) }
            await refreshCompanyWorkspace()
            await refreshAppBotPointers()
            await refreshAppShortcuts()
            startPendingAssistantLifecycleResume()
        } catch {
            LiveAuthDiagnostics.record(phase: phase, error: error)
            guard context?.installation == current.installation, !signOutInProgress else { return }
            rememberRetryWindow(Self.domainNotice(error))
            storeCommerce.reset()
            domainClient = nil
            domainRecoveryState = .reauthenticationRequired
        }
    }

    private var isBusy: Bool {
        switch stage {
        case .booting, .authorizingMatrix, .preparingDevice, .authorizingDomain:
            return true
        default:
            return false
        }
    }

    private func performBootstrap() async {
        LiveAuthDiagnostics.clear()
        defer { scheduleArchivedSDKExchangeRecovery() }
        do {
            if let receipt = try localSignOut?.resumePending() {
                LiveFlowLog.session(.continuity, outcome: "sign_out_local_resumed",
                                    code: receipt.purgePending ? "purge_pending" : "purged")
                // REQ-APPLE-INTEGRATIONS-01 (Sol R1 P1 #4).
                try appleSources.purge()
                if usesLiveAccountCleanup { try voiceNoteSendJournal.removeAll() }
                RetiredCaptureRoomStore.clearAll()
                CaptureOwnerCache.clear(defaults: captureDefaults)
                lockedCaptureOwner = nil
                retireCaptureWork()
                bindWidgetPublisher(nil)
                await shareIntake.clearAccount()
            }
            // A sign-out whose Apple purge failed or was interrupted finishes
            // it here, before any account can bind (Sol R1 P1 #4).
            try appleSources.resumePendingPurge()
            try localSignOut?.requireReadyForExplicitSignIn()
            let recoveryNeedsAction = await recoverPendingSDKExchange()
            replayPendingOIDCRevocations()
            if recoveryNeedsAction { return }
        } catch {
            LiveAuthDiagnostics.record(phase: "bootstrap_sign_out_resume", error: error)
            launchFailureOutcome = .retryLaunch
            stage = .unavailable
            return
        }
        var failurePhase: StaticString = "bootstrap_installation"
        var launchCustody: MatrixSessionKeychain?
        do {
            guard let installation = try marker.load() else {
                CaptureOwnerCache.clear(defaults: captureDefaults)
                lockedCaptureOwner = nil
                retireCaptureWork()
                bindWidgetPublisher(nil)
                await shareIntake.clearAccount()
                failurePhase = "bootstrap_empty_inventory"
                if try strandedArchive.requiresRecovery(allowRetainedRecovery: true) {
                    launchFailureOutcome = .sessionExpired
                    LiveFlowLog.session(.continuity, outcome: "launch_records_without_installation")
                    stage = .recoveryRequired
                } else {
                    launchFailureOutcome = nil
                    enterSignedOut(nil)
                }
                return
            }

            bindWidgetPublisher(installation.generation)
            failurePhase = "bootstrap_metadata"
            let (clients, metadata) = try await authenticationConfiguration()
            let reader = signInReader(clients: clients, metadata: metadata)
            failurePhase = "bootstrap_matrix_custody"
            let (sessionStore, domainStore) = signInStores(generation: installation.generation,
                                                          clients: clients, metadata: metadata)
            launchCustody = sessionStore
            failurePhase = "bootstrap_matrix_refresh"
            let recovery = rejectedCombinedBearer.flatMap { $0.installation == installation ? $0.recovery : nil }
            let ticket: MatrixCustodyTicket
            if let recovery {
                guard let recovered = try await sessionStore.resumeAfterBearerRejection(recovery, marker: marker,
                                                                                        using: transport) else {
                    fenceCaptureAccessForRevokedOrDeletedAccount()
                    sdkMatrixRetryRequiresSignIn = true
                    launchFailureOutcome = .retryLaunch
                    stage = .recoveryRequired
                    return
                }
                ticket = recovered
            } else {
                _ = try await sessionStore.refreshAccessToken(marker: marker, using: transport)
                failurePhase = "bootstrap_matrix_custody"
                ticket = try sessionStore.resume(marker: marker)
            }
            var combinedAccount: (account: OIDCRestoredAccount, betaFeatures: Bool)?
            if ticket.usesCombinedGrant {
                failurePhase = "sdk_matrix_account_binding"
                do {
                    combinedAccount = try await sessionStore.restoreCombinedAccount(matrix: ticket, marker: marker, using: transport)
                } catch MASHTTPFailure.authenticationRefused {
                    fenceCaptureAccessForRevokedOrDeletedAccount()
                    let rejected = MatrixBearerRejection(accessToken: ticket.session.accessToken)
                    rejectedCombinedBearer = (installation, recovery == nil ? .refresh(rejected) : .reuseSuccessor(rejected))
                    throw MASHTTPFailure.authenticationRefused
                }
            }
            failurePhase = "bootstrap_matrix_runtime"
            let runtime = try await resumeMatrixRuntime(ticket, store: sessionStore, reader: reader)
            resumeRecoveryJournal(session: ticket, sessionStore: sessionStore,
                                  installationID: installation.id)
            if let combinedAccount {
                let resumed = Context(installation: installation, sessionStore: sessionStore, domainStore: domainStore,
                    runtime: runtime, domainRefresh: nil, combinedAccount: combinedAccount.account)
                context = resumed
                publishSignedIn(resumed, betaFeatures: combinedAccount.betaFeatures)
                LiveAuthDiagnostics.recordSuccess()
                return
            }
            context = Context(installation: installation,
                              sessionStore: sessionStore,
                              domainStore: domainStore,
                              runtime: runtime,
                              domainRefresh: nil)
            var domainFailure: (any Error)?
            var restoredDomainRefresh: OIDCGrantRefresh?
            var restoredDomainAccount: OIDCRestoredAccount?
            do {
                failurePhase = "bootstrap_domain"
                let domain = try domainStore.resume(installation: marker)
                try domain.account.reconcile(matrix: runtime.ticket)
                restoredDomainRefresh = try OIDCGrantRefresh(resuming: domain)
                restoredDomainAccount = domain.account
                domainRecoveryState = .available
            } catch {
                domainFailure = error
                domainRecoveryState = MobileDomainRecoveryPolicy.state(for: error)
            }
            // The Matrix session must still be current; a failure here is a
            // launch failure (the outer catch).
            failurePhase = "bootstrap_runtime_recheck"
            try runtime.requireCurrent()
            let resumed = Context(installation: installation, sessionStore: sessionStore, domainStore: domainStore,
                                  runtime: runtime, domainRefresh: restoredDomainRefresh)
            if let domainFailure {
                LiveAuthDiagnostics.record(phase: "bootstrap_domain", error: domainFailure)
                // Chats always open. A definitive grant failure becomes one
                // inline Home action; discovery/storage failures remain quiet
                // retry states. No Matrix state is removed.
                LiveFlowLog.session(.continuity, outcome: "launch_without_account_service",
                                    code: LiveAuthDiagnostics.code(domainFailure))
                publishSignedIn(resumed)
            } else {
                publishSignedIn(resumed, restoredAccount: restoredDomainAccount)
                LiveAuthDiagnostics.recordSuccess()
            }
        } catch {
            LiveAuthDiagnostics.record(phase: failurePhase, error: error)
            // W4 E3: a custody that refuses (a spend journaled and never
            // finished) is an expired session, not a network problem: no
            // automatic retries and no "check your connection".
            let outcome = MobileSessionContinuityPolicy.outcome(
                for: .matrix(custody: launchCustody.map { custodyGrant($0) })
            )
            let combinedExpired = outcome == .sessionExpired
                && (try? launchCustody?.containsCombinedGrant(marker: marker)) == true
            if outcome == .sessionExpired {
                fenceCaptureAccessForRevokedOrDeletedAccount()
            }
            sdkMatrixRetryRequiresSignIn = combinedExpired
            launchFailureOutcome = combinedExpired ? .retryLaunch : outcome
            LiveFlowLog.session(.continuity,
                                outcome: outcome == .sessionExpired ? "launch_custody_refused" : "launch_retry_state",
                                code: LiveAuthDiagnostics.code(error))
            stage = .recoveryRequired
        }
    }

    /// A replay can recover custody for cleanup, but the temporary SDK
    /// client cannot make an interrupted installation ready. A known pair
    /// always wins over replay and goes through ordinary custody restore.
    private func recoverPendingSDKExchange() async -> Bool {
        guard let sdkMatrixExchanges else { return false }
        sdkMatrixAdmissionInProgress = true
        defer { sdkMatrixAdmissionInProgress = false }
        do {
            guard let pending = try sdkMatrixExchanges.pending() else { return false }
            guard let installation = try marker.load(), pending.belongs(to: installation), let oidcRevocations else {
                throw MatrixCustodyFailure.recoveryRequired
            }
            let hasStagedPair = try pending.requiresCleanupOnly
                ? sdkMatrixExchanges.hasStagedPair(for: pending, in: oidcRevocations)
                : oidcRevocations.containsSDKAttempt(pending.attemptID)
            if hasStagedPair {
                try sdkMatrixExchanges.clear(attemptID: pending.attemptID, installation: installation)
                return false
            }
            let (legacyClients, metadata) = try await authenticationConfiguration()
            let clients = pending.clientID == MASProduction.combinedMatrixClientID
                ? try MASProduction.clients(combinedMatrixGrant: true) : legacyClients
            let custody = MatrixSDKTokenCustody(journal: oidcRevocations, exchanges: sdkMatrixExchanges,
                installation: installation, marker: marker, clients: clients, metadata: metadata, attemptID: pending.attemptID)
            let outcome = try await recoverSDKExchange(pending, custody: custody, metadata: metadata)
            switch outcome {
            case .deferred:
                LiveFlowLog.session(.continuity, outcome: "sdk_oauth_recovery_deferred")
            case .unresolved:
                LiveFlowLog.session(.continuity, outcome: "sdk_oauth_recovery_unresolved")
            case .freshSignInRequired:
                sdkMatrixRetryRequiresSignIn = !pending.requiresCleanupOnly
                LiveFlowLog.session(.continuity, outcome: "sdk_oauth_invalid_grant_unconfirmed")
            case .signedIn:
                sdkMatrixRetryRequiresSignIn = true
                LiveFlowLog.session(.continuity, outcome: "sdk_oauth_recovered_for_revocation")
            case .stagedForCleanup:
                sdkMatrixRetryRequiresSignIn = true
                LiveFlowLog.session(.continuity, outcome: "sdk_oauth_staged_for_cleanup")
            }
        } catch {
            LiveAuthDiagnostics.record(phase: "sdk_matrix_exchange_recovery", error: error)
        }
        launchFailureOutcome = .retryLaunch
        stage = .unavailable
        return true
    }

    private func recoverSDKExchange(_ pending: MatrixSDKExchangeStore.Pending, custody: MatrixSDKTokenCustody,
                                    metadata: MASMetadata) async throws -> OAuthExchangeRecovery {
        #if DEBUG
        if let sdkMatrixRecoveryFixture { return try await sdkMatrixRecoveryFixture(pending, custody) }
        #endif
        try await transport.requireMatrixOAuthMetadata(metadata)
        do { return try await custody.recover(pending) }
        catch { throw MatrixSDKLoginFailure.exchange }
    }

    /// Older installations are cleanup work. Run their replay off the launch
    /// path so an offline or unresolved archive cannot block the next account.
    private func scheduleArchivedSDKExchangeRecovery() {
        guard archivedSDKRecoveryTask == nil, let sdkMatrixExchanges, let oidcRevocations else { return }
        let attempts: Set<UUID>
        do { attempts = try sdkMatrixExchanges.archivedAttempts() }
        catch {
            LiveAuthDiagnostics.record(phase: "sdk_matrix_archive_inventory", error: error)
            return
        }
        guard !attempts.isEmpty else { return }
        archivedSDKRecoveryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                archivedSDKRecoveryTask = nil
                replayPendingOIDCRevocations()
            }
            for attempt in attempts {
                do {
                    guard let record = try sdkMatrixExchanges.archived(attempt),
                          try !sdkMatrixExchanges.clearArchivedIfStaged(record, journal: oidcRevocations) else { continue }
                    let (_, metadata) = try await authenticationConfiguration()
                    let clients = try MASProduction.clients(combinedMatrixGrant: true)
                    let custody = MatrixSDKTokenCustody(journal: oidcRevocations, exchanges: sdkMatrixExchanges,
                                                        archived: record, clients: clients, metadata: metadata)
                    _ = try await recoverSDKExchange(record, custody: custody, metadata: metadata)
                } catch {
                    LiveAuthDiagnostics.record(phase: "sdk_matrix_archived_exchange_recovery", error: error)
                }
            }
        }
    }

    /// The phone-only recovery journal is optional since 0.20: a missing or
    /// unmatched record means only that old history needs the person's key.
    private func resumeRecoveryJournal(session: MatrixCustodyTicket,
                                       sessionStore: MatrixSessionKeychain,
                                       installationID: UUID? = nil) {
        do {
            let ticket = try recovery.resumeForExplicitReconciliation(session: session,
                                                                      sessionStore: sessionStore,
                                                                      marker: marker)
            _ = ticket
            holdsRecoveryKey = true
            if let installationID = installationID ?? context?.installation.id {
                recoveryKeySavedOnThisPhone = recoverySavedStore.isSaved(installationID: installationID)
            }
            LiveFlowLog.session(.recoveryJournal, outcome: "present")
        } catch {
            holdsRecoveryKey = false
            recoveryKeySavedOnThisPhone = false
            LiveFlowLog.session(.recoveryJournal, outcome: "unavailable_" + LiveAuthDiagnostics.code(error))
        }
    }

    private func makeSignIn(clients: MASPublicClients,
                            metadata: MASMetadata) throws -> OIDCSignIn {
        #if DEBUG
        if let authFixture { return authFixture.signIn(clients, metadata) }
        #endif
        return try makeMASPresenter()
            .signIn(clients: clients, metadata: metadata, transport: transport, revocations: oidcRevocations)
    }

    private func makeMASPresenter(flows: OIDCFlows = OIDCFlows()) throws -> MASWebAuthPresenter {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let anchor = scenes.first(where: { $0.activationState == .foregroundActive })?.keyWindow,
              anchor.isKeyWindow else { throw OIDCFailure.browserUnavailable }
        return MASWebAuthPresenter(anchor: anchor, flows: flows)
    }

    /// REL-DEL: the live deletion service for the signed-in account, or nil
    /// (no domain client yet) so Settings offers the email request instead.
    /// The fresh sign-in uses the client the bearer was issued to: the
    /// combined Matrix client, or the separate domain client.
    func accountDeletionService() -> AccountDeletionService? {
        guard case .signedIn = stage, let domainClient, let current = context else { return nil }
        let clientID: String
        if current.runtime.ticket.usesCombinedGrant {
            clientID = MASProduction.combinedMatrixClientID
        } else {
            guard let domain = (try? clients ?? MASProduction.clients())?.domain else { return nil }
            clientID = domain
        }
        let transport = transport, revocations = oidcRevocations, known = metadata
        return LiveAccountDeletionService(domain: domainClient) { [weak self] nonce in
            guard let self else { throw AccountDeletionReauthFailure.failed }
            let metadata: MASMetadata
            if let known { metadata = known } else {
                do { metadata = try await MASProduction.metadata(using: transport) }
                catch { throw AccountDeletionReauthFailure.failed }
            }
            let flows = OIDCFlows()
            let presenter: MASWebAuthPresenter
            do { presenter = try self.makeMASPresenter(flows: flows) }
            catch { throw AccountDeletionReauthFailure.failed }
            let reauth = AccountDeletionReauthentication(
                clientID: clientID, metadata: metadata, transport: transport, revocations: revocations, flows: flows
            ) { flow in
                do { return try await presenter.authorize(flow, ephemeral: true) }
                catch MASWebAuthFailure.cancelled { throw AccountDeletionReauthFailure.cancelled }
            }
            return try await reauth.proof(nonce: nonce)
        }
    }

    /// Keep the active admission and unresolved exchanges fenced while older
    /// installations release their completed cleanup handoffs to the drain.
    func reconcileSDKRevocations() throws {
        guard let oidcRevocations else { return }
        var unresolved = try sdkMatrixExchanges?.archivedAttempts() ?? []
        if let pending = try sdkMatrixExchanges?.pending() {
            unresolved.insert(pending.attemptID)
        }
        let admittingGeneration = sdkMatrixAdmissionInProgress ? try marker.load()?.generation : nil
        if sdkMatrixAdmissionInProgress && admittingGeneration == nil { return }
        try oidcRevocations.reconcileSDKGrants(excluding: unresolved, admittingGeneration: admittingGeneration)
    }

    private func replayPendingOIDCRevocations() {
        if let metadata, let clients {
            replayDomainQuarantine(clients: clients, metadata: metadata)
        }
        guard let oidcRevocations else { return }
        do { try reconcileSDKRevocations() }
        catch { LiveAuthDiagnostics.record(phase: "sdk_matrix_cleanup_reconcile", error: error) }
        do { try strandedArchive.collectRevocations(using: oidcRevocations) }
        catch { LiveAuthDiagnostics.record(phase: "revocation_archive_replay", error: error) }
        guard revocationReplayTask == nil else {
            if !oidcRevocations.requestFollowUpDrain() { revocationReplayRequested = true }
            return
        }
        do {
            guard try oidcRevocations.hasPendingRevocations() else { return }
        } catch {
            LiveAuthDiagnostics.record(phase: "revocation_journal", error: error)
            return
        }
        let transport = self.transport
        let cachedMetadata = metadata
        revocationReplayTask = Task { @MainActor [weak self] in
            defer {
                self?.revocationReplayTask = nil
                if self?.revocationReplayRequested == true {
                    self?.revocationReplayRequested = false
                    self?.replayPendingOIDCRevocations()
                }
            }
            do {
                let metadata: MASMetadata
                if let cachedMetadata { metadata = cachedMetadata }
                else { metadata = try await MASProduction.metadata(using: transport) }
                await oidcRevocations.drain(using: transport, metadata: metadata)
            } catch {
                LiveAuthDiagnostics.record(phase: "revocation_discovery", error: error)
            }
        }
    }

    private func publishSignedIn(_ current: Context, betaFeatures: Bool? = nil,
                                 restoredAccount: OIDCRestoredAccount? = nil,
                                 clearingCaptureFence: Bool = true) {
        rejectedCombinedBearer = nil
        personalChatRestoreSession.begin(installationID: current.installation.id)
        if appAccountInstallationID != current.installation.id {
            try? providerRoomStarts.activate(account: current.installation.id)
            invalidateAppAccount(nextInstallationID: current.installation.id)
        }
        activateDisplayScopes(current)
        let profile = nativeDisplay.profile.entry?.value
        let fallback = LiveAccountSummary(matrixUserID: current.runtime.ticket.session.userID,
                                          displayName: profile?.displayName, avatarURL: profile?.avatarURL)
        handleStore.bind(owner: fallback.matrixUserID)
        refreshPersonalContactsQuietly()
        ownerTimeZone.begin(accountID: fallback.matrixUserID)
        betaFeatureState.beginAccountScope(fallback.matrixUserID)
        if let betaFeatures { betaFeatureState.record(betaFeatures) }
        bindWidgetPublisher(current.installation.generation)
        widgetRouter.widgetSessionReady(WidgetSnapshot.generation(for: current.installation.generation))
        stage = .signedIn(fallback)
        syncAppleSourcesAvailability()
        if clearingCaptureFence {
            accountAccessFenced = false
        }
        rebindMobileWorkStore()
        syncCompanyWork(probeCapabilities: true)
        lockedCaptureOwner = nil
        launchFailureOutcome = nil
        renewalRetry = MobileSessionContinuityPolicy.RenewalRetry()
        #if DEBUG
        if authFixture != nil { return }
        #endif
        beginProduct(current, restoredAccount: restoredAccount)
        refreshDisplayProfile(current)
    }

    private func refreshDisplayProfile(_ current: Context) {
        let request = nativeDisplay.begin(.profile)
        Task { @MainActor [weak self] in
            let profile = await current.runtime.currentProfile().map {
                NativeDisplayProfile(displayName: $0.displayName, avatarURL: $0.avatarURL)
            }
            guard let self, !self.signOutInProgress,
                  self.context?.runtime === current.runtime,
                  self.context?.installation == current.installation,
                  case let .signedIn(existing) = self.stage,
                  existing.matrixUserID == current.runtime.ticket.session.userID else { return }
            let result: Result<NativeDisplayProfile, NativeDisplayRefresh.Condition> =
                profile.map(Result.success) ?? .failure(.failed)
            guard self.nativeDisplay.finishProfile(result, request: request), let profile else { return }
            self.stage = .signedIn(LiveAccountSummary(matrixUserID: existing.matrixUserID,
                                                      displayName: profile.displayName,
                                                      avatarURL: profile.avatarURL))
        }
    }

    /// Settings' inline name edit. The write is the SDK's own-profile call;
    /// the summary changes only after it succeeds, and only for the account
    /// and installation that asked.
    func saveProfileName(_ name: String) async -> AccountProfileSaveResult {
        // The editor already refused a name outside the desktop's rule; the
        // model checks again so no caller can write one (the desktop checks in
        // the window, at the native boundary and in the SDK host alike).
        guard AccountProfileName.validate(name) == .valid(name),
              let current = context, case let .signedIn(before) = stage else { return .failed }
        do {
            try await current.runtime.setOwnDisplayName(name)
        } catch {
            return .failed
        }
        guard context?.runtime === current.runtime, !signOutInProgress,
              context?.installation == current.installation,
              case let .signedIn(existing) = stage,
              existing.matrixUserID == before.matrixUserID else { return .failed }
        stage = .signedIn(LiveAccountSummary(matrixUserID: existing.matrixUserID,
                                             displayName: name,
                                             avatarURL: existing.avatarURL))
        nativeDisplay.replaceProfile(.init(displayName: name, avatarURL: existing.avatarURL))
        return .saved
    }

    /// Settings' inline photo change (nil removes the photo). Writes for an
    /// account run one after another on `profilePhotoLane`, across editors and
    /// reopened sheets: a slow upload finishes before a later removal starts,
    /// so the removal (or the later photo) is what the profile keeps. A write
    /// queued for an account that is no longer signed in here is dropped.
    func saveProfilePhoto(_ photo: AccountProfilePhoto?) async -> AccountProfileSaveResult {
        guard let current = context, case let .signedIn(before) = stage else { return .failed }
        let result = try? await profilePhotoLane.run(before.matrixUserID) { [weak self] in
            guard let self else { return AccountProfileSaveResult.failed }
            return await self.writeProfilePhoto(photo, current: current, before: before)
        }
        return result ?? .failed
    }

    private func writeProfilePhoto(_ photo: AccountProfilePhoto?, current: Context,
                                   before: LiveAccountSummary) async -> AccountProfileSaveResult {
        guard context?.runtime === current.runtime, !signOutInProgress,
              context?.installation == current.installation,
              case let .signedIn(queued) = stage, queued.matrixUserID == before.matrixUserID else { return .failed }
        let avatarURL: String?
        do {
            avatarURL = try await current.runtime.setOwnAvatar(mimeType: photo?.mimeType ?? "",
                                                                data: photo?.data)
        } catch {
            return .failed
        }
        guard context?.runtime === current.runtime, !signOutInProgress,
              context?.installation == current.installation,
              case let .signedIn(existing) = stage,
              existing.matrixUserID == before.matrixUserID else { return .failed }
        stage = .signedIn(LiveAccountSummary(matrixUserID: existing.matrixUserID,
                                             displayName: existing.displayName,
                                             avatarURL: avatarURL))
        nativeDisplay.replaceProfile(.init(displayName: existing.displayName, avatarURL: avatarURL))
        return .saved
    }

    private func invalidateAppAccount(nextInstallationID: UUID? = nil, preserveChatList: Bool = false) {
        if nextInstallationID == nil || appAccountInstallationID != nil {
            retireCaptureWork()
            captureController?.clearForAccountChange()
            captureRegistration = nil
            cachedPrimaryCaptureDestination = nil
            selectedCaptureAssistantUserID = nil
            aiConsentPromptRequested = false
            voiceCaptureSettings = nil
            captureStateRevision &+= 1
        }
        if nextInstallationID == nil || appAccountInstallationID != nil || nativeDisplay.generation != nil {
            retireDisplayScopes(clear: !preserveChatList, clearNative: true)
        }
        assistantRoster = MobileAssistantRoster()
        agentsRead.clear()
        retiredAssistantRoomIDs.removeAll()
        resetRetiredCaptureState()
        lastAuthoritativeHome = nil
        departedAssistantIDs.removeAll()
        rosterAccessWithdrawn = false
        stopAgentScreen()
        handleStore.bind(owner: nil)
        personalContacts.signOut()
        personalContactsClient = nil
        personalContactsStatus = .idle
        personalContactsAvailabilityConfirmed = false
        assistantReachabilityBinder.teardown()
        roomTurnStops.removeAll()
        cancelAppOnboarding()
        appCatalogRetryRefreshTask?.cancel()
        appCatalogRetryRefreshTask = nil
        providerNoticeRefresh?.cancel()
        providerNoticeRefresh = nil
        providerNoticeHistory.bind(account: nextInstallationID)
        appContentPage = nil
        appOnboardingReadyRoomID = nil
        appAccountGeneration &+= 1
        appBotPointers.removeAll()
        appBotCanonicalRoomCache.invalidateAll()
        lastCanonicalRoomListSignature.removeAll()
        appBotCatalogMemo.reset()
        appBotCatalogCache = nil
        chatInfoCache = nil
        appManageMemory.reset()
        appBotChatChips.beginAccount(appAccountGeneration, accountKey: nextInstallationID?.uuidString)
        appAccountInstallationID = nextInstallationID
        cancelScheduledDomainReads()
        liveMatrix?.stopObservingRoomLook()
        openRoomLook = .default
        roomLookWrites.removeAll()
        lookAssets.endAccountScope()
        clearChatMemoryAccountScope()
        appCatalogRefresh.begin()
        appWorkspaceReads.reset()
        appShortcuts.removeAll()
        appShortcutRefreshEpoch &+= 1
        officialAccountsRead.clear()
        officialAccountsCadence.activate(nil)
        resetFounderState()
        resetMobileWorkStore()
        workRelayPriorityStore.reset()
        resetCompanyWorkForSignOut()
    }

    private enum ProductReadResult<Value: Sendable>: Sendable {
        case success(Value)
        case failure(NativeRead<Value>.Condition)
    }

    private enum OfficialAccountsAttempt: Sendable {
        case completed(ProductReadResult<OfficialAccountsResponse>, retryAfterSeconds: Int64?)
        case abandoned
    }

    /// A new domain client (sign-in, renewal, recovery) gets its own phone
    /// approvals lifecycle; its first refresh retries owed revocations.
    private func rebindPhoneApprovals() {
        guard let domainClient, let owner = context?.runtime.ticket.session.userID,
              let model = PhoneApprovalLive.model(owner: owner, server: domainClient,
                                                  identity: { [weak self] in await self?.liveMatrix?.phoneApprovalIdentity() })
        else {
            phoneApprovals = nil
            return
        }
        model.onRegistrationChanged = { [weak self, weak model] changed in
            guard let self, let model, self.phoneApprovals === model else { return }
            self.rebindMobileWorkStore()
            if changed { self.handleCompanyWorkPhoneApprovalChanged() }
        }
        phoneApprovals = model
        Task { await model.refresh() }
    }

    /// A new client (sign-in, account switch) gets fresh stores; sign-out,
    /// deletion and every other client loss wipe the old ones. No read here.
    private func rebindGoogleStores() {
        retireGoogleStores()
        guard let domainClient, let owner = context?.runtime.ticket.session.userID else { return }
        let connection = GoogleConnectionStore(client: domainClient)
        connection.bindAccount(owner)
        let proposals = GoogleProposalsStore(client: domainClient)
        proposals.bindAccount(owner)
        googleConnectionStore = connection
        googleProposalsStore = proposals
    }

    private func rebindWorkRelayPriorityStore() {
        if let domainClient, context != nil {
            workRelayPriorityStore.bind(domainClient)
        } else {
            workRelayPriorityStore.reset()
        }
    }

    private func retireGoogleStores() {
        googleConnectionStore?.reset()
        googleProposalsStore?.reset()
        googleConnectionStore = nil
        googleProposalsStore = nil
    }

    private func resetMobileWorkStore() {
        mobileWorkBindGeneration &+= 1
        mobileWorkBindTask?.cancel()
        mobileWorkBindTask = nil
        mobileWorkBoundScope = nil
        mobileWorkStore.reset()
        workMobileSyncStore.reset()
    }

    /// The binding task owns discovery. An access change cancels the old
    /// probe before it can publish into the next account or online session.
    func syncMobileWorkAccess() {
        let offline = accountConnection == .offline
        mobileWorkStore.handleConnectivityChanged(isOffline: offline)
        workMobileSyncStore.handleConnectivityChanged(isOffline: offline)
        if betaFeatures && !offline {
            if mobileWorkBindTask == nil { rebindMobileWorkStore() }
        } else {
            resetMobileWorkStore()
        }
    }

    /// Only retain tunnel credentials while the personal Work tab is entitled.
    func syncWorkWebAccess(enabled: Bool) {
        guard enabled, betaFeatures, !signOutInProgress, !accountAccessFenced,
              case let .signedIn(account) = stage,
              let client = domainClient,
              let current = context,
              appAccountInstallationID == current.installation.id,
              account.matrixUserID == current.runtime.ticket.session.userID else {
            workMobileSyncStore.reset()
            return
        }
        workMobileSyncStore.bind(accountID: account.matrixUserID, platform: client)
        workMobileSyncStore.handleConnectivityChanged(isOffline: accountConnection == .offline)
    }

    /// An unenrolled phone may negotiate /me, but only an active registration
    /// supplies the device identity, Door client and Secure Enclave keys.
    private func rebindMobileWorkStore() {
        // Keep the setup page mounted while the first enrollment is running.
        // A bound signer must still be retired at the start of any mutation.
        if phoneApprovals?.busy == .settingUp, mobileWorkBoundScope?.phoneID == nil,
           mobileWorkStore.capabilities != nil { return }
        mobileWorkBindGeneration &+= 1
        mobileWorkBindTask?.cancel()
        mobileWorkBindTask = nil

        guard !signOutInProgress, !accountAccessFenced,
              case let .signedIn(account) = stage,
              let client = domainClient,
              let current = context,
              appAccountInstallationID == current.installation.id,
              account.matrixUserID == current.runtime.ticket.session.userID,
              phoneApprovals?.owner == account.matrixUserID, phoneApprovals?.busy == nil,
              let ownerAccount = try? boundAccount(current) else {
            mobileWorkBoundScope = nil
            mobileWorkStore.reset()
            return
        }

        let generation = mobileWorkBindGeneration
        let accountID = current.runtime.ticket.session.userID
        let installation = current.installation
        let ownerPrincipal = ownerAccount.principal

        if let bound = mobileWorkBoundScope,
           bound.clientID != ObjectIdentifier(client)
               || bound.accountID != accountID
               || bound.ownerPrincipal != ownerPrincipal {
            mobileWorkBoundScope = nil
            mobileWorkStore.reset()
        }

        mobileWorkBindTask = Task { @MainActor [weak self] in
            defer {
                if self?.mobileWorkBindGeneration == generation { self?.mobileWorkBindTask = nil }
            }
            let registration = await PhoneApprovalLive.registration(owner: accountID)
            guard let self,
                  !Task.isCancelled,
                  self.mobileWorkBindGeneration == generation,
                  !self.signOutInProgress, !self.accountAccessFenced,
                  case let .signedIn(active) = self.stage, active.matrixUserID == accountID,
                  self.appAccountInstallationID == installation.id,
                  self.domainClient === client,
                  self.context?.installation == installation,
                  self.context?.runtime.ticket.session.userID == accountID else {
                return
            }
            let vault = SecureEnclavePhoneKeyVault()
            if self.usesLiveAccountCleanup, self.mobileWorkStore.isKeyWipePending(for: accountID) {
                self.mobileWorkStore.retryPendingKeyWipe(owner: accountID, vault: vault)
                // The registration read above predates the key sweep.
                self.resetMobileWorkStore()
                return
            }
            guard self.betaFeatures, self.accountConnection != .offline else {
                self.resetMobileWorkStore()
                return
            }
            let phoneID = registration.flatMap { try? NativeID($0.deviceServiceId.uuidString.lowercased()) }
            guard registration == nil || (registration?.owner == accountID && phoneID != nil) else {
                self.resetMobileWorkStore()
                return
            }
            let nextScope = MobileWorkBoundScope(
                clientID: ObjectIdentifier(client),
                accountID: accountID,
                ownerPrincipal: ownerPrincipal,
                phoneID: phoneID,
                phoneEpoch: registration?.enrollmentEpoch,
                keyNamespace: registration?.namespace.value
            )
            let store = self.mobileWorkStore
            if self.mobileWorkBoundScope != nextScope {
                // A first enrollment for the same owner can upgrade the existing
                // discovery binding in place, keeping the selected Work tab.
                if self.mobileWorkBoundScope == nil || self.mobileWorkBoundScope?.phoneID != nil {
                    store.bindForDiscovery(accountID: accountID, ownerPrincipal: ownerPrincipal, platform: client)
                }
                self.mobileWorkBoundScope = nextScope
            }
            store.handleConnectivityChanged(isOffline: false)
            if store.capabilities == nil {
                await store.refreshCapabilities(account: ownerAccount)
            }
            guard !Task.isCancelled, self.mobileWorkBindGeneration == generation,
                  self.betaFeatures, self.accountConnection != .offline,
                  store.capabilities != nil, store.phoneID == nil,
                  let registration, let phoneID else { return }
            store.activateEnrolledPhone(phoneID: phoneID, phoneEpoch: registration.enrollmentEpoch,
                                        door: self.mobileWorkDoor, keys: vault.store(for: registration.namespace))
        }
    }

    private func makeDomainClient(refresh: OIDCGrantRefresh,
                                  metadata: MASMetadata) -> NativeDomainClient {
        domainRefreshForClient = refresh
        let tokenTransport = transport
        return NativeDomainClient(
            refresh: refresh,
            preflight: { [weak self] in
                guard self?.signOutInProgress == false else { throw CancellationError() }
                _ = try await MASProduction.metadata(using: tokenTransport)
                guard self?.signOutInProgress == false else { throw CancellationError() }
            },
            exchange: { request in
                try await tokenTransport.refresh(request, metadata: metadata)
            },
            onAuthenticationFailure: { [weak self] error in
                self?.domainAuthenticationFailed(error)
            }
        )
    }

    private func makeCombinedDomainClient(_ current: Context, forCleanup: Bool = false) -> NativeDomainClient {
        let installation = current.installation
        let sessionStore = current.sessionStore
        let generation = appAccountGeneration
        let isCurrent: @MainActor @Sendable () -> Bool = { [weak self] in
            guard let self, context?.installation == installation, appAccountGeneration == generation,
                  signOutInProgress == forCleanup else { return false }
            if forCleanup { return true }
            if case .signedIn = stage { return true }
            return false
        }
        let refresh: @MainActor @Sendable (MatrixBearerRejection) async throws -> String = { [weak self] rejected in
            guard let self, isCurrent() else { throw CancellationError() }
            let assertion = LiveBackgroundAssertion(name: "atum.matrix-renewal")
            defer {
                assertion.end()
                // The journal can commit even if the resource request was cancelled.
                if isCurrent(), let matrix = liveMatrix,
                   sessionStore.hasReadyCombinedSuccessor(to: matrix.runtime.ticket, marker: marker) {
                    wakeSessionKeepAlive()
                }
            }
            return try await sessionStore.refreshAccessToken(marker: marker, rejecting: rejected, using: transport) {
                guard isCurrent() else { throw CancellationError() }
            }
        }
        // An expired bearer (the phone slept past its 300 s lifetime) waits
        // for a keep-alive renewal already in progress, bounded so a renewal
        // can never hold domain reads hostage, then takes the same journaled
        // rejected-bearer path as a 401 (a stored successor is reused, never
        // spent twice). The client coalesces the herd onto one call of this.
        let renewExpired: @MainActor @Sendable (MatrixBearerRejection) async throws -> String = { [weak self] expired in
            guard let self, isCurrent() else { throw CancellationError() }
            if matrixRenewal.isRunning {
                let joined = await MobileBoundedWait.run(atMost: .seconds(8)) { [weak self] in
                    _ = await self?.matrixRenewal.joinIfRunning()
                }
                LiveFlowLog.authHerd(outcome: joined ? "joined_keep_alive" : "keep_alive_wait_timeout", callers: 1)
            }
            return try await refresh(expired)
        }
        return NativeDomainClient(combinedStore: sessionStore, marker: marker, isCurrent: isCurrent,
                                  refreshRejectedBearer: forCleanup ? nil : refresh,
                                  renewExpiredBearer: forCleanup ? nil : renewExpired,
                                  onExpiredBearerRenewal: { [weak self] callers, failure in
            guard !forCleanup, isCurrent() else { return }
            self?.expiredBearerRenewalSettled(callers: callers, failure: failure)
        },
                                  onBearerRejection: { [weak self] recovery, error in
            guard let self, !forCleanup, isCurrent(), !(error is CancellationError) else { return }
            rejectedCombinedBearer = (installation, recovery)
            domainAuthenticationFailed(error)
        }, onAuthenticationFailure: { [weak self] error in
            guard !forCleanup, isCurrent() else { return }
            self?.domainAuthenticationFailed(error)
        })
    }

    /// A status screen can have a verified bound grant before the product
    /// client exists. Use its current bearer for device cleanup without
    /// starting a refresh or publishing a product client.
    private func makePhoneApprovalCleanupClient(_ current: Context) -> NativeDomainClient? {
        if current.runtime.ticket.usesCombinedGrant {
            guard domainRecoveryState != .reauthenticationRequired else { return nil }
            return makeCombinedDomainClient(current, forCleanup: true)
        }
        do {
            let resume = try current.domainStore.resume(installation: marker)
            try resume.account.reconcile(matrix: current.runtime.ticket)
            let refresh = try OIDCGrantRefresh(resuming: resume)
            guard refresh.storedAccessTokenWithoutRefresh(now: Date(), minimumValidity: 0) != nil else { return nil }
            return NativeDomainClient(refresh: refresh, preflight: { throw CancellationError() },
                                      exchange: { _ in throw CancellationError() })
        } catch {
            return nil
        }
    }

    /// One line per shared renewal: how many domain requests met the expired
    /// bearer together. A success re-reads whatever failed before it.
    private func expiredBearerRenewalSettled(callers: Int, failure: (any Error)?) {
        if let failure {
            LiveFlowLog.authHerd(outcome: "renewal_failed", callers: callers,
                                 code: LiveAuthDiagnostics.code(failure))
        } else {
            LiveFlowLog.authHerd(outcome: "renewal_shared", callers: callers)
            retryDomainReadsAfterAuthRecovery(reason: "bearer_renewed")
        }
    }

    /// Reads that failed while the grant was being renewed (or unavailable)
    /// run again once it recovers, so a transient failure never leaves the
    /// roster stale (and voice-capture recovery stuck on "checking") until
    /// the next launch.
    private func retryDomainReadsAfterAuthRecovery(reason: String) {
        guard case .signedIn = stage, !signOutInProgress, domainReread.trigger() else { return }
        scheduleDomainReread(reason: reason)
    }

    /// A read succeeded (or failed) for a runtime a renewal has since
    /// replaced: its response is not published to the new runtime (guards
    /// kept) and the reads run once more instead (Sol R1 P1, 1.0.19).
    private func domainReadSuperseded(_ current: Context, client: NativeDomainClient, stage readStage: String) {
        let decision = MobileDomainReadPublication.decide(
            sameInstallation: context?.installation == current.installation,
            sameRuntime: context?.runtime === current.runtime,
            sameClient: domainClient === client,
            signingOut: signOutInProgress
        )
        guard decision == .rereadAfterRuntimeSwap, case .signedIn = stage else { return }
        LiveFlowLog.authHerd(outcome: "read_superseded_by_runtime_swap", callers: 0, code: readStage)
        if domainReread.request() { scheduleDomainReread(reason: "runtime_swap") }
    }

    /// Waits for a refresh already in progress, then runs the foreground read
    /// set once. A request stays pending until a reread actually starts.
    private func scheduleDomainReread(reason: String) {
        LiveFlowLog.authHerd(outcome: "reread_scheduled", callers: 0, code: reason)
        let installation = context?.installation
        Task { @MainActor [weak self] in
            var waits = 0
            while let self, self.isRefreshingProduct || self.isRefreshingDomainOnForeground, waits < 60 {
                try? await Task.sleep(for: .milliseconds(500))
                waits += 1
            }
            guard let self else { return }
            guard case .signedIn = self.stage, !self.signOutInProgress,
                  self.context?.installation == installation else {
                if self.context?.installation != installation { self.domainReread.reset() }
                else { _ = self.domainReread.start(busy: true) }
                return
            }
            guard self.domainReread.start(busy: self.isRefreshingProduct || self.isRefreshingDomainOnForeground) else {
                LiveFlowLog.authHerd(outcome: "reread_left_pending", callers: 0, code: reason)
                return
            }
            await self.refreshDomainOnForeground()
            LiveFlowLog.authHerd(outcome: "reread_finished", callers: 0,
                                 code: "agents_" + Self.readConditionCode(self.agentsRead.condition))
        }
    }

    nonisolated static func readConditionCode(_ condition: NativeRead<AgentsResponse>.Condition) -> String {
        switch condition {
        case .loading: "loading"
        case .fresh: "fresh"
        case .offline: "offline"
        case .failed: "failed"
        case .unavailable: "unavailable"
        }
    }

    private func domainAuthenticationFailed(_ error: any Error) {
        guard case .signedIn = stage else { return }
        let state = MobileDomainRecoveryPolicy.state(for: error)
        if state != .reauthenticationRequired, !(error is CancellationError) {
            domainReread.markFailed()
        }
        let combined = context?.runtime.ticket.usesCombinedGrant == true
        if state == .reauthenticationRequired || (combined && rejectedCombinedBearer != nil) {
            if state == .reauthenticationRequired { withdrawRosterDisplay() }
            storeCommerce.reset()
            domainClient = nil
            domainRecoveryState = state
            if state == .reauthenticationRequired {
                drive.requireReauthentication()
            }
            if combined {
                // A resource refusal can be retried with a successor. A
                // refused MAS refresh leaves a definitive spending journal.
                sdkMatrixRetryRequiresSignIn = (error as? OIDCRefreshFailure)?.refusesGrant == true
                    || context.map { custodyGrant($0.sessionStore) == .refused } == true
                invalidateAppAccount(preserveChatList: state != .reauthenticationRequired)
                launchFailureOutcome = .retryLaunch
                stage = .recoveryRequired
            }
        }
        LiveAuthDiagnostics.record(
            phase: state == .reauthenticationRequired
                ? "domain_refresh_reauthentication"
                : "domain_refresh_unavailable",
            error: error
        )
    }

    private func readBetaFeatures(using client: NativeDomainClient, account: OIDCRestoredAccount) {
        Task { @MainActor [weak self] in
            guard let self, self.domainClient === client, !self.signOutInProgress else { return }
            await self.betaFeatureState.refresh {
                let me = try await client.me(for: account)
                guard self.domainClient === client, !self.signOutInProgress else { throw CancellationError() }
                return me.betaFeatures
            }
            self.syncAppleSourcesAvailability()
        }
    }

    /// Pull-to-refresh and foreground return may repair discovery, a locked
    /// Keychain, or another temporary local failure. A definitive interrupted
    /// spend is never retried silently; Home keeps the one sign-in action.
    private func restoreDomainAccessSilently() async {
        guard domainClient == nil, !signOutInProgress,
              domainRecoveryState != .reauthenticationRequired,
              let current = context,
              !current.runtime.ticket.usesCombinedGrant,
              let clients else { return }
        do {
            let metadata: MASMetadata
            if let existing = self.metadata {
                metadata = existing
            } else {
                metadata = try await MASProduction.metadata(using: transport)
                self.metadata = metadata
            }
            let finished = try await current.domainStore.finishPendingBinding(
                matrix: current.runtime.ticket, installation: current.installation,
                using: transport, revocations: oidcRevocations
            ) {
                try self.requireCurrentDomainAuthorization(current)
            }
            let resume = try current.domainStore.resume(installation: marker)
            try resume.account.reconcile(matrix: current.runtime.ticket)
            let refresh = try OIDCGrantRefresh(resuming: resume)
            guard context?.runtime === current.runtime, !signOutInProgress else { return }
            let client = makeDomainClient(refresh: refresh, metadata: metadata)
            domainClient = client
            if let finished { betaFeatureState.record(finished.betaFeatures); syncAppleSourcesAvailability() }
            else { readBetaFeatures(using: client, account: resume.account) }
            domainRecoveryState = .available
            LiveFlowLog.session(.continuity, outcome: "account_service_restored_silently")
        } catch {
            guard context?.installation == current.installation else { return }
            domainRecoveryState = MobileDomainRecoveryPolicy.state(for: error)
            LiveAuthDiagnostics.record(
                phase: self.metadata == nil ? "domain_discovery_retry" : "domain_resume_retry",
                error: error
            )
        }
    }

    private func beginProduct(_ current: Context, restoredAccount: OIDCRestoredAccount?) {
        beginCompanyAccountScope(current.runtime.ticket.session.userID)
        let avatarThumbnailScope = MatrixAvatarThumbnailCache.shared.beginAccountScope(
            sessionGeneration: current.runtime.ticket.generation
        )
        productTask?.cancel()
        productTask = nil
        assistantPlacementTask?.cancel()
        assistantPlacementTask = nil
        cancelAssistantLifecycle()
        assistantLifecycleCapability = nil
        homeHoldTask?.cancel()
        homeHoldTask = nil
        homeHoldExpired = false
        if let previous = liveMatrix {
            Task { @MainActor in await previous.stop() }
        }
        closeConversation()
        drafts = [:]
        unsentReplies.removeAll()
        for mediaDraft in mediaDrafts.values { mediaDraft.discardAll() }
        mediaDrafts = [:]
        localMediaDrafts = [:]
        matrixRecoverySnapshot = nil
        firstRunMarkerCoordinator?.reset()
        firstRunMarkerCoordinator = nil
        firstRunMarker = .unknown
        firstRunVerifiedRoomID = nil
        firstRunVerificationEpoch &+= 1
        agentsRead.clear()
        appsRead.clear()
        appWorkspaceReads.updateCatalog(nil)
        appShortcuts.removeAll()
        appShortcutRefreshEpoch &+= 1
        officialAccountsRead.clear()
        officialAccountsCadence.activate(nil)
        officialAccountsCadence.activate(.init(
            accountID: current.runtime.ticket.session.userID,
            generation: officialAccountsClientGeneration
        ))
        resetFounderState()
        storeCommerce.reset()
        storeCatalogRead.clear()
        walletRead.clear()
        routineSnapshots.removeAll()

        let store = LiveHiddenRoomStore(matrixUserID: current.runtime.ticket.session.userID)
        hiddenRoomStore = store
        hiddenRooms = store.load()
        botIdentityCache = botIdentityCacheStore.load(Self.botIdentityScope(current.runtime))
        assistantLifecycleStore = LiveAssistantLifecycleStore(
            matrixUserID: current.runtime.ticket.session.userID
        )
        lastLoggedRecoveryState = nil
        loggedAgentRoomChoices = [:]
        roomCreation.clear()
        didRefreshDomainOnForegroundEntry = false
        suppressedInvitationIDs = []
        invitationDeclinesAwaitingReplacement = []
        inviteDeclineRetryInviters = [:]
        pendingRoomMutations = [:]
        roomMutationQueue.cancelAll()
        roomPublicationRevision = 0

        let matrix = LiveMatrixSession(runtime: current.runtime, avatarThumbnailScope: avatarThumbnailScope,
                                       cachedRoster: cachedChatList)
        liveMatrix = matrix
        cancelScheduledDomainReads()
        observeInvites(on: matrix)
        installCaptureSession(matrix)
        homeHoldTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard let self, self.context?.installation == current.installation else { return }
            self.homeHoldExpired = true
        }
        beginRecoveryObservation(current: current, matrix: matrix)
        do {
            guard let metadata else {
                throw OIDCFailure.invalidConfiguration
            }
            if current.runtime.ticket.usesCombinedGrant {
                domainRefreshForClient = nil
                domainClient = makeCombinedDomainClient(current)
            } else {
                let refresh: OIDCGrantRefresh
                let account: OIDCRestoredAccount?
                if let established = current.domainRefresh {
                    refresh = established
                    account = restoredAccount
                } else {
                    let resume = try current.domainStore.resume(installation: marker)
                    try resume.account.reconcile(matrix: current.runtime.ticket)
                    refresh = try OIDCGrantRefresh(resuming: resume)
                    account = resume.account
                }
                let client = makeDomainClient(refresh: refresh, metadata: metadata)
                domainClient = client
                if let account { readBetaFeatures(using: client, account: account) }
            }
            domainRecoveryState = .available
        } catch {
            storeCommerce.reset()
            domainClient = nil
            domainRecoveryState = MobileDomainRecoveryPolicy.state(for: error)
            LiveAuthDiagnostics.record(
                phase: metadata == nil ? "domain_metadata_unavailable" : "domain_resume",
                error: error
            )
            if domainRecoveryState != .reauthenticationRequired { domainReread.markFailed() }
            agentsRead.fail(domainCondition(for: error, value: AgentsResponse.self))
            appsRead.fail(domainCondition(for: error, value: AppCatalogResponse.self))
            officialAccountsRead.fail(domainCondition(for: error,
                                                      value: OfficialAccountsResponse.self))
            storeCatalogRead.fail(domainCondition(for: error, value: StoreCatalogResponse.self))
            walletRead.fail(domainCondition(for: error, value: WalletResponse.self))
        }

        if driveSession?.generation != current.installation.generation {
            driveSession = nil
        }
        drive.configure(
            accountID: current.runtime.ticket.session.userID,
            installationGeneration: current.installation.generation,
            resume: { [weak self] in
                guard let self else { throw DriveFailure.offline }
                return try await self.driveAccess()
            },
            connect: { [weak self] in
                guard let self else { throw DriveFailure.offline }
                return try await self.driveAccess()
            }
        )

        productTask = Task { @MainActor [weak self] in
            guard let self,
                  self.context?.installation == current.installation else { return }
            await self.refreshProduct()
        }
        if let client = domainClient {
            assistantPlacementTask = Task { @MainActor [weak self] in
                await self?.placeAssistantInCloud(using: client, current: current)
            }
        }
        startSessionKeepAlive()
    }

    private func driveAccess() async throws -> LiveDriveAccess {
        guard let current = context, let metadata else {
            throw DriveFailure.serviceUnavailable(retryAfter: nil)
        }
        let account: OIDCRestoredAccount
        do {
            if let existing = driveSession, existing.generation == current.installation.generation {
                account = existing.account
            } else {
                account = try boundAccount(current)
            }
        } catch let failure as OIDCGrantFailure where failure == .storageUnavailable {
            return LiveDriveAccess(cache: nil, state: .serviceUnavailable)
        } catch let failure as OIDCGrantFailure where failure == .refreshInterrupted && domainClient != nil {
            // A live account refresh may currently own the spend journal. Its controller
            // decides recovery; a simultaneous Drive access must not declare it stranded.
            return LiveDriveAccess(cache: nil, state: .serviceUnavailable)
        } catch {
            domainAuthenticationFailed(error)
            return LiveDriveAccess(cache: nil, state: .serviceUnavailable)
        }

        let session: LiveDriveSession
        if let existing = driveSession,
           existing.generation == current.installation.generation,
           existing.account == account {
            session = existing
        } else {
            let cache: DriveCache
            do {
                cache = try DriveCache.live(scope: DriveCacheScope(account: account))
            } catch {
                return LiveDriveAccess(cache: nil, state: .storageUnavailable)
            }
            let store = OIDCDriveKeychain(
                generation: current.installation.generation,
                account: account,
                metadata: metadata
            )
            let created = LiveDriveSession(
                generation: current.installation.generation,
                account: account,
                cache: cache,
                store: store
            )
            driveSession = created
            try? await cache.trim()
            guard context?.installation == current.installation,
                  driveSession === created else {
                return LiveDriveAccess(cache: cache, state: .serviceUnavailable)
            }
            session = created
        }

        // Upgrade cleanup: withdraw the old Drive-only chain before using the account grant.
        // Retry a locked Keychain on the next access; never resume or refresh this grant.
        if !session.legacyGrantCleaned {
            do {
                let record = try session.store.withdraw()
                session.legacyGrantCleaned = true
                if let record {
                    let tokenTransport = transport
                    Task { try? await tokenTransport.revokeDrive(record, metadata: metadata) }
                }
            } catch {
                return LiveDriveAccess(cache: session.cache, state: .storageUnavailable)
            }
        }
        guard let domainClient else {
            let state: LiveDriveAccessState = domainRecoveryState == .reauthenticationRequired
                ? .reauthenticationRequired
                : .serviceUnavailable
            return LiveDriveAccess(cache: session.cache, state: state)
        }
        if session.domainClient !== domainClient {
            session.client = nil
            session.domainClient = domainClient
        }
        if let client = session.client {
            return LiveDriveAccess(cache: session.cache, state: .active(client))
        }
        if let flight = session.activationFlight { return await flight.value }
        let task = Task<LiveDriveAccess, Never> { @MainActor [weak self, weak session] in
            guard let self, let session else {
                return LiveDriveAccess(cache: nil, state: .serviceUnavailable)
            }
            return await self.activateDriveSession(
                session,
                current: current,
                domainClient: domainClient
            )
        }
        session.activationFlight = task
        let result = await task.value
        if driveSession === session { session.activationFlight = nil }
        return result
    }

    private func activateDriveSession(_ session: LiveDriveSession,
                                      current: Context,
                                      domainClient: NativeDomainClient) async -> LiveDriveAccess {
        let account: DriveAccount
        do { account = try await domainClient.driveAccount() }
        catch let failure as NativeDomainClientFailure {
            switch failure {
            case .transportUnavailable:
                return LiveDriveAccess(cache: session.cache, state: .offline)
            case .cancelled:
                return LiveDriveAccess(cache: session.cache, state: .serviceUnavailable)
            case .authenticationRefused:
                return LiveDriveAccess(
                    cache: session.cache,
                    state: domainRecoveryState == .reauthenticationRequired ? .reauthenticationRequired : .serviceUnavailable
                )
            case let .http(http) where http.response.error == .unauthenticated:
                return LiveDriveAccess(
                    cache: session.cache,
                    state: domainRecoveryState == .reauthenticationRequired ? .reauthenticationRequired : .serviceUnavailable
                )
            case let .http(http) where http.response.error == .denied:
                return LiveDriveAccess(cache: session.cache, state: .denied)
            case let .http(http) where http.response.error == .rateLimited:
                return LiveDriveAccess(cache: session.cache, state: .rateLimited)
            default:
                return LiveDriveAccess(
                    cache: session.cache,
                    state: domainRecoveryState == .reauthenticationRequired ? .reauthenticationRequired : .serviceUnavailable
                )
            }
        } catch {
            return LiveDriveAccess(
                cache: session.cache,
                state: domainRecoveryState == .reauthenticationRequired ? .reauthenticationRequired : .serviceUnavailable
            )
        }
        guard driveSession === session,
              context?.installation == current.installation else {
            return LiveDriveAccess(cache: session.cache, state: .serviceUnavailable)
        }
        switch account.state {
        case .provisioning:
            return LiveDriveAccess(cache: session.cache, state: .provisioning)
        case .active:
            do {
                let client = try DriveClient(serverURL: account.serverURL, domainClient: domainClient)
                session.client = client
                return LiveDriveAccess(cache: session.cache, state: .active(client))
            } catch {
                return LiveDriveAccess(cache: session.cache, state: .serviceUnavailable)
            }
        case .suspended, .deleting, .deleted:
            return LiveDriveAccess(cache: session.cache, state: .denied)
        }
    }

    private func withdrawDrive(_ current: Context, reason: DriveExitReason) async {
        let memoized = driveSession
        driveSession = nil
        memoized?.activationFlight?.cancel()
        await drive.withdraw(reason: reason)
        DriveCache.wipeAll()
        guard let metadata else {
            try? OIDCDriveKeychain.forceWithdraw(generation: current.installation.generation)
            return
        }
        if let memoized, memoized.generation == current.installation.generation {
            guard let record = try? memoized.store.withdraw() else {
                try? OIDCDriveKeychain.forceWithdraw(generation: current.installation.generation)
                return
            }
            let tokenTransport = transport
            Task { try? await tokenTransport.revokeDrive(record, metadata: metadata) }
            return
        }
        guard let account = try? boundAccount(current) else {
            try? OIDCDriveKeychain.forceWithdraw(generation: current.installation.generation)
            return
        }
        let store = OIDCDriveKeychain(
            generation: current.installation.generation,
            account: account,
            metadata: metadata
        )
        guard let record = try? store.withdraw() else {
            try? OIDCDriveKeychain.forceWithdraw(generation: current.installation.generation)
            return
        }
        let tokenTransport = transport
        Task { try? await tokenTransport.revokeDrive(record, metadata: metadata) }
    }

    private func withdrawContextlessDrive(reason: DriveExitReason) async {
        let memoized = driveSession
        driveSession = nil
        memoized?.activationFlight?.cancel()
        await drive.withdraw(reason: reason)
        DriveCache.wipeAll()
        guard let installation = try? marker.load() else { return }
        guard let clients, let metadata else {
            try? OIDCDriveKeychain.forceWithdraw(generation: installation.generation)
            return
        }
        if let memoized, memoized.generation == installation.generation {
            guard let record = try? memoized.store.withdraw() else {
                try? OIDCDriveKeychain.forceWithdraw(generation: installation.generation)
                return
            }
            let tokenTransport = transport
            Task { try? await tokenTransport.revokeDrive(record, metadata: metadata) }
            return
        }
        let domainStore = OIDCDomainKeychain(
            generation: installation.generation,
            clients: clients,
            metadata: metadata
        )
        guard let account = try? domainStore.resume(installation: marker).account else {
            try? OIDCDriveKeychain.forceWithdraw(generation: installation.generation)
            return
        }
        let store = OIDCDriveKeychain(
            generation: installation.generation,
            account: account,
            metadata: metadata
        )
        guard let record = try? store.withdraw() else {
            try? OIDCDriveKeychain.forceWithdraw(generation: installation.generation)
            return
        }
        let tokenTransport = transport
        Task { try? await tokenTransport.revokeDrive(record, metadata: metadata) }
    }

    /// Owner decision 2026-10-19: every new account's assistant is placed in
    /// the cloud at sign-up. The sentence shown on the sign-in screen is the
    /// consent, so here the phone reads the active disclosure version and
    /// reports it once on `POST /assistant` (the desktop's readCloudDisclosure
    /// Version/ensureDomainAssistant contract, including the empty-body retry
    /// for a Shell that predates the versioned body). It runs alongside the
    /// first domain reads and never blocks them: a failure only means this
    /// account behaves as before and the next sign-in tries again. Only a
    /// default assistant that still answers locally is ever enrolled.
    private func placeAssistantInCloud(using client: NativeDomainClient, current: Context) async {
        let version = await client.cloudDisclosureVersion()
        guard !Task.isCancelled, context?.installation == current.installation else { return }
        do {
            try await client.ensureAssistant(disclosureVersion: version,
                                             timeZone: TimeZone.autoupdatingCurrent.identifier)
            LiveFlowLog.session(.cloudPlacement,
                                outcome: version == nil ? "mac_first" : "requested")
        } catch {
            LiveFlowLog.session(.cloudPlacement, outcome: "failed",
                                code: LiveAuthDiagnostics.code(error))
        }
    }

    private func refreshRecoveryState() async {
        guard let current = context else { return }
        do {
            let snapshot = try await current.runtime.recoverySnapshot()
            guard context?.runtime === current.runtime, let liveMatrix else { return }
            receiveRecoverySnapshot(snapshot, matrix: liveMatrix)
            refreshLocalRecoveryKeyState(current)
        } catch {
            guard context?.runtime === current.runtime else { return }
            LiveAuthDiagnostics.record(phase: "recovery_state_refresh", error: error)
        }
    }

    private func beginRecoveryObservation(current: Context, matrix: LiveMatrixSession) {
        current.runtime.observeRecovery { [weak self, weak matrix] snapshot in
            guard let self, let matrix, self.liveMatrix === matrix else { return }
            self.receiveRecoverySnapshot(snapshot, matrix: matrix)
            self.refreshLocalRecoveryKeyState(current)
        }
    }

    private func receiveRecoverySnapshot(_ snapshot: MatrixLiveRecoverySnapshot,
                                         matrix: LiveMatrixSession) {
        guard liveMatrix === matrix else { return }
        matrixRecoverySnapshot = snapshot
        if lastLoggedRecoveryState != snapshot.logCode {
            lastLoggedRecoveryState = snapshot.logCode
            LiveFlowLog.recovery(.trustState, outcome: snapshot.logCode, code: snapshot.logCode)
        }
    }

    private func refreshLocalRecoveryKeyState(_ current: Context) {
        do {
            holdsRecoveryKey = try recovery.currentInput(
                session: current.runtime.ticket, sessionStore: current.sessionStore, marker: marker
            ) != nil
            recoveryKeySavedOnThisPhone = holdsRecoveryKey
                && recoverySavedStore.isSaved(installationID: current.installation.id)
        } catch {
            holdsRecoveryKey = false
            recoveryKeySavedOnThisPhone = false
        }
    }

    /// Server-authored names for the owner's agents (`/agents`) and catalog
    /// bots (`/apps`), keyed by Matrix user ID.
    var knownAgentAndBotNames: [String: String] {
        var names = [String: String]()
        for app in appsRead.value?.apps ?? [] {
            if let bot = app.bot {
                names[bot.userID.rawValue] = app.name.localized(locale: appLanguage,
                                                                fallback: app.app)
            }
        }
        for agent in agentsRead.value?.agents ?? [] {
            if let user = agent.matrixUser?.rawValue { names[user] = agent.displayName }
        }
        return names
    }

    private var knownAgentAndBotUserIDs: Set<String> {
        Set(knownAgentAndBotNames.keys).union(catalogBotUserIDs)
    }

    private var catalogBotUserIDs: Set<String> {
        LiveRosterRows.catalogBotUserIDs(appsRead.value?.apps ?? [])
    }

    private func botUserID(for room: LiveMatrixRoomRow) -> String? {
        LiveRosterRows.botUserID(for: room, catalogBotUserIDs: catalogBotUserIDs)
    }

    /// The bot's one chat in desktop's order (`LiveRosterRows.botChatChoice`).
    private func botChatChoice(forBot bot: String, appID: String) -> MobileAppBotChatChoice? {
        guard let liveMatrix else { return nil }
        return LiveRosterRows.botChatChoice(forBot: bot, appID: appID, rooms: liveMatrix.rooms,
                                            invites: liveMatrix.invites, pointers: appBotPointers,
                                            catalogBotUserIDs: catalogBotUserIDs)
    }

    /// The chat an app row opens, with the pointer read again first.
    private func botChatToOpen(forAppRow rowID: String) async -> MobileAppBotChatChoice? {
        let appID = String(rowID.dropFirst("app:".count))
        guard let bot = appsRead.value?.apps.first(where: { $0.appID.rawValue == appID })?.bot?.userID.rawValue
        else { return nil }
        await refreshAppBotPointer(appID: appID, botUserID: bot)
        let choice = botChatChoice(forBot: bot, appID: appID)
        LiveFlowLog.botRoom(.pointer, outcome: (appBotPointers[appID] == nil ? "missing_" : "present_")
                                + (choice?.reason.rawValue ?? "no_choice"), roomID: appBotPointers[appID])
        return choice
    }

    /// Reads every catalog bot's pointer from the SDK's cached account data.
    private func refreshAppBotPointers() async {
        for app in appsRead.value?.apps ?? [] {
            guard let bot = app.bot?.userID.rawValue else { continue }
            await refreshAppBotPointer(appID: app.appID.rawValue, botUserID: bot)
        }
    }

    private func refreshAppBotPointer(appID: String, botUserID: String) async {
        guard let current = context else { return }
        let pointer = await current.runtime.appBotPointerRoomID(appID: appID, botUserID: botUserID)
        guard context?.runtime === current.runtime, appBotPointers[appID] != pointer else { return }
        appBotPointers[appID] = pointer
        appBotCanonicalRoomCache.invalidateAll()
    }

    /// Reads every explicit app-shortcut preference that can produce a phone
    /// row (catalog bots) from the current
    /// SDK's synchronized account-data store. That read is a cache, not a
    /// network request, and a nil result before this session has completed
    /// its initial sync is a cache miss rather than proof of absence: until
    /// both readiness gates pass, every candidate stays `unknown` and no read
    /// is attempted. There is no custom-event observer in the pinned SDK, so
    /// this runs with the existing product/foreground/session-ready refresh
    /// and the first-sync completion callback. A wrong runtime/account
    /// generation drops late results; a failed or malformed read stays
    /// `unknown` and the row fails closed.
    private func refreshAppShortcuts() async {
        guard case .signedIn = stage,
              let current = context,
              let matrix = liveMatrix,
              let catalog = appsRead.value else {
            appShortcutRefreshEpoch &+= 1
            appShortcuts.removeAll()
            return
        }
        let generation = appAccountGeneration
        let candidateIDs = catalog.apps.filter { $0.bot != nil }.map(\.appID)
        appShortcutRefreshEpoch &+= 1
        let refreshEpoch = appShortcutRefreshEpoch
        let canReadCachedAccountData = FirstRunMarkerReadiness.canRead(
            sessionReady: matrix.isReady,
            completedInitialSync: matrix.hasCompletedInitialSync
        )
        let next = await MobileAppShortcutRefreshPolicy.states(
            existing: appShortcuts,
            candidates: candidateIDs,
            canReadCachedAccountData: canReadCachedAccountData,
            read: { appID in
                await current.runtime.appShortcutState(
                    appID: appID.rawValue,
                    canReadCachedAccountData: canReadCachedAccountData
                )
            },
            isCurrent: {
                guard case .signedIn = stage else { return false }
                return context?.runtime === current.runtime
                    && liveMatrix === matrix
                    && appAccountGeneration == generation
                    && appShortcutRefreshEpoch == refreshEpoch
                    && FirstRunMarkerReadiness.canRead(
                        sessionReady: matrix.isReady,
                        completedInitialSync: matrix.hasCompletedInitialSync
                    )
            }
        )
        guard let next, appShortcutRefreshEpoch == refreshEpoch else { return }
        // Per app: a candidate the pass could not read keeps its last value.
        let candidateSet = Set(candidateIDs)
        var merged = appShortcuts.filter { candidateSet.contains($0.key) }
        for appID in candidateIDs {
            if let state = next[appID] { merged[appID] = state }
        }
        if merged != appShortcuts { appShortcuts = merged }
    }

    // MARK: Founder chat

    /// Applies the last good official-accounts answer. A different named
    /// Founder invalidates every binding from the previous one; a failed read
    /// keeps the last good answer and is never treated as "no Founder".
    private func applyFounderRead() {
        let founder = founderUserID
        guard founder != founderBoundUserID else { return }
        founderBoundUserID = founder
        founderRoomID = nil
        founderDraftOpen.reset()
        founderDraftAvailable = false
        founderAvatarURL = nil
        founderChatMarker = .unknown
        founderUnrecordedRoomID = nil
    }

    private func resetFounderState() {
        founderRoomID = nil
        founderDraftOpen.reset()
        founderDraftAvailable = false
        founderAvatarURL = nil
        founderBoundUserID = nil
        founderChatMarker = .unknown
        founderUnrecordedRoomID = nil
    }

    /// The person's explicit Contact us. It opens a usable chat or replaces a
    /// record whose chat was left. It is the only path that may create after a
    /// record exists, and it uses the same canonical recipe and fences.
    func contactFounder() async -> String? {
        if founderEnsureInFlight {
            let deadline = Date().addingTimeInterval(6)
            while founderEnsureInFlight, Date() < deadline {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard !founderEnsureInFlight else { return founderRoomID }
        }
        founderEnsureInFlight = true
        defer { founderEnsureInFlight = false }

        guard case .signedIn = stage,
              let current = context,
              let matrix = liveMatrix,
              let founder = founderUserID,
              founder != current.runtime.ticket.session.userID,
              FirstRunMarkerReadiness.canRead(sessionReady: matrix.isReady,
                                              completedInitialSync: matrix.hasCompletedInitialSync) else {
            return nil
        }
        let generation = appAccountGeneration
        let marker = await current.runtime.founderChatMarker(canReadCachedAccountData: true)
        guard founderContextCurrent(current, matrix, generation) else { return nil }
        founderChatMarker = marker

        if case .absent = marker, let pending = founderUnrecordedRoomID {
            if await retryPendingFounderMarker(pending, founder: founder, current: current,
                                               matrix: matrix, generation: generation) {
                return pending
            }
            return nil
        }

        let usability = await founderMarkerRoomUsability(marker, founder: founder, current: current)
        guard founderContextCurrent(current, matrix, generation) else { return nil }
        switch MobileFounderPolicy.explicitAction(
            founder: founder,
            marker: marker,
            ownUserID: current.runtime.ticket.session.userID,
            sessionReady: matrix.isReady,
            completedInitialSync: matrix.hasCompletedInitialSync,
            existingRoomUsability: usability
        ) {
        case let .bindExisting(roomID):
            bindFounderRoom(roomID, founder: founder, current: current, matrix: matrix,
                            generation: generation)
            return roomID
        case .createReplacement:
            guard let roomID = await establishFounderRoom(founder: founder, current: current,
                                                          matrix: matrix, generation: generation) else {
                return nil
            }
            bindFounderRoom(roomID, founder: founder, current: current, matrix: matrix,
                            generation: generation)
            return roomID
        case .unavailable, .founderMode, .wait:
            return nil
        }
    }

    /// Reads the canonical account marker and binds a chat that already exists. It never
/** Preserve user-visible identity, state and recovery behavior across connection changes. */
    /// the server's default it only offers the roster's local draft. Called on the existing
    /// sign-in/foreground/session-ready refreshes and on first-sync completion; never from a
    /// background ticker.
    private func refreshFounderChat() async {
        guard !founderEnsureInFlight else { return }
        founderEnsureInFlight = true
        defer { founderEnsureInFlight = false }
        await performFounderEnsure()
    }

    private func performFounderEnsure() async {
        guard case .signedIn = stage,
              let current = context,
              let matrix = liveMatrix,
              let founder = founderUserID,
              founder != current.runtime.ticket.session.userID,
              FirstRunMarkerReadiness.canRead(sessionReady: matrix.isReady,
                                              completedInitialSync: matrix.hasCompletedInitialSync) else {
            return
        }
        let generation = appAccountGeneration
        let marker = await current.runtime.founderChatMarker(canReadCachedAccountData: true)
        guard founderContextCurrent(current, matrix, generation) else { return }
        founderChatMarker = marker

        if case .absent = marker, let pending = founderUnrecordedRoomID {
            _ = await retryPendingFounderMarker(pending, founder: founder, current: current,
                                                matrix: matrix, generation: generation)
            return
        }

        let usability = await founderMarkerRoomUsability(marker, founder: founder, current: current)
        guard founderContextCurrent(current, matrix, generation) else { return }
        founderDraftAvailable = false
        switch MobileFounderPolicy.autoAction(
            founder: founder,
            roster: officialAccountsRead.value?.founderRoster,
            marker: marker,
            ownUserID: current.runtime.ticket.session.userID,
            sessionReady: matrix.isReady,
            completedInitialSync: matrix.hasCompletedInitialSync,
            existingRoomUsability: usability
        ) {
        case let .bindExisting(roomID):
            bindFounderRoom(roomID, founder: founder, current: current, matrix: matrix,
                            generation: generation)
        case .draft:
            // The roster's local draft row; nothing exists on the server yet.
            founderRoomID = nil
            founderAvatarURL = nil
            founderDraftAvailable = true
        case .decline, .suppressed, .unavailable, .founderMode:
            founderRoomID = nil
            founderAvatarURL = nil
            founderDraftAvailable = false
        case .wait:
            // Unknown/pre-sync never creates and never replaces the last good
            // binding established by an earlier completed read.
            break
        }
    }

    /// A room created before its account marker could be written. The marker
    /// write is retried on the next readiness callback; no second room is made.
    private func retryPendingFounderMarker(_ roomID: String, founder: String,
                                           current: Context, matrix: LiveMatrixSession,
                                           generation: UInt64) async -> Bool {
        do {
            try await current.runtime.writeFounderChatMarker(
                founder: founder, roomID: roomID,
                atMilliseconds: Int64(Date().timeIntervalSince1970 * 1_000)
            )
            guard founderContextCurrent(current, matrix, generation) else { return false }
            founderUnrecordedRoomID = nil
            founderChatMarker = .present(founder: founder, roomID: roomID)
            bindFounderRoom(roomID, founder: founder, current: current, matrix: matrix,
                            generation: generation)
            return true
        } catch {
            guard founderContextCurrent(current, matrix, generation) else { return false }
            bindFounderRoom(roomID, founder: founder, current: current, matrix: matrix,
                            generation: generation)
            LiveFlowLog.creation(.founder, outcome: "marker_refused", code: "account_data")
            return false
        }
    }

    private enum FounderRoomPortFailure: Error { case stale }

    /// The one adapter from the package-testable establishment state machine
    /// to this account's current SDK runtime and phone-hidden-room ledger.
    @MainActor
    private final class FounderRoomRuntimePort: MobileFounderPolicy.FounderRoomPort {
        unowned let owner: LiveAppModel
        let current: Context
        let matrix: LiveMatrixSession
        let generation: UInt64

        init(owner: LiveAppModel, current: Context, matrix: LiveMatrixSession,
             generation: UInt64) {
            self.owner = owner
            self.current = current
            self.matrix = matrix
            self.generation = generation
        }

        private var isCurrent: Bool {
            owner.founderContextCurrent(current, matrix, generation)
        }

        func serverMarker(anchorRoomID: String?) async -> MobileFounderPolicy.ChatMarker {
            var anchors = [String]()
            if let anchorRoomID { anchors.append(anchorRoomID) }
            if let recorded = owner.founderChatMarker.readableRoomID { anchors.append(recorded) }
            anchors.append(contentsOf: matrix.rooms.map(\.roomID))
            var seen = Set<String>()
            for roomID in anchors where seen.insert(roomID).inserted {
                let marker = await current.runtime.fetchFounderChatMarker(roomID: roomID)
                guard isCurrent else { return .unknown }
                if marker != .unknown { return marker }
            }
            return .unknown
        }

        func roomUsability(roomID: String, founder: String) async
            -> MobileFounderPolicy.RoomUsability {
            let value = await current.runtime.founderRoomUsability(roomID: roomID,
                                                                   founder: founder)
            return isCurrent ? value : .unknown
        }

        func adoptableRoomID(founder: String, ownUserID: String) async -> String? {
            let candidateRoomIDs = matrix.rooms
                .filter {
                    $0.memberCount <= 2
                        && ($0.memberUserIDs.isEmpty || $0.memberUserIDs.contains(founder))
                }
                .map(\.roomID)
            let roomID = await current.runtime.adoptableFounderRoom(
                founder: founder, ownUserID: ownUserID,
                candidateRoomIDs: candidateRoomIDs
            )
            return isCurrent ? roomID : nil
        }

        func createRoom(founder: String) async throws -> String {
            guard isCurrent else { throw FounderRoomPortFailure.stale }
            let roomID = try await current.runtime.createFounderChat(founder: founder)
            guard isCurrent else { throw FounderRoomPortFailure.stale }
            return roomID
        }

        func writeMarker(founder: String, roomID: String) async throws {
            guard isCurrent else { throw FounderRoomPortFailure.stale }
            try await current.runtime.writeFounderChatMarker(
                founder: founder, roomID: roomID,
                atMilliseconds: Int64(Date().timeIntervalSince1970 * 1_000)
            )
            guard isCurrent else { throw FounderRoomPortFailure.stale }
        }

        func rememberDirect(founder: String, roomID: String) async {
            guard isCurrent else { return }
            await matrix.rememberFounderDirect(roomID: roomID, founderUserID: founder)
        }

        func ownMessageState(roomID: String, ownUserID: String) async
            -> MobileFounderPolicy.OwnMessageState {
            _ = await owner.waitForFounderRoom(roomID, matrix: matrix, current: current,
                                               generation: generation)
            guard isCurrent,
                  let room = matrix.rooms.first(where: { $0.roomID == roomID }) else {
                return .unknown
            }
            if room.latestText == nil, room.latestPreviewContent == .none {
                return .absent
            }
            if room.latestSenderID == ownUserID {
                return .present
            }
            return .unknown
        }

        func leaveAndForget(roomID: String) async -> Bool {
            guard isCurrent else { return false }
            return await matrix.leaveAndForgetFounderRoom(roomID: roomID)
        }

        func hide(roomID: String) {
            guard isCurrent else { return }
            owner.hideFounderRaceLoser(roomID, matrix: matrix)
        }
    }

    /// Desktop's authoritative ensure recipe, executed through the fakeable
    /// port above. The server marker is read before any create and again after
    /// the write; only a proved message-free created loser is left+forgotten.
    private func establishFounderRoom(founder: String, current: Context,
                                      matrix: LiveMatrixSession, generation: UInt64) async -> String? {
        let port = FounderRoomRuntimePort(owner: self, current: current,
                                          matrix: matrix, generation: generation)
        let result = await MobileFounderPolicy.establishRoom(
            founder: founder,
            ownUserID: current.runtime.ticket.session.userID,
            port: port
        )
        guard founderContextCurrent(current, matrix, generation) else { return nil }
        switch result {
        case let .ready(roomID):
            founderUnrecordedRoomID = nil
            founderChatMarker = .present(founder: founder, roomID: roomID)
            _ = await waitForFounderRoom(roomID, matrix: matrix, current: current,
                                         generation: generation)
            return roomID
        case let .unrecorded(roomID):
            LiveFlowLog.creation(.founder, outcome: "marker_refused", code: "account_data")
            founderUnrecordedRoomID = roomID
            founderChatMarker = .present(founder: founder, roomID: roomID)
            _ = await waitForFounderRoom(roomID, matrix: matrix, current: current,
                                         generation: generation)
            return roomID
        case .failed:
            LiveFlowLog.creation(.founder, outcome: "room_refused", code: "matrix")
            return nil
        case .declined:
            founderRoomID = nil
            founderAvatarURL = nil
            return nil
        case .wait:
            return nil
        }
    }

    private func hideFounderRaceLoser(_ roomID: String, matrix: LiveMatrixSession) {
        let latest = matrix.rooms.first(where: { $0.roomID == roomID })?.latestTimestamp
        let now = UInt64(max(0, Date().timeIntervalSince1970 * 1_000))
        hiddenRooms.hide(roomID: roomID, latestTimestamp: latest, nowMillis: now)
        hiddenRoomStore?.save(hiddenRooms)
        discardRoomDrafts(roomID)
        if conversation?.roomID == roomID { closeConversation() }
        LiveFlowLog.creation(.founder, outcome: "race_loser_hidden", code: "message_state")
    }

    private func waitForFounderRoom(_ roomID: String, matrix: LiveMatrixSession,
                                    current: Context, generation: UInt64) async -> Bool {
        await matrix.waitForRoomUpdate(
            timeout: .seconds(5),
            stillCurrent: { [weak self, weak matrix] in
                guard let self, let matrix else { return false }
                return self.founderContextCurrent(current, matrix, generation)
            },
            match: { [weak matrix] in
                matrix?.rooms.contains(where: { $0.roomID == roomID }) == true ? true : nil
            }
        ) ?? false
    }

    private func founderMarkerRoomUsability(_ marker: MobileFounderPolicy.ChatMarker,
                                            founder: String, current: Context)
        async -> MobileFounderPolicy.RoomUsability {
        guard let roomID = marker.readableRoomID else { return .unusable }
        return await current.runtime.founderRoomUsability(roomID: roomID, founder: founder)
    }

    private func bindFounderRoom(_ roomID: String, founder: String, current: Context,
                                 matrix: LiveMatrixSession, generation: UInt64) {
        guard founderContextCurrent(current, matrix, generation) else { return }
        founderRoomID = roomID
        founderDraftAvailable = false
        founderAvatarURL = matrix.rooms.first(where: { $0.roomID == roomID })?.avatarURL
        founderBoundUserID = founder
        if founderChatMarker.readableRoomID != roomID
            || founderChatMarker.readableFounder != founder {
            founderChatMarker = .present(founder: founder, roomID: roomID)
        }
        guard matrix.rooms.contains(where: { $0.roomID == roomID }) else { return }
        Task { @MainActor [weak self, weak matrix] in
            guard let self, let matrix else { return }
            let members = await matrix.members(roomID: roomID)
            guard self.liveMatrix === matrix,
                  self.context?.runtime === current.runtime,
                  self.appAccountGeneration == generation,
                  self.founderRoomID == roomID else { return }
            if let avatar = members?.first(where: { $0.userID == founder })?.avatarURL {
                self.founderAvatarURL = avatar
            }
        }
    }

    private func founderContextCurrent(_ current: Context, _ matrix: LiveMatrixSession,
                                       _ generation: UInt64) -> Bool {
        guard case .signedIn = stage else { return false }
        return context?.runtime === current.runtime
            && liveMatrix === matrix
            && appAccountGeneration == generation
            && FirstRunMarkerReadiness.canRead(sessionReady: matrix.isReady,
                                              completedInitialSync: matrix.hasCompletedInitialSync)
    }

    /// A room publication can arrive after the marker read. Re-bind from the
    /// marker already observed; never perform a new account-data or network
    /// read from this callback.
    private func reconcileFounderBindingFromKnownMarker() {
        guard case .signedIn = stage, let matrix = liveMatrix,
              let founder = founderUserID else { return }
        guard founderChatMarker.readableFounder == founder,
              let roomID = founderChatMarker.readableRoomID else {
            if founderChatMarker.hasRecord {
                founderRoomID = nil
                founderAvatarURL = nil
            }
            return
        }
        if matrix.rooms.contains(where: { $0.roomID == roomID }) {
            if founderRoomID != roomID {
                founderRoomID = roomID
                founderAvatarURL = nil
            }
        } else if founderRoomID == roomID {
            founderRoomID = nil
            founderAvatarURL = nil
        }
    }

    private func refreshMatrix() async {
        if await matrixRenewal.joinIfRunning() { return }
        guard let liveMatrix, let current = context else { return }
        let now = Date()
        if current.sessionStore.hasReadyCombinedSuccessor(to: current.runtime.ticket, marker: marker, now: now) {
            await renewMatrixRuntime(current: current, session: liveMatrix, now: now,
                                     rebuildStoredOnly: true, reason: "refresh_rebuild")
            return
        }
        if MobileMatrixSessionKeepAlivePolicy.needsRefresh(expiresAt: current.runtime.ticket.session.expiresAt,
                                                            now: now) {
            await renewMatrixRuntime(current: current, session: liveMatrix, now: now, reason: "refresh")
            return
        }
        if liveMatrix.error == .currentSessionInvalid {
            // W4 E3: the session no longer matches custody. Rebuild it on
            // custody's grant without leaving the product; a refresh token is
            // spent only when that grant is inside the renewal lead, as the
            // old lock screen's "Thử lại" (launch) spent only on expiry. The
            // result is logged after the attempt.
            await renewMatrixRuntime(current: current, session: liveMatrix, now: now,
                                     reason: "session_invalid_rebuild")
        } else if liveMatrix.error != nil {
            await liveMatrix.restartAfterFailedSync()
        } else {
            await liveMatrix.start()
        }
    }

    /// One renewal attempt: its result and, for a failure, the closed
    /// failure class (`LiveAuthDiagnostics.code`).
    private struct RenewalAttempt {
        let result: MobileSessionContinuityPolicy.RenewalResult
        var code: String?
    }

    /// Rebuild the SDK client over the same encrypted stores and verified
    /// device keys, on custody's grant when it already outlives what the
    /// caller needs, otherwise after rotating the grant (W4 E3:
    /// `MobileSessionContinuityPolicy.renewalGrant`, decided before the
    /// working session is touched). The suspended session's display snapshot
    /// is presentation only and cannot authorize a send. An account-service
    /// failure never fails the renewal (as at launch). Nothing in custody is
    /// removed or overwritten.
    private func replaceMatrixRuntimeAfterRefresh(current: Context,
                                                  session: LiveMatrixSession,
                                                  rebuildStoredOnly: Bool) async -> RenewalAttempt {
        guard let clients, let metadata else {
            return RenewalAttempt(result: .failed, code: "metadata_missing")
        }

        // Custody first: a spend that completed but was never installed (a
        // failure after the spend), or a session that only needs rebuilding,
        // resumes custody's grant and spends nothing. A refusing custody
        // leaves the working session alone and stops automatic renewals.
        let grant = MobileSessionContinuityPolicy.renewalGrant(
            custody: custodyGrant(current.sessionStore), now: Date(),
            requiredLifetimeSeconds: MobileMatrixSessionKeepAlivePolicy.refreshLeadSeconds,
            rebuildStoredOnly: rebuildStoredOnly
        )
        switch grant {
        case .stop: return RenewalAttempt(result: .custodyRefused, code: "custody_refused")
        case .retryLater: return RenewalAttempt(result: .failed, code: "custody_unreadable")
        case .resumeStored, .spend: break
        }

        // Refresh custody before taking down the working client. A proven
        // pre-dispatch failure leaves its ticket current and the client live.
        // `self.metadata` is already validated for this installation; skip the
        // redundant serial `MASProduction.metadata` HTTP round-trip on renewal.
        do {
            guard self.liveMatrix === session, context?.runtime === current.runtime, !signOutInProgress else {
                return RenewalAttempt(result: .superseded)
            }
            if grant == .spend {
                _ = try await current.sessionStore.refreshAccessToken(marker: marker,
                    minimumValidity: MobileMatrixSessionKeepAlivePolicy.refreshLeadSeconds, using: transport)
            }
        } catch {
            guard self.liveMatrix === session,
                  context?.installation == current.installation else { return RenewalAttempt(result: .superseded) }
            if MobileMatrixSessionKeepAlivePolicy.isExpired(expiresAt: current.runtime.ticket.session.expiresAt, now: Date()) {
                detachConversationForReplacement()
                _ = await session.suspendForRuntimeReplacement(retaining: .offline)
                await current.runtime.pause()
            }
            let result: MobileSessionContinuityPolicy.RenewalResult
            let refreshFailure = error as? OIDCRefreshFailure
            if refreshFailure?.refusesGrant == true { withdrawRosterDisplay() }
            if custodyGrant(current.sessionStore) == .refused { result = .custodyRefused }
            else if error is MASHTTPFailure || (refreshFailure?.dispatch == .notSent && refreshFailure?.stage == .token) {
                result = .unreachable
            }
            else { result = .failed }
            return RenewalAttempt(result: result, code: LiveAuthDiagnostics.code(error))
        }
        guard self.liveMatrix === session,
              context?.installation == current.installation else { return RenewalAttempt(result: .superseded) }

        // The open chat keeps its rows and draft; sends tapped now wait in
        // its store and go out once it reattaches to the new session.
        // Same-account token renewal preserves `nativeDisplay`,
        // `chatListSnapshotScope`, and `assistantProjections` so warm icons
        // and cached display metadata never blank out during token rotation.
        flushChatListSnapshot()
        detachConversationForReplacement()
        _ = await session.suspendForRuntimeReplacement()
        await current.runtime.pause()
        guard self.liveMatrix === session,
              context?.installation == current.installation else { return RenewalAttempt(result: .superseded) }

        // The candidate SDK's persisted multi-process lease is 500 ms and can
        // outlive `pause` even though renewal has stopped. Match the proven
        // conformance margin before opening the same encrypted stores with the
        // replacement client; this is not a retry of the one-time token spend.
        do {
            try await Task.sleep(for: .milliseconds(
                MobileMatrixLeasePolicy.reopenDelayMilliseconds
            ))
        }
        catch { return RenewalAttempt(result: .superseded) }
        guard self.liveMatrix === session,
              context?.installation == current.installation else { return RenewalAttempt(result: .superseded) }

        var builtRuntime: MatrixLiveRuntime?
        do {
            let ticket = try current.sessionStore.resume(marker: marker)
            guard ticket.session.userID == current.runtime.ticket.session.userID,
                  ticket.session.deviceID == current.runtime.ticket.session.deviceID else {
                return RenewalAttempt(result: .superseded)
            }
            let reader = MatrixSessionReader(clients: clients, metadata: metadata)
            let runtime = try await MatrixLiveRuntime.resume(
                ticket: ticket,
                store: current.sessionStore,
                marker: marker,
                recoveryStore: recovery,
                directories: MatrixStoreDirectory(),
                reader: reader,
                recoveryOperations: current.runtime.recoveryOperations
            )
            builtRuntime = runtime
            resumeRecoveryJournal(session: ticket, sessionStore: current.sessionStore)
            // The account service never fails the renewal (as at launch): a
            // record that does not reconcile keeps the chats, and no domain
            // client is built from it.
            var accountResume: OIDCDomainResume?
            var accountFailure: (any Error)?
            if !ticket.usesCombinedGrant {
                do {
                    let domain = try current.domainStore.resume(installation: marker)
                    try domain.account.reconcile(matrix: ticket)
                    accountResume = domain
                } catch {
                    accountFailure = error
                }
            }
            try runtime.requireCurrent()

            guard self.liveMatrix === session,
                  context?.installation == current.installation else {
                await runtime.pause()
                return RenewalAttempt(result: .superseded)
            }
            let replacement = LiveMatrixSession(runtime: runtime,
                                                avatarThumbnailScope: session.avatarThumbnailScope,
                                                displaySnapshot: rosterAccessWithdrawn ? nil : session.displaySnapshot,
                                                cachedRoster: cachedChatList)
            observeInvites(on: replacement)
            let replacementContext = Context(installation: current.installation,
                                             sessionStore: current.sessionStore,
                                             domainStore: current.domainStore,
                                             runtime: runtime,
                                             domainRefresh: accountFailure == nil ? current.domainRefresh : nil,
                                             combinedAccount: current.combinedAccount)
            context = replacementContext
            sessionAccountDataTask?.cancel(); sessionAccountDataTask = nil
            sessionAccountDataRefreshed = nil
            foregroundRefreshTask?.cancel(); foregroundRefreshTask = nil
            liveMatrix = replacement
            cancelScheduledDomainReads()
            installCaptureSession(replacement)
            inviteDeclineRetryInviters = [:]
            activateDisplayScopes(replacementContext)
            if let catalog = appsRead.value { appWorkspaceReads.updateCatalog(catalog) }
            refreshDisplayProfile(replacementContext)
            matrixRecoverySnapshot = nil
            beginRecoveryObservation(current: replacementContext, matrix: replacement)
            builtRuntime = nil
            if let accountFailure {
                LiveFlowLog.session(.continuity, outcome: "renewal_account_unreconciled",
                                    code: LiveAuthDiagnostics.code(accountFailure))
            } else if let accountResume {
                restoreAccountServiceIfMissing(accountResume)
            }
            scheduleTier1DomainReads()
            if let roomID = conversation?.roomID { loadOpenRoomDomains(roomID) }
            await replacement.start()
            guard self.liveMatrix === replacement,
                  context?.installation == current.installation else { return RenewalAttempt(result: .superseded) }
            if replacement.error == .currentSessionInvalid {
                await runtime.pause()
                return RenewalAttempt(result: .failed, code: "renewed_session_invalid")
            }
            return RenewalAttempt(result: .renewed, code: grant == .resumeStored ? "resumed_without_spend" : nil)
        } catch {
            await builtRuntime?.pause()
            guard self.liveMatrix === session,
                  context?.installation == current.installation else { return RenewalAttempt(result: .superseded) }
            let refused = custodyGrant(current.sessionStore) == .refused
            return RenewalAttempt(result: refused ? .custodyRefused : .failed, code: LiveAuthDiagnostics.code(error))
        }
    }

    /// W4 E3: a launch or a renewal that could not reconcile the account
    /// service left the product without a domain client. Once a renewal
    /// reconciles the record, build the client (only when none exists, so
    /// two refreshers never share the record) and read agents, apps, Store
    /// and wallet again.
    private func restoreAccountServiceIfMissing(_ resume: OIDCDomainResume) {
        guard domainClient == nil, let metadata else { return }
        do {
            let refresh = try OIDCGrantRefresh(resuming: resume)
            let client = makeDomainClient(refresh: refresh, metadata: metadata)
            domainClient = client
            readBetaFeatures(using: client, account: resume.account)
            domainRecoveryState = .available
            LiveFlowLog.session(.continuity, outcome: "account_service_restored")
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.refreshDomainReads()
                if let liveMatrix = self.liveMatrix { self.acceptKnownInvites(liveMatrix.invites, session: liveMatrix) }
                await self.refreshAppBotPointers()
                await self.refreshAppShortcuts()
                self.startPendingAssistantLifecycleResume()
            }
        } catch {
            domainRecoveryState = MobileDomainRecoveryPolicy.state(for: error)
            LiveFlowLog.session(.continuity, outcome: "account_service_still_unavailable",
                                code: LiveAuthDiagnostics.code(error))
        }
    }

    /// Matrix sync restarts change the SDK epoch without replacing the domain
    /// client. Retire reads only at actual ownership and scene boundaries.
    private func cancelScheduledDomainReads(background: Bool = false) {
        modelBootstrapStore.cancelAccountWarm()
        tier1DomainReadTask?.cancel()
        tier1DomainReadTask = nil
        for task in lazyReads.values { task.cancel() }
        lazyReads.removeAll()
        appWorkspaceReads.cancelReads()
        if let scope = officialAccountsCadence.scope { officialAccountsCadence.abandon(scope: scope) }
        if background {
            domainReadScheduler.cancelPendingWork()
        } else {
            domainReadScheduler.reset()
            domainLoadRevision &+= 1
        }
    }

    private var canLoadDomains: Bool {
        guard case .signedIn = stage else { return false }
        return !signOutInProgress && !accountAccessFenced && (!returningFromBackground || isSceneActive)
    }

    /// Tiered startup & foreground domain reads (`REQ-MOBILE-10X-LEANDOWN-01` Slice 4):
    /// - Tier 0 (immediate): `refreshAgentRoster` + `readApps` (no N-app workspace prefetch).
    /// - Tier 1 (deferred ~1.5 s, 60 s TTL, push-hydration gated): `readOfficialAccounts`,
    ///   `readAssistantLifecycleCapability`, `refreshChatMemoryIfBound`, `modelBootstrapStore.warmAccount()`.
    /// - Tier 2 (strictly lazy on-demand): `readStoreCatalog`, `readWallet`, `refreshLookGallery`,
    ///   and per-app workspace reads.
    private func refreshDomainReads(prioritizingWorkspace slug: String? = nil) async {
        let catalogRevision = appCatalogRefresh.begin()
        if domainClient == nil { await restoreDomainAccessSilently() }
        guard let current = context, let displayGeneration = nativeDisplay.generation,
              !signOutInProgress, !Task.isCancelled else { return }
        guard let domainClient else {
            agentsRead.fail(.unavailable)
            nativeDisplay.finishRoster(.failure(.unavailable), request: nativeDisplay.begin(.roster))
            if appCatalogRefresh.canPublish(catalogRevision) { appsRead.fail(.unavailable) }
            officialAccountsRead.fail(.unavailable)
            storeCatalogRead.fail(.unavailable)
            walletRead.fail(.unavailable)
            assistantLifecycleCapability = nil
            return
        }
        let appGeneration = appAccountGeneration
        // Start the bounded timer independently of slow roster or catalog reads.
        scheduleTier1DomainReads()

        async let rosterRefresh = refreshAgentRoster(using: domainClient)
        async let appsResponse = readApps(using: domainClient)
        let (_, appsResult) = await (rosterRefresh, appsResponse)
        guard self.domainClient === domainClient, context?.runtime === current.runtime,
              nativeDisplay.generation == displayGeneration, !Task.isCancelled, !signOutInProgress else {
            domainReadSuperseded(current, client: domainClient, stage: "domain_reads")
            return
        }
        let canPublishCatalog = !Task.isCancelled && self.domainClient === domainClient
            && appAccountGeneration == appGeneration && appCatalogRefresh.canPublish(catalogRevision)
        if canPublishCatalog {
            publishAppCatalog(appsResult, account: current.installation.id, client: domainClient,
                              catalogRevision: catalogRevision)
        }
        configureCommerceTargets(client: domainClient, accountID: current.runtime.ticket.session.userID)
        if let slug, self.domainClient === domainClient, appAccountGeneration == appGeneration {
            _ = await refreshAppWorkspace(slug: slug)
        }
    }

    private func scheduleTier1DomainReads() {
        guard canLoadDomains, tier1DomainReadTask == nil,
              let current = context, let client = domainClient else { return }
        let fence = domainReadScheduler.fence
        // The bootstrap store also invalidates on consent and source changes.
        if !modelBootstrapStore.isAccountWarmFresh() {
            domainReadScheduler.invalidate([.modelBootstrapWarm])
        }
        tier1DomainReadTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.domainReadScheduler.isCurrent(fence) {
                    self.tier1DomainReadTask = nil
                }
            }
            while !Task.isCancelled {
                guard let self,
                      case .signedIn = self.stage,
                      !self.signOutInProgress,
                      self.domainReadScheduler.isCurrent(fence),
                      self.domainClient === client,
                      self.context?.runtime === current.runtime else { return }

                let pendingDeepLink = self.widgetRouter.pendingDeepLinkRoomID != nil
                switch self.domainReadScheduler.evaluateTier1(pendingDeepLink: pendingDeepLink, at: .now) {
                case .skipAllFresh:
                    return
                case let .deferFor(delay, _):
                    do { try await Task.sleep(for: delay) } catch { return }
                case let .runNow(pipelines, runFence):
                    await self.runTier1DomainReads(pipelines, for: current, client: client, fence: runFence)
                    return
                }
            }
        }
    }

    private func runTier1DomainReads(_ pipelines: Set<DomainReadScheduler.Pipeline>,
                                     for current: Context,
                                     client: NativeDomainClient,
                                     fence: DomainReadScheduler.Fence) async {
        guard canLoadDomains, !Task.isCancelled, domainReadScheduler.isCurrent(fence) else { return }

        let officialScope = OfficialAccountsRetryCadence.Scope(
            accountID: current.runtime.ticket.session.userID, generation: officialAccountsClientGeneration
        )
        let shouldReadOfficial = pipelines.contains(.officialAccounts)
            && officialAccountsCadence.begin(scope: officialScope, now: Date())
        let shouldReadLifecycle = pipelines.contains(.assistantLifecycle)
        let shouldRefreshMemory = pipelines.contains(.chatMemory)
        let shouldWarmModels = pipelines.contains(.modelBootstrapWarm)
        let lifecycleGeneration = assistantLifecycleGeneration

        async let officialAccountsResponse = readOfficialAccounts(if: shouldReadOfficial, using: client)
        async let lifecycleCapability: AgentLifecycleCapability? = shouldReadLifecycle
            ? readAssistantLifecycleCapability(using: client) : nil
        async let chatMemoryRefresh = shouldRefreshMemory ? refreshChatMemoryIfBound() : false
        async let modelBootstrapWarm: Void = shouldWarmModels
            ? modelBootstrapStore.warmAccount() : ()

        let (officialAccountsResult, lifecycleResult, memorySucceeded, _) = await (
            officialAccountsResponse, lifecycleCapability, chatMemoryRefresh, modelBootstrapWarm
        )

        guard !Task.isCancelled, !signOutInProgress,
              domainReadScheduler.isCurrent(fence),
              domainClient === client, context?.runtime === current.runtime else {
            // Cancellation already released the cadence slot for this generation.
            return
        }

        let completedAt = ContinuousClock.now
        if shouldReadLifecycle {
            let lifecycleSucceeded = lifecycleResult != nil && assistantLifecycleGeneration == lifecycleGeneration
            if assistantLifecycleGeneration == lifecycleGeneration {
                assistantLifecycleCapability = lifecycleResult
            }
            domainReadScheduler.complete(.assistantLifecycle, succeeded: lifecycleSucceeded,
                                         fence: fence, at: completedAt)
        }

        if shouldRefreshMemory {
            domainReadScheduler.complete(.chatMemory, succeeded: memorySucceeded,
                                         fence: fence, at: completedAt)
        }

        if shouldWarmModels {
            let warmSucceeded = modelBootstrapStore.isAccountWarmFresh()
            domainReadScheduler.complete(.modelBootstrapWarm, succeeded: warmSucceeded,
                                         fence: fence, at: completedAt)
        }

        guard pipelines.contains(.officialAccounts) else { return }
        guard case let .completed(result, retryAfterSeconds)? = officialAccountsResult else {
            if shouldReadOfficial { officialAccountsCadence.abandon(scope: officialScope) }
            domainReadScheduler.complete(.officialAccounts, succeeded: false, fence: fence, at: completedAt)
            return
        }
        let accepted: Bool
        switch result {
        case .success:
            accepted = officialAccountsCadence.succeed(scope: officialScope)
        case .failure:
            accepted = officialAccountsCadence.fail(scope: officialScope, now: Date(),
                                                   retryAfterSeconds: retryAfterSeconds)
        }
        if accepted {
            apply(result, to: &officialAccountsRead)
            applyFounderRead()
        }
        let fresh = accepted && officialAccountsRead.condition == .fresh
        domainReadScheduler.complete(.officialAccounts, succeeded: fresh, fence: fence, at: completedAt)
        if fresh { await refreshFounderChat() }
    }

    // MARK: Tier 2 Lazy On-Demand Domain Reads

    /// Explicit pull-to-refresh on Store/Discover: refreshes Tier 0/1 product state
    /// and forces fresh Store catalog + Wallet reads in parallel.
    func refreshStoreSurface() async {
        async let product: Void = refreshProduct()
        async let storeAndWallet: Void = ensureStoreAndWalletLoaded(force: true)
        _ = await (product, storeAndWallet)
    }

    /// Tier 2 lazy loader for Store/Discover: fetches Store catalog and Wallet on demand,
    /// TTL-gated so repeated tab switches do not spam HTTP.
    func ensureStoreAndWalletLoaded(force: Bool = false) async {
        await ensureLazyStoreOrWallet(pipelines: [.storeCatalog, .wallet], force: force)
    }

    /// Tier 2 lazy loader for Wallet / Billing / Top-Up surfaces.
    func ensureWalletLoaded(force: Bool = false) async {
        await ensureLazyStoreOrWallet(pipelines: [.wallet], force: force)
    }

    private func ensureLazyStoreOrWallet(pipelines: Set<DomainReadScheduler.Pipeline>, force: Bool) async {
        guard canLoadDomains, !Task.isCancelled else { return }
        let account = accountScopeGeneration
        if domainClient == nil {
            guard !isRefreshingProduct, !isRefreshingDomainOnForeground else { return }
            await restoreDomainAccessSilently()
        }
        guard canLoadDomains, accountScopeGeneration == account, !Task.isCancelled else { return }
        guard let client = domainClient else {
            if pipelines.contains(.storeCatalog) { storeCatalogRead.fail(.unavailable) }
            if pipelines.contains(.wallet) { walletRead.fail(.unavailable) }
            return
        }
        let catalog: Task<Void, Never>?
        if pipelines.contains(.storeCatalog) {
            catalog = lazyRead(.storeCatalog, force: force) { model in
                if model.storeCatalogRead.value == nil { model.storeCatalogRead.clear() }
                let result = await model.readStoreCatalog(using: client)
                guard !Task.isCancelled else { return false }
                model.apply(result, to: &model.storeCatalogRead)
                return model.storeCatalogRead.condition == .fresh
            }
        } else {
            catalog = nil
        }
        if pipelines.contains(.wallet) {
            await lazyRead(.wallet, force: force) { model in
                if model.walletRead.value == nil { model.walletRead.clear() }
                let request = model.beginWalletRefresh()
                let result = await model.readWallet(using: client)
                guard !Task.isCancelled else { return false }
                model.applyWalletRefresh(result, request: request, client: client)
                return model.walletRead.condition == .fresh && request == model.walletRefreshGeneration
            }?.value
        }
        await catalog?.value
    }

    /// The model owns shared reads. A disappearing view may stop waiting but
    /// only a scope change cancels the flight for all of its consumers.
    private func lazyRead(_ pipeline: DomainReadScheduler.Pipeline, force: Bool,
                          read: @escaping @MainActor (LiveAppModel) async -> Bool) -> Task<Void, Never>? {
        if let task = lazyReads[pipeline] { return task }
        guard domainReadScheduler.beginLazy(pipeline, at: .now, force: force) else { return nil }
        let fence = domainReadScheduler.fence
        let task = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            let succeeded = await read(self)
            guard !Task.isCancelled, self.domainReadScheduler.isCurrent(fence) else { return }
            self.lazyReads[pipeline] = nil
            self.domainReadScheduler.complete(pipeline, succeeded: succeeded, fence: fence, at: .now)
        }
        lazyReads[pipeline] = task
        return task
    }

    var lookGalleryLoading: Bool {
        nativeDisplay.lookGallery.entry == nil && nativeDisplay.lookGallery.condition == .refreshing
    }

    var legacyLookVersions: [String] {
        (appsRead.value?.apps ?? []).filter { $0.hasSurface && !$0.hasLookProjection }
            .map { $0.appVersionID.rawValue }
    }

    func ensureLookGalleryLoaded(includeLegacyAppWorkspaces: Bool, force: Bool = false) async {
        guard canLoadDomains, !Task.isCancelled else { return }
        let account = accountScopeGeneration
        if domainClient == nil, force, !isRefreshingProduct, !isRefreshingDomainOnForeground {
            await restoreDomainAccessSilently()
        }
        guard canLoadDomains, accountScopeGeneration == account, !Task.isCancelled, let client = domainClient else { return }
        let gallery = lazyRead(.lookGallery, force: force) { model in
            let request = model.nativeDisplay.begin(.lookGallery)
            let result: Result<[LookPack], NativeDisplayRefresh.Condition>
            do {
                if let gallery = try await client.lookGallery() { result = .success(gallery.items) }
                else { result = .failure(.unavailable) }
            } catch { result = .failure(model.displayCondition(for: error)) }
            guard !Task.isCancelled, model.nativeDisplay.finishLookGallery(result, request: request)
            else { return false }
            if case .success = result { return true }
            return false
        }
        if includeLegacyAppWorkspaces { await ensureLegacyRoomLook(force: force) }
        await gallery?.value
    }

    private func ensureLegacyRoomLook(force: Bool = false) async {
        if canLoadDomains, let client = domainClient, let catalog = appsRead.value, !legacyLookVersions.isEmpty {
            await lazyRead(.appWorkspaces, force: force) { model in
                await model.appWorkspaceReads.loadLegacyLooks(catalog, fetch: client.appWorkspace(slug:))
            }?.value
        }
    }

    /// Publishes one catalog read (the domain reads' and the panel's
    /// catalog-only refresh): the roster, workspace and provider facts that
    /// follow the catalog, and an onboarding attempt the new catalog no longer matches.
    private func publishAppCatalog(_ appsResult: Result<AppCatalogResponse, NativeDisplayRefresh.Condition>,
                                   account: UUID, client domainClient: NativeDomainClient,
                                   catalogRevision: UInt64) {
        appBotCanonicalRoomCache.invalidateAll()
        switch appsResult {
        case .success(let catalog):
            let previousVersions = legacyLookVersions
            appsRead.receive(catalog)
            if previousVersions != legacyLookVersions {
                lazyReads.removeValue(forKey: .appWorkspaces)?.cancel()
                domainReadScheduler.complete(.appWorkspaces, succeeded: false, fence: domainReadScheduler.fence, at: .now)
            }
            appCatalogPublishSerial &+= 1
            appWorkspaceReads.updateCatalog(catalog)
            if let roomID = conversation?.roomID { loadOpenRoomDomains(roomID) }
            if let liveMatrix { acceptKnownInvites(liveMatrix.invites, session: liveMatrix) }
            try? providerRoomStarts.reconcile(account: account, catalog: catalog)
            refreshFulfilledProviderNotices(catalog: catalog, client: domainClient, catalogRevision: catalogRevision)
        case .failure(.denied):
            appsRead.clear()
            appsRead.fail(.unavailable)
            appWorkspaceReads.updateCatalog(nil, withdrawDisplay: true)
        case .failure(.offline): appsRead.fail(.offline)
        case .failure(.unavailable): appsRead.fail(.unavailable)
        case .failure: appsRead.fail(.failed)
        }
        if let attempt = appOnboardingAttempt, !appOnboardingCatalogMatches(attempt) {
            appOnboardingTask?.cancel()
            appLinkPresenter?.cancel()
            failAppOnboarding(attempt.id)
        }
        if let directAttempt = activeBotAPIDirectStart,
           directAttempt.session.map({
               !isEligibleForBotAPIDirectStart(pinned: directAttempt.app, session: $0,
                                               generation: directAttempt.generation)
           }) ?? true {
            activeBotAPIDirectStart = nil
            if appOnboardingTaskID == directAttempt.id {
                appOnboardingTaskID = nil
            }
            appOnboardingTask?.cancel()
            appOnboardingTask = nil
        }
        refreshConversationIdentity()
    }

    /// Account-settings panel (iOS slice 1 review R1 P2-3): the catalog alone,
    /// under the same revision fencing as the domain reads, so a Disconnect or
    /// Withdraw's follow-up never waits on the roster, store or wallet. A new
    /// revision begins first, so a read begun before the action can no longer
    /// publish. True when a fresh catalog was published by this read.
    func refreshAppCatalogOnly() async -> Bool {
        let catalogRevision = appCatalogRefresh.begin()
        guard let domainClient, let current = context, case .signedIn = stage, !signOutInProgress else {
            return false
        }
        let generation = appAccountGeneration
        let serial = appCatalogPublishSerial
        let result = await readApps(using: domainClient)
        guard !Task.isCancelled, self.domainClient === domainClient, context?.runtime === current.runtime,
              appAccountGeneration == generation, !signOutInProgress,
              appCatalogRefresh.canPublish(catalogRevision) else { return false }
        publishAppCatalog(result, account: current.installation.id, client: domainClient,
                          catalogRevision: catalogRevision)
        return appCatalogPublishSerial != serial
    }

    @discardableResult
    private func refreshAgentRoster(using client: NativeDomainClient) async -> AgentsResponse? {
        guard let current = context, domainClient === client, !signOutInProgress,
              let request = nativeDisplay.begin(.roster) else { return nil }
        let report = ownerTimeZone.report(deviceTimeZone: TimeZone.autoupdatingCurrent.identifier)
        let result: Result<AgentsResponse, NativeDisplayRefresh.Condition>
        do {
            let read = try await client.agents(timeZone: report?.zone)
            guard context?.runtime === current.runtime, domainClient === client,
                  !signOutInProgress, !Task.isCancelled else {
                domainReadSuperseded(current, client: client, stage: "agents")
                return nil
            }
            ownerTimeZone.record(report, acknowledgement: read.timeZoneAck)
            let retired = assistantRoster.retiredIDs.union(read.response.agents.flatMap { agent in
                (agent.retiredAgents ?? []).map(\.id)
            })
            result = .success(read.response.retiring(retired))
        } catch {
            // A missing collection endpoint is not an assistant deletion or
            // an authorization refusal. Keep the last authorized projection.
            if case let .http(http)? = error as? NativeDomainClientFailure, http.response.error == .notFound {
                result = .failure(.unavailable)
            } else {
                result = .failure(displayCondition(for: error))
            }
        }
        guard context?.runtime === current.runtime, context?.installation == current.installation,
              domainClient === client, !signOutInProgress, liveMatrix?.rosterAuthorizationWithdrawn != true,
              nativeDisplay.finishRoster(result, request: request) else {
            domainReadSuperseded(current, client: client, stage: "agents")
            return nil
        }
        switch result {
        case .success(let response):
            let resumingWithdrawnRoster = rosterAccessWithdrawn
            if resumingWithdrawnRoster { liveMatrix?.resumeRosterDisplay() }
            rosterAccessWithdrawn = false
            if resumingWithdrawnRoster { syncWidgetPublisherAuthorization() }
            if chatListSnapshotScope == nil { activateDisplayScopes(current) }
            assistantRoster.apply(response.agents)
            for row in savedChatList ?? [] where row.isAssistantConversation && snapshotAssistantRetired(row) {
                retiredAssistantRoomIDs.insert(row.roomID)
            }
            if let liveMatrix { invalidateCachedRosterPreviews(using: liveMatrix, rooms: liveMatrix.rooms) }
            agentsRead.receive(response)
            assistantTurnStopUnavailable.removeAll()
            syncPrimaryCaptureDestinationCache()
            if captureSession != nil { wakeCaptureWork() }
        case .failure(.denied):
            withdrawRosterDisplay()
            agentsRead.fail(.unavailable)
        case .failure(.offline): agentsRead.fail(.offline); return nil
        case .failure(.unavailable): agentsRead.fail(.unavailable); return nil
        case .failure: agentsRead.fail(.failed); return nil
        }
        assistantProjections.reconcileAssistants(assistantDisplayRoster.entry?.value ?? [])
        if let liveMatrix { acceptKnownInvites(liveMatrix.invites, session: liveMatrix) }
        refreshConversationIdentity()
        aiConsentInputsChanged()
        configureCommerceTargets(client: client, accountID: current.runtime.ticket.session.userID)
        return try? result.get()
    }

    private func configureCommerceTargets(client: NativeDomainClient, accountID: String) {
        let targets = (agentsRead.value?.agents ?? []).filter { $0.status == .active }.map { agent in
            LiveStoreCommerce.Target(id: agent.id, principal: agent.principal, name: agent.displayName,
                roomID: liveMatrix?.rooms.first(where: { agentForRoom($0.roomID)?.id == agent.id })?.roomID)
        }
        storeCommerce.configure(account: accountID, client: client, targets: targets) { [weak self] in
            guard let self, self.context?.runtime.ticket.session.userID == accountID else { return false }
            return self.betaFeatures
        }
    }

    private func displayCondition(for error: any Error) -> NativeDisplayRefresh.Condition {
        if NativeDisplaySnapshots.wasWithdrawn(error) { return .denied }
        switch domainCondition(for: error, value: AgentsResponse.self) {
        case .offline: return .offline
        case .unavailable: return .unavailable
        default: return .failed
        }
    }

    private func readApps(using client: NativeDomainClient) async -> Result<AppCatalogResponse, NativeDisplayRefresh.Condition> {
        guard domainClient === client, let runtime = context?.runtime else { return .failure(.unavailable) }
        let generation = appAccountGeneration
        do {
            let catalog = try await client.apps()
            // Even a response superseded for display is positive bot evidence.
            if context?.runtime === runtime, generation == appAccountGeneration, !signOutInProgress {
                botIdentityCache = botIdentityCacheStore.absorb(
                    catalogBotUserIDs: catalog.apps.compactMap { $0.bot?.userID.rawValue },
                    scope: Self.botIdentityScope(runtime)
                )
            }
            return .success(catalog)
        } catch { return .failure(displayCondition(for: error)) }
    }

    private func readOfficialAccounts(if shouldRead: Bool, using client: NativeDomainClient)
        async -> OfficialAccountsAttempt? {
        guard shouldRead else { return nil }
        do {
            return .completed(.success(try await client.officialAccounts()),
                              retryAfterSeconds: nil)
        } catch is CancellationError {
            return .abandoned
        } catch let error as URLError where error.code == .cancelled {
            return .abandoned
        } catch let failure as NativeDomainClientFailure where failure == .cancelled {
            return .abandoned
        } catch {
            let retryAfter: Int64? = if case let .http(http)? = error as? NativeDomainClientFailure,
                                         http.response.error == .rateLimited {
                http.retryAfterSeconds
            } else {
                nil
            }
            return .completed(
                .failure(domainCondition(for: error, value: OfficialAccountsResponse.self)),
                retryAfterSeconds: retryAfter
            )
        }
    }

    private func readStoreCatalog(using client: NativeDomainClient)
        async -> ProductReadResult<StoreCatalogResponse> {
        do { return .success(try await client.storeCatalog()) }
        catch { return .failure(domainCondition(for: error, value: StoreCatalogResponse.self)) }
    }

    private func readWallet(using client: NativeDomainClient) async -> ProductReadResult<WalletResponse> {
        do { return .success(try await client.wallet()) }
        catch { return .failure(domainCondition(for: error, value: WalletResponse.self)) }
    }

    private func beginWalletRefresh() -> Int {
        walletRefreshGeneration += 1
        return walletRefreshGeneration
    }

    private func applyWalletRefresh(_ result: ProductReadResult<WalletResponse>,
                                    request: Int, client: NativeDomainClient) {
        guard request == walletRefreshGeneration, domainClient === client else { return }
        apply(result, to: &walletRead)
    }

    /// Capability is a closed read; an unavailable or invalid answer hides the
    /// action rather than inventing a disclosure version or a provider state.
    private func readAssistantLifecycleCapability(using client: NativeDomainClient) async
        -> AgentLifecycleCapability? {
        try? await client.agentLifecycleCapability()
    }

    private func apply<Value>(_ result: ProductReadResult<Value>, to read: inout NativeRead<Value>) {
        switch result {
        case let .success(value): read.receive(value)
        case let .failure(condition): read.fail(condition)
        }
    }

    private func domainCondition<Value>(for error: any Error,
                                        value _: Value.Type) -> NativeRead<Value>.Condition {
        guard let failure = error as? NativeDomainClientFailure else { return .failed }
        switch failure {
        case .transportUnavailable:
            return .offline
        case let .http(http) where http.cloudUnavailable:
            return .unavailable
        case .cancelled:
            return .offline
        default:
            return .failed
        }
    }

    func isPrivateCosHomeRow(_ room: ChatListSnapshot.Room) -> Bool {
        LiveRosterRows.isPrivateCosHomeRow(room, agents: assistantRoster.agents,
                                           bindings: companyWorkspace.privateCosBindings)
    }

    func isRetiredCaptureRoom(_ room: ChatListSnapshot.Room) -> Bool {
        if let roomID = room.previewRoomKey ?? (room.roomID.hasPrefix("!") ? room.roomID : nil),
           let live = liveMatrix?.rooms.first(where: { $0.roomID == roomID }) {
            return LiveRosterRows.isRetiredCaptureLiveRoom(live, retiredCaptureRoomIDs: retiredCaptureRoomIDs)
        }
        return LiveRosterRows.isRetiredCaptureHomeRow(room, retiredCaptureRoomIDs: retiredCaptureRoomIDs)
    }

    var hasCachedChatList: Bool { savedChatList != nil }

    /// True once the room list and both catalog reads are fresh. Until then
    /// the cached projection stays, so a failed or slow `/agents` or `/apps`
    /// can never turn known photos back into initials. A list with no cached
    /// rows still paints live rows after the bounded hold.
    var chatListIsAuthoritative: Bool {
        guard !signOutInProgress, liveMatrix?.roomRosterProvenance == .synced else { return false }
        return agentsRead.condition == .fresh && appsRead.condition == .fresh
    }

    /// The first-launch bounded wait has elapsed; Home may paint partial
    /// rows rather than keep the skeleton forever.
    var chatListHoldExpired: Bool { homeHoldExpired }

    private func activateDisplayScopes(_ current: Context) {
        let persistedRetired = RetiredCaptureRoomStore.load(for: current.installation.generation)
        if retiredCaptureRoomCache.absorbPersistedConfirmed(persistedRetired)
            || retiredCaptureRoomIDs != retiredCaptureRoomCache.retiredRoomIDs {
            retiredCaptureRoomIDs = retiredCaptureRoomCache.retiredRoomIDs
        }
        let accountID = current.runtime.ticket.session.userID
        let scope = chatListSnapshots.begin(accountID: accountID, installationID: current.installation.id)
        if chatListSnapshotScope != scope {
            let loaded = chatListSnapshots.load(scope)?.rooms
            chatListSnapshotScope = scope
            if let loaded {
                let filtered = loaded.filter { !isRetiredCaptureRoom($0) }
                savedChatList = filtered
                if filtered != loaded {
                    try? chatListSnapshots.save(filtered, for: scope)
                }
            } else {
                savedChatList = nil
            }
        }
        nativeDisplay.activate(.init(matrixUserID: accountID, installationID: current.installation.id))
        for assistant in nativeDisplay.roster.entry?.value ?? [] where assistantRoster.retiredIDs.contains(assistant.id) {
            nativeDisplay.removeAssistant(assistant.identity)
        }
        bindNativeDisplayReaders()
    }

    private func bindNativeDisplayReaders() {
        guard let generation = nativeDisplay.generation else { return }
        assistantProjections.bindDisplayCache(nativeDisplay.snapshots, generation: generation)
        appWorkspaceReads.bindDisplayCache(nativeDisplay.snapshots, generation: generation)
    }

    private func retireDisplayScopes(clear: Bool, clearNative: Bool? = nil) {
        chatListSnapshots.retire(clear: clear)
        chatListSnapshotScope = nil
        lastAuthoritativeHome = nil
        if clear { savedChatList = nil }
        let removesNativeDisplay = clearNative ?? clear
        nativeDisplay.retire(clear: removesNativeDisplay)
        if removesNativeDisplay { lookAssets.endAccountScope() }
        assistantProjections.retire()
        appWorkspaceReads.cancelReads()
    }

    // MARK: Widget activation and publication

    var widgetRosterReady: Bool {
        pushRoutingReady && (liveMatrix?.roomRosterProvenance == .synced || liveMatrix?.error != nil)
    }

    var widgetAtumRoomID: String? {
        guard agentsRead.condition == .fresh else { return nil }
        let locale = Locale(identifier: appLanguage)
        return productRooms().first { $0.canOpen && HomeRow(product: $0, locale: locale).kind == .atum }?.id
    }

    var widgetGeneration: String? {
        guard let shareAccount else { return nil }
        return WidgetSnapshot.generation(for: shareAccount.generation)
    }

    var widgetRouteAdapter: WidgetRouteAdapter {
        WidgetRouteAdapter { [weak self] in self?.widgetStore?.readSnapshot()?.identity }
    }

    func holdWidgetActivation(_ destination: WidgetActivationStore.Destination) {
        switch stage {
        case .booting, .signedIn:
            widgetRouter.holdWidgetActivation(destination, generation: widgetGeneration)
        default: break
        }
    }

    func configureWidgetPublisher(design: LiveDesign) {
        guard widgetPublisher == nil else { return }
        do {
            let store = try WidgetSnapshotStore()
            widgetStore = store
            widgetPublisher = WidgetSnapshotPublisher(store: store, renderer: WidgetAvatarRenderer(
                design: design, loadMatrixThumbnail: { [weak self] uri, side in
                    await self?.avatarThumbnail(uri: uri, pixelSide: side)
                }))
            if let shareAccount { bindWidgetPublisher(shareAccount.generation) }
            else if rosterAccessWithdrawn { syncWidgetPublisherAuthorization() }
        } catch {
            Self.captureLog.error("Widget snapshot storage is unavailable")
        }
    }

    private func syncWidgetPublisherAuthorization() {
        if rosterAccessWithdrawn {
            widgetRouter.cancelWidgetAction(reason: .signedOut)
            do { try widgetPublisher?.setAccountGeneration(nil) }
            catch { Self.captureLog.error("Widget snapshot withdrawal cleanup failed") }
        } else if let shareAccount {
            bindWidgetPublisher(shareAccount.generation)
        }
    }

    private func bindWidgetPublisher(_ generation: UUID?) {
        if generation == nil {
            widgetRouter.cancelWidgetAction(reason: .signedOut)
            LiveCaptureRuntime.scheduleDelivery(at: nil)
        } else if rosterAccessWithdrawn {
            widgetRouter.cancelWidgetAction(reason: .signedOut)
            do { try widgetPublisher?.setAccountGeneration(nil) }
            catch { Self.captureLog.error("Widget snapshot withdrawal cleanup failed") }
            return
        }
        do { try widgetPublisher?.setAccountGeneration(generation) }
        catch { Self.captureLog.error("Widget snapshot account binding failed") }
        if let generation {
            let retired = retiredCaptureRoomIDs.union(RetiredCaptureRoomStore.load(for: generation))
            if !retired.isEmpty {
                widgetPublisher?.pruneRetiredRooms(
                    retired,
                    accountGeneration: generation,
                    recomputedAppIconCount: retiredScrubbedAppIconCount(excluding: retired)
                )
            }
        }
    }

    // MARK: Voice capture

    func recoverCaptureAtLaunch() async {
        if let captureRecovery { await captureRecovery.value; return }
        let task = Task {
            await captureActivity.endOrphanedActivities()
            do { try await captureQueue?.recover() }
            catch { Self.captureLog.error("Capture queue recovery failed") }
        }
        captureRecovery = task
        await task.value
    }

    /// Active cloud assistants that have a joined personal `io.atum.assistant`
    /// room, ordered with primary (`isDefault == true`) first, falling back to
    /// the cached primary assistant on cold launch before `agentsRead` settles.
    var captureDestinations: [CaptureDestination] {
        _ = captureStateRevision
        guard let owner = currentCaptureOwner else { return [] }
        let live = liveCaptureDestinations()
        if !live.isEmpty { return live }
        if !captureRosterSettledWithoutCloudAssistant,
           let cached = cachedPrimaryCaptureDestination, cached.owner == owner {
            return [cached.destination]
        }
        return []
    }

    var primaryCaptureDestination: CaptureDestination? {
        captureDestinations.first
    }

    var selectedCaptureDestination: CaptureDestination? {
        if let committed = captureController?.displayedDestination {
            return committed
        }
        let destinations = captureDestinations
        if let selectedID = selectedCaptureAssistantUserID,
           let match = destinations.first(where: { $0.assistantUserID == selectedID }) {
            return match
        }
        return destinations.first
    }

    /// Decision A10: evaluates voice capture eligibility for `entryPoint`
    /// under `scope` (defaulting to the live shared `activeSpaceScope`).
    func capturePolicyDecision(
        for entryPoint: SpaceCapturePolicy.EntryPoint,
        in scope: SpaceScope? = nil
    ) -> SpaceCapturePolicy.Decision {
        SpaceCapturePolicy.evaluate(scope: scope ?? activeSpaceScope, entryPoint: entryPoint)
    }

    private var hasActiveSystemCapture: Bool {
        captureController?.activeCapture != nil && captureController?.lastCaptureSource != .inApp
    }

    /// Space-scoped capture destinations for the capture overlay (Decision A10).
    /// Inside `.company(_)`, refuses immediately BEFORE consulting
    /// `captureDestinations` or its cached personal fallback (unless an active
    /// system-initiated personal capture is currently running).
    func captureDestinations(in scope: SpaceScope) -> [CaptureDestination] {
        guard hasActiveSystemCapture
                || SpaceCapturePolicy.evaluate(scope: scope, entryPoint: .inApp).isAllowed else {
            return []
        }
        return captureDestinations
    }

    /// Space-scoped selected destination for the capture overlay (Decision A10).
    /// Returns `nil` in `.company(_)` without consulting personal destinations
    /// (unless an active system-initiated personal capture is currently running).
    func selectedCaptureDestination(in scope: SpaceScope) -> CaptureDestination? {
        guard hasActiveSystemCapture
                || SpaceCapturePolicy.evaluate(scope: scope, entryPoint: .inApp).isAllowed else {
            return nil
        }
        return selectedCaptureDestination
    }

    func selectCaptureDestination(_ assistantUserID: String, in scope: SpaceScope? = nil) {
        let effectiveScope = scope ?? activeSpaceScope
        guard hasActiveSystemCapture
                || SpaceCapturePolicy.evaluate(scope: effectiveScope, entryPoint: .inApp).isAllowed else {
            return
        }
        guard let destination = captureDestinations.first(where: { $0.assistantUserID == assistantUserID }) else {
            return
        }
        if captureController?.activeCapture != nil {
            guard captureController?.selectDestination(destination) == true else { return }
        }
        if selectedCaptureAssistantUserID != destination.assistantUserID {
            captureSession?.delivery.invalidatePreflightCache()
        }
        selectedCaptureAssistantUserID = destination.assistantUserID
    }

    private func liveCaptureDestinations() -> [CaptureDestination] {
        guard !rosterAccessWithdrawn, !signOutInProgress,
              let agents = agentsRead.value?.agents, !agents.isEmpty,
              let matrix = liveMatrix else { return [] }
        let matrixRooms = matrix.rooms
        let assistantRoomIDs = Set(matrixRooms.compactMap { room -> String? in
            guard room.roomType == "io.atum.assistant", room.memberCount <= 2 else { return nil }
            return room.roomID
        })
        let predecessors = matrix.hiddenUpgradePredecessors(visibleRoomIDs: assistantRoomIDs)
        let candidates = matrixRooms.map { room in
            let personalOrUnknown: Bool = switch companyWorkspace.roomClassification(room.roomID) {
            case .personal, .unknown: true
            default: false
            }
            let excluded = predecessors.contains(room.roomID)
                || retiredAssistantRoomIDs.contains(room.roomID)
                || companyWorkspace.privateCosBindings.roomIDs.contains(room.roomID)
                || hiddenRooms.isHidden(roomID: room.roomID, latestTimestamp: room.latestTimestamp)
            return CaptureDestinationRoomCandidate(
                roomID: room.roomID,
                roomType: room.roomType,
                memberCount: room.memberCount,
                memberUserIDs: room.memberUserIDs,
                latestSenderID: room.latestSenderID,
                latestTimestamp: room.latestTimestamp,
                isPersonalOrUnknown: personalOrUnknown,
                isExcluded: excluded
            )
        }
        return CaptureDestination.resolve(agents: agents, rooms: candidates)
    }

    private var captureRosterSettledWithoutCloudAssistant: Bool {
        guard agentsRead.condition == .fresh else { return false }
        let hasActiveCloudAgent = (agentsRead.value?.agents ?? []).contains {
            $0.status == .active && $0.answering == .cloud && $0.matrixUser != nil
        }
        if !hasActiveCloudAgent { return true }
        return liveMatrix?.roomRosterProvenance == .synced && liveCaptureDestinations().isEmpty
    }

    private func syncPrimaryCaptureDestinationCache() {
        guard let owner = currentCaptureOwner else { return }
        let live = liveCaptureDestinations()
        if let primary = live.first {
            if cachedPrimaryCaptureDestination?.owner != owner
                || cachedPrimaryCaptureDestination?.destination != primary {
                cachedPrimaryCaptureDestination = (owner, primary)
                CapturePrimaryAssistantCache.save(primary, generation: owner.account.generation, defaults: captureDefaults)
                captureStateRevision &+= 1
            }
        } else if captureRosterSettledWithoutCloudAssistant {
            if cachedPrimaryCaptureDestination != nil {
                cachedPrimaryCaptureDestination = nil
                CapturePrimaryAssistantCache.clear(generation: owner.account.generation, defaults: captureDefaults)
                captureStateRevision &+= 1
            }
        }
    }

    private func resolveHermesCaptureTarget(for item: CaptureQueue.Item,
                                            owner: CaptureQueue.Owner) -> CaptureDelivery.TargetResolution {
        syncPrimaryCaptureDestinationCache()
        let live = liveCaptureDestinations()
        let rosterSettled = agentsRead.condition == .fresh && liveMatrix?.roomRosterProvenance == .synced
        if let targetAssistantID = item.targetAssistantUserID {
            if let match = live.first(where: { $0.assistantUserID == targetAssistantID }) {
                return .resolved(match)
            }
            if !rosterSettled {
                if let cached = cachedPrimaryCaptureDestination,
                   cached.owner == owner,
                   cached.destination.assistantUserID == targetAssistantID,
                   item.targetRoomID == nil || item.targetRoomID == cached.destination.roomID {
                    return .resolved(cached.destination)
                }
                return .pendingHydration
            }
            return .unavailable
        }
        if let primary = live.first {
            return .resolved(primary)
        }
        if captureRosterSettledWithoutCloudAssistant {
            return .unavailable
        }
        if let cached = cachedPrimaryCaptureDestination, cached.owner == owner {
            return .resolved(cached.destination)
        }
        return .pendingHydration
    }

    func openVoiceCaptureSettings() {
        captureSetupRequest &+= 1
        Task { await voiceCaptureHistory.refresh() }
    }

    /// Settings › Voice capture as every entry opens it: the owner-bound page
    /// once delivery has attached, and before that a read-only page that lists
    /// the current owner's recordings from this iPhone (or says they are
    /// locked). It is never nil, so the Settings rows never disappear.
    var voiceCaptureHistory: VoiceCaptureSettingsModel {
        let owner = currentCaptureOwner
        if let owner, captureSession?.owner == owner, let voiceCaptureSettings { return voiceCaptureSettings }
        if let cached = captureHistoryFallback, cached.owner == owner { return cached.model }
        let read: @MainActor () -> VoiceCaptureSettingsState = { [weak self] in
            guard let self, let owner, self.currentCaptureOwner == owner else { return .locked }
            return self.captureHistoryState(owner: owner)
        }
        let fallback = VoiceCaptureSettingsModel(state: read(), operations: .readOnly(
            refresh: read,
            deleteHeld: { [weak self] id in
                guard let self, let owner, UIApplication.shared.isProtectedDataAvailable,
                      self.currentCaptureOwner == owner, let queue = self.captureQueue,
                      let item = try queue.items(accountUserID: owner.account.userID).first(where: { $0.id == id }) else {
                    throw CaptureQueue.Failure.accountChanged
                }
                try queue.deleteHeld(id: id, owner: item.owner)
            },
            openSystemSettings: {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
        ))
        captureHistoryFallback = (owner, fallback)
        return fallback
    }

    @ObservationIgnored private var captureHistoryFallback: (owner: CaptureQueue.Owner?, model: VoiceCaptureSettingsModel)?

    private func captureHistoryState(owner: CaptureQueue.Owner) -> VoiceCaptureSettingsState {
        // Names only: the live roster, else the cached primary assistant. Nothing is written back.
        var destinations = captureDestinations
        if destinations.isEmpty,
           let cached = CapturePrimaryAssistantCache.load(generation: owner.account.generation,
                                                          defaults: captureDefaults) {
            destinations = [cached]
        }
        return VoiceCaptureSettingsState.history(
            owner: owner,
            queue: captureQueue,
            protectedDataAvailable: UIApplication.shared.isProtectedDataAvailable,
            agents: destinations.map {
                VoiceCaptureSettingsState.Agent(userID: $0.assistantUserID, name: $0.name, aliases: [])
            },
            primaryAssistantUserID: destinations.first?.assistantUserID
        )
    }

    func startVoiceCaptureFromHero() async {
        _ = await startVoiceCaptureFromApp()
    }

    /// Decision A10: enforces `SpaceCapturePolicy` before any in-app voice
    /// capture start, retry, or attention "Record now" consults
    /// `captureDestinations` or reaches `CaptureController`.
    @discardableResult
    func startVoiceCaptureFromApp(in scope: SpaceScope? = nil) async -> SpaceCapturePolicy.Decision {
        let decision = capturePolicyDecision(for: .inApp, in: scope)
        guard decision.isAllowed else { return decision }
        await captureController?.startOrRevealFromApp()
        return decision
    }

    func allowCaptureMicrophoneInPlace(attentionID: UUID) async {
        guard let controller = captureController, controller.attention?.id == attentionID else { return }
        guard capturePolicyDecision(for: .inApp).isAllowed else { return }
        if let settings = voiceCaptureSettings {
            await settings.allowMicrophone()
        } else {
            _ = await AVAudioApplication.requestRecordPermission()
        }
        guard controller.attention?.id == attentionID,
              capturePolicyDecision(for: .inApp).isAllowed else { return }
        await controller.resumeAfterSetup(attentionID: attentionID)
    }

    func requestAIProviderConsentPrompt() {
        guard case .signedIn = stage else { return }
        aiConsentPromptRequested = true
    }

    func dismissAIProviderConsentPrompt() {
        aiConsentPromptRequested = false
    }

    /// The same fence protects the Matrix write, its local effects, and the
    /// handoff to the recorder. A session can outlive its setup window.
    private func captureSetupIsCurrent(_ attentionID: UUID, owner: CaptureQueue.Owner,
                                       primary: CaptureDestination) -> Bool {
        guard !Task.isCancelled, !signOutInProgress, !rosterAccessWithdrawn,
              case let .signedIn(account) = stage, account.matrixUserID == owner.account.userID,
              currentCaptureOwner == owner, captureController?.attention?.id == attentionID,
              capturePolicyDecision(for: .inApp).isAllowed else { return false }
        return primaryCaptureDestination == primary
    }

    /// Read only. A local readiness mark suffices for microphone-only setup,
    /// but never use it to enable account-wide AI sharing.
    func preflightCaptureSetup(attentionID: UUID) async -> VoiceCaptureSetupPreflight {
        guard capturePolicyDecision(for: .inApp).isAllowed, let owner = currentCaptureOwner,
              let primary = primaryCaptureDestination,
              captureSetupIsCurrent(attentionID, owner: owner, primary: primary) else { return .unknown }
        if captureAccess == .ready(owner) { return .allowed }
        guard let session = captureSession, session.owner == owner, session.isCurrent() else { return .unknown }
        do {
            let room = try session.matrix.room(id: primary.roomID)
            let decision = try await session.matrix.voiceNoteConsent(
                room: room, assistantID: primary.assistantUserID, confirmed: nil,
                isCurrent: { session.isCurrent() && self.captureSession === session
                    && self.captureSetupIsCurrent(attentionID, owner: owner, primary: primary) }
            )
            guard captureSession === session, session.isCurrent(),
                  captureSetupIsCurrent(attentionID, owner: owner, primary: primary) else { return .unknown }
            switch decision {
            case .allowed: return .allowed
            case let .required(provider):
                return .confirm(.init(assistantUserID: primary.assistantUserID, provider: provider))
            case .unavailable: return .unknown
            }
        } catch {
            return .unknown
        }
    }

    /// Only the disclosure captured by the rendered button authorizes a write.
    /// A provider change, failed check or stale tap must not enable AI for the
    /// entire account (including unrelated chat queues).
    func completeUnifiedCaptureSetup(attentionID: UUID, shown: CaptureTranscriptionConsentRequest?,
                                     disclosedAI: Bool) async -> VoiceCaptureSetupResult {
        guard !Task.isCancelled, !signOutInProgress, let owner = currentCaptureOwner,
              let controller = captureController, controller.attention?.id == attentionID,
              capturePolicyDecision(for: .inApp).isAllowed else { return .failed }
        if captureRosterSettledWithoutCloudAssistant {
            await controller.resumeAfterSetup(attentionID: attentionID)
            return .started
        }
        guard let primary = primaryCaptureDestination,
              captureSetupIsCurrent(attentionID, owner: owner, primary: primary),
              disclosedAI || AIProviderConsentPolicy.allowsAssistantContent(aiProviderConsent) else { return .failed }
        let revision = aiConsentRevision
        if shown != nil || captureAccess != .ready(owner) {
            do {
                if let next = try await captureTranscriptionConsent(
                    for: primary, owner: owner, confirming: shown, setupAttentionID: attentionID
                ) {
                    return .disclose(next)
                }
            } catch {
                return .failed
            }
        }
        guard captureSetupIsCurrent(attentionID, owner: owner, primary: primary),
              aiConsentRevision == revision else { return .failed }
        if !AIProviderConsentPolicy.allowsAssistantContent(aiProviderConsent) {
            setAIProviderConsent(.allowed)
        }
        guard captureAccess == .ready(owner) else { return .failed }
        if AVAudioApplication.shared.recordPermission == .undetermined {
            _ = await AVAudioApplication.requestRecordPermission()
        }
        guard captureSetupIsCurrent(attentionID, owner: owner, primary: primary),
              captureAccess == .ready(owner) else { return .failed }
        // Refresh synchronously while the setup still belongs to this account.
        voiceCaptureSettings?.apply(captureSettingsState(owner: owner))
        // Starting consumes the attention before ActivityKit and microphone
        // startup can suspend. Keep checking A10 through the engine's canStart.
        await controller.resumeAfterSetup(attentionID: attentionID) { [weak self] in
            guard let self, !self.signOutInProgress, self.currentCaptureOwner == owner,
                  self.capturePolicyDecision(for: .inApp).isAllowed else { return false }
            return self.primaryCaptureDestination == primary
        }
        return .started
    }

    /// The recorder's "Open <Agent> chat" after a send: the same request the
    /// Voice capture page's Open chat makes, for the capture's own assistant.
    func openCaptureChat(roomID: String) {
        guard currentCaptureOwner != nil, canOpenPushedRoom(roomID) else { return }
        captureChatRequest = CaptureChatRequest(roomID: roomID)
    }

    /// Capture's transcription consent in two deliberate steps
    /// (REQ-CAPTURE-DELIVERY-01); see `captureTranscriptionConsentStep`.
    /// Returns nil when the account allows `destination`'s current provider,
    /// else the (assistant, provider) the owner must be shown and confirm.
    private func captureTranscriptionConsent(
        for destination: CaptureDestination,
        owner: CaptureQueue.Owner,
        confirming: CaptureTranscriptionConsentRequest?,
        setupAttentionID: UUID? = nil
    ) async throws -> CaptureTranscriptionConsentRequest? {
        guard currentCaptureOwner == owner,
              let session = captureSession,
              session.owner == owner,
              session.isCurrent() else {
            throw CancellationError()
        }
        guard setupAttentionID != nil || AIProviderConsentPolicy.allowsAssistantContent(aiProviderConsent) else {
            requestAIProviderConsentPrompt()
            throw VoiceNoteMatrixError.unavailable
        }
        let revision = aiConsentRevision
        let isCurrent: @MainActor () -> Bool = {
            guard session.isCurrent(), self.captureSession === session else { return false }
            guard let setupAttentionID else { return true }
            return self.aiConsentRevision == revision
                && self.captureSetupIsCurrent(setupAttentionID, owner: owner, primary: destination)
        }
        guard isCurrent() else { throw CancellationError() }
        let room = try session.matrix.room(id: destination.roomID)
        let step: CaptureTranscriptionConsentStep
        do {
            step = try await Self.captureTranscriptionConsentStep(
                for: destination,
                confirming: confirming,
                userID: owner.account.userID,
                queue: captureQueue,
                primaryAssistantUserID: primaryCaptureDestination?.assistantUserID,
                isCurrent: isCurrent,
                decide: { confirmed in
                    try await session.matrix.voiceNoteConsent(
                        room: room,
                        assistantID: destination.assistantUserID,
                        confirmed: confirmed,
                        isCurrent: isCurrent
                    )
                }
            )
        } catch {
            // The readiness cache may have dropped a stale mark.
            if isCurrent() { captureStateRevision &+= 1 }
            throw error
        }
        guard isCurrent() else { throw CancellationError() }
        captureStateRevision &+= 1
        switch step {
        case .allowed(releasedHolds: false) where setupAttentionID != nil:
            // An already-authorized new primary still needs its own tap.
            guard let provider = VoiceCaptureTranscriptionConsentCache.grantedProvider(
                userID: owner.account.userID, assistantUserID: destination.assistantUserID
            ) else { throw VoiceNoteMatrixError.unavailable }
            return .init(assistantUserID: destination.assistantUserID, provider: provider)
        case .allowed:
            session.checkedTranscriptionConsent = true
            session.checkedAssistantUserID = destination.assistantUserID
            wakeCaptureWork()
            return nil
        case let .confirm(request):
            return request
        }
    }

    /// One step of capture transcription consent (REQ-CAPTURE-DELIVERY-01),
    /// on the composer's own decision (`VoiceNoteTranscription.decide`, which
    /// reads the assistant's live advertised provider).
    ///
    /// - `confirming == nil` only reads: `.allowed` when the account already
    ///   allows the assistant's current provider (its consent holds are
    ///   released), else `.confirm` with the request to show.
    /// - A confirmation grants only when it was shown for this exact
    ///   assistant and the assistant still advertises that exact provider.
    ///   A confirmation shown for another assistant (the primary switched
    ///   between the taps) is a read-only check of this one: no grant is
    ///   written, no recording is released, and a `.required` answer comes
    ///   back as a new request for a fresh tap. A provider switch on the same
    ///   assistant is the same: `decide` writes nothing and names the new one.
    /// - `.unavailable` (unfamiliar or missing provider) writes nothing,
    ///   keeps every recording, drops a stale readiness mark, and throws.
    ///
    /// Every answer updates the local readiness cache to follow the server.
    static func captureTranscriptionConsentStep(
        for destination: CaptureDestination,
        confirming: CaptureTranscriptionConsentRequest?,
        userID: String,
        queue: CaptureQueue?,
        primaryAssistantUserID: String?,
        defaults: UserDefaults = .standard,
        isCurrent: @MainActor () -> Bool,
        decide: @MainActor (VoiceNoteProvider?) async throws -> VoiceNoteTranscription.Decision
    ) async throws -> CaptureTranscriptionConsentStep {
        let bound = confirming.flatMap { $0.assistantUserID == destination.assistantUserID ? $0.provider : nil }
        let shownForAnotherAssistant = confirming != nil && bound == nil
        let decision = try await decide(bound)
        guard isCurrent() else { throw CancellationError() }
        VoiceCaptureTranscriptionConsentCache.record(decision, userID: userID,
                                                     assistantUserID: destination.assistantUserID,
                                                     defaults: defaults)
        switch decision {
        case .allowed:
            // Nothing is released on a tap that was shown for someone else;
            // this assistant's own "Allow transcription" check releases them.
            guard !shownForAnotherAssistant else { return .allowed(releasedHolds: false) }
            if let queue {
                releaseTranscriptionConsentHolds(in: queue, userID: userID, for: destination,
                                                 primaryAssistantUserID: primaryAssistantUserID)
            }
            return .allowed(releasedHolds: true)
        case let .required(provider):
            return .confirm(.init(assistantUserID: destination.assistantUserID, provider: provider))
        case .unavailable:
            throw VoiceNoteMatrixError.unavailable
        }
    }

    /// Releases only `transcriptionConsentRequired` holds made for
    /// `destination`'s assistant, after the server allowed it. Every other
    /// hold (`roomChanged`, `mediaTooLarge`, other assistants) is untouched.
    static func releaseTranscriptionConsentHolds(in queue: CaptureQueue, userID: String,
                                                 for destination: CaptureDestination,
                                                 primaryAssistantUserID primaryID: String?) {
        guard let items = try? queue.items(accountUserID: userID) else { return }
        for item in items where item.lastError == "transcriptionConsentRequired" && item.state.isDeliveryState {
            let matchesTarget = item.targetAssistantUserID == destination.assistantUserID
                || (item.targetAssistantUserID == nil
                    && (destination.isPrimary || destination.assistantUserID == primaryID))
            guard matchesTarget else { continue }
            _ = try? queue.updateDelivery(id: item.id, owner: item.owner) {
                $0.lastError = nil
            }
        }
    }

    var captureAccess: CaptureController.Access {
        resolveCaptureAccess(
            aiConsentChoice: { owner in captureAIProviderConsent(for: owner) },
            transcriptionConsentGranted: { userID, assistantUserID in
                VoiceCaptureTranscriptionConsentCache.isGranted(
                    userID: userID,
                    assistantUserID: assistantUserID
                )
            }
        )
    }

    func resolveCaptureAccess(
        aiConsentChoice: (CaptureQueue.Owner) -> AIProviderConsentChoice?,
        transcriptionConsentGranted: (String, String) -> Bool
    ) -> CaptureController.Access {
        _ = captureStateRevision
        guard let owner = currentCaptureOwner else { return .signedOut }
        if captureRosterSettledWithoutCloudAssistant { return .roomUnavailable }
        guard let primary = primaryCaptureDestination else { return .needsSetup }
        guard AIProviderConsentPolicy.allowsAssistantContent(aiConsentChoice(owner)),
              transcriptionConsentGranted(owner.account.userID, primary.assistantUserID) else {
            return .needsSetup
        }
        return .ready(owner)
    }

    private func captureAIProviderConsent(for owner: CaptureQueue.Owner) -> AIProviderConsentChoice? {
        if case .signedIn = stage {
            return aiProviderConsent
        }
        guard stage == .booting, lockedCaptureOwner == owner else { return nil }
        return aiConsentStore.choice(accountID: owner.account.userID)
    }

    func handleQueuedCapture(
        id: UUID,
        owner: CaptureQueue.Owner,
        scheduleDelivery: @MainActor (Date?) -> Void = LiveCaptureRuntime.scheduleDelivery
    ) {
        if let session = captureSession, session.owner == owner {
            scheduleDelivery(.now)
            wakeCaptureWork()
        } else if currentCaptureOwner == owner {
            scheduleDelivery(.now)
        }
    }

    private var currentCaptureOwner: CaptureQueue.Owner? {
        guard !accountAccessFenced else { return nil }
        if let shareAccount, let ticket = context?.runtime.ticket {
            return .init(account: shareAccount, deviceID: ticket.session.deviceID)
        }
        guard stage == .booting, !signOutInProgress else { return nil }
        return lockedCaptureOwner
    }

    private func captureUnavailable(_ reason: CaptureController.StartUnavailable) {
        // In-place capture attention is owned by CaptureController.attention and
        // presented inside the single scene-local capture window; keep Settings
        // state fresh without hijacking navigation.
        if reason != .signedOut {
            Task { await voiceCaptureSettings?.refresh() }
        }
    }

    private func installCaptureSession(_ matrix: LiveMatrixSession) {
        let previous = captureSession?.owner
        retireCaptureWork()
        guard let owner = currentCaptureOwner, let captureQueue else {
            voiceCaptureSettings = nil
            captureRegistration = nil
            cachedPrimaryCaptureDestination = nil
            selectedCaptureAssistantUserID = nil
            captureStateRevision &+= 1
            return
        }
        CaptureOwnerCache.save(owner, defaults: captureDefaults)
        if cachedPrimaryCaptureDestination?.owner != owner {
            cachedPrimaryCaptureDestination = CapturePrimaryAssistantCache
                .load(generation: owner.account.generation, defaults: captureDefaults)
                .map { (owner, $0) }
        }
        let isCurrent: NativeDispatchGate = { [weak self, weak matrix] in
            guard let self, let matrix else { return false }
            return self.liveMatrix === matrix && self.currentCaptureOwner == owner
        }
        let intake = CaptureIntakeClient(matrix: matrix, isCurrent: isCurrent, separateAccountBearer: { [weak self] in
            guard let self, isCurrent(), let refresh = self.domainRefreshForClient ?? self.context?.domainRefresh,
                  let metadata = self.metadata else { throw CancellationError() }
            if !self.isSceneActive {
                guard let token = refresh.storedAccessTokenWithoutRefresh(now: .now, minimumValidity: 0) else {
                    throw NativeDomainClientFailure.authenticationRefused
                }
                return token
            }
            let transport = self.transport
            return try await refresh.accessToken(now: .now, preflight: {
                guard isCurrent() else { throw CancellationError() }
                _ = try await MASProduction.metadata(using: transport)
                guard isCurrent() else { throw CancellationError() }
            }, exchange: { request in
                try await transport.refresh(request, metadata: metadata)
            })
        })
        let delivery = CaptureDelivery(
            queue: captureQueue,
            root: captureQueue.root,
            owner: owner,
            matrix: matrix,
            resolveTarget: { [weak self] item in
                guard let self else { return .pendingHydration }
                return self.resolveHermesCaptureTarget(for: item, owner: owner)
            },
            admitsAIConsent: { [weak self] roomID in
                guard let self else { return false }
                guard self.aiProviderConsent == .allowed else { return false }
                return await self.aiConsentAdmitsDispatch(roomID: roomID)
            },
            consentRevision: { [weak self] in
                guard let self else { return 0 }
                return self.aiConsentRevision
            },
            onTranscriptionConsentDecision: { [weak self] destination, decision in
                guard let self, isCurrent() else { return }
                VoiceCaptureTranscriptionConsentCache.record(decision, userID: owner.account.userID,
                                                             assistantUserID: destination.assistantUserID)
                self.captureStateRevision &+= 1
            },
            isCurrent: isCurrent
        )
        delivery.onUploadProgressChanged = { [weak self] attempt, measurement in
            guard let self, isCurrent() else { return }
            let attemptChanged = self.liveCaptureUploadAttempt != attempt
            self.liveCaptureUploadAttempt = attempt
            self.liveCaptureUploadMeasurement = measurement
            if attemptChanged {
                Task { @MainActor [weak self] in
                    guard let self, isCurrent() else { return }
                    await self.voiceCaptureSettings?.refresh()
                }
            }
        }
        captureSession = LiveCaptureSession(owner: owner, matrix: matrix, intake: intake,
                                            delivery: delivery, isCurrent: isCurrent)
        let shouldClearCapture = CaptureSessionContinuity.shouldClearActiveCapture(
            previousSessionOwner: previous,
            activeCaptureOwner: captureController?.inFlightCaptureOwner,
            nextOwner: owner
        )
        if previous != owner {
            resetRetiredCaptureState()
        }
        if shouldClearCapture {
            selectedCaptureAssistantUserID = nil
            captureController?.clearForAccountChange()
        }
        _ = retiredCaptureRoomCache.absorbPersistedConfirmed(
            RetiredCaptureRoomStore.load(for: owner.account.generation)
        )
        _ = retiredCaptureRoomCache.setCachedRegistrationRoomID(
            CaptureRegistrationCache.roomID(for: owner.account.generation)
        )
        if retiredCaptureRoomIDs != retiredCaptureRoomCache.retiredRoomIDs {
            retiredCaptureRoomIDs = retiredCaptureRoomCache.retiredRoomIDs
        }
        reconcileRetiredCaptureRooms(rooms: matrix.rooms, matrix: matrix)
        syncPrimaryCaptureDestinationCache()
        if previous != owner || voiceCaptureSettings == nil {
            voiceCaptureSettings = makeCaptureSettings(owner: owner)
        }
        captureStateRevision &+= 1
        captureConnectivityMonitor.start { [weak self] in
            self?.handleCaptureConnectivityRestored()
        }
        wakeCaptureWork()
    }

    private func handleCaptureConnectivityRestored() {
        guard let session = captureSession, session.isCurrent() else { return }
        _ = session.delivery.prepareForConnectivityRecovery()
        wakeCaptureWork()
    }

    private func retireCaptureWork() {
        captureConnectivityMonitor.stop()
        captureSession?.delivery.invalidatePreflightCache()
        lockedCaptureOwner = nil
        captureWake?.cancel()
        captureWake = nil
        captureWork?.cancel()
        captureWork = nil
        captureWorkRequested = false
        // A tap still waiting on this session fails now; the retired worker
        // only ever touches this session's own ledger.
        captureSession?.manualPasses.finish()
        cancelRetiredCaptureProbes(clearInFlight: true)
        captureSession?.delivery.resetLiveUploadProgress()
        captureSession = nil
        liveCaptureUploadAttempt = nil
        liveCaptureUploadMeasurement = nil
        captureChatRequest = nil
        if currentCaptureOwner == nil {
            selectedCaptureAssistantUserID = nil
            cachedPrimaryCaptureDestination = nil
            captureController?.clearForAccountChange()
        }
    }

    private func makeCaptureSettings(owner: CaptureQueue.Owner) -> VoiceCaptureSettingsModel {
        let userID = owner.account.userID
        return VoiceCaptureSettingsModel(state: captureSettingsState(owner: owner), operations: .init(
            refresh: { [weak self] in self?.captureSettingsState(owner: owner) ?? .init(signedIn: false) },
            allowMicrophone: { _ = await AVAudioApplication.requestRecordPermission() },
            allowRouting: { [weak self] confirming in
                guard let self, self.currentCaptureOwner == owner else { throw CancellationError() }
                self.syncPrimaryCaptureDestinationCache()
                guard let primary = self.primaryCaptureDestination else {
                    throw VoiceNoteMatrixError.unavailable
                }
                return try await self.captureTranscriptionConsent(for: primary, owner: owner, confirming: confirming)
            },
            createRoom: { [weak self] in
                guard let self, self.currentCaptureOwner == owner else { throw CancellationError() }
                self.syncPrimaryCaptureDestinationCache()
                guard self.primaryCaptureDestination != nil else { throw VoiceNoteMatrixError.unavailable }
            },
            cancel: { _ in throw CancellationError() },
            decide: { _, _ in throw CancellationError() },
            setAliases: { _, _ in throw CancellationError() },
            retryNow: { [weak self] in
                guard let self, self.currentCaptureOwner == owner,
                      let session = self.captureSession, session.isCurrent() else { throw CancellationError() }
                self.syncPrimaryCaptureDestinationCache()
                session.checkedTranscriptionConsent = false
                // The owner asked: run now, past the retry deadline
                // (REQ-CAPTURE-DELIVERY-01). Every other delivery gate holds.
                // The ticket binds this tap to the manual pass that serves
                // it, even when an automatic pass is running or follows.
                let passes = session.manualPasses
                let ticket = passes.request()
                guard let work = self.wakeCaptureWork() else {
                    passes.finish()
                    throw CancellationError()
                }
                _ = await work.value
                // That pass's own result: a failed item or a failed pass says
                // so; a hold it reached (e.g. consent) shows on its own row.
                guard session.isCurrent(),
                      let outcome = passes.outcome(for: ticket) else {
                    throw CancellationError()
                }
                try outcome.check()
            },
            allowHeldTranscription: { [weak self] id, confirming in
                guard let self, self.currentCaptureOwner == owner, let queue = self.captureQueue,
                      let item = try queue.items(accountUserID: userID).first(where: { $0.id == id }) else {
                    throw CaptureQueue.Failure.accountChanged
                }
                self.syncPrimaryCaptureDestinationCache()
                let target: CaptureDestination? = if let assistantID = item.targetAssistantUserID {
                    self.captureDestinations.first(where: { $0.assistantUserID == assistantID })
                } else {
                    self.primaryCaptureDestination
                }
                guard let target else { throw CaptureDelivery.Failure.roomChanged }
                return try await self.captureTranscriptionConsent(for: target, owner: owner, confirming: confirming)
            },
            checkHeldRecovery: { [weak self] id in
                guard let self, self.currentCaptureOwner == owner else { throw CaptureQueue.Failure.accountChanged }
                self.syncPrimaryCaptureDestinationCache()
                // A runtime renewal mid-check retires the session; the check
                // runs again, from the start, on its replacement.
                return try await MobileSessionSwapRetry.run(
                    current: { [weak self] in self?.currentCaptureSession(owner) },
                    onRetry: { LiveFlowLog.capture(.heldCheck, outcome: "session_swapped") }
                ) { session in
                    try await session.delivery.checkHeldRecovery(
                        id: id,
                        roster: { [weak self] in self?.captureRecoveryRoster() ?? .init(destinations: [], settled: false) },
                        syncObservedAt: { session.syncObservedAt },
                        refresh: { [weak self] wait in await self?.refreshForHeldRecovery(session, wait: wait) }
                    )
                }
            },
            confirmHeldRecovery: { [weak self] proposal in
                guard let self, self.currentCaptureOwner == owner else { throw CaptureQueue.Failure.accountChanged }
                self.syncPrimaryCaptureDestinationCache()
                // On a session swap the confirmation runs again on the
                // replacement with every gate: the fresh check must still
                // confirm exactly this proposal, or it comes back `.changed`.
                let result = try await MobileSessionSwapRetry.run(
                    current: { [weak self] in self?.currentCaptureSession(owner) },
                    onRetry: { LiveFlowLog.capture(.heldConfirm, outcome: "session_swapped") }
                ) { session in
                    try await session.delivery.confirmHeldRecovery(
                        proposal,
                        roster: { [weak self] in self?.captureRecoveryRoster() ?? .init(destinations: [], settled: false) },
                        syncObservedAt: { session.syncObservedAt },
                        refresh: { [weak self] wait in await self?.refreshForHeldRecovery(session, wait: wait) }
                    )
                }
                if result == .queued, self.currentCaptureSession(owner) != nil {
                    _ = await self.wakeCaptureWork()?.value
                }
                return result
            },
            deleteHeld: { [weak self] id in
                guard let self, self.currentCaptureOwner == owner, let queue = self.captureQueue,
                      let item = try queue.items(accountUserID: userID).first(where: { $0.id == id }) else {
                    throw CaptureQueue.Failure.accountChanged
                }
                // A recovery check or release for this recording finishes first.
                if self.captureSession?.delivery.isRecoveringHeld(id) == true {
                    throw CaptureQueue.Failure.invalidState
                }
                try queue.deleteHeld(id: id, owner: item.owner)
            },
            openChat: { [weak self] in
                guard let self, self.currentCaptureOwner == owner,
                      let primary = self.primaryCaptureDestination,
                      self.canOpenPushedRoom(primary.roomID) else { return }
                self.captureChatRequest = CaptureChatRequest(roomID: primary.roomID)
            },
            openSystemSettings: {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
        ))
    }

    /// The live capture session for `owner`, or nil when another account (or
    /// none) is current or the session's runtime has been retired.
    private func currentCaptureSession(_ owner: CaptureQueue.Owner) -> LiveCaptureSession? {
        guard currentCaptureOwner == owner, let session = captureSession, session.owner == owner,
              session.isCurrent() else { return nil }
        return session
    }

    /// Held-recording recovery checks today's joined cloud assistant rooms
    /// only, never the cold-launch primary cache.
    private func captureRecoveryRoster() -> CaptureDelivery.HeldRecoveryRoster {
        let rooms = liveMatrix?.roomRosterProvenance
        return .init(destinations: liveCaptureDestinations(),
                     settled: agentsRead.condition == .fresh && rooms == .synced,
                     why: "agents=" + Self.readConditionCode(agentsRead.condition)
                        + " rooms=" + Self.provenanceCode(rooms))
    }

    nonisolated private static func provenanceCode(_ provenance: LiveMatrixRosterProvenance?) -> String {
        switch provenance {
        case .synced: "synced"
        case .sdkCache: "sdk_cache"
        case .awaitingCache: "awaiting_cache"
        case nil: "no_session"
        }
    }

    /// Held-recording recovery found its inputs stale. Bring them up to date
    /// through the normal paths, within 12 s in total: read agents again if
    /// the last read is not fresh (`refreshAgentRoster`), wait for the room
    /// list to report a sync, and take the same catch-up checkpoint as
    /// `runCaptureWork`. The check then looks once more and shows a definite
    /// result; nothing here sends.
    private func refreshForHeldRecovery(_ session: LiveCaptureSession,
                                        wait: CaptureDelivery.HeldRecoveryWait) async {
        guard currentCaptureOwner == session.owner else { return }
        let started = ContinuousClock.now
        LiveFlowLog.capture(.heldRefresh, outcome: "started", code: wait.rawValue,
                            detail: captureRecoveryRoster().why)
        let finished = await MobileBoundedWait.run(atMost: .seconds(12)) { [weak self] in
            guard let self else { return }
            if self.agentsRead.condition != .fresh, let client = self.domainClient {
                _ = await self.refreshAgentRoster(using: client)
                LiveFlowLog.capture(.heldRefresh, outcome: "agents_read",
                                    code: Self.readConditionCode(self.agentsRead.condition))
            }
            // The room list reports its own sync; wait for it, bounded above.
            var polls = 0
            while self.liveMatrix?.roomRosterProvenance != .synced, polls < 40, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                polls += 1
            }
            // The checkpoint belongs to whichever session is live now: a
            // renewal during the refresh replaced the one the check began on.
            if let live = self.currentCaptureSession(session.owner) {
                self.syncPrimaryCaptureDestinationCache()
                let checkpoint = await self.captureCatchUpCheckpoint(live, force: true)
                LiveFlowLog.capture(.heldRefresh, outcome: "checkpoint",
                                    code: checkpoint ? (live === session ? "observed" : "observed_new_session") : "unavailable")
            }
        }
        let elapsed = ContinuousClock.now - started
        LiveFlowLog.capture(.heldRefresh, outcome: finished ? "finished" : "timed_out",
                            code: elapsed < .seconds(2) ? "lt2s" : elapsed < .seconds(6) ? "lt6s" : "lt12s",
                            detail: captureRecoveryRoster().why)
    }

    /// An authenticated catch-up read of the primary assistant room (or any
    /// live assistant room) supplies a fresh sync checkpoint when the room
    /// list had no new publication. `force` takes one regardless of age.
    @discardableResult
    private func captureCatchUpCheckpoint(_ session: LiveCaptureSession, force: Bool) async -> Bool {
        guard force || Date().timeIntervalSince(session.syncObservedAt ?? .distantPast) >= 120,
              let roomID = primaryCaptureDestination?.roomID ?? liveCaptureDestinations().first?.roomID,
              (try? await session.matrix.captureHistory(roomID: roomID, from: nil, limit: 1)) != nil,
              session.isCurrent() else { return false }
        session.syncObservedAt = .now
        return true
    }

    private func captureSettingsState(owner: CaptureQueue.Owner) -> VoiceCaptureSettingsState {
        // Another account (or none) is current: this page shows nothing of `owner`'s.
        guard UIApplication.shared.isProtectedDataAvailable, currentCaptureOwner == owner,
              let queue = captureQueue else { return .locked }
        // Delivery detached (relaunch, reconnect): keep listing the recordings, read-only.
        guard captureSession != nil else { return captureHistoryState(owner: owner) }
        syncPrimaryCaptureDestinationCache()
        let userID = owner.account.userID
        let items = (try? queue.items(accountUserID: userID)) ?? []
        let local = VoiceCaptureSettingsState.project(queue: items, file: { item in
            guard item.state != .unrecoverable, let ogg = try? queue.files(id: item.id, owner: item.owner).ogg,
                  FileManager.default.fileExists(atPath: ogg.path) else { return nil }
            return ogg
        })
        let delivery = captureSession?.delivery
        let recordings = VoiceCaptureSettingsState.projectRecordings(
            queue: items,
            evidence: (try? delivery?.deliveryEvidence()) ?? [],
            unconfirmed: (try? delivery?.unconfirmedSends()) ?? [],
            jobs: (try? delivery?.jobs()) ?? [],
            primaryAssistantUserID: captureDestinations.first?.assistantUserID,
            liveUploadingID: delivery?.liveUploadAttempt?.recordingID
        )
        let microphone: VoiceCaptureSettingsState.Microphone = switch AVAudioApplication.shared.recordPermission {
        case .granted: .allowed
        case .denied: .denied
        default: .undetermined
        }
        let destinations = captureDestinations
        let primary = destinations.first
        let hasConsent = primary.map {
            AIProviderConsentPolicy.allowsAssistantContent(aiProviderConsent)
                && VoiceCaptureTranscriptionConsentCache.isGranted(
                    userID: userID,
                    assistantUserID: $0.assistantUserID
                )
        } ?? false
        let roomState: VoiceCaptureSettingsState.Room = if captureRosterSettledWithoutCloudAssistant {
            .unavailable
        } else if primary != nil {
            .ready
        } else {
            .needed
        }
        let agents = destinations.map {
            VoiceCaptureSettingsState.Agent(userID: $0.assistantUserID, name: $0.name, aliases: [])
        }
        return .init(
            microphone: microphone,
            routingConsent: hasConsent,
            room: roomState,
            liveActivitiesEnabled: captureActivity.isEnabled,
            agents: agents,
            commands: [],
            confirmations: [],
            waiting: local.waiting,
            recovered: local.recovered,
            held: local.held,
            recordings: recordings
        )
    }

    private func cancelRetiredCaptureProbes(clearInFlight: Bool = true) {
        retiredCaptureProbeToken &+= 1
        retiredCaptureProbeTask?.cancel()
        retiredCaptureProbeTask = nil
        if clearInFlight {
            retiredCaptureRoomCache.clearInFlight()
        }
    }

    private func resetRetiredCaptureState() {
        retiredCaptureProbeToken &+= 1
        retiredCaptureProbeTask?.cancel()
        retiredCaptureProbeTask = nil
        retiredCaptureProbeSessionID = nil
        retiredCaptureRoomCache.reset()
        retiredCaptureRoomIDs.removeAll()
    }

    private func retiredScrubbedAppIconCount(excluding retired: Set<String>) -> Int? {
        guard let home = lastAuthoritativeHome else { return nil }
        return Badge.appIconCount(home.rows.compactMap { row -> Badge.AppIconRow? in
            guard !retired.contains(row.roomID), !retired.contains(row.id) else { return nil }
            return Badge.AppIconRow(input: row.badgeInput, isListed: true,
                                    isJoined: !row.isInvitation, isHidden: false)
        } + home.companyAppIconRows)
    }

    private func handleConfirmedRetiredCaptureRooms(_ newlyConfirmed: Set<String>) {
        guard !newlyConfirmed.isEmpty else { return }
        if let generation = shareAccount?.generation ?? context?.installation.generation {
            RetiredCaptureRoomStore.record(newlyConfirmed, for: generation)
            widgetPublisher?.pruneRetiredRooms(
                retiredCaptureRoomIDs,
                accountGeneration: generation,
                recomputedAppIconCount: retiredScrubbedAppIconCount(excluding: retiredCaptureRoomIDs)
            )
            if chatListIsAuthoritative, let lastAuthoritativeHome {
                widgetPublisher?.observe(lastAuthoritativeHome, accountGeneration: generation,
                                         isAuthoritative: true,
                                         excludingRoomIDs: retiredCaptureRoomIDs)
            }
        }
        scrubRetiredCaptureRoomsFromSavedChatList()
    }

    private func scrubRetiredCaptureRoomsFromSavedChatList() {
        guard let scope = chatListSnapshotScope, let cached = savedChatList,
              context?.installation.id == scope.installationID,
              context?.runtime.ticket.session.userID == scope.accountID else { return }
        saveChatListSnapshot(eligibleRosterSnapshot(cached), for: scope)
    }

    private func reconcileRetiredCaptureRooms(rooms: [LiveMatrixRoomRow], matrix: LiveMatrixSession) {
        guard liveMatrix === matrix, !signOutInProgress, !rosterAccessWithdrawn else { return }
        let matrixID = ObjectIdentifier(matrix)
        if retiredCaptureProbeSessionID != matrixID {
            retiredCaptureProbeSessionID = matrixID
            cancelRetiredCaptureProbes(clearInFlight: true)
            retiredCaptureRoomCache.clearRetryCooldowns()
        }
        if retiredCaptureRoomCache.syncSessionEpoch(matrix.sessionEpoch) {
            cancelRetiredCaptureProbes(clearInFlight: false)
        }
        if let generation = shareAccount?.generation ?? context?.installation.generation {
            _ = retiredCaptureRoomCache.absorbPersistedConfirmed(
                RetiredCaptureRoomStore.load(for: generation)
            )
            _ = retiredCaptureRoomCache.setCachedRegistrationRoomID(
                CaptureRegistrationCache.roomID(for: generation)
            )
        }
        let newlyConfirmed = retiredCaptureRoomCache.absorbKnownMarkers(from: rooms)
        let current = retiredCaptureRoomCache.retiredRoomIDs
        if retiredCaptureRoomIDs != current {
            retiredCaptureRoomIDs = current
        }
        if !newlyConfirmed.isEmpty {
            handleConfirmedRetiredCaptureRooms(newlyConfirmed)
        }
        guard retiredCaptureProbeTask == nil else { return }
        let candidates = retiredCaptureRoomCache.claimRoomsToProbe(from: rooms)
        guard !candidates.isEmpty else { return }
        let epoch = matrix.sessionEpoch
        retiredCaptureProbeToken &+= 1
        let token = retiredCaptureProbeToken
        retiredCaptureProbeTask = Task { @MainActor [weak self, weak matrix] in
            var completedBatch = false
            defer {
                if let self, self.retiredCaptureProbeToken == token {
                    self.retiredCaptureProbeTask = nil
                    if !completedBatch {
                        self.retiredCaptureRoomCache.clearInFlight()
                    }
                }
            }
            for roomID in candidates {
                guard !Task.isCancelled, let self, let matrix,
                      self.liveMatrix === matrix,
                      !self.signOutInProgress, !self.rosterAccessWithdrawn,
                      matrix.sessionEpoch == epoch else { return }
                let result = await matrix.probeCaptureRoomMarker(roomID: roomID)
                guard !Task.isCancelled, self.liveMatrix === matrix,
                      !self.signOutInProgress, !self.rosterAccessWithdrawn,
                      matrix.sessionEpoch == epoch else { return }
                if self.retiredCaptureRoomCache.finishProbe(roomID: roomID, result: result) {
                    self.retiredCaptureRoomIDs = self.retiredCaptureRoomCache.retiredRoomIDs
                    self.handleConfirmedRetiredCaptureRooms([roomID])
                }
            }
            completedBatch = true
            guard !Task.isCancelled, let self, let matrix,
                  self.liveMatrix === matrix,
                  self.retiredCaptureProbeToken == token,
                  !self.signOutInProgress, !self.rosterAccessWithdrawn,
                  matrix.sessionEpoch == epoch else { return }
            self.retiredCaptureProbeTask = nil
            self.reconcileRetiredCaptureRooms(rooms: matrix.rooms, matrix: matrix)
        }
    }

    private func refreshRetiredCaptureRoomAccountData(matrix: LiveMatrixSession) async {
        guard liveMatrix === matrix, !signOutInProgress, !rosterAccessWithdrawn else { return }
        let epoch = matrix.sessionEpoch
        let roomID = await matrix.cachedCaptureRoomAccountDataID()
        guard liveMatrix === matrix, !signOutInProgress, !rosterAccessWithdrawn,
              matrix.sessionEpoch == epoch else { return }
        _ = retiredCaptureRoomCache.recordAccountDataRoomID(roomID)
        reconcileRetiredCaptureRooms(rooms: matrix.rooms, matrix: matrix)
    }

    private func bindCaptureRegistration(_ roomID: String?, owner: CaptureQueue.Owner) {
        captureRegistration = roomID.map { (owner, $0) }
        UserDefaults.standard.set(roomID, forKey: CaptureRegistrationCache.key(for: owner.account.generation))
    }

    private static func captureAliasesKey(userID: String) -> String {
        let digest = SHA256.hash(data: Data(userID.utf8)).map { String(format: "%02x", $0) }.joined()
        return "capture.aliases." + digest
    }

    /// Checks whether the primary cloud assistant already has MSC4133
    /// transcription consent in Matrix global account data and warms the local
    /// cache so accounts that already sent a voice note are immediately ready.
    private func restoreCaptureAssistantReady(_ session: LiveCaptureSession) async {
        syncPrimaryCaptureDestinationCache()
        guard let primary = primaryCaptureDestination else { return }
        if session.checkedTranscriptionConsent,
           session.checkedAssistantUserID == primary.assistantUserID {
            return
        }
        let userID = session.owner.account.userID
        // A mark from before providers were recorded is checked once online
        // (read-only) so a provider switch since then cannot stay "ready".
        if VoiceCaptureTranscriptionConsentCache.grantedProvider(userID: userID,
                                                                 assistantUserID: primary.assistantUserID) != nil {
            session.checkedTranscriptionConsent = true
            session.checkedAssistantUserID = primary.assistantUserID
            return
        }
        guard let room = try? session.matrix.room(id: primary.roomID) else { return }
        do {
            let decision = try await session.matrix.voiceNoteConsent(
                room: room,
                assistantID: primary.assistantUserID,
                confirmed: nil,
                isCurrent: session.isCurrent
            )
            guard session.isCurrent() else { return }
            VoiceCaptureTranscriptionConsentCache.record(decision, userID: userID,
                                                         assistantUserID: primary.assistantUserID)
            captureStateRevision &+= 1
            switch decision {
            case .allowed, .required:
                session.checkedTranscriptionConsent = true
                session.checkedAssistantUserID = primary.assistantUserID
            case .unavailable:
                break
            }
        } catch {
            Self.captureLog.debug("Existing assistant voice transcription consent could not be checked")
        }
    }

    private func captureSyncObserved(_ matrix: LiveMatrixSession) {
        guard let session = captureSession, session.matrix === matrix, session.isCurrent() else { return }
        if matrix.roomRosterProvenance == .synced { session.syncObservedAt = .now }
        syncPrimaryCaptureDestinationCache()
        wakeCaptureWork()
    }

    /// A pass skips the journal's retry deadline only when the owner's
    /// explicit "Try now" registered with the session's `manualPasses` before
    /// it started. Automatic wakes keep it. When the worker stops for any
    /// reason, a tap it did not serve fails instead of lingering.
    @discardableResult
    func wakeCaptureWork() -> Task<Bool, Never>? {
        guard let session = captureSession, session.isCurrent() else { return nil }
        captureWake?.cancel()
        captureWake = nil
        if let captureWork {
            captureWorkRequested = true
            return captureWork
        }
        let passes = session.manualPasses
        let task = Task { [weak self] in
            let backgroundAssertion = LiveBackgroundAssertion(name: "atum.capture-delivery")
            defer { backgroundAssertion.end() }
            var success = false
            // Cancelled, expired or retired: a queued tap this worker never
            // served is answered as failed, not consumed by a later wake.
            await passes.serve({ ignoreBackoff in
                guard let self else { return .passFailed }
                self.captureWorkRequested = false
                let pass = await self.runCaptureWork(session, ignoreBackoff: ignoreBackoff)
                success = pass.success
                return pass.outcome
            }, again: {
                guard let self else { return false }
                return self.captureSession === session && self.captureWorkRequested
            })
            guard let self else { return false }
            if self.captureSession === session {
                self.captureWork = nil
                self.scheduleCaptureWake(session)
            }
            return success
        }
        captureWork = task
        return task
    }

    /// `success` keeps its meaning for background delivery; `outcome` is the
    /// pass's own result, reported to a "Try now" it served.
    private func runCaptureWork(_ session: LiveCaptureSession, ignoreBackoff: Bool = false) async
        -> (success: Bool, outcome: CaptureManualPasses.Outcome) {
        await recoverCaptureAtLaunch()
        guard !Task.isCancelled, session.isCurrent() else { return (false, .passFailed) }
        await restoreCaptureAssistantReady(session)
        guard !Task.isCancelled, session.isCurrent() else { return (false, .passFailed) }

        // An authenticated catch-up read of the primary assistant room supplies
        // a fresh checkpoint when the room list had no new publication.
        if primaryCaptureDestination != nil { await captureCatchUpCheckpoint(session, force: false) }
        let observedAt = session.syncObservedAt
        var success = true
        var failures: [UUID: String]?
        do {
            failures = try await session.delivery.deliverToAssistant(syncObservedAt: observedAt,
                                                                     ignoreBackoff: ignoreBackoff)
        } catch { success = false }
        // Settle completion UI even when another capture in the pass failed.
        if session.isCurrent() { await captureController?.refreshDeliveryFeedback(owner: session.owner) }
        if session.isCurrent() { await voiceCaptureSettings?.refresh() }
        return (success, CaptureManualPasses.Outcome(passSucceeded: success && session.isCurrent(), failures: failures))
    }

    private func scheduleCaptureWake(_ session: LiveCaptureSession) {
        guard session.isCurrent(), let queue = captureQueue else { return }
        let retry = try? session.delivery.nextDeliveryRetry()
        let hasQueued = (try? queue.items(accountUserID: session.owner.account.userID).contains {
            !$0.isHeld && [.queued, .uploading, .sent].contains($0.state)
        }) ?? false
        let catchUp: Date? = hasQueued ? .now + 120 : nil
        let next = [retry, catchUp].compactMap { $0 }.min()
        LiveCaptureRuntime.scheduleDelivery(at: next)
        guard isSceneActive, let next else { return }
        captureWake = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(1, next.timeIntervalSinceNow))) } catch { return }
            self?.captureWake = nil
            if LiveScenePhaseRelay.shared.phase == .active { self?.wakeCaptureWork() }
        }
    }

    func prepareForCaptureIntent() async {
        if captureController?.recordingID != nil { return }
        await recoverCaptureAtLaunch()
        if hydrateLockedColdLaunchCaptureIfEligible(
            isProtectedDataUnavailableOrLocking: CaptureDeviceLockState.shared.isProtectedDataUnavailableOrLocking,
            isProtectedDataAvailable: UIApplication.shared.isProtectedDataAvailable
        ) {
            return
        }
        lockedCaptureOwner = nil
        await bootstrap()
        if let session = captureSession, session.isCurrent() {
            await restoreCaptureAssistantReady(session)
        }
    }

    /// Immediately and synchronously fences locked/background voice capture
    /// access whenever the session is locally revoked (`endStrandedSession`) or
    /// the server accepts account deletion, before any async teardown begins.
    func fenceCaptureAccessForRevokedOrDeletedAccount(defaults: UserDefaults? = nil) {
        let resolvedDefaults = defaults ?? captureDefaults
        let knownGeneration = context?.installation.generation
            ?? lockedCaptureOwner?.account.generation
            ?? captureSession?.owner.account.generation
            ?? CaptureOwnerCache.load(defaults: resolvedDefaults)?.account.generation
            ?? CaptureOwnerCache.activeGeneration(defaults: resolvedDefaults)
        accountAccessFenced = true
        cancelScheduledDomainReads()
        syncCompanyBotProfile()
        resetMobileWorkStore()
        resetCompanyWorkForSignOut()
        lockedCaptureOwner = nil
        CaptureOwnerCache.clear(defaults: resolvedDefaults)
        if let knownGeneration {
            CapturePrimaryAssistantCache.clear(generation: knownGeneration, defaults: resolvedDefaults)
        }
        cachedPrimaryCaptureDestination = nil
        selectedCaptureAssistantUserID = nil
        captureController?.clearForAccountChange()
        captureStateRevision &+= 1
    }

    @discardableResult
    func hydrateLockedColdLaunchCaptureIfEligible(
        isProtectedDataUnavailableOrLocking: Bool,
        isProtectedDataAvailable: Bool,
        defaults: UserDefaults? = nil
    ) -> Bool {
        guard !accountAccessFenced else { return false }
        let resolvedDefaults = defaults ?? captureDefaults
        let hasPendingSignOut = localSignOut?.hasPendingJournal ?? false
        let cachedOwner = CaptureOwnerCache.load(defaults: resolvedDefaults)
        let installation = installationCheckForLockedCapture(isProtectedDataAvailable: isProtectedDataAvailable)
        guard let owner = CaptureSessionContinuity.validatedLockedColdLaunchOwner(
            stageIsBooting: stage == .booting,
            isProtectedDataUnavailableOrLocking: isProtectedDataUnavailableOrLocking,
            hasPendingLocalSignOut: hasPendingSignOut,
            cachedOwner: cachedOwner,
            installation: installation
        ) else {
            return false
        }
        lockedCaptureOwner = owner
        cachedPrimaryCaptureDestination = CapturePrimaryAssistantCache
            .load(generation: owner.account.generation, defaults: resolvedDefaults)
            .map { (owner, $0) }
        captureStateRevision &+= 1
        Self.captureLog.info("Admitted locked cold-launch capture owner from cache")
        return true
    }

    private func installationCheckForLockedCapture(
        isProtectedDataAvailable: Bool
    ) -> CaptureSessionContinuity.InstallationCheck {
        guard marker.hasActiveInstallationFile() else { return .missing }
        do {
            if let installation = try marker.load() {
                return .matched(installation.generation)
            }
            return .missing
        } catch {
            if !isProtectedDataAvailable {
                return .unreadableWhileLocked(hasActiveFile: marker.hasActiveInstallationFile())
            }
            return .unreadableWhileUnlocked
        }
    }

    /// Acceptance is irreversible. The sheet and flow can both report it,
    /// and later local sign-out can fail before phone cleanup runs.
    func accountDeletionAccepted(owner: String) {
        guard context?.runtime.ticket.session.userID == owner, !accountAccessFenced else { return }
        fenceCaptureAccessForRevokedOrDeletedAccount()
        if usesLiveAccountCleanup {
            mobileWorkStore.wipeForAccountDeletion(owner: owner, vault: SecureEnclavePhoneKeyVault())
        }
        resetCompanyWorkForSignOut()
    }

    func signOutAfterAccountDeletion(owner: String) async -> AccountSignOutResult {
        guard context?.runtime.ticket.session.userID == owner else { return .failed }
        accountDeletionAccepted(owner: owner)
        return await signOut(confirmedRecoverySaved: true, allowUnfinishedRecovery: true,
                             preserveHistory: false, deletingAccount: true)
    }

    private func purgeCaptureForDeletion(owner: CaptureQueue.Owner) async throws {
        let userID = owner.account.userID
        retireCaptureWork()
        await recoverCaptureAtLaunch()
        if let controller = captureController {
            // Sign-out is already fencing both start and delivery. Give an
            // already-started writer time to close before deleting its files.
            let deadline = ContinuousClock.now + .seconds(12)
            capture: while true {
                switch controller.state {
                case let .recording(capture):
                    await controller.stopAndSend(captureID: capture.id, trigger: .activityDismissed)
                case .starting, .saving:
                    guard ContinuousClock.now < deadline else { throw CaptureQueue.Failure.invalidState }
                    try await Task.sleep(for: .milliseconds(50))
                case .idle, .completed:
                    break capture
                }
            }
        }
        try captureQueue?.deleteAccount(userID: userID)
        bindCaptureRegistration(nil, owner: owner)
        RetiredCaptureRoomStore.clear(generation: owner.account.generation)
        CapturePrimaryAssistantCache.clear(generation: owner.account.generation, defaults: captureDefaults)
        CaptureOwnerCache.clear(defaults: captureDefaults)
        lockedCaptureOwner = nil
        resetRetiredCaptureState()
        cachedPrimaryCaptureDestination = nil
        selectedCaptureAssistantUserID = nil
        VoiceCaptureConsent.withdraw(for: userID)
        VoiceCaptureTranscriptionConsentCache.clear(for: userID)
        UserDefaults.standard.removeObject(forKey: Self.captureAliasesKey(userID: userID))
    }

    func runBackgroundCaptureDelivery(
        isProtectedDataUnavailableOrLocking: @MainActor () -> Bool = {
            CaptureDeviceLockState.shared.startObserving()
            return CaptureDeviceLockState.shared.isProtectedDataUnavailableOrLocking
        },
        scheduleDelivery: @MainActor (Date?) -> Void = LiveCaptureRuntime.scheduleDelivery
    ) async -> Bool {
        if stage == .booting && isProtectedDataUnavailableOrLocking() {
            Self.captureLog.info("Deferring background capture delivery while device is locked")
            scheduleDelivery(.now + 120)
            return false
        }
        await bootstrap()
        guard !Task.isCancelled else { return false }
        if let captureWork { return await captureWork.value }
        guard let work = wakeCaptureWork() else { return false }
        return await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
    }

    func stopQueuedCaptureFromNotification(_ id: UUID) async {
        await bootstrap()
        guard let session = captureSession, session.isCurrent() else { return }
        do {
            try await captureNotificationStop.perform(id, cancel: { captureID in
                _ = try await session.intake.cancel(captureID: captureID)
            })
            if session.isCurrent() {
                session.delivery.resumeStatusPolling()
                wakeCaptureWork()
            }
        } catch {
            Self.captureLog.error("Capture notification stop could not be confirmed")
        }
    }

    private func withdrawRosterDisplay() {
        rosterAccessWithdrawn = true
        clearChatListSnapshot()
        syncWidgetPublisherAuthorization()
        nativeDisplay.finishRoster(.failure(.denied), request: nativeDisplay.begin(.roster))
        assistantProjections.reconcileAssistants([])
        assistantRoster = MobileAssistantRoster()
        retiredAssistantRoomIDs.removeAll()
        resetRetiredCaptureState()
        lastAuthoritativeHome = nil
        departedAssistantIDs.removeAll()
        agentsRead.clear()
        liveMatrix?.clearRosterDisplay()
    }

    private func snapshotAssistantRetired(_ row: ChatListSnapshot.Room) -> Bool {
        let id = row.assistantID ?? (row.id.hasPrefix("agent:") ? String(row.id.dropFirst(6)) : nil)
        if let id, let nativeID = try? NativeID(id), assistantRoster.retiredIDs.contains(nativeID) { return true }
        if let principal = row.assistantPrincipal, let nativeID = try? NativeID(principal),
           assistantRoster.retiredPrincipals.contains(nativeID) { return true }
        return row.assistantMatrixUserID.map(assistantRoster.retiredMatrixUsers.contains) == true
    }

    private func eligibleRosterSnapshot(_ rows: [ChatListSnapshot.Room]) -> [ChatListSnapshot.Room] {
        let matrix = liveMatrix
        let liveByID = Dictionary((matrix?.rooms ?? []).map { ($0.roomID, $0) }, uniquingKeysWith: { first, _ in first })
        let exited = exitedPersonalChatRoomIDs
        return rows.filter { row in
            guard !snapshotAssistantRetired(row), !isPrivateCosHomeRow(row),
                  !isRetiredCaptureRoom(row) else { return false }
            guard let roomID = row.previewRoomKey, roomID.hasPrefix("!") else { return true }
            guard !exited.contains(roomID), !retiredAssistantRoomIDs.contains(roomID) else { return false }
            guard !hiddenRooms.isHidden(roomID: roomID, latestTimestamp: liveByID[roomID]?.latestTimestamp)
            else { return false }
            switch companyWorkspace.roomClassification(roomID) {
            case .conversation, .privateCos, .notesSelf, .quarantined: return false
            case .company where row.kind == .group: return false
            default: break
            }
            if row.kind != .invitation, matrix?.rosterMembershipWasLost(roomID) == true { return false }
            if let room = liveByID[roomID] {
                if room.isCaptureRoom || MobileRoomTypePolicy.isHiddenFromChats(room.roomType) || TeamSpaceRoomType.isClaimed(room.roomType) {
                    return false
                }
                if row.isAssistantConversation {
                    if room.membersCurrent && room.memberCount > 2 { return false }
                    if room.memberCount <= 2, room.memberUserIDs.count == 1,
                       assistantRoster.retiredMatrixUsers.contains(room.memberUserIDs[0]) { return false }
                    if room.membersCurrent, let user = row.assistantMatrixUserID,
                       !room.memberUserIDs.contains(user) { return false }
                }
            }
            return true
        }
    }

    /// Commit rendered rows before another partial publication can erase
    /// them. An unsettled publication only contributes ready conversations.
    func recordChatListSnapshot(scope: ChatListSnapshotSession.Scope?, rows: [HomeRow], home: HomePresentation) {
        guard let scope, scope == chatListSnapshotScope, !signOutInProgress, !rosterAccessWithdrawn,
              let matrix = liveMatrix,
              context?.installation.id == scope.installationID,
              context?.runtime.ticket.session.userID == scope.accountID else { return }
        if chatListIsAuthoritative, home.rowsProvenance == .live {
            lastAuthoritativeHome = home
        }
        if let shareAccount {
            widgetPublisher?.observe(home, accountGeneration: shareAccount.generation,
                                     isAuthoritative: chatListIsAuthoritative,
                                     excludingRoomIDs: retiredCaptureRoomIDs)
        }
        let snapshot = rows.map { row in
            var snapshot = row.snapshotRow
            if let agent = assistantRoster.agents.first(where: { $0.id.rawValue == row.assistantID }) {
                snapshot.assistantPrincipal = agent.principal.rawValue
                snapshot.assistantMatrixUserID = agent.matrixUser?.rawValue
            }
            return snapshot
        }
        let current = eligibleRosterSnapshot(snapshot)
        let cached = cachedChatList
        let resolved: [ChatListSnapshot.Room]
        if chatListIsAuthoritative {
            resolved = ChatListSnapshot.authoritative(cached: cached, live: current)
        } else {
            let joined = current.filter(\.isAssistantConversation)
            guard !joined.isEmpty else { return }
            resolved = ChatListSnapshot.merged(cached: cached, live: joined, liveIsAuthoritative: false)
        }
        let hidden = matrix.hiddenUpgradePredecessors(visibleRoomIDs: Set(resolved.map(\.roomID)))
        // A rendered Home update can arrive after a newer Matrix invalidation.
        saveChatListSnapshot(removingInvalidatedPreviews(from: resolved.filter { !hidden.contains($0.roomID) },
                                                         using: matrix, rooms: matrix.rooms),
                             for: scope)
    }

    /// Clear proven invalidations even when Home is hidden or its catalogs
    /// are still loading. A missing room-list row alone is transient.
    private func invalidateCachedRosterPreviews(using matrix: LiveMatrixSession, rooms: [LiveMatrixRoomRow]) {
        guard let scope = chatListSnapshotScope, let cached = savedChatList,
              context?.installation.id == scope.installationID,
              context?.runtime.ticket.session.userID == scope.accountID else { return }
        for row in cached where row.isAssistantConversation && matrix.rosterMembershipWasLost(row.roomID) {
            if let id = row.assistantID { departedAssistantIDs.insert(id) }
        }
        saveChatListSnapshot(removingInvalidatedPreviews(from: eligibleRosterSnapshot(cached),
                                                         using: matrix, rooms: rooms), for: scope)
    }

    private func removingInvalidatedPreviews(from snapshot: [ChatListSnapshot.Room], using matrix: LiveMatrixSession,
                                             rooms: [LiveMatrixRoomRow]) -> [ChatListSnapshot.Room] {
        let states = Dictionary(rooms.map { ($0.roomID, $0.localPreviewFallbackState ?? $0.previewState) },
                                uniquingKeysWith: { first, _ in first })
        let evidence = matrix.rosterPreviewEvidence
        return snapshot.compactMap { row -> ChatListSnapshot.Room? in
            guard let roomID = row.previewRoomKey, roomID.hasPrefix("!"), row.kind != .invitation else { return row }
            if matrix.rosterMembershipWasLost(roomID) { return nil }
            let identity = row.previewIdentity ?? .init(senderID: nil, backingEventIDs: [])
            let invalidated = row.hasSemanticPreview && evidence.invalidates(identity, in: roomID)
            let state = invalidated ? .invalidated : states[roomID]
            guard let state, state.clearsCachedPreview else { return row }
            if row.previewState == state, row.latestEventAt == nil, row.previewIdentity == nil { return row }
            var cleared = row
            cleared.discardPreview()
            cleared.previewState = state
            return cleared
        }
    }

    private func saveChatListSnapshot(_ snapshot: [ChatListSnapshot.Room], for scope: ChatListSnapshotSession.Scope) {
        guard snapshot != savedChatList, scope == chatListSnapshotScope else { return }
        savedChatList = snapshot
        // The rows above are current at once; the encode and the file write
        // run off the main actor, one per burst (`ChatListSnapshotSession`).
        try? chatListSnapshots.schedule(snapshot, for: scope)
    }

    /// The scene is leaving the foreground: waiting rows go to disk now.
    func flushChatListSnapshot() {
        chatListSnapshots.flush()
    }

    private func clearChatListSnapshot() {
        savedChatList = nil
        chatListSnapshotScope = nil
        lastAuthoritativeHome = nil
        chatListSnapshots.retire()
    }

    /// Sign-out removes device-local model faces, catalog avatars, legacy
    /// thumbnails, staged shares and the notification room directory.
    private func clearAccountCaches(accountID: String?) async {
        ModelNameMemory.clear(accountID: accountID)
        bindWidgetPublisher(nil)
        modelBootstrapStore.reset(clearDurableCache: true, accountID: accountID)
        clearChatMemoryAccountScope()
        WorkStartupReads.shared.reset()
        await shareIntake.clearAccount()
        await AvatarDiskCache().removeAll()
        NotificationRoomPublisher.removeAll()
    }

    private var shareAccount: ShareAccount? {
        guard case .signedIn = stage, !signOutInProgress, let ticket = context?.runtime.ticket else { return nil }
        return ShareAccount(userID: ticket.session.userID, generation: ticket.generation)
    }

    func shareIntakeInput(rooms: [LiveProductRoom]) -> ShareIntake.Input? {
        guard let account = shareAccount, let session = liveMatrix, session.isReady, session.hasPublishedRooms else { return nil }
        let directory = ShareIntake.directory(account: account, products: rooms, rooms: session.rooms,
                                             workspace: companyWorkspace, allows: allowsShareTarget)
            // REL-B2: no chat an assistant reads in the Share sheet until
            // Allow: assistant chats, and groups or team rooms with an
            // assistant member (finalize (b)).
            .admittingAssistants(AIProviderConsentPolicy.allowsAssistantContent(aiProviderConsent),
                                 gatedRoomIDs: aiConsentGatedRoomIDs(session.rooms.map(\.roomID)))
        return ShareIntake.Input(directory: directory, sessionID: ObjectIdentifier(session))
    }

    // MARK: REL-B2 third-party AI consent

    /// The signed-in account's answer to "Allow third-party AI for
    /// assistants?"; nil until asked. Read from the device cache on each
    /// access, so an account switch reads that account's own answer.
    var aiProviderConsent: AIProviderConsentChoice? {
        _ = aiConsentRevision
        guard case let .signedIn(account) = stage else { return nil }
        return aiConsentStore.choice(accountID: account.matrixUserID)
    }

    /// Whether the account's copy has been read this session (or the read
    /// gave up), so the post-sign-in question may ask without overriding an
    /// answer given on another device.
    var aiProviderConsentSettled: Bool {
        guard case let .signedIn(account) = stage else { return false }
        return aiConsentSettledAccount == account.matrixUserID
    }

    /// Allow or Not now, from the post-sign-in question, a chat's card or
    /// Settings. The device cache is written at once (nothing can fail or
    /// hold sign-in); the account's copy follows in the background, and a
    /// failed write is retried by the next sync (the device answer is newer).
    func setAIProviderConsent(_ choice: AIProviderConsentChoice) {
        guard case let .signedIn(account) = stage else { return }
        let record = AIProviderConsentRecord(choice: choice,
                                             updatedAt: Int64(Date().timeIntervalSince1970 * 1_000))
        aiConsentStore.store(record, accountID: account.matrixUserID)
        aiConsentSettledAccount = account.matrixUserID
        aiConsentPromptRequested = false
        aiConsentRevision &+= 1
        captureSession?.delivery.invalidatePreflightCache()
        LiveFlowLog.session(.aiProviderConsent, outcome: choice.rawValue)
        aiConsentInputsChanged(answerChanged: true)
        // An Allow wakes the session's queues once a server read confirms it.
        if choice == .allowed { Task { @MainActor [weak self] in _ = await self?.reconcileAIProviderConsent() } }
        guard let current = context else { return }
        Task { @MainActor in
            do {
                try await current.runtime.client.setAccountData(eventType: AIProviderConsentRecord.accountDataType,
                                                                content: record.accountDataJSON)
            } catch {
                LiveFlowLog.session(.aiProviderConsent, outcome: "account_write_failed")
            }
        }
    }

    /// Reads the account's copy and reconciles the device cache with it:
    /// on session readiness and initial sync, on foreground return and sync
    /// recovery, and right before every assistant handoff
    /// (`aiConsentFreshAnswer`). The SDK's account-data listener only takes
    /// the standard types (`AccountDataEventType`), not
    /// `io.atum.ai_provider_consent`, so the phone reads at these moments
    /// instead. Concurrent callers share one read. True when the
    /// homeserver's copy was read.
    @discardableResult
    func reconcileAIProviderConsent() async -> Bool {
        if let running = aiConsentSyncTask { return await running.value }
        // P0: an explicit `Task<Bool, Never>`; a closure ending in `self?.…`
        // would infer an optional result.
        let task = Task<Bool, Never> { @MainActor [weak self] in
            guard let self else { return false }
            return await self.syncAIProviderConsent()
        }
        aiConsentSyncTask = task
        let proven = await task.value
        if aiConsentSyncTask == task { aiConsentSyncTask = nil }
        return proven
    }

    /// R19 consent round 2 (F3): the account's CURRENT server decision,
    /// read now, for an assistant handoff (chat send, edit, retry, queue
    /// wake, Agent Screen). No cached window: a failed read is `unreadable`
    /// and the handoff waits. A device answer newer than the server's (an
    /// Allow tapped a moment ago whose upload is in flight) wins by time, as
    /// in `AIProviderConsentSync`.
    func aiConsentFreshAnswer() async -> AIProviderConsentFreshAnswer {
        guard case let .signedIn(account) = stage, !signOutInProgress else { return .unreadable }
        guard AIProviderConsentPolicy.allowsAssistantContent(aiProviderConsent) else { return .notAsked }
        let proven = await reconcileAIProviderConsent()
        guard proven, case let .signedIn(now) = stage, now.matrixUserID == account.matrixUserID,
              !signOutInProgress else { return .unreadable }
        return AIProviderConsentPolicy.allowsAssistantContent(aiProviderConsent) ? .allowed : .notAllowed
    }

    /// After sign-in, once the Matrix session can read account data: adopt
    /// the account's answer when it is newer (a new phone never asks again),
    /// or upload the device's when the account lacks it or it is older.
    /// True when the homeserver's copy was read.
    private func syncAIProviderConsent() async -> Bool {
        guard case let .signedIn(account) = stage, !signOutInProgress,
              let current = context, let matrix = liveMatrix, matrix.isReady else { return false }
        let accountID = account.matrixUserID
        let remote: AIProviderConsentRecord?
        var proven = false
        do {
            // The homeserver's copy: authoritative even before this session
            // has synced, and current even when another device changed it
            // since the last sync.
            remote = AIProviderConsentRecord.decode(accountDataJSON: try await matrix.serverGlobalAccountData(
                eventType: AIProviderConsentRecord.accountDataType))
            proven = true
        } catch {
            // Offline or refused: the SDK's synced store still answers for
            // the post-sign-in question, but proves nothing for assistant
            // sends.
            guard FirstRunMarkerReadiness.canRead(sessionReady: matrix.isReady,
                                                  completedInitialSync: matrix.hasCompletedInitialSync) else {
                return false
            }
            do {
                remote = AIProviderConsentRecord.decode(accountDataJSON: try await current.runtime.client.accountData(
                    eventType: AIProviderConsentRecord.accountDataType))
            } catch {
                LiveFlowLog.session(.aiProviderConsent, outcome: "account_read_failed")
                settleAIProviderConsent(accountID: accountID)
                return false
            }
        }
        guard case let .signedIn(now) = stage, now.matrixUserID == accountID,
              context?.runtime === current.runtime, liveMatrix === matrix else { return false }
        let resolution = AIProviderConsentSync.resolve(local: aiConsentStore.record(accountID: accountID),
                                                       remote: remote)
        if let adopt = resolution.adopt {
            let changed = aiConsentStore.choice(accountID: accountID) != adopt.choice
            aiConsentStore.store(adopt, accountID: accountID)
            aiConsentRevision &+= 1
            captureSession?.delivery.invalidatePreflightCache()
            LiveFlowLog.session(.aiProviderConsent, outcome: "account_adopted")
            if changed { aiConsentInputsChanged(answerChanged: true) }
        }
        settleAIProviderConsent(accountID: accountID)
        if proven {
            matrix.lifecycle?.consentAnswerRead(
                allowed: AIProviderConsentPolicy.allowsAssistantContent(aiConsentStore.choice(accountID: accountID)))
        }
        if let upload = resolution.upload {
            do {
                try await current.runtime.client.setAccountData(eventType: AIProviderConsentRecord.accountDataType,
                                                                content: upload.accountDataJSON)
            } catch {
                LiveFlowLog.session(.aiProviderConsent, outcome: "account_write_failed")
            }
        }
        return proven
    }

    /// The account's copy could not be read in time: the device cache
    /// decides, so the question is never held back for good.
    func settleAIProviderConsent() {
        guard case let .signedIn(account) = stage else { return }
        settleAIProviderConsent(accountID: account.matrixUserID)
    }

    private func settleAIProviderConsent(accountID: String) {
        guard aiConsentSettledAccount != accountID else { return }
        aiConsentSettledAccount = accountID
    }

    /// Finalize (b), R19 consent round 2 (F4): whether this room's composer
    /// shows the consent card, and whether Share or Forward leaves it out.
    /// Only on POSITIVE identification by the shared rule
    /// (`AIProviderConsentPolicy.gatesRoom`): the person's assistant chat, a
    /// Chief of Staff room, a company thread bound to its agent, or a room
    /// with one of the account's agents or a company agent among its known
    /// members. A room whose members or agent roster are still loading is
    /// never gated here (a people chat never shows the AI question); its
    /// sends, Shares and Forwards meet the dispatch fence instead
    /// (`aiConsentDispatch`), which waits for the members and holds.
    ///
    /// `focusedContext` is a focused thread store's own context: a Team Space
    /// thread carries its company-agent binding there, not in the room's.
    func aiConsentGatesRoom(roomID: String, focusedContext: RoomContext? = nil) -> Bool {
        let choice = aiProviderConsent
        guard case let .signedIn(account) = stage,
              !AIProviderConsentPolicy.allowsAssistantContent(choice) else { return false }
        let room = liveMatrix?.rooms.first(where: { $0.roomID == roomID })
        let present = room.map { Set($0.memberUserIDs).union($0.memberProfiles.map(\.userID)) } ?? []
        if let focusedContext,
           AIProviderConsentPolicy.gatesRoom(focusedContext, membership: .known(present),
                                             companyAgentUserIDs: companyAgentUserIDs, choice: choice) {
            return true
        }
        guard let room,
              let info = conversationInfo(roomID: roomID, title: room.displayName, ownUserID: account.matrixUserID)
        else {
            // Before the room row exists only an open assistant chat is known.
            return conversation?.roomID == roomID && conversation?.kind == .assistant
        }
        return AIProviderConsentPolicy.gatesRoom(info.context, membership: .known(present),
                                                 companyAgentUserIDs: companyAgentUserIDs, choice: choice)
    }

    /// How long the dispatch fence waits for the SDK's member read of a room
    /// whose member list is not complete yet (F4).
    static let aiConsentMemberReadTimeout: Duration = .seconds(3)

    /// The contexts the fence judges a room by: the sending store's own (a
    /// focused thread's binding) and the room's.
    private func aiConsentContexts(roomID: String, context: RoomContext?) -> [RoomContext] {
        var contexts: [RoomContext] = context.map { [$0] } ?? []
        if case let .signedIn(account) = stage,
           let row = liveMatrix?.rooms.first(where: { $0.roomID == roomID }),
           let info = conversationInfo(roomID: roomID, title: row.displayName, ownUserID: account.matrixUserID) {
            contexts.append(info.context)
        }
        return contexts
    }

    /// Whether an assistant reads this room, from what is already on the
    /// phone (the room row; no SDK read). The `/agents` roster still loading
    /// is `unknown`, never "no assistant".
    private func aiConsentReach(roomID: String, contexts: [RoomContext],
                                membership: AIProviderConsentMembership? = nil) -> AIProviderConsentReach {
        let row = liveMatrix?.rooms.first(where: { $0.roomID == roomID })
        let present = row.map { Set($0.memberUserIDs).union($0.memberProfiles.map(\.userID)) } ?? []
        let known: AIProviderConsentMembership = membership
            ?? (row?.membersConfirmed == true ? .known(present) : .unknown)
        return AIProviderConsentPolicy.reach(contexts, membership: known, presentUserIDs: present,
                                             agentRosterKnown: agentsRead.value != nil,
                                             companyAgentUserIDs: companyAgentUserIDs)
    }

    /// R19 consent round 2, the dispatch fence: a chat send, an edit, a
    /// failed send's retry, a token-parked retry, a queue wake, a Share
    /// delivery and a Forward each ask here right before the SDK gets the
    /// message. A room proven free of assistants always passes, without a
    /// consent read. A room whose members are not complete first waits
    /// briefly for the SDK's member read (`provenMemberUserIDs`); still
    /// unknown (or the agent roster still loading), the item is held, never
    /// bounced. An assistant room needs Allow confirmed by a read of the
    /// account's server copy made now (`aiConsentFreshAnswer`); otherwise the
    /// item goes back to the composer whole. `context` is the sending
    /// store's own; nil derives the room's.
    func aiConsentDispatch(roomID: String, context: RoomContext? = nil) async -> AIProviderConsentDispatch {
        guard case let .signedIn(account) = stage, !signOutInProgress else { return .restore }
        var reach = aiConsentReach(roomID: roomID, contexts: aiConsentContexts(roomID: roomID, context: context))
        if reach == .unknown {
            let membership = await aiConsentProvenMembership(roomID: roomID)
            guard case let .signedIn(now) = stage, now.matrixUserID == account.matrixUserID, !signOutInProgress
            else { return .restore }
            reach = aiConsentReach(roomID: roomID, contexts: aiConsentContexts(roomID: roomID, context: context),
                                   membership: membership)
        }
        if reach == .none { return .admit }
        let answer = await aiConsentFreshAnswer()
        guard case let .signedIn(now) = stage, now.matrixUserID == account.matrixUserID, !signOutInProgress
        else { return .restore }
        let decision = AIProviderConsentPolicy.dispatch(reach: reach, freshAnswer: answer)
        switch decision {
        case .admit: break
        case .restore: LiveFlowLog.session(.aiProviderConsent, outcome: "dispatch_held")
        case .hold: LiveFlowLog.session(.aiProviderConsent, outcome: "dispatch_unresolved")
        }
        return decision
    }

    /// Share delivery and Forward: only an admitted room receives. A held
    /// Share waits in its queue and is retried; a Forward reports failure.
    func aiConsentAdmitsDispatch(roomID: String, context: RoomContext? = nil) async -> Bool {
        await aiConsentDispatch(roomID: roomID, context: context) == .admit
    }

    /// The SDK's complete member list, waiting at most
    /// `aiConsentMemberReadTimeout`; `unknown` when it is not complete.
    private func aiConsentProvenMembership(roomID: String) async -> AIProviderConsentMembership {
        guard let session = liveMatrix, let room = try? session.room(id: roomID) else { return .unknown }
        // The SDK read may not observe cancellation, so the first of the read
        // and the deadline answers (both on the main actor: no race).
        let read = AIConsentMemberRead()
        Task { @MainActor in
            let members = try? await session.provenMemberUserIDs(of: room)
            read.finish(members)
        }
        Task { @MainActor in
            try? await Task.sleep(for: Self.aiConsentMemberReadTimeout)
            read.finish(nil)
        }
        let members = await read.value()
        guard let members else { return .unknown }
        return .known(members)
    }

    /// Wires a chat store into the dispatch fence and the held-send retry.
    func registerAIConsentFence(_ store: LiveConversationStore, roomID: String) {
        store.allowsOrdinarySend = { [weak self, weak store] in
            guard let self, let store, !self.signOutInProgress else { return false }
            guard store.admitsWorkConsent else { return true }
            return self.context?.runtime.ticket.session.userID == store.ownUserID
                && !self.chatMemoryStore.requiresProtectedSendAuthorization(roomID: roomID)
        }
        store.aiConsentDispatch = { [weak self] context in
            await self?.aiConsentDispatch(roomID: roomID, context: context) ?? .restore
        }
        aiConsentStores.add(store)
    }

    /// F2/F4: the answer, a member list or the agent roster changed. Open
    /// chats ask the fence again about held sends, and the session's send
    /// queues are re-evaluated (rooms now admitted wake; rooms now reaching
    /// an assistant without Allow sleep). Coalesced to one pass per turn of
    /// the main actor.
    func aiConsentInputsChanged(answerChanged: Bool = false) {
        if answerChanged {
            if !AIProviderConsentPolicy.allowsAssistantContent(aiProviderConsent) {
                retireWorkModelPickers()
                modelBootstrapStore.revokeWorkAccess()
                assistantProjections.revokeWorkAccess()
            } else {
                modelBootstrapStore.invalidateAccount()
                wakeCaptureWork()
            }
            captureStateRevision &+= 1
            liveMatrix?.lifecycle?.reevaluateSendQueues(answerChanged: true)
        }
        guard aiConsentInputsTask == nil else { return }
        aiConsentInputsTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self else { return }
            self.aiConsentInputsTask = nil
            for store in self.aiConsentStores.allObjects { store.retryHeldDispatch() }
            self.liveMatrix?.lifecycle?.reevaluateSendQueues(answerChanged: false)
        }
    }

    /// F2: which send queues a session start, foreground return, sync
    /// recovery or consent change may wake. Every room on an Allow confirmed
    /// by a server read made now (`readsServer`; a later successful read
    /// reports through `SessionLifecycle.consentAnswerRead`); otherwise only
    /// rooms proven to reach no assistant (complete members and agent
    /// roster). The rest stay asleep until `aiConsentInputsChanged`
    /// re-evaluates. Sign-in is never held:
    /// this runs inside the session's own lifecycle, after it started.
    func aiConsentSendQueueScope(readsServer: Bool) async -> SendQueueWakeScope {
        guard case .signedIn = stage, !signOutInProgress, let session = liveMatrix else { return .rooms([]) }
        var answer = AIProviderConsentFreshAnswer.notAsked
        if readsServer { answer = await aiConsentFreshAnswer() }
        if answer == .allowed { return .all }
        guard liveMatrix === session else { return .rooms([]) }
        let admitted = session.rooms.compactMap { row -> String? in
            let reach = aiConsentReach(roomID: row.roomID, contexts: aiConsentContexts(roomID: row.roomID,
                                                                                       context: nil))
            return AIProviderConsentPolicy.wakesSendQueue(reach: reach, freshAnswer: answer) ? row.roomID : nil
        }
        return .rooms(Set(admitted))
    }

    /// The rooms among `roomIDs` that wait for Allow (Share and Forward):
    /// positively identified assistant rooms only (F4).
    func aiConsentGatedRoomIDs(_ roomIDs: [String]) -> Set<String> {
        guard !AIProviderConsentPolicy.allowsAssistantContent(aiProviderConsent) else { return [] }
        return Set(roomIDs.filter { aiConsentGatesRoom(roomID: $0) })
    }

    /// Company agents the account can see: the Chief of Staff bindings.
    private var companyAgentUserIDs: Set<String> {
        Set(companyWorkspace.privateCosStates.values.compactMap { $0.view.binding?.agentUserId })
    }

    func updateShareIntake(_ input: ShareIntake.Input?) {
        let session = liveMatrix
        let account = input?.directory.account
        shareIntake.update(input, session: session) { [weak self, weak session] roomID in
            guard let self, let session, self.liveMatrix === session,
                  self.shareAccount == account,
                  let row = session.rooms.first(where: { $0.roomID == roomID }) else { return false }
            // REL-B2: the final delivery checks consent too, not only room
            // eligibility (unconfirmed members count as an assistant member).
            return self.allowsShareTarget(row) && !self.aiConsentGatesRoom(roomID: roomID)
        } admits: { [weak self, weak session] roomID in
            guard let self, let session, self.liveMatrix === session, self.shareAccount == account else { return false }
            return await self.aiConsentAdmitsDispatch(roomID: roomID)
        }
    }

    private func allowsShareTarget(_ row: LiveMatrixRoomRow) -> Bool {
        let id = row.roomID
        guard id.hasPrefix("!"), row.legacyAppBotMove == nil,
              !(pendingRoomMutations[RoomMutationKey(roomID: id, kind: .lowPriority)]?.desired ?? row.isLowPriority),
              !hiddenRooms.isHidden(roomID: id, latestTimestamp: row.latestTimestamp),
              !MobileAppBotRoomAccountData.isHidden(hiddenAt: row.appBotHiddenAt, lastMessageAt: row.latestTimestamp ?? 0)
        else { return false }
        switch companyWorkspace.personalChatRestoreClassification(id) {
        case let .company(claim):
            return !companyWorkspace.isLeavePending(companyID: claim.companyID)
                && companyWorkspace.channelsByCompany[claim.companyID]?.channels.contains {
                    $0.room.roomId == id && $0.room.state == "ready" && $0.channel.state == .active
                } == true
        case let .conversation(claim):
            return !companyWorkspace.isLeavePending(companyID: claim.companyID)
                && claim.state == .active && companyWorkspace.conversations.isFresh(roomID: id)
                && companyWorkspace.conversations.conversation(roomID: id)?.hidden == false
        case .privateCos, .notesSelf, .quarantined, .unknown:
            return false
        case .personal:
            return row.roomType == nil || row.roomType == "io.atum.assistant"
        }
    }

    /// The signed-in Matrix account the notification room directory belongs to.
    var notificationOwnUserID: String? { context?.runtime.ticket.session.userID }

    /// A pending restore can retry when its Matrix claim read settles.
    var personalChatRestoreRevision: UInt64 { liveMatrix?.personalChatClaimRevision ?? 0 }
    /// M1 (plan §3.1): presentation-only Matrix claim for an open room whose
    /// platform bot-DM binding has not resolved; never grants access or identity.
    func presentationBotDMClaim(roomID: String) -> PersonalChatCompanyClaim? {
        _ = liveMatrix?.presentationBotDMClaimRevision
        return liveMatrix?.cachedPresentationBotDMClaim(roomID)
    }
    var presentationBotDMClaimScope: String? { liveMatrix?.presentationBotDMClaimScopeKey }
    func checkPresentationBotDMClaim(roomID: String) async {
        await liveMatrix?.checkPresentationBotDMClaim(roomID)
    }
    var hasPersonalChatAgentRoster: Bool { agentsRead.value != nil }
    /// The SDK's first local room publication can admit a restore before sync.
    var personalChatRestoreMatrixReady: Bool {
        liveMatrix?.hasPublishedRooms == true
    }
    var personalChatRestoreRoomPublication: UInt64 { liveMatrix?.roomPublication ?? 0 }
    var preparedChatRestoreTimeline: InitialChatTimelineState? {
        guard preparedChatRestore != nil else { return nil }
        return conversation?.initialTimelineState
    }

    /// True while an input the restore policy reads is still arriving: the
    /// first room publication, the agent roster, workspace classification or
    /// a claim read. The shell keeps Chats' root covered only while this
    /// holds, so a launch with nothing to restore shows the roster at once.
    var personalChatRestoreIsWaiting: Bool {
        guard case .signedIn = stage, !signOutInProgress else { return false }
        guard let liveMatrix else { return true }
        if let preparedChatRestoreTimeline { return preparedChatRestoreTimeline == .waiting }
        guard liveMatrix.error == nil else { return false }
        guard personalChatRestoreMatrixReady else { return true }
        if agentsRead.value == nil, agentsRead.condition == .loading { return true }
        switch companyWorkspace.phase {
        case .hidden, .unavailable: break
        case .idle, .probing, .ready: if !companyWorkspace.classificationComplete { return true }
        }
        _ = personalChatRestoreRevision
        return liveMatrix.isCheckingPersonalChatCompanyClaim
    }

    /// The shell calls this on launch (a tab return never restores). It owns the
    /// navigation generation and supplies a unique ID for each restore intent.
    /// Prepare the SDK timeline under the existing launch hold. The route
    /// stays at the root until the first local batch resolves.
    @discardableResult
    func restorePersonalChat(for entry: PersonalChatRestoreEntry, intentID: UUID, hasExplicitRoute: Bool,
                             stillCurrent: @escaping @MainActor () -> Bool) -> String? {
        guard !Task.isCancelled, stillCurrent(), !hasExplicitRoute,
              case let .signedIn(account) = stage,
              let context, account.matrixUserID == context.runtime.ticket.session.userID,
              personalChatRestoreSession.canRestore(installationID: context.installation.id,
                                                    signOutInProgress: signOutInProgress),
              personalChatRestoreMatrixReady, let liveMatrix,
              entry != .launch || ((conversation == nil || preparedChatRestore == intentID)
                                   && appBotRoomOpening == nil) else { return nil }
        liveMatrix.beginPersonalChatClaimChecks(intentID: intentID)
        let store = LastPersonalChatStore(matrixUserID: account.matrixUserID)
        let decision = PersonalChatRestorePolicy.decision(
            for: entry, rememberedRoomID: store.roomID(), joinedRooms: liveMatrix.rooms,
            rows: productRooms(), agents: personalChatAgents,
            hasExplicitRoute: hasExplicitRoute, isCurrent: stillCurrent(),
            exitedRoomIDs: store.exitedRoomIDs(),
            classification: companyWorkspace.personalChatRestoreClassification,
            companyClaim: liveMatrix.personalChatCompanyClaim
        )
        switch decision {
        case let .checkCompanyClaim(roomID):
            guard cachedPersonalRoom(roomID) != nil else { return nil }
            liveMatrix.checkPersonalChatCompanyClaim(roomID, stillCurrent: stillCurrent)
            return nil
        case let .open(row):
            guard cachedPersonalRoom(row.id) != nil else { return nil }
            if preparedChatRestore != intentID || conversation?.roomID != row.id {
                openConversation(roomID: row.id, row: row, isRestore: true)
                guard conversation?.roomID == row.id else { return nil }
                preparedChatRestore = intentID
            }
            guard preparedChatRestoreTimeline == .cacheHit || preparedChatRestoreTimeline == .cacheMiss else { return nil }
            preparedChatRestore = nil
            rememberOpenedPersonalChat(row.id, store: store)
            liveMatrix.clearPersonalChatClaimChecks()
            return row.id
        case nil:
            return nil
        }
    }

    func discardPreparedChatRestore(keeping intentID: UUID?) {
        guard let preparedChatRestore, preparedChatRestore != intentID else { return }
        closeConversation()
        liveMatrix?.clearPersonalChatClaimChecks()
    }

    /// A retained tab can outlive the room it points to. Cached roster gaps
    /// have no say here; only explicit SDK membership loss closes the route.
    func roomRouteIsUnavailable(_ roomID: String) -> Bool {
        guard roomID.hasPrefix("!"), let liveMatrix, appBotRoomOpening?.roomID != roomID else { return false }
        _ = liveMatrix.roomPublication
        return liveMatrix.isRoomAuthoritativelyUnavailable(roomID)
    }

    var exitedPersonalChatRoomIDs: Set<String> {
        guard let accountID = context?.runtime.ticket.session.userID else { return [] }
        return LastPersonalChatStore(matrixUserID: accountID).exitedRoomIDs()
    }

    private var personalChatAgents: [AgentsResponse.Agent]? {
        let bindings = companyWorkspace.privateCosBindings
        return agentsRead.value?.agents.filter {
            !bindings.agentPrincipals.contains($0.principal.rawValue)
                && !bindings.agentUserIDs.contains($0.matrixUser?.rawValue ?? "")
        }
    }

    private func clearPersonalChatExit(_ roomID: String) {
        guard let accountID = context?.runtime.ticket.session.userID else { return }
        LastPersonalChatStore(matrixUserID: accountID).clearExit(roomID)
    }

    private func rememberOpenedPersonalChat(_ roomID: String, store: LastPersonalChatStore) {
        guard let liveMatrix, let room = liveMatrix.rooms.first(where: { $0.roomID == roomID }),
              liveMatrix.personalChatCompanyClaim(roomID) != .claimed,
              PersonalChatRestorePolicy.mayRemember(
                  room, classification: companyWorkspace.personalChatRestoreClassification(roomID),
                  agents: personalChatAgents ?? []
              ) else { return }
        store.remember(roomID)
    }

    /// S3: `productRooms()`, built once per change of what it reads and shared
    /// by every view that draws from the chat list (the Home, Team Space and
    /// Store tabs, Settings, the open chat's info and the room classification
    /// observer). Always equal to `productRooms()` now; a view that reads it
    /// re-runs only when the rows differ.
    @ObservationIgnored private lazy var productRoomsMemo = ObservedMemo<[LiveProductRoom]> { [weak self] in
        self?.productRooms() ?? []
    }

    func cachedProductRooms() -> [LiveProductRoom] { productRoomsMemo.value }

    /// The chat list's rows (`LiveRosterRows`, pure) from the live values.
    func productRooms() -> [LiveProductRoom] {
        guard !rosterAccessWithdrawn, !signOutInProgress else { return [] }
        let catalogApps = appsRead.value?.apps ?? []
        let matrixRooms = liveMatrix?.rooms ?? []
        // Resolve verified upgrades before the assistant chooser counts plain
        // rooms. A joined predecessor and its replacement are one conversation.
        let knownAssistants = Set(assistantRoster.agents.filter { $0.status == .active }.compactMap { $0.matrixUser?.rawValue })
        let assistantRoomIDs = Set(matrixRooms.compactMap { room -> String? in
            guard room.memberCount <= 2, room.memberUserIDs.contains(where: knownAssistants.contains),
                  !MobileRoomTypePolicy.isHiddenFromChats(room.roomType), !TeamSpaceRoomType.isClaimed(room.roomType),
                  !hiddenRooms.isHidden(roomID: room.roomID, latestTimestamp: room.latestTimestamp),
                  !companyWorkspace.privateCosBindings.roomIDs.contains(room.roomID) else { return nil }
            return room.roomID
        })
        let predecessors = liveMatrix?.hiddenUpgradePredecessors(visibleRoomIDs: assistantRoomIDs) ?? []
        let output = LiveRosterRows.rows(LiveRosterRows.Input(
            agents: assistantRoster.agents,
            retiredAgentUsers: assistantRoster.retiredMatrixUsers,
            retiredAgentRoomIDs: retiredAssistantRoomIDs,
            retiredCaptureRoomIDs: retiredCaptureRoomIDs,
            departedAssistantIDs: departedAssistantIDs,
            privateCosBindings: companyWorkspace.privateCosBindings,
            notesSelfRoomIDs: Set(companyWorkspace.notesSelfRooms.values),
            notesSelfTitle: companyWorkspace.copy.map { DirectMessagesCopy(design: $0.design).you },
            apps: catalogApps,
            rooms: matrixRooms.filter { !predecessors.contains($0.roomID) },
            invites: liveMatrix?.invites ?? [],
            pointers: appBotPointers,
            hiddenRooms: hiddenRooms,
            appShortcuts: appShortcuts,
            copyTerms: appCopyTermsStates(for: catalogApps),
            locale: Self.currentLocale,
            waitingDetail: waitingDetail,
            founderRoomID: founderRoomID,
            founderUserID: founderUserID,
            founderName: founderName,
            founderSubtitle: founderSubtitle,
            founderAvatarURL: founderAvatarURL
        ))
        for (groupKey, choice) in output.agentChoices {
            logAgentRoomChoice(groupKey: groupKey, choice: choice)
        }
        for (groupKey, count) in output.agentDuplicatePlainRoomCounts {
            logDuplicatePlainAgentRooms(groupKey: groupKey, count: count)
        }
        let rows = suppressedInvitationIDs.isEmpty ? output.rows : output.rows.filter {
            !$0.isInvitation || !suppressedInvitationIDs.contains($0.id)
        }
        guard !pendingRoomMutations.isEmpty else { return rows }
        return rows.map { room in
            room.withRosterState(
                unreadOverride: pendingRoomMutations[RoomMutationKey(roomID: room.id, kind: .unread)]?.desired,
                pinnedOverride: pendingRoomMutations[RoomMutationKey(roomID: room.id, kind: .pinned)]?.desired,
                mutedOverride: pendingRoomMutations[RoomMutationKey(roomID: room.id, kind: .muted)]?.desired,
                lowPriorityOverride: pendingRoomMutations[RoomMutationKey(roomID: room.id, kind: .lowPriority)]?.desired
            )
        }
    }

    private func reconcileRoomMutations(with rooms: [LiveMatrixRoomRow], revision: UInt64,
                                        acknowledgedRoomID: String? = nil) {
        guard acknowledgedRoomID != nil || liveMatrix?.roomRosterProvenance == .synced else { return }
        var byID = [String: LiveMatrixRoomRow]()
        for room in rooms where byID[room.roomID] == nil { byID[room.roomID] = room }
        var completed = [RoomMutationKey]()
        for (key, mutation) in pendingRoomMutations {
            guard let room = byID[key.roomID] else { continue }
            let matches: Bool = switch key.kind {
            case .unread where mutation.desired:
                room.isMarkedUnread
            case .unread:
                !room.isMarkedUnread && room.unreadCount == 0
                    && room.notificationCount == 0 && room.highlightCount == 0
            case .pinned:
                room.isFavourite == mutation.desired
            case .muted:
                room.isMuted == mutation.desired
            case .lowPriority:
                room.isLowPriority == mutation.desired
            }
            let confirmedRevision = key.roomID == acknowledgedRoomID ? revision : (mutation.settleAfterRoomRevision ?? revision)
            if mutation.shouldRetire(actualMatches: matches, publicationRevision: confirmedRevision) {
                completed.append(key)
            }
        }
        for key in completed { pendingRoomMutations[key] = nil }
        if let opened = conversationOpenedRoom, let live = byID[opened.id] {
            syncOpenedRoomState(opened, with: live)
        }
    }

    private func syncOpenedRoomState(_ opened: LiveProductRoom, with live: LiveMatrixRoomRow) {
        let unread = pendingRoomMutations[
            RoomMutationKey(roomID: opened.id, kind: .unread)
        ]?.desired
        let updated = opened.withRosterState(
            unreadOverride: unread ?? live.isMarkedUnread,
            unreadCountOverride: unread == nil ? Self.boundedRoomCount(live.unreadCount) : nil,
            notificationCountOverride: unread == nil ? Self.boundedRoomCount(live.notificationCount) : nil,
            highlightCountOverride: unread == nil ? Self.boundedRoomCount(live.highlightCount) : nil,
            pinnedOverride: pendingRoomMutations[
                RoomMutationKey(roomID: opened.id, kind: .pinned)
            ]?.desired ?? live.isFavourite,
            mutedOverride: pendingRoomMutations[
                RoomMutationKey(roomID: opened.id, kind: .muted)
            ]?.desired ?? live.isMuted,
            lowPriorityOverride: pendingRoomMutations[
                RoomMutationKey(roomID: opened.id, kind: .lowPriority)
            ]?.desired ?? live.isLowPriority
        )
        if updated != opened { conversationOpenedRoom = updated }
        if conversation?.roomID == live.roomID {
            conversation?.markedUnreadChanged(live.isMarkedUnread)
        }
    }

    private static func boundedRoomCount(_ value: UInt64) -> Int {
        Int(min(value, UInt64(Int.max)))
    }

    /// One line per agent when its chat or its number of unlisted rooms
    /// changes. The roster is recomputed on every render, so this is deduped.
    private func logAgentRoomChoice(groupKey: String, choice: MobileAgentRoomChoice) {
        let signature = choice.chatRoomID + "|" + String(choice.hiddenRoomIDs.count) + "|" + choice.reason.rawValue
        guard loggedAgentRoomChoices[groupKey] != signature else { return }
        loggedAgentRoomChoices[groupKey] = signature
        LiveFlowLog.roster(.agentRooms, outcome: choice.reason.rawValue, roomID: choice.chatRoomID,
                           count: choice.hiddenRoomIDs.count)
    }

    /// A duplicate-plain failure has no room choice, but it must remain
    /// observable without logging an agent ID or selecting either room.
    private func logDuplicatePlainAgentRooms(groupKey: String, count: Int) {
        let signature = "duplicate_plain|" + String(count)
        guard loggedAgentRoomChoices[groupKey] != signature else { return }
        loggedAgentRoomChoices[groupKey] = signature
        LiveFlowLog.roster(.agentRooms, outcome: "duplicate_plain", roomID: nil, count: count)
    }

    private func roomAvailability(rows: [LiveProductRoom]) -> LiveProductAvailability {
        let roomSource: HomeReadiness.Source
        if let error = liveMatrix?.error {
            roomSource = error == .offline ? .offline : .failed
        } else if liveMatrix?.isLoadingRooms == true || liveMatrix?.isReady != true {
            roomSource = .loading
        } else {
            roomSource = .ready
        }
        let result = HomeReadiness.decide(.init(
            hasListedRows: !rows.isEmpty,
            hasMatrixRooms: !(liveMatrix?.rooms.isEmpty ?? true)
                || !(liveMatrix?.invites.isEmpty ?? true),
            rooms: roomSource,
            agents: Self.homeSource(agentsRead.condition),
            apps: Self.homeSource(appsRead.condition),
            holdExpired: homeHoldExpired
        ))
        return switch result {
        case .loading: .loading
        case .ready: .ready
        case .empty: .empty
        case .offline: .offline
        case .error: .unavailable
        }
    }

    private static func homeSource<Value>(_ condition: NativeRead<Value>.Condition) -> HomeReadiness.Source {
        switch condition {
        case .loading: .loading
        case .fresh: .ready
        case .offline: .offline
        case .failed, .unavailable: .failed
        }
    }

    /// The catalog apps the Store's Apps shelf lists, in roster order. A
    /// coming-soon entry is not listed (owner, 30 Nov 2026; desktop drops the
    /// same rows), so Store search never returns one either.
    nonisolated static func storeListedApps(_ apps: [AppDescriptor]) -> [AppDescriptor] {
        apps.filter { $0.effectiveRosterState != .comingSoon }
            .sorted { left, right in
                left.rosterOrder == right.rosterOrder
                    ? left.appID.rawValue < right.appID.rawValue
                    : left.rosterOrder < right.rosterOrder
            }
    }

    /// The Store shelf and wallet, for `StoreTabHost` and `AccountSheetHost`,
    /// over `cachedProductRooms()`.
    func storePresentation(rooms: [LiveProductRoom]) -> LiveProductStoreRead {
        let openableRooms = Set(rooms.lazy.filter {
            $0.canOpen && !$0.isInvitation && !$0.id.hasPrefix("app:")
        }.map(\.id))
        let items = (storeCatalogRead.value?.items ?? [])
            .filter(\.isVisibleInStore)
            .sorted { left, right in
                left.sortOrder == right.sortOrder
                    ? left.itemID < right.itemID
                    : left.sortOrder < right.sortOrder
            }
            .map { item in
                let kind: LiveProductStoreItemKind = switch item.kind {
                case .agent: .agent
                case .skill: .skill
                case .pet: .pet
                }
                return LiveProductStoreItem(
                    id: item.itemID,
                    kind: kind,
                    title: item.title.localized(locale: Self.currentLocale, fallback: item.itemID),
                    summary: item.summary.localized(locale: Self.currentLocale),
                    glyph: item.glyph,
                    featured: item.featured,
                    price: item.offer.map {
                        MicroProtonFormat.string($0.priceMicroProtons,
                                                 locale: Locale.current.identifier)
                    },
                    accent: Self.catalogAccent(item.accent),
                    art: Self.installedStoreArt[item.itemID],
                    detailDescription: item.description.localized(locale: Self.currentLocale),
                    tryPrompt: item.tryPrompt.localized(locale: Self.currentLocale),
                    offer: item.offer, ownership: item.ownership, deliverable: item.deliverable,
                    needs: item.needs, install: item.install
                )
            }
        let catalogApps = appsRead.value?.apps ?? []
        let listedApps = Self.storeListedApps(catalogApps)
        let choices = LiveRosterRows.botChatChoices(for: listedApps, rooms: liveMatrix?.rooms ?? [],
                                                   invites: liveMatrix?.invites ?? [], pointers: appBotPointers,
                                                   catalogBotUserIDs: LiveRosterRows.catalogBotUserIDs(catalogApps))
        let apps = listedApps
            .map { app in
                let choice = choices[app.appID]
                let roomID = choice.flatMap {
                    $0.action == .open && openableRooms.contains($0.roomID) ? $0.roomID : nil
                }
                let verification: LiveProductAppVerification? = switch app.verification {
                case .official?: .official
                case .verified?: .verified
                case nil: nil
                }
                let canStartChat = AppStartPolicy.canStartChat(app,
                                                               copyTerms: appCopyTermsState(for: app.app))
                    && roomID == nil
                return LiveProductStoreApp(
                    id: app.appID.rawValue,
                    title: app.name.localized(locale: Self.currentLocale, fallback: app.app),
                    subtitle: app.subtitle?.localized(locale: Self.currentLocale),
                    avatarCandidates: app.displayAvatarCandidates.map {
                        LiveProductRemoteArt(url: $0.url, sha256: $0.sha256)
                    },
                    accent: Self.catalogAccent(app.accent),
                    isAvailable: app.availability == .available,
                    isVerified: app.verification != nil,
                    verification: verification,
                    roomID: roomID,
                    canStartChat: canStartChat,
                    slug: app.app,
                    isInChats: app.link.state == .linked,
                    isRosterDefault: app.rosterDefault,
                    shortcut: appShortcuts[app.appID] ?? .unknown
                )
            }
        let isWalletLoading = walletRead.condition == .loading && walletRead.value == nil
        if storeCatalogRead.condition == .loading && storeCatalogRead.value == nil {
            return LiveProductStoreRead(availability: .loading,
                                        walletMicroProtons: walletRead.value?.displayMicroProtons,
                                        isWalletLoading: isWalletLoading)
        }
        if walletRead.value != nil || appsRead.value != nil || storeCatalogRead.value != nil {
            let anyOffline = walletRead.condition == .offline || appsRead.condition == .offline
                || storeCatalogRead.condition == .offline
            let anyUnavailable = walletRead.condition == .unavailable || walletRead.condition == .failed
                || appsRead.condition == .unavailable || appsRead.condition == .failed
                || storeCatalogRead.condition == .unavailable || storeCatalogRead.condition == .failed
            let staleAvailability: LiveProductAvailability?
            if anyOffline {
                staleAvailability = .offline
            } else if anyUnavailable {
                staleAvailability = .unavailable
            } else {
                staleAvailability = nil
            }
            return LiveProductStoreRead(
                availability: .ready,
                walletMicroProtons: walletRead.value?.displayMicroProtons,
                items: items,
                apps: apps,
                staleAvailability: staleAvailability,
                isWalletLoading: isWalletLoading
            )
        }
        if walletRead.condition == .loading || appsRead.condition == .loading
            || storeCatalogRead.condition == .loading {
            return LiveProductStoreRead(availability: .loading, isWalletLoading: isWalletLoading)
        }
        if walletRead.condition == .offline || appsRead.condition == .offline
            || storeCatalogRead.condition == .offline {
            return LiveProductStoreRead(availability: .offline)
        }
        return LiveProductStoreRead(availability: .unavailable)
    }

    private func availability<Value>(for condition: NativeRead<Value>.Condition) -> LiveProductAvailability {
        switch condition {
        case .loading: .loading
        case .fresh: .ready
        case .offline: .offline
        case .failed, .unavailable: .unavailable
        }
    }

    private static var currentLocale: String {
        let identifier = Locale.current.identifier.replacingOccurrences(of: "_", with: "-")
        return identifier.split(separator: "-", maxSplits: 1).first.map(String.init) ?? identifier
    }

    private static func catalogAccent(_ hex: String?) -> Color? {
        guard let hex = AppBrand.resolve(accentHex: hex).avatarRingHex,
              let value = UInt64(hex.dropFirst(), radix: 16) else { return nil }
        return Color(.sRGB,
                     red: Double((value >> 16) & 0xff) / 255,
                     green: Double((value >> 8) & 0xff) / 255,
                     blue: Double(value & 0xff) / 255,
                     opacity: 1)
    }

    private static func newDeviceID() -> String {
        "ATUM-IOS-" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
    }

    static func initialNotice(_ error: any Error) -> LiveSignInNotice? {
        classifiedNotice(error) ?? .failed
    }

    static func domainNotice(_ error: any Error) -> LiveSignInNotice {
        classifiedNotice(error) ?? .domainUnavailable
    }

    private static func classifiedNotice(_ error: any Error) -> LiveSignInNotice? {
        if let failure = error as? MASHTTPFailure {
            return switch failure {
            case .cancelled: .cancelled
            case .authenticationRefused, .oauthRefused: .refused
            case let .rateLimited(seconds): .rateLimited(retryAfterSeconds: seconds)
            case .transportUnavailable: .network
            case let .httpStatus(status) where (500...599).contains(status): .network
            case .invalidResponse, .responseTooLarge: .schema
            default: nil
            }
        }
        if let failure = error as? OIDCRefreshFailure {
            if failure.refusesGrant { return .refused }
            if failure.status == 429 || failure.stage == .retryWindow,
               let seconds = failure.retryAfterSeconds {
                return .rateLimited(retryAfterSeconds: seconds)
            }
        }
        if let failure = error as? OIDCFailure {
            return switch failure {
            case .authorizationDenied: .refused
            case .subjectMismatch: .subjectMismatch
            case .providerUnavailable: .network
            case .providerResponseInvalid, .invalidCallback, .invalidToken, .invalidClaims,
                 .unsupportedAlgorithm, .invalidSignature, .deviceMismatch: .schema
            default: nil
            }
        }
        if (error as? MASWebAuthFailure) == .cancelled || error is CancellationError {
            return .cancelled
        }
        if let error = error as? URLError {
            return error.code == .cancelled ? .cancelled : .network
        }
        if error is DecodingError || error is ContractViolation { return .schema }
        if (error as? OIDCGrantFailure) == .storageUnavailable
            || (error as? MatrixCustodyFailure) == .storageUnavailable
            || (error as? MatrixRecoveryFailure) == .storageUnavailable
            || error is MatrixStoreFailure || error is LocalSignOutFailure { return .storage }
        return nil
    }
}

private struct LiveRecoverySavedStore {
    private let defaults = UserDefaults.standard
    private func key(_ id: UUID) -> String { "com.atum.mobile.recovery-saved." + id.uuidString }
    func isSaved(installationID: UUID) -> Bool { defaults.bool(forKey: key(installationID)) }
    func markSaved(installationID: UUID) { defaults.set(true, forKey: key(installationID)) }
    func clear(installationID: UUID) { defaults.removeObject(forKey: key(installationID)) }
}

enum CaptureRegistrationCache {
    static func key(for generation: UUID) -> String {
        "capture.room." + WidgetSnapshot.generation(for: generation)
    }

    static func roomID(for generation: UUID, defaults: UserDefaults = .standard) -> String? {
        guard let value = defaults.string(forKey: key(for: generation)),
              CaptureRoom.isRoomID(value) else { return nil }
        return value
    }

    static func clear(generation: UUID, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key(for: generation))
    }
}

enum CapturePrimaryAssistantCache {
    static func key(for generation: UUID) -> String {
        "capture.primaryAssistant." + WidgetSnapshot.generation(for: generation)
    }

    static func load(generation: UUID, defaults: UserDefaults = .standard) -> CaptureDestination? {
        guard let data = defaults.data(forKey: key(for: generation)),
              let decoded = try? JSONDecoder().decode(CaptureDestination.self, from: data),
              !decoded.assistantUserID.isEmpty,
              CaptureRoom.isRoomID(decoded.roomID) else {
            return nil
        }
        return decoded
    }

    static func save(_ destination: CaptureDestination, generation: UUID,
                     defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(destination) else { return }
        defaults.set(data, forKey: key(for: generation))
    }

    static func clear(generation: UUID, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key(for: generation))
    }
}

/// Non-secret verified capture owner persisted in `UserDefaults.standard`
/// (`AfterFirstUnlock`) so a locked cold-launch Action Button press can admit
/// capture without reading `WhenUnlocked` Keychain items or awaiting network auth.
///
/// The cached owner is strictly bound to an `AfterFirstUnlock` active-generation
/// key written only on verified sign-in (`installCaptureSession`) and cleared
/// synchronously on revocation, account deletion acceptance, sign-out start,
/// local sign-out resume, or empty installation marker.
enum CaptureOwnerCache {
    static let key = "capture.owner.v1"
    static let activeGenerationKey = "capture.owner.activeGeneration.v1"

    private struct Record: Codable, Equatable {
        let userID: String
        let generation: UUID
        let deviceID: String
    }

    static func activeGeneration(defaults: UserDefaults = .standard) -> UUID? {
        guard let raw = defaults.string(forKey: activeGenerationKey) else { return nil }
        return UUID(uuidString: raw)
    }

    static func load(defaults: UserDefaults = .standard) -> CaptureQueue.Owner? {
        guard let activeGeneration = activeGeneration(defaults: defaults),
              let data = defaults.data(forKey: key),
              let record = try? JSONDecoder().decode(Record.self, from: data),
              !record.userID.isEmpty,
              !record.deviceID.isEmpty,
              record.generation == activeGeneration else {
            return nil
        }
        return CaptureQueue.Owner(
            account: ShareAccount(userID: record.userID, generation: record.generation),
            deviceID: record.deviceID
        )
    }

    static func save(_ owner: CaptureQueue.Owner, defaults: UserDefaults = .standard) {
        guard !owner.account.userID.isEmpty, !owner.deviceID.isEmpty,
              let data = try? JSONEncoder().encode(Record(
                  userID: owner.account.userID,
                  generation: owner.account.generation,
                  deviceID: owner.deviceID
              )) else { return }
        defaults.set(data, forKey: key)
        defaults.set(owner.account.generation.uuidString, forKey: activeGenerationKey)
    }

    static func clear(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
        defaults.removeObject(forKey: activeGenerationKey)
    }
}

enum CaptureSessionContinuity {
    enum InstallationCheck: Equatable {
        case matched(UUID)
        case missing
        case unreadableWhileLocked(hasActiveFile: Bool)
        case unreadableWhileUnlocked
    }

    /// Decides whether installing `nextOwner` should clear an in-flight capture.
    ///
    /// On a locked cold-launch, recording starts before `captureSession` attaches
    /// (`previousSessionOwner == nil`). When the phone unlocks and `installCaptureSession`
    /// attaches for the same owner, returning `false` keeps the recording alive.
    /// Any owner mismatch always clears.
    static func shouldClearActiveCapture(
        previousSessionOwner: CaptureQueue.Owner?,
        activeCaptureOwner: CaptureQueue.Owner?,
        nextOwner: CaptureQueue.Owner
    ) -> Bool {
        if let previousSessionOwner, previousSessionOwner != nextOwner {
            return true
        }
        if let activeCaptureOwner, activeCaptureOwner != nextOwner {
            return true
        }
        return false
    }

    /// Validates whether a locked cold-launch may admit `cachedOwner` without
    /// touching `WhenUnlocked` Keychain items or running blocking network bootstrap.
    static func validatedLockedColdLaunchOwner(
        stageIsBooting: Bool,
        isProtectedDataUnavailableOrLocking: Bool,
        hasPendingLocalSignOut: Bool,
        cachedOwner: CaptureQueue.Owner?,
        installation: InstallationCheck
    ) -> CaptureQueue.Owner? {
        guard stageIsBooting,
              isProtectedDataUnavailableOrLocking,
              !hasPendingLocalSignOut,
              let cachedOwner else {
            return nil
        }
        switch installation {
        case let .matched(generation):
            return generation == cachedOwner.account.generation ? cachedOwner : nil
        case let .unreadableWhileLocked(hasActiveFile):
            return hasActiveFile ? cachedOwner : nil
        case .missing, .unreadableWhileUnlocked:
            return nil
        }
    }
}

/// Background execution time for one short operation. Ended explicitly, or by
/// the system's expiration callback; never held past either.
@MainActor
private final class LiveCaptureSession {
    struct Pointer: Decodable { let roomId: String }

    let owner: CaptureQueue.Owner
    let matrix: LiveMatrixSession
    let intake: CaptureIntakeClient
    let delivery: CaptureDelivery
    let isCurrent: NativeDispatchGate
    var roomUnavailable = false
    var checkedRegistration = false
    var checkedTranscriptionConsent = false
    var checkedAssistantUserID: String?
    var syncObservedAt: Date?
    /// This session's "Try now" taps (REQ-CAPTURE-DELIVERY-01).
    let manualPasses = CaptureManualPasses()

    init(owner: CaptureQueue.Owner, matrix: LiveMatrixSession, intake: CaptureIntakeClient,
         delivery: CaptureDelivery, isCurrent: @escaping NativeDispatchGate) {
        self.owner = owner
        self.matrix = matrix
        self.intake = intake
        self.delivery = delivery
        self.isCurrent = isCurrent
    }
}


@MainActor
final class LiveBackgroundAssertion {
    private var identifier = UIBackgroundTaskIdentifier.invalid

    init(name: String) {
        identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}

/// Whether the one-time notification card was shown on this install. A flag
/// only; no identifiers or content.
struct LivePushPromptStore {
    private let key = "atum.live.notificationPromptShown.v1"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var wasShown: Bool { defaults.bool(forKey: key) }
    func markShown() { defaults.set(true, forKey: key) }
}

/// This phone's list of hidden rooms (bot deletes and unresolved Founder race
/// losers), kept per account in the app's own defaults. It holds room IDs and
/// message times only: no content, keys or tokens. The historical key name is
/// retained for compatibility. Losing it only brings hidden rooms back.
struct LiveHiddenRoomStore {
    private let key: String
    private let defaults: UserDefaults

    init(matrixUserID: String, defaults: UserDefaults = .standard) {
        key = "atum.live.hiddenBotRooms.v1." + LiveFlowLog.fingerprint(matrixUserID)
        self.defaults = defaults
    }

    func load() -> MobileHiddenRoomLedger {
        guard let data = defaults.data(forKey: key),
              let ledger = try? JSONDecoder().decode(MobileHiddenRoomLedger.self, from: data) else {
            return MobileHiddenRoomLedger()
        }
        return ledger
    }

    func save(_ ledger: MobileHiddenRoomLedger) {
        guard let data = try? JSONEncoder().encode(ledger) else { return }
        defaults.set(data, forKey: key)
    }
}

/// The listing hires still unfinished, per account and listing: the request
/// UUID, the name it was sent under, whether its price was confirmed, and,
/// once the POST succeeded, the assistant it made. A hire resumes under
/// exactly these, so it is never made twice.
///
/// It follows the Store journal (`StoreFileJournal`,
/// `Sources/AtumNativeAPI/StoreAcquisition.swift`): one atomic, protected
/// file per account, named by the full SHA-256 of its Matrix ID (never the
/// 32-bit log fingerprint), so two accounts can't share a ledger. A missing
/// file is empty; an unreadable one throws, and the caller then mints and
/// sends nothing. Every write throws on failure. Sign-out never deletes it.
struct LiveListingHireStore {
    struct Pending: Codable, Equatable, Sendable {
        let requestID: String
        var name: String
        var hireConfirmed: Bool
        /// The platform refused `name`: the next try sends this request
        /// under the name it is picked with then.
        var nameRefused: Bool = false
        /// Set once the POST succeeded: the hire is made, and only waits for
        /// Home to open its chat.
        var assistantID: String? = nil
    }

    private let file: URL

    init(matrixUserID: String, directory: URL = Self.defaultDirectory) {
        file = directory.appendingPathComponent(Self.fileName(matrixUserID: matrixUserID))
    }

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ListingHires", isDirectory: true)
    }

    static func fileName(matrixUserID: String) -> String {
        SHA256.hash(data: Data(matrixUserID.utf8)).map { String(format: "%02x", $0) }.joined() + ".json"
    }

    private func all() throws -> [String: Pending] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        let data = try Data(contentsOf: file)
        guard data.count <= 262_144 else { throw ContractViolation.invalidValue }
        let value = try JSONDecoder().decode([String: Pending].self, from: data)
        guard value.count <= 64 else { throw ContractViolation.invalidValue }
        return value
    }

    private func write(_ value: [String: Pending]) throws {
        guard value.count <= 64 else { throw ContractViolation.invalidValue }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(value)
        #if os(iOS)
        try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try data.write(to: file, options: .atomic)
        #endif
    }

    func pending(_ listingID: String) throws -> Pending? { try all()[listingID] }

    func save(_ pending: Pending, for listingID: String) throws {
        var value = try all()
        value[listingID] = pending
        try write(value)
    }

    /// Clears only the request it observed, as the lifecycle store does.
    func clear(_ listingID: String, requestID: String) throws {
        var value = try all()
        guard value[listingID]?.requestID == requestID else { return }
        value[listingID] = nil
        try write(value)
    }
}

extension OpenAgentHireRefusal {
    /// A closed code for `LiveFlowLog`.
    var logCode: String {
        switch self {
        case .hireRequired: "hire_required"
        case .short: "short"
        case .name: "name"
        case .limit: "limit"
        case .account: "account"
        case .retry: "retry"
        }
    }
}

/// One opaque lifecycle UUID per account. Names, instructions, room IDs and
/// provider state remain authoritative on the platform and never enter
/// defaults. The key is derived from the owner's Matrix ID, so two accounts on
/// the same phone can never resume each other's setup.
struct LiveAssistantLifecycleStore {
    private let key: String
    private let defaults: UserDefaults

    init(matrixUserID: String, defaults: UserDefaults = .standard) {
        key = "atum.live.assistantLifecycle.v1." + LiveFlowLog.fingerprint(matrixUserID)
        self.defaults = defaults
    }

    func pending() -> NativeID? {
        defaults.string(forKey: key).flatMap { try? NativeID($0) }
    }

    func save(_ requestID: NativeID) {
        defaults.set(requestID.rawValue, forKey: key)
    }

    /// A completion may clear only the exact operation it observed. Together
    /// with the live generation fence this prevents an old A session from
    /// erasing a newer request after an A→B→A account sequence.
    func clear(_ requestID: NativeID) {
        guard pending() == requestID else { return }
        defaults.removeObject(forKey: key)
    }
}

extension LiveAppModel {
    private func boundAccount(_ current: Context) throws -> OIDCRestoredAccount {
        let account: OIDCRestoredAccount
        if let combined = current.combinedAccount {
            account = combined
        } else {
            account = try current.domainStore.resume(installation: marker).account
        }
        try account.reconcile(matrix: current.runtime.ticket)
        return account
    }

    /// Non-visual desk entry point. One viewer engine survives panel changes
    /// within the same foreground conversation and Matrix device.
    func agentScreen(roomID: String) async -> AgentScreen? {
        guard !signOutInProgress, let activeChat = conversation, activeChat.roomID == roomID,
              let matrix = liveMatrix, let current = context,
              let desk = agentDeskContext(roomID: roomID), desk.agent.runsOnHermes,
              let agentUserID = desk.agent.matrixUser?.rawValue else { return nil }
        if let engine = activeAgentScreen, !engine.isStopped, engine.scope.roomID == roomID,
           screenScopeIsCurrent(engine.scope, agentUserID: agentUserID, store: activeChat) {
            return engine
        }
        guard let owner = try? boundAccount(current),
              (try? owner.reconcile(matrix: matrix.runtime.ticket)) != nil else { return nil }
        let session = matrix.runtime.ticket.session
        let scope = AgentScreenScope(ownerPrincipal: owner.principal, ownerUserID: session.userID,
                                     deviceID: session.deviceID, roomID: roomID, agentPrincipal: desk.agent.principal)
        let accountGeneration = appAccountGeneration
        let isCurrent: @MainActor () -> Bool = { [weak self, weak activeChat] in
            guard let self, let activeChat, self.appAccountGeneration == accountGeneration else { return false }
            return self.screenScopeIsCurrent(scope, agentUserID: agentUserID, store: activeChat)
        }
        guard isCurrent(), (try? await matrix.requireAgentScreenRoom(scope, agentUserID: agentUserID)) != nil,
              !Task.isCancelled, isCurrent(), liveMatrix === matrix else { return nil }
        if let engine = activeAgentScreen, !engine.isStopped, engine.scope == scope { return engine }
        let engine = AgentScreen(
            scope: scope, isCurrent: isCurrent,
            accessToken: { [weak self] in
                guard let self, isCurrent(), let runtime = self.liveMatrix?.runtime else {
                    throw AgentScreenFailure.forbidden
                }
                try runtime.requireCurrent()
                let session = try runtime.client.session()
                guard session.userId == scope.ownerUserID, session.deviceId == scope.deviceID else {
                    throw AgentScreenFailure.forbidden
                }
                return session.accessToken
            },
            askEventID: { [weak activeChat] in activeChat?.agentScreenAskEventID },
            supportsContinuation: { [weak self] in
                self?.liveMatrix?.rooms.first { $0.roomID == scope.roomID }?.isEncrypted == false
            },
            continuationText: { [weak self] in
                let locale = self?.appLanguage ?? "en"
                let key = AgentScreenPendingCopy.exportKey
                let exported = try? self?.copyCatalog?.text(key, locale: locale)
                return AgentScreenPendingCopy.continueMessage(locale: locale, exported: exported)
            },
            sendContinuation: { [weak self, weak activeChat] ask, body, transactionID in
                guard let self, let matrix = self.liveMatrix, let activeChat, isCurrent(),
                      activeChat.agentScreenAskEventID == ask else { throw AgentScreenFailure.forbidden }
                // F3: the continuation reaches the agent; it needs the
                // account's Allow read from the server now.
                guard await self.aiConsentFreshAnswer() == .allowed, isCurrent(), self.liveMatrix === matrix,
                      activeChat.agentScreenAskEventID == ask else { throw AgentScreenFailure.forbidden }
                try await matrix.sendAgentScreenContinuation(
                    scope: scope, agentUserID: agentUserID, body: body, transactionID: transactionID,
                    canSend: { [weak self, weak activeChat] in
                        isCurrent() && self?.liveMatrix === matrix && activeChat?.agentScreenAskEventID == ask
                    })
            })
        return installAgentScreen(engine)
    }

    private func screenScopeIsCurrent(_ scope: AgentScreenScope, agentUserID: String,
                                      store: LiveConversationStore) -> Bool {
        guard isSceneActive, !signOutInProgress, case .signedIn = stage, conversation === store,
              store.roomID == scope.roomID, store.kind == .assistant,
              let session = liveMatrix?.runtime.ticket.session,
              session.userID == scope.ownerUserID, session.deviceID == scope.deviceID,
              let room = liveMatrix?.rooms.first(where: { $0.roomID == scope.roomID }),
              room.roomType == "io.atum.assistant", room.memberCount == 2, room.memberUserIDs == [agentUserID],
              let desk = agentDeskContext(roomID: scope.roomID), desk.agent.runsOnHermes,
              desk.agent.principal == scope.agentPrincipal, desk.agent.matrixUser?.rawValue == agentUserID
        else { return false }
        switch companyWorkspace.roomClassification(scope.roomID) {
        case .personal, .unknown: return true
        default: return false
        }
    }

    func beginSignOutPreflight() {
        signOutInProgress = true
        cancelScheduledDomainReads()
        syncCompanyBotProfile()
        liveMatrix?.cancelPushRoomObservation()
        resetMobileWorkStore()
        resetCompanyWorkForSignOut()
        lockedCaptureOwner = nil
        CaptureOwnerCache.clear(defaults: captureDefaults)
        cancelRetiredCaptureProbes(clearInFlight: true)
        stopAgentScreen()
    }

    @discardableResult
    func installAgentScreen(_ engine: AgentScreen) -> AgentScreen? {
        guard !signOutInProgress else {
            engine.stop()
            return nil
        }
        stopAgentScreen()
        activeAgentScreen = engine
        return engine
    }

    private func stopAgentScreen() {
        activeAgentScreen?.stop()
        activeAgentScreen = nil
    }
}

/// F4: the first of the SDK member read and its deadline answers.
private final class AIConsentMemberRead: @unchecked Sendable {
    private let lock = NSLock()
    /// Outer nil: no answer yet.
    private var result: Set<String>??
    private var waiter: CheckedContinuation<Set<String>?, Never>?

    func finish(_ members: Set<String>?) {
        lock.lock()
        guard result == nil else {
            lock.unlock()
            return
        }
        result = .some(members)
        let waiting = waiter
        waiter = nil
        lock.unlock()
        waiting?.resume(returning: members)
    }

    func value() async -> Set<String>? {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let result {
                lock.unlock()
                continuation.resume(returning: result)
                return
            }
            waiter = continuation
            lock.unlock()
        }
    }
}
