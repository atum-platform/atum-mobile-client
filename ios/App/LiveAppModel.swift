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
    @ObservationIgnored var widgetPublisher: WidgetSnapshotPublisher?
    @ObservationIgnored var widgetStore: WidgetSnapshotStore?

    static let captureLog = Logger(subsystem: "com.atum.mobile", category: "capture-integration")
    @ObservationIgnored lazy var captureQueue = try? CaptureQueue()
    @ObservationIgnored let captureDefaults: UserDefaults
    @ObservationIgnored let captureActivity = CaptureActivityDriver()
    @ObservationIgnored var captureRecovery: Task<Void, Never>?
    @ObservationIgnored var captureSession: LiveCaptureSession?
    @ObservationIgnored var lockedCaptureOwner: CaptureQueue.Owner?
    @ObservationIgnored var cachedPrimaryCaptureDestination: (owner: CaptureQueue.Owner, destination: CaptureDestination)?
    @ObservationIgnored var captureWork: Task<Bool, Never>?
    @ObservationIgnored var captureWorkRequested = false
    /// Pairs each owner "Try now" with the one pass that served it.
    @ObservationIgnored var captureWake: Task<Void, Never>?
    @ObservationIgnored let captureConnectivityMonitor = CaptureConnectivityMonitor()
    @ObservationIgnored let captureNotificationStop = CaptureNotificationStop()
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
    var accountAccessFenced = false
    var captureStateRevision: UInt64 = 0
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
    static let installedStoreArt: [String: LiveProductStoreArt] = {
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
    final class CompanyWorkLiveBinding {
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
    @ObservationIgnored let companyWorkBinding = CompanyWorkLiveBinding()
    @ObservationIgnored var companyWorkConfigured = false
    @ObservationIgnored private(set) var companyWorkClient: CompanyWorkClient?
    @ObservationIgnored var companyWorkDomainClient: NativeDomainClient?
    @ObservationIgnored var companyWorkBoundAccountID: String?
    @ObservationIgnored var companyWorkShellCompanyProvider: (@MainActor () -> String?)?
    @ObservationIgnored var companyWorkCapabilityTask: Task<Void, Never>?
    @ObservationIgnored var companyWorkCapabilityGeneration: UInt64 = 0
    @ObservationIgnored var companyWorkProbedCompanyID: NativeID?
    @ObservationIgnored var companyWorkProbedClientID: ObjectIdentifier?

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
    private(set) var matrixRecoverySnapshot: MatrixLiveRecoverySnapshot?
    private(set) var recoveryInProgress = false
    /// The one-time "allow notifications?" card on the chat list.
    private(set) var notificationPromptVisible = false
    /// The account-wide first-run answer (`io.atum.onboarding.first_run.v2` with
    /// legacy `io.atum.onboarding.first_run` read compat). Unknown is never offered;
    /// an open chat also requires a fresh server read (`firstRunVerifiedRoomID`).
    private(set) var firstRunMarker: FirstRunMarkerState = .unknown
    private(set) var firstRunVerifiedRoomID: String?
    @ObservationIgnored var firstRunVerificationEpoch: UInt64 = 0
    @ObservationIgnored var firstRunMarkerCoordinator: FirstRunMarkerCoordinator?
    private(set) var holdsRecoveryKey = false
    private(set) var recoveryKeySavedOnThisPhone = false
    private(set) var signOutInProgress = false
    /// REQ-T3-MOBILE-LITERAL-GRAFT-01 P1-D2: the native T3 graft's host, nil
    /// until the generated `AtumWorkMobile` runtime is linked (the Work tab
    /// then keeps `WorkT3WebGraftView`). `syncWorkGraftAccess()` reports every
    /// sign-in, account, entitlement and fence change to it.
    let workGraft: WorkGraftHost? = WorkGraftNativeLink.host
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
    var conversationOpenedRoom: LiveProductRoom?
    @ObservationIgnored var isRefreshingDomainOnForeground = false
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
    var appBotPointers = [String: String]()
    /// The person's explicit `io.atum.app_shortcut.<appId>` choice, read from
    /// the same SDK global account data the desktop writes. Unknown covers
    /// loading/failed reads; the roster fails closed on it.
    var appShortcuts = [AppCatalogID: MobileAppShortcutState]()
    /// Only the latest refresh pass may publish. A newer overlapping refresh,
    /// account invalidation or session replacement retires every older pass.
    @ObservationIgnored var appShortcutRefreshEpoch: UInt64 = 0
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
    @ObservationIgnored var founderBoundUserID: String?
    @ObservationIgnored var founderChatMarker = MobileFounderPolicy.ChatMarker.unknown
    @ObservationIgnored var founderEnsureInFlight = false
    /// A room this device created but could not record yet. It is retried on
    /// the next readiness callback; it is never invented after a restart.
    @ObservationIgnored var founderUnrecordedRoomID: String?
    let appWorkspaceReads = AppWorkspaceReads()
    let nativeDisplay = NativeDisplayRefresh()
    var lookGallery: [LookPack] { nativeDisplay.lookGallery.entry?.value ?? [] }
    var openRoomLook: RoomLookSelection = .default
    @ObservationIgnored var domainReadScheduler = DomainReadScheduler()
    @ObservationIgnored private var tier1DomainReadTask: Task<Void, Never>?
    @ObservationIgnored var lazyReads: [DomainReadScheduler.Pipeline: Task<Void, Never>] = [:]
    private(set) var domainLoadRevision: UInt64 = 0
    @ObservationIgnored var roomLookWrites = [String: UUID]()
    @ObservationIgnored let lookAssets = LookAssetStore()
    @ObservationIgnored var appCatalogRefresh = AppCatalogRefresh()
    /// Bumped each time a catalog read is published, so an app panel's
    /// post-mutation refresh knows a catalog begun after its action landed.
    @ObservationIgnored var appCatalogPublishSerial: UInt64 = 0
    /// Account-settings slice 1: the account's Disconnect/Withdraw facts and
    /// the per-app page closure (observable: `appContentAuthority` reads it).
    @ObservationIgnored let appManageMemory = AppManageMemory()
    struct AppOnboardingAttempt {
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
    struct BotAPIDirectStartAttempt {
        let id: UUID
        let app: AppDescriptor
        weak var session: LiveMatrixSession?
        let generation: UInt64
    }
    @ObservationIgnored var appOnboardingAttempt: AppOnboardingAttempt?
    @ObservationIgnored var activeBotAPIDirectStart: BotAPIDirectStartAttempt?
    @ObservationIgnored var appOnboardingTask: Task<Void, Never>?
    @ObservationIgnored var appCatalogRetryRefreshTask: Task<Void, Never>?
    /// Identifies the Bot API direct-start task that owns `appOnboardingTask`,
    /// so a superseded task never clears or reports over its replacement.
    @ObservationIgnored var appOnboardingTaskID: UUID?
    @ObservationIgnored var appLinkPresenter: AppLinkWebAuthPresenter?
    @ObservationIgnored let providerRoomStarts = ProviderIntakeRoomStartJournal(
        file: URL.applicationSupportDirectory.appendingPathComponent("Atum/provider-intake-room-start.json")
    )
    @ObservationIgnored var providerNoticeRefresh: Task<Void, Never>?
    var providerNoticeHistory = ProviderIntakeNoticeHistory()
    @ObservationIgnored var appAccountGeneration: UInt64 = 0
    @ObservationIgnored var appAccountInstallationID: UUID?
    /// The last launch attempt, for the spaced foreground retry (W4 E3).
    @ObservationIgnored private var lastLaunchAttemptAt: Date?
    /// What the last failed launch showed (W4 E3); nil after a launch that
    /// opened a session.
    private(set) var launchFailureOutcome: MobileSessionContinuityPolicy.LaunchOutcome?
    /// Set on entering the background; the next activation is a return.
    @ObservationIgnored private var returningFromBackground = false
    @ObservationIgnored private var didFirstActivation = false
    @ObservationIgnored private var didRefreshDomainOnForegroundEntry = false
    @ObservationIgnored private var foregroundRefreshTask: Task<Void, Never>?
    @ObservationIgnored var sessionAccountDataTask: Task<Void, Never>?
    @ObservationIgnored var sessionAccountDataRefreshed: (session: ObjectIdentifier, epoch: UInt64)?
    @ObservationIgnored private var scenePhaseToken: LiveScenePhaseRelay.Token?
    @ObservationIgnored private var willEnterForegroundToken: LiveScenePhaseRelay.Token?
    @ObservationIgnored private(set) var activeAgentScreen: AgentScreen?

    let marker: OIDCInstallationMarker
    let recovery: MatrixRecoveryKeychain
    private let strandedArchive: StrandedSessionArchive
    private let recoverySavedStore = LiveRecoverySavedStore()
    @ObservationIgnored let localSignOut: LocalSignOutCoordinator?
    let usesLiveAccountCleanup: Bool
    typealias PhoneApprovalCleanup = @MainActor (String, PhoneApprovalSettingsModel?, String?, PhoneApprovalServer?)
        async -> PhoneApprovalSignOutResult
    @ObservationIgnored private let phoneApprovalCleanup: PhoneApprovalCleanup
    let transport: MASHTTP
    @ObservationIgnored private var domainQuarantineReplayTask: Task<Void, Never>?
    @ObservationIgnored private var domainQuarantineRetryUntil: Date?
    @ObservationIgnored private var signInRetryUntil: Date?
    @ObservationIgnored private var revocationReplayTask: Task<Void, Never>?
    @ObservationIgnored private var revocationReplayRequested = false
    @ObservationIgnored private var archivedSDKRecoveryTask: Task<Void, Never>?
    @ObservationIgnored private let oidcRevocations: OIDCRevocationJournal?
    @ObservationIgnored private let sdkMatrixExchanges: MatrixSDKExchangeStore?
    @ObservationIgnored weak var domainRefreshForClient: OIDCGrantRefresh?
    /// The vendored copy pack, read once for the roster's waiting line.
    let copyCatalog: AtumCopy?
    // AccountDeletionSheet builds its service during view initialization.
    // Keep both inputs observable through accountDeletionService().
    private var clients: MASPublicClients?
    private(set) var metadata: MASMetadata?
    var context: Context? {
        willSet {
            if context?.runtime !== newValue?.runtime { context?.runtime.retireRefresh() }
        }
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
    @ObservationIgnored private var bootstrapTask: Task<Void, Never>?
    @ObservationIgnored private var productTask: Task<Void, Never>?
    /// One placement request per sign-in product start (owner decision
    /// 2026-10-19: a new account's assistant runs in the cloud at sign-up,
    /// phone-first included). It never gates sign-in, and a failure is retried
    /// by the next sign-in.
    @ObservationIgnored private var assistantPlacementTask: Task<Void, Never>?
    var assistantLifecycleCapability: AgentLifecycleCapability?
    /// A refused source stays unavailable until product facts refresh.
    /// A transport failure remains retryable with the original request UUID.
    var assistantTurnStopUnavailable = [NativeID: Set<AssistantTurnStopIntent.Target>]()
    var assistantLifecycleStore: LiveAssistantLifecycleStore?
    @ObservationIgnored var assistantLifecycleTask: Task<Void, Never>?
    /// Identifies an interactive begin/resume across suspension points. The
    /// token is process-local; the request UUID remains the sole durable state.
    @ObservationIgnored var assistantLifecycleOperationToken: UUID?
    /// Bumped when the signed-in account or live session is replaced. A
    /// lifecycle begin/resume from an older generation can never publish a
    /// room or clear another account's retained UUID.
    @ObservationIgnored var assistantLifecycleGeneration: UInt64 = 0
    @ObservationIgnored var isRefreshingProduct = false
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

    @ObservationIgnored private(set) var confirmedSessionEnds = 0

    func attachRefreshFixtureConversation(_ store: LiveConversationStore) {
        conversation = store
    }

    func installRefreshFixture(runtime: MatrixLiveRuntime, installation: OIDCInstallation,
                               store: MatrixSessionKeychain, domain: OIDCDomainKeychain,
                               observeSDK: Bool) throws -> LiveMatrixSession {
        let fixture = Context(installation: installation, sessionStore: store, domainStore: domain,
                              runtime: runtime, domainRefresh: nil)
        context = fixture
        stage = .signedIn(LiveAccountSummary(matrixUserID: runtime.ticket.session.userID,
                                            displayName: nil, avatarURL: nil))
        isSceneActive = true
        bindRefresh(fixture)
        let scope = MatrixAvatarThumbnailCache.shared.beginAccountScope(sessionGeneration: installation.generation)
        let matrix = LiveMatrixSession(runtime: runtime, avatarThumbnailScope: scope)
        liveMatrix = matrix
        matrix.onSessionInvalid = { [weak self, weak runtime] in
            if let runtime { self?.deliverRefusal(runtime) }
        }
        if observeSDK { try runtime.observeRosterAuthentication(for: matrix) }
        return matrix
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

    @ObservationIgnored lazy var handleStore: VerifiedHandleStore = {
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

    var domainClient: NativeDomainClient? {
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
    @ObservationIgnored let workModelPickers = NSHashTable<PhoneModelPickerWorkSelection>.weakObjects()
    let modelBootstrapStore = LiveModelBootstrapStore(
        accountWarmTTL: DomainReadScheduler.Policy.default.tier1TTL
    )
    /// REQ-AGENT-INCOGNITO-01: account-scoped "Pause memory for this chat" store
    /// backed by the active `NativeDomainClient`. Cleared on every sign-out,
    /// teardown, and account switch so cross-account state can never bleed.
    @ObservationIgnored private let chatMemoryBridge = ChatMemoryDomainBridge()
    @ObservationIgnored private(set) lazy var chatMemoryStore = ChatMemoryStore(client: chatMemoryBridge)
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
    let assistantProjections = LiveAssistantProjections()

    private func configureModelBootstrapStore(client: NativeDomainClient, accountID: String) {
        let generation = accountScopeGeneration
        let accountCurrent: NativeDispatchGate = { [weak self] in
            guard let self else { return false }
            return self.accountScopeGeneration == generation
                && self.domainClient === client
                && self.context?.runtime.ticket.session.userID == accountID
        }
        let transport = ModelBootstrapTransport(
            fetchBootstrap: { principals, includeAccount, sinceRevision, etag, isCurrent in
                try await client.agentModelBootstrap(
                    principals: principals,
                    includeAccount: includeAccount,
                    sinceRevision: sinceRevision,
                    etag: etag,
                    isCurrent: isCurrent
                )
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

    func retireWorkModelPickers() {
        for picker in workModelPickers.allObjects { picker.retire() }
        workModelPickers.removeAllObjects()
    }

    func modelOfferState(for principal: NativeID) -> ManagedModelPickerState<ManagedModelSnapshot> {
        if let state = modelOffers[principal] { return state }
        let state = ManagedModelPickerState<ManagedModelSnapshot>(revision: \.revision)
        modelOffers[principal] = state
        return state
    }

    func modelDestinationState(for principal: NativeID) -> ManagedModelPickerState<ManagedModelDestinationSnapshot> {
        if let state = modelDestinations[principal] { return state }
        let state = ManagedModelPickerState<ManagedModelDestinationSnapshot>(revision: \.revision)
        modelDestinations[principal] = state
        return state
    }

    func modelPickerScope(client: NativeDomainClient, roomID: String, principal: NativeID) -> NativeDispatchGate {
        let generation = accountScopeGeneration
        return { [weak self] in
            self?.accountScopeGeneration == generation && self?.domainClient === client
                && self?.agentForRoom(roomID)?.principal == principal
        }
    }

    /// A38: the per-account acknowledged zone for the roster read, and the
    /// one system-time-zone observer, which reuses the foreground refresh.
    @ObservationIgnored let ownerTimeZone = OwnerTimeZoneBookkeeper()
    @ObservationIgnored private var timeZoneObserver: OwnerTimeZoneChangeObserver?
    var agentsRead = NativeRead<AgentsResponse>()
    var appsRead = NativeRead<AppCatalogResponse>()
    let storeCommerce = LiveStoreCommerce()
    var storeCatalogRead = NativeRead<StoreCatalogResponse>()
    var walletRead = NativeRead<WalletResponse>()
    @ObservationIgnored var walletRefreshGeneration = 0
    @ObservationIgnored var routineSnapshots = [NativeID: AgentRoutinesSnapshot]()
    @ObservationIgnored private var lastLoggedRecoveryState: String?
    var hiddenRooms = MobileHiddenRoomLedger()
    var homeHoldExpired = false
    @ObservationIgnored private var homeHoldTask: Task<Void, Never>?
    /// The last complete chat list from disk, painted before the room list
    /// and the catalog reads answer. Presentation only; it never opens a
    /// room or performs a room action on its own.
    var savedChatList: [ChatListSnapshot.Room]?
    var cachedChatList: [ChatListSnapshot.Room] {
        guard !signOutInProgress, !rosterAccessWithdrawn else { return [] }
        return eligibleRosterSnapshot(savedChatList ?? [])
    }
    private(set) var chatListSnapshotScope: ChatListSnapshotSession.Scope?
    @ObservationIgnored let chatListSnapshots = ChatListSnapshotSession()
    @ObservationIgnored private var personalChatRestoreSession = PersonalChatRestoreSession()
    private var preparedChatRestore: UUID?
    @ObservationIgnored private var conversationAttachTask: Task<Void, Never>?
    @ObservationIgnored weak var conversationAttachSession: LiveMatrixSession?
    @ObservationIgnored var conversationAttachEpoch: UInt64?
    var assistantRoster = MobileAssistantRoster()
    var retiredAssistantRoomIDs = Set<String>()
    @ObservationIgnored var retiredCaptureRoomCache = RetiredCaptureRoomCache()
    @ObservationIgnored var retiredCaptureProbeTask: Task<Void, Never>?
    @ObservationIgnored var retiredCaptureProbeToken: UInt64 = 0
    @ObservationIgnored var retiredCaptureProbeSessionID: ObjectIdentifier?
    @ObservationIgnored var lastAuthoritativeHome: HomePresentation?
    private(set) var retiredCaptureRoomIDs = Set<String>()
    private var departedAssistantIDs = Set<String>()
    var rosterAccessWithdrawn = false
    @ObservationIgnored var hiddenRoomStore: LiveHiddenRoomStore?
    /// Plug-and-Play A5 `I-a5`: every bot ID this account's catalog has ever
    /// named, per `(account, homeserver)`. Protection only: it turns a
    /// Delete chat into a hide and is never used to route, create or grant.
    @ObservationIgnored var botIdentityCache: BotIdentityCache?
    @ObservationIgnored let botIdentityCacheStore = BotIdentityCacheStore()
    @ObservationIgnored private var loggedAgentRoomChoices = [String: String]()
    /// Room creation retry gates, app-bot chat memory and invite-join
    /// attempts for the signed-in account. Cleared together when a product
    /// session begins and on every local sign-out path.
    @ObservationIgnored let roomCreation = RoomCreationSessionState()
    var suppressedInvitationIDs = Set<String>()
    @ObservationIgnored var invitationDeclinesAwaitingReplacement = Set<String>()
    /// Verified invite-decline attempts in this session (roomID -> blocked
    /// inviterID if any), so a retry after a partial failure succeeds
    /// idempotently even if sync already removed the invite row.
    @ObservationIgnored var inviteDeclineRetryInviters = [String: String?]()
    var pendingRoomMutations = [RoomMutationKey: PendingRoomMutation]()
    @ObservationIgnored private var nextRoomMutationGeneration: UInt64 = 0
    @ObservationIgnored var roomPublicationRevision: UInt64 = 0
    @ObservationIgnored private var roomMutationQueue = RoomMutationQueue<RoomMutationKey>()
    @ObservationIgnored var pushConsidered = false
    /// S3: the phone's in-memory pusher identity; removed on sign-out and on
    /// token rotation. Never persisted, never logged.
    @ObservationIgnored let push = MobilePushCoordinator()
    @ObservationIgnored var isSceneActive = false
    @ObservationIgnored private let shareIntake = ShareIntake()
    /// REL-B2: the per-account third-party AI choice. The account's copy is
    /// Matrix account data (`AIProviderConsentRecord.accountDataType`); this
    /// store is the device's cache of it. `aiConsentRevision` makes a write
    /// observable.
    @ObservationIgnored let aiConsentStore = AIProviderConsentStore()
    var aiConsentRevision: UInt64 = 0 {
        // REQ-APPLE-INTEGRATIONS-01 (Sol R1 P1 #1): a withdrawal reaches the
        // Apple write fence synchronously, before any awaited save.
        didSet { appleSources.aiConsentDidChange() }
    }
    /// The account whose account-data copy has been read this session (or
    /// whose read gave up), so the post-sign-in question can ask.
    var aiConsentSettledAccount: String?
    /// One account read at a time; later callers share it. Its value is
    /// whether the homeserver's copy was read (R19 consent round 2: every
    /// assistant handoff reads it fresh, `aiConsentFreshAnswer`).
    @ObservationIgnored var aiConsentSyncTask: Task<Bool, Never>?
    /// F4: open chats (main and focused threads) whose sends meet the fence,
    /// asked again when the answer, a member list or the agent roster
    /// changes.
    @ObservationIgnored let aiConsentStores = NSHashTable<LiveConversationStore>.weakObjects()
    @ObservationIgnored var aiConsentInputsTask: Task<Void, Never>?
    /// F6: reply targets of items refused or held after their chat closed,
    /// for the room's next composer (text goes to `drafts`, media to
    /// `mediaDrafts`).
    @ObservationIgnored var unsentReplies = [String: String]()
    let pushPromptStore = LivePushPromptStore()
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
    @ObservationIgnored var companyConfigured = false
    @ObservationIgnored var companyAccountID: String?

    enum RoomMutationKind: Hashable {
        case unread
        case pinned
        case muted
        case lowPriority
    }

    struct RoomMutationKey: Hashable {
        let roomID: String
        let kind: RoomMutationKind
    }

    struct Context {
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

    /// One creation shared by every send tapped while it runs; a failed attempt can be tried
    /// again, a made chat is kept.
    @ObservationIgnored lazy var founderDraftOpen = MobileFounderPolicy.DraftOpen { [weak self] in
        await self?.contactFounder()
    }

    var showsConnectionGlyph: Bool {
        guard case .signedIn = stage, let liveMatrix else { return false }
        if let lifecycle = liveMatrix.lifecycle { return lifecycle.showsConnectionGlyph }
        return liveMatrix.error != nil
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
        case _?: return .error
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
                let fresh = try current.sessionStore.readyTicket(matching: current.runtime.ticket, marker: marker)
                return try recovery.currentInput(session: fresh,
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
    func signOut(confirmedRecoverySaved: Bool, allowUnfinishedRecovery: Bool = false,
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
        let signingOut = context?.runtime
        beginSignOutPreflight()
        defer {
            if !deletingAccount, !signOutInProgress, context?.runtime === signingOut, case .signedIn = stage {
                try? signingOut?.refreshAuthority?.reopen()
            }
        }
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
        await signingOut?.refreshAuthority?.drain()
        guard context?.runtime === signingOut, let current = context, current.installation == installation else {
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
        // Preflight already closed spending. Delete the pusher while
        // requireCurrent still admits this exact live client.
        if usesLiveAccountCleanup { await removePushForSignOut(using: current.runtime) }
        guard context?.runtime === current.runtime else {
            signOutInProgress = false
            return .failed
        }
        // The suspended authority already refuses every pull. Leave the
        // runtime unpaused until `pause()` below, so an unfinished recovery
        // setup can still store its key for the receipt check that precedes it.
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
        foregroundRefreshTask?.cancel(); foregroundRefreshTask = nil; isRefreshingDomainOnForeground = false
        sessionAccountDataTask?.cancel(); sessionAccountDataTask = nil
        sessionAccountDataRefreshed = nil
        roomMutationQueue.cancelAll(); pendingRoomMutations = [:]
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
                try AttachmentPreparer.purgeLegacyVoiceNotes(accountID: current.runtime.ticket.session.userID)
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
            // After retirement a restored namespace must pass bootstrap
            // with a new client and owner.
            context = nil
            domainClient = nil
            launchFailureOutcome = .retryLaunch
            stage = .unavailable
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
            if usesLiveAccountCleanup { try AttachmentPreparer.purgeLegacyVoiceNotes() }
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

    struct ChatInfoMemoKey: Equatable {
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

    @ObservationIgnored var chatInfoCache: (key: ChatInfoMemoKey, value: ChatInfoPresentation)?
    @ObservationIgnored var cachedThumbnailLoader: (generation: UInt64, loader: ChatThumbnailLoader)?

    /// Account-generation-scoped reference-stable box for `\.chatLoadMatrixThumbnail`
    /// so `LiveChatHost.body` re-renders never defeat `ChatRowView.equatable()`.
    // MARK: Work account consent (REQ-WORK-CONSENT-UX-01)

    /// This account scope's last Work consent record (from any read, Allow or
    /// switch change) and the consent notices answered or dismissed in this
    /// session. Both end with the account scope.
    struct WorkConsentSession {
        var generation: UInt64
        var record: WorkAccountConsentRecord?
        var resolved: Set<String> = []
    }

    var workConsentSession = WorkConsentSession(generation: 0)

    struct AppBotCatalogMemoKey: Equatable {
        let apps: [AppDescriptor]
        let appLanguage: String
        let workspaces: [AppWorkspaceSnapshot?]
        let roomIDBySlug: [String: String]
        let fulfilledSetupNotices: Set<AppBotSetupNotice>
    }

    @ObservationIgnored var appBotCatalogCache: (key: AppBotCatalogMemoKey, value: AppBotCatalogPresentation)?
    @ObservationIgnored lazy var appBotCatalogMemo = ObservedMemo<AppBotCatalogPresentation> { [weak self] in
        self?.computeAppBotCatalogPresentation() ?? .empty
    }

    // MARK: Bot API 1.3 composer chips (`atum.chat-chips/1`)

    /// Per-`(accountGeneration, slug)` cache of canonical `appBotStatus.roomID`
    /// values so repeated chips reads avoid issuing a serial `GET /bot/status`
    /// before every `GET /bot/chips`. Invalidated on account change, catalog
    /// refresh, room-list membership/encryption change, pointer update,
    /// mismatch, or downstream error.
    @ObservationIgnored var appBotCanonicalRoomCache = AppBotCanonicalRoomCache()
    struct CanonicalRoomFacts: Equatable {
        let encrypted: Bool?
        let members: [String]
        let confirmed: Bool
        let count: UInt64
        let retired: Bool
    }
    @ObservationIgnored var lastCanonicalRoomListSignature = [String: CanonicalRoomFacts]()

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
        syncWorkGraftAccess()
    }

    /// The open app chat's chips context: its scope, its catalog bot, its
    /// starter chips, and the routes a chip may open, which are exactly the
    /// routes `appRoutePage` opens (a linked app with accepted consent, a
    /// declared session route, no commerce or purchase route). Nil outside
    /// an app chat. The room's one-to-one and encryption checks are the
    /// store's (`AppBotChatChipsLifecycle`, `AppBotChatChipsPolicy`).
    func beginRoomMutation(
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

    func recordRoomActionFailure(_ roomID: String) {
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
        guard let row = cachedProductRooms().first(where: { $0.id == roomID && $0.canOpen }) else { return nil }
        if row.isInvitation {
            guard await acceptInvitationAndWait(roomID, stillCurrent: stillCurrent) else { return nil }
            guard stillCurrent(), !signOutInProgress,
                  !companyWorkspace.isWithheldTeamSpaceRoom(roomID),
                  !companyWorkspace.isAwaitingOwnerDm(roomID),
                  let joinedRow = productRooms().first(where: { $0.id == roomID && $0.canOpen && !$0.isInvitation })
            else { return nil }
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

    func startAppBotJoin(roomID: String, app: AppBotPresentation,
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

    func openConversation(roomID: String, row: LiveProductRoom, isRestore: Bool = false,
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
    func attachConversation() {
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
                if self.widgetRouter.pendingDeepLinkRoomID == nil {
                    self.domainReadScheduler.endPushHydration(roomID: roomID)
                }
            }
        }
        if liveMatrix.isReady { observeConversationLook(on: liveMatrix, roomID: roomID) }
    }

    func loadOpenRoomDomains(_ roomID: String) {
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

    func observeConversationLook(on liveMatrix: LiveMatrixSession, roomID: String) {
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
    func refreshConversationIdentity() -> Bool {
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
    func hideAppRooms(startingAt roomID: String, outcome: String) {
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

    func discardRoomDrafts(_ roomID: String) {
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
    /// `applicationWillEnterForeground`), waking sync and
    /// foreground domain refresh during the app-switch animation.
    func sceneWillEnterForeground() {
        isSceneActive = true
        guard !signOutInProgress else { return }
        checkRefreshOnForeground()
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
    /// The native lifecycle starts sync and wakes admitted queues.
    func sceneBecameActive() {
        isSceneActive = true
        let returnedFromBackground = returningFromBackground
        let isFirstActivation = !didFirstActivation
        didFirstActivation = true
        let companyWorkExpired = companyWorkStore.enforceViewFreshness()
        shareIntake.setForeground(true)
        activeAgentScreen?.resume()
        checkRefreshOnForeground()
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

    /// Close foreground admission. An already dispatched spend finishes
    /// under the authority's assertion and journal.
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

    private func bindRefresh(_ current: Context) {
        let runtime = current.runtime
        let installation = current.installation
        let app = appAccountGeneration, scope = accountScopeGeneration
        runtime.bindRefresh(transport: transport, current: { [weak self, weak runtime] in
            guard let self, let runtime, case .signedIn = stage, !signOutInProgress,
                  !accountAccessFenced, appAccountGeneration == app, accountScopeGeneration == scope,
                  context?.installation == installation, context?.runtime === runtime else { return false }
            return true
        }, foreground: { [weak self] in self?.isSceneActive == true }) { [weak self, weak runtime] event in
            guard let self, let runtime, context?.runtime === runtime else { return }
            switch event {
            case .refused:
                // Give the SDK hard-auth event first delivery. A dropped
                // callback or a domain-only pull reaches the same gate.
                Task { @MainActor [weak self, weak runtime] in
                    try? await Task.sleep(for: .milliseconds(100))
                    if let runtime { self?.deliverRefusal(runtime) }
                }
            case .recovered:
                self.retryDomainReadsAfterAuthRecovery(reason: "bearer_renewed")
                if let context { self.refreshLocalRecoveryKeyState(context) }
                self.liveMatrix?.lifecycle?.refreshSettled(recovered: true)
            case .unavailable:
                self.domainReread.markFailed()
                self.liveMatrix?.lifecycle?.refreshSettled(recovered: false)
            }
        }
    }

    private func checkRefreshOnForeground() {
        guard let runtime = context?.runtime else { return }
        deliverRefusal(runtime)
        guard !runtime.isPaused, !signOutInProgress else { return }
        if let current = context { refreshLocalRecoveryKeyState(current) }
    }

    @ObservationIgnored private weak var pendingRefusal: MatrixLiveRuntime?

    func deliverRefusal(_ runtime: MatrixLiveRuntime) {
        guard context?.runtime === runtime, pendingRefusal !== runtime,
              runtime.refreshAuthority?.confirmedRefusal == true else { return }
        pendingRefusal = runtime
        if let matrix = liveMatrix, matrix.runtime === runtime, !matrix.rosterAuthorizationWithdrawn {
            matrix.rosterAuthenticationWasWithdrawn()
        }
        // Also covers a dropped SDK event, absent delegate or domain-only pull.
        Task { @MainActor [weak self, weak runtime] in
            guard let self, let runtime, self.pendingRefusal === runtime else { return }
            self.pendingRefusal = nil
            guard self.context?.runtime === runtime, runtime.refreshAuthority?.confirmedRefusal == true else { return }
            await self.endStrandedSession()
        }
    }

    /// Domain reads on foreground (B30), consolidated into a single-flight task.
    /// Foreground entry, push taps and auth recovery share one in-flight refresh.
    func refreshDomainOnForeground() async {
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
                // Teardown cancels and clears the slot. A later session may already own it.
                if !Task.isCancelled {
                    self.isRefreshingDomainOnForeground = false
                    self.foregroundRefreshTask = nil
                }
            }
            guard !Task.isCancelled, account == self.accountScopeGeneration else { return }
            async let domainReads: Void = self.refreshDomainReads()
            async let companyRefresh: Void = self.refreshCompanyWorkspace()
            _ = await (domainReads, companyRefresh)
            guard !Task.isCancelled, account == self.accountScopeGeneration, !self.signOutInProgress,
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
            guard !Task.isCancelled, account == self.accountScopeGeneration, !self.signOutInProgress,
                  case .signedIn = self.stage else { return }
            self.startPendingAssistantLifecycleResume()
        }
        foregroundRefreshTask = task
        await task.value
    }

    // MARK: Team Space People & roles (REQ-CONTACT-MANAGEMENT-01 Slice 3B)

    /// The open company's People & roles (`company-people-roles` v1): roles,
    /// channel leads, job titles and reporting lines. Team Space only; bound to
    /// (account scope, open company, domain client) by `syncCompanyPeopleRoles`.
    @ObservationIgnored let companyPeopleRoles = CompanyPeopleRolesStore()
    /// The client last handed to the store (nil after a rebind wiped it).
    @ObservationIgnored var companyPeopleRolesClient: NativeDomainClient?

    /// Binds the People & roles store to this account scope, its domain client
    /// and the open company. A new account (or sign-out) wipes it; a new
    // MARK: Team Space company bot profile (REQ-TEAMSPACE-SLACK-UX-NAMED-BOT-01 M2b)

    /// The open company's canonical bot profile (`atum.company-bot-profile/1`):
    /// name, `@*_bot` handle, `mxc://` portrait, and for the owner only the
    /// definition. Bound with People & roles to (account, domain client, open
    /// company), so an account switch, sign-out, company switch or Personal
    /// space wipes it before anything else can read it.
    @ObservationIgnored let companyBotProfile = CompanyBotProfileStore()
    /// The client last handed to the bot profile store (nil after a rebind wiped it).
    @ObservationIgnored var companyBotProfileClient: NativeDomainClient?

    // MARK: Team Space workspace theme (Slice T, `T-M`, render only)

    /// The open company's logo-derived theme, cached per company for this account.
    /// Bound with the bot profile to (account, domain client, open Team Space
    /// company); Personal space selects nil, so it always paints neutral.
    @ObservationIgnored let companyWorkspaceTheme = CompanyWorkspaceThemeStore()

    // MARK: Team Space Workspace settings (REQ-TEAMSPACE-WORKSPACE-LOGO-POLICY-01)

    /// Owners' and admins' channel creation policy and saved company logos, per
    /// company for this account. Bound with the workspace theme to (account,
    /// domain client); sign-out (owner nil) or a new client wipes it.
    @ObservationIgnored let companyWorkspaceAdmin = CompanyWorkspaceAdminStore()

    // MARK: Team Space Marketplace (P-4b, `atum.company-store/1`, browse only)

    /// The open company's Marketplace, cached per company for this account. Bound
    /// with the workspace theme to (account, domain client, open Team Space
    /// company); Personal space selects nil, and sign-out (owner nil) wipes it.
    @ObservationIgnored let companyMarketplace = CompanyMarketplaceStore()

    // MARK: Team Space Board (`atum.company-board/1.1`)

    /// The open company's Board, cached per company for this account. Bound with
    /// the Marketplace to (account, domain client, open Team Space company);
    /// Personal space selects nil, and sign-out (owner nil) wipes it.
    @ObservationIgnored let companyBoard = CompanyBoardStore()

    // MARK: Company notes to self ("You")

    /// Create content is immutable: each notes-typed room's facts are read once.
    @ObservationIgnored var notesSelfCreates = [String: CompanyNotesSelfCreateFacts]()
    @ObservationIgnored var notesSelfOpens = [String: Task<String?, Never>]()
    @ObservationIgnored var notesSelfRoomSet = Set<String>()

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
        guard case .signedIn = stage, !signOutInProgress else { return }
        #if DEBUG
        confirmedSessionEnds += 1
        #endif
        let retiring = context
        signOutInProgress = true
        defer { signOutInProgress = false }
        retiring?.runtime.retireRefresh()
        let combined = retiring?.runtime.ticket.usesCombinedGrant == true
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
        await retiring?.runtime.pause()
        guard context?.runtime === retiring?.runtime else { return }
        if usesLiveAccountCleanup {
            if let current = retiring { await withdrawDrive(current, reason: .forcedSessionEnd) }
            else { await withdrawContextlessDrive(reason: .forcedSessionEnd) }
            try? await shareIntake.suspendIntake()
        }
        guard context?.runtime === retiring?.runtime else { return }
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
        let retiring = context?.runtime
        retiring?.retireRefresh()
        await retiring?.refreshAuthority?.drain()
        guard context?.runtime === retiring else { return }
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
        // Reuse only a client that was never published and still holds the
        // exact stored grant. No authority follows custody for it, so a
        // rotated, journaled or expired record needs a new client. A published
        // client may carry a suspended authority and is reopened as well.
        if current.runtime.refreshAuthority == nil, (try? current.runtime.requireCurrent()) != nil,
           (try? current.sessionStore.recheck(current.runtime.ticket, marker: marker)) != nil,
           current.runtime.ticket.session.expiresAt > Date() { return current }

        let store = current.sessionStore
        try store.validateLocalTeardown(current.runtime.ticket, marker: marker)
        try await store.refreshForRestore(marker: marker, using: transport)
        try requireDomainInstallation(current)
        await current.runtime.pause()
        // The SDK's store lease can outlive pause, so wait before reopening.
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
            if !domain.betaFeatures { syncWorkGraftAccess(confirmedDenial: true) }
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
                if usesLiveAccountCleanup { try AttachmentPreparer.purgeLegacyVoiceNotes() }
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
                try await sessionStore.refreshForRestore(marker: marker, using: transport)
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
                                 restoredAccount: OIDCRestoredAccount? = nil) {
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
        if betaFeatures == false { syncWorkGraftAccess(confirmedDenial: true) }
        syncAppleSourcesAvailability()
        accountAccessFenced = false
        beginCompanyAccountScope(current.runtime.ticket.session.userID)
        bindRefresh(current)
        rebindMobileWorkStore()
        syncCompanyWork(probeCapabilities: true)
        lockedCaptureOwner = nil
        launchFailureOutcome = nil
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

    enum ProductReadResult<Value: Sendable>: Sendable {
        case success(Value)
        case failure(NativeRead<Value>.Condition)
    }

    enum OfficialAccountsAttempt: Sendable {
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
        // Every caller is a sign-out, account switch, fence or client change:
        // the graft invalidates its generation before the next client serves.
        syncWorkGraftAccess()
    }

    /// What `syncWorkGraftAccess()` reads; the shell reports each change.
    struct WorkGraftAccessKey: Equatable {
        var owner: UUID?
        var stageSignedIn: Bool
        var entitled: Bool?
        var beta: Bool
        var signingOut: Bool
        var fenced: Bool
    }

    var workGraftAccessKey: WorkGraftAccessKey {
        let relay = mobileWorkStore.capabilities?.account.workRelay
        var signedIn = false
        if case .signedIn = stage { signedIn = true }
        return WorkGraftAccessKey(
            owner: context?.installation.generation, stageSignedIn: signedIn,
            entitled: mobileWorkStore.capabilities == nil
                ? nil : (relay?.contract == MobileWorkContract.workPhoneID && relay?.entitled == true),
            beta: betaFeatures, signingOut: signOutInProgress, fenced: accountAccessFenced)
    }

    /// REQ-T3-MOBILE-LITERAL-GRAFT-01 P1-D2: sign-out, account switch, fence
    /// and entitlement revocation always dispose the T3 runtime and wipe its
    /// storage (`WorkGraftLifecycle`). The owner token is derived from the
    /// installation generation, minted at each explicit sign-in. Unknown
    /// capabilities (offline, rebinding) never wipe: they keep the current
    /// decision for the same owner, and only lock out a different one.
    func syncWorkGraftAccess(confirmedDenial: Bool = false) {
        guard let controller = workGraft?.controller else { return }
        let owner: UUID?
        if case let .signedIn(account) = stage, let current = context,
           appAccountInstallationID == current.installation.id,
           account.matrixUserID == current.runtime.ticket.session.userID {
            owner = WorkGraftAccess.ownerToken(installationGeneration: current.installation.generation)
        } else if case .signedOut = stage {
            owner = nil
        } else if signOutInProgress || accountAccessFenced || controller.access?.ownerToken != nil {
            // Mid-transition after an account was bound in this process: fail closed.
            owner = nil
        } else {
            // Launch: nothing is mounted yet, and mounting needs a signed-in account.
            return
        }
        let capabilities = mobileWorkStore.capabilities
        if let owner, capabilities == nil, !confirmedDenial, !signOutInProgress, !accountAccessFenced {
            guard let previous = controller.access else { return }
            if previous.ownerToken == owner && betaFeatures {
                controller.accessChanged(previous, platform: previous.denial == nil ? domainClient : nil)
            } else {
                controller.accessChanged(WorkGraftAccess(ownerToken: owner, workRelayEntitled: false,
                                                         betaEnabled: betaFeatures, signOutInProgress: false,
                                                         accountAccessFenced: false), platform: nil)
            }
            return
        }
        let relay = capabilities?.account.workRelay
        controller.accessChanged(WorkGraftAccess(
            ownerToken: owner,
            workRelayEntitled: !confirmedDenial && relay?.contract == MobileWorkContract.workPhoneID && relay?.entitled == true,
            betaEnabled: betaFeatures, signOutInProgress: signOutInProgress,
            accountAccessFenced: accountAccessFenced), platform: domainClient)
    }

    /// The binding task owns discovery. An access change cancels the old
    /// probe before it can publish into the next account or online session.
    func syncMobileWorkAccess() {
        let offline = accountConnection == .offline
        mobileWorkStore.handleConnectivityChanged(isOffline: offline)
        workMobileSyncStore.handleConnectivityChanged(isOffline: offline)
        if betaFeatures && !offline {
            if mobileWorkBindTask == nil { rebindMobileWorkStore() }
            workGraft?.controller.networkRestored()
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
                await store.refreshCapabilities(account: ownerAccount) {
                    self.syncWorkGraftAccess(confirmedDenial: true)
                }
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
        let runtime = current.runtime
        let generation = appAccountGeneration
        let isCurrent: @MainActor @Sendable () -> Bool = { [weak self] in
            guard let self, context?.installation == installation, context?.runtime === runtime, appAccountGeneration == generation,
                  signOutInProgress == forCleanup else { return false }
            if forCleanup { return (try? sessionStore.validateLocalTeardown(runtime.ticket, marker: marker)) != nil }
            if case .signedIn = stage { return true }
            return false
        }
        return NativeDomainClient(combinedStore: sessionStore, marker: marker, isCurrent: isCurrent,
                                  authority: forCleanup ? nil : current.runtime.refreshAuthority,
                                  onBearerRejection: { [weak self] _, _ in
            guard !forCleanup, isCurrent() else { return }
            self?.domainReread.markFailed()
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

    /// Reads that failed while the grant was being renewed (or unavailable)
    /// run again once it recovers, so a transient failure never leaves the
    /// roster stale (and voice-capture recovery stuck on "checking") until
    /// the next launch.
    private func retryDomainReadsAfterAuthRecovery(reason: String) {
        guard case .signedIn = stage, !signOutInProgress, domainReread.trigger() else { return }
        scheduleDomainReread(reason: reason)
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
        if context?.runtime.ticket.usesCombinedGrant == true {
            if !(error is CancellationError) { domainReread.markFailed() }
            return
        }
        if state == .reauthenticationRequired {
            withdrawRosterDisplay()
            storeCommerce.reset()
            domainClient = nil
            domainRecoveryState = state
            drive.requireReauthentication()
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
                if !me.betaFeatures { self.syncWorkGraftAccess(confirmedDenial: true) }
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
            guard context?.runtime === current.runtime, !signOutInProgress, domainClient == nil else { return }
            let client = makeDomainClient(refresh: refresh, metadata: metadata)
            domainClient = client
            if let finished {
                betaFeatureState.record(finished.betaFeatures)
                if !finished.betaFeatures { syncWorkGraftAccess(confirmedDenial: true) }
                syncAppleSourcesAvailability()
            } else { readBetaFeatures(using: client, account: resume.account) }
            domainRecoveryState = .available
            if let liveMatrix { acceptKnownInvites(liveMatrix.invites, session: liveMatrix) }
            startPendingAssistantLifecycleResume()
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
            let fresh = try current.sessionStore.readyTicket(matching: current.runtime.ticket, marker: marker)
            holdsRecoveryKey = try recovery.currentInput(
                session: fresh, sessionStore: current.sessionStore, marker: marker
            ) != nil
            recoveryKeySavedOnThisPhone = holdsRecoveryKey
                && recoverySavedStore.isSaved(installationID: current.installation.id)
        } catch {
            // A journal or protected-data lock cannot waive a save requirement.
            return
        }
    }

    private func refreshMatrix() async {
        guard let liveMatrix, !signOutInProgress, liveMatrix.runtime === context?.runtime,
              (try? liveMatrix.runtime.requireCurrent()) != nil else { return }
        if let lifecycle = liveMatrix.lifecycle { lifecycle.wakeSyncNow() }
        else if liveMatrix.error != nil { await liveMatrix.restartAfterFailedSync() }
        else { await liveMatrix.start() }
    }

    /// Matrix sync restarts change the SDK epoch without replacing the domain
    /// client. Retire reads only at actual ownership and scene boundaries.
    func cancelScheduledDomainReads(background: Bool = false) {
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

    var canLoadDomains: Bool {
        guard case .signedIn = stage else { return false }
        return !signOutInProgress && !accountAccessFenced && (!returningFromBackground || isSceneActive)
    }

    /// Tiered startup & foreground domain reads (`REQ-MOBILE-10X-LEANDOWN-01` Slice 4):
    /// - Tier 0 (immediate): `refreshAgentRoster` + `readApps` (no N-app workspace prefetch).
    /// - Tier 1 (deferred ~1.5 s, 60 s TTL, push-hydration gated): `readOfficialAccounts`,
    ///   `readAssistantLifecycleCapability`, `refreshChatMemoryIfBound`, `modelBootstrapStore.warmAccount()`.
    /// - Tier 2 (strictly lazy on-demand): `readStoreCatalog`, `readWallet`, `refreshLookGallery`,
    ///   and per-app workspace reads.
    func refreshDomainReads(prioritizingWorkspace slug: String? = nil) async {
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

    func scheduleTier1DomainReads() {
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

    @ObservationIgnored var captureHistoryFallback: (owner: CaptureQueue.Owner?, model: VoiceCaptureSettingsModel)?

    func withdrawRosterDisplay() {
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

    func snapshotAssistantRetired(_ row: ChatListSnapshot.Room) -> Bool {
        let id = row.assistantID ?? (row.id.hasPrefix("agent:") ? String(row.id.dropFirst(6)) : nil)
        if let id, let nativeID = try? NativeID(id), assistantRoster.retiredIDs.contains(nativeID) { return true }
        if let principal = row.assistantPrincipal, let nativeID = try? NativeID(principal),
           assistantRoster.retiredPrincipals.contains(nativeID) { return true }
        return row.assistantMatrixUserID.map(assistantRoster.retiredMatrixUsers.contains) == true
    }

    func eligibleRosterSnapshot(_ rows: [ChatListSnapshot.Room]) -> [ChatListSnapshot.Room] {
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
    func invalidateCachedRosterPreviews(using matrix: LiveMatrixSession, rooms: [LiveMatrixRoomRow]) {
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

    func saveChatListSnapshot(_ snapshot: [ChatListSnapshot.Room], for scope: ChatListSnapshotSession.Scope) {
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

    var shareAccount: ShareAccount? {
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

    func reconcileRoomMutations(with rooms: [LiveMatrixRoomRow], revision: UInt64,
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

    // MARK: Cross-file extension state helpers

    func setVoiceCaptureSettings(_ value: VoiceCaptureSettingsModel?) { voiceCaptureSettings = value }
    func setSelectedCaptureAssistantUserID(_ value: String?) { selectedCaptureAssistantUserID = value }
    func setLiveCaptureUploadAttempt(_ value: CaptureUploadAttempt?) { liveCaptureUploadAttempt = value }
    func setLiveCaptureUploadMeasurement(_ value: CaptureUploadMeasurement?) { liveCaptureUploadMeasurement = value }
    func setAIConsentPromptRequested(_ value: Bool) { aiConsentPromptRequested = value }
    func bumpCaptureSetupRequest() { captureSetupRequest &+= 1 }
    func setCaptureChatRequest(_ value: CaptureChatRequest?) { captureChatRequest = value }
    func setCompanyWorkClient(_ value: CompanyWorkClient?) { companyWorkClient = value }
    func setNotificationPromptVisible(_ value: Bool) { notificationPromptVisible = value }
    func setFirstRunMarker(_ value: FirstRunMarkerState) { firstRunMarker = value }
    func setFirstRunVerifiedRoomID(_ value: String?) { firstRunVerifiedRoomID = value }
    func setShareActivityState(_ value: Bool) { shareActivity = value }
    func setAppOnboarding(_ value: AppOnboardingPresentation?) { appOnboarding = value }
    func modifyAppOnboarding(_ mutate: (inout AppOnboardingPresentation) -> Void) {
        guard var current = appOnboarding else { return }
        mutate(&current)
        appOnboarding = current
    }
    func bumpAppOnboardingRevision() { appOnboardingRevision &+= 1 }
    func setAppOnboardingReadyRoomID(_ value: String?) { appOnboardingReadyRoomID = value }
    func setAppContentPage(_ value: AppContentPage?) { appContentPage = value }
    func setFounderRoomID(_ value: String?) { founderRoomID = value }
    func setFounderDraftAvailable(_ value: Bool) { founderDraftAvailable = value }
    func setFounderAvatarURL(_ value: String?) { founderAvatarURL = value }
    func setChatListSnapshotScope(_ value: ChatListSnapshotSession.Scope?) { chatListSnapshotScope = value }
    func setRetiredCaptureRoomIDs(_ value: Set<String>) { retiredCaptureRoomIDs = value }
    func setCompanyLeftRooms(_ value: Set<String>) { companyLeftRooms = value }
    func bumpCompanyLeftToken() { companyLeftToken &+= 1 }
    func bumpAccountScopeGeneration() { accountScopeGeneration &+= 1 }
    func performMobileWorkStoreReset() { resetMobileWorkStore() }
    func restoreDomainAccessSilentlyIfNeeded() async { await restoreDomainAccessSilently() }
}

private struct LiveRecoverySavedStore {
    let defaults = UserDefaults.standard
    func key(_ id: UUID) -> String { "com.atum.mobile.recovery-saved." + id.uuidString }
    func isSaved(installationID: UUID) -> Bool { defaults.bool(forKey: key(installationID)) }
    func markSaved(installationID: UUID) { defaults.set(true, forKey: key(installationID)) }
    func clear(installationID: UUID) { defaults.removeObject(forKey: key(installationID)) }
}

@MainActor
final class LiveBackgroundAssertion {
    var identifier = UIBackgroundTaskIdentifier.invalid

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

/// This phone's list of hidden rooms (bot deletes and unresolved Founder race
/// losers), kept per account in the app's own defaults. It holds room IDs and
/// message times only: no content, keys or tokens. The historical key name is
/// retained for compatibility. Losing it only brings hidden rooms back.
struct LiveHiddenRoomStore {
    let key: String
    let defaults: UserDefaults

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
            accessToken: { [weak self, weak runtime = matrix.runtime] in
                guard let self, let runtime, isCurrent(), self.liveMatrix?.runtime === runtime else {
                    throw AgentScreenFailure.forbidden
                }
                try runtime.requireCurrent()
                let token = try await runtime.accessToken()
                guard isCurrent(), self.liveMatrix?.runtime === runtime,
                      runtime.ticket.session.userID == scope.ownerUserID,
                      runtime.ticket.session.deviceID == scope.deviceID else { throw AgentScreenFailure.forbidden }
                return token
            },
            cleanupToken: { [weak runtime = matrix.runtime] in
                guard let runtime, let authority = runtime.refreshAuthority else { throw AgentScreenFailure.forbidden }
                return try authority.stored()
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
        context?.runtime.refreshAuthority?.suspend()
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
