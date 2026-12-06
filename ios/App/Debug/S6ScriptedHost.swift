#if DEBUG
import AtumChat
import AtumNativeAPI
import SwiftUI

/// A plain reference count: changing it is not a SwiftUI state change.
final class ScriptedReadCounter {
    var count = 0
}

private struct S6StatusFixtureHost: View {
    @State private var model: LiveAppModel

    init(stage: LiveAppStage, expired: Bool = false) {
        _model = State(initialValue: try! LiveAppModel(statusFixture: stage, expired: expired))
    }

    var body: some View { AppRoot(model: model) }
}

/// REL-B2/B6 (`consent.first-run`): the welcome's usage-data switch, a
/// scripted sign-in, and the live app's post-sign-in question and rule
/// (`AIProviderConsentPolicy`) over a store that starts empty each launch.
/// The probe texts expose the recorded answer and the usage switch.
private struct ScriptedConsentFirstRunHost: View {
    let design: LiveDesign
    @State private var signedIn = false
    @State private var usageData = true
    @State private var signIns = 0
    @State private var revision = 0
    @State private var dismissedThisSession = false
    @State private var store = AIProviderConsentStore(
        defaults: UserDefaults(suiteName: "scripted.ai-consent." + UUID().uuidString) ?? .standard)
    private let account = "@scripted:atum.invalid"

    var body: some View {
        if signedIn {
            let _ = revision
            let choice = store.choice(accountID: account)
            let asks = AIProviderConsentPolicy.promptsAfterSignIn(choice, dismissedThisSession: dismissedThisSession)
            VStack(spacing: design.kit.space(.s4)) {
                Text(verbatim: "Chats").font(.title2).accessibilityIdentifier("scripted.signed-in")
                Text(verbatim: "ai-consent \(choice?.rawValue ?? "unanswered") sign-ins \(signIns)")
                    .font(.caption2)
                    .accessibilityIdentifier("scripted.ai-consent-choice")
                Text(verbatim: "usage-data \(usageData)")
                    .font(.caption2)
                    .accessibilityIdentifier("scripted.usage-data")
                Button { signedIn = false } label: { Text(verbatim: "Sign out") }
                    .accessibilityIdentifier("scripted.sign-out")
            }
            .atumSheet(isPresented: Binding(get: { asks }, set: { presented in
                if !presented, store.choice(accountID: account) == nil { dismissedThisSession = true }
            })) {
                AIProviderConsentSheet(design: design) { answer in
                    store.record(answer, accountID: account)
                    revision += 1
                }
            }
        } else {
            S6WelcomeScreen(design: design, presentation: .idle,
                            onSignIn: { _ in
                                signIns += 1
                                signedIn = true
                            },
                            onOpenLegal: { _ in },
                            usageDataEnabled: usageData,
                            setUsageDataEnabled: { usageData = $0 })
        }
    }
}

struct S6ScriptedHost: View {
    let scenario: S6ScriptedScenario
    private let design = try! LiveDesign()
    @State private var router = Router()
    @State private var signedOut = false
    @State private var recoveryRestored = false
    @State private var legalLinks = ChatLinkRouter()
    @State private var storePath = NavigationPath()
    /// Counted without redrawing the host: a redraw would rebuild the page
    /// and read the list again, hiding the failed first read.
    @State private var deviceReads = ScriptedReadCounter()
    @State private var openedDeviceSignOut: URL?
    @State private var phoneApprovals: PhoneApprovalSettingsModel?
    @State private var connectionReads = ScriptedReadCounter()
    /// `connections.in-use`: Stop using ran (the scripted consent is off).
    @State private var consentRevoked = ScriptedReadCounter()

    var body: some View {
        Group {
            switch scenario {
            case .systemGallery: S6SystemGallery(design: design)
            case .welcome: welcome(.idle)
            case .welcomeCancelled: welcome(.cancelled)
            case .welcomeExpired: welcome(.expired)
            case .welcomeBusy: welcome(.busy)
            case .statusCannotConnect:
                S6StatusFixtureHost(stage: .unavailable)
            case .statusDomain:
                S6StatusFixtureHost(stage: .domainRequired(.domainUnavailable))
            case .statusExpired:
                S6StatusFixtureHost(stage: .recoveryRequired, expired: true)
            case .bootSlow: S6BootWait(design: design, revealAfter: AtumDebugLaunch.s6ClockZero)
            case .storeCatalog, .storeFirstLoad, .storeEmpty, .storeUnavailable,
                 .storeStale, .storePartial, .storeOpenApp:
                storeHost
            case .storeAcquire: StoreCommerceScriptedHost(design: design, mode: .acquire)
            case .storeInsufficient: StoreCommerceScriptedHost(design: design, mode: .insufficient)
            case .storeUncertain: StoreCommerceScriptedHost(design: design, mode: .uncertain)
            case .storeOwned: StoreCommerceScriptedHost(design: design, mode: .owned)
            case .storeClosed: StoreCommerceScriptedHost(design: design, mode: .closed)
            case .storeCheckoutSlow: StoreCommerceScriptedHost(design: design, mode: .slowCheckout)
            case .accountDefault, .accountRestore, .recoveryRejected, .recoveryDone,
                 .accountKey, .signOutPlain, .signOutSaveKey, .accountLegal,
                 .accountDevices, .accountDevicesFailed, .accountDeletion, .accountDeletionOff:
                accountHost
            case .connectionsMixed, .connectionsFailed, .connectionsLands, .connectionsInUse:
                accountHost
            case .consentFirstRun:
                ScriptedConsentFirstRunHost(design: design)
            case .approvalsOff, .approvalsCancel, .approvalsOn, .approvalsNoPasscode,
                 .approvalsPasscodeOnly, .approvalsKeyMissing, .approvalsLegacy, .approvalsOffline:
                accountHost
                    .task { phoneApprovals = await ScriptedPhoneApprovals.make(scenario) }
            }
        }
        .foregroundStyle(design.color("ink", scheme: scheme))
        .tint(design.color("ink", scheme: scheme))
        .atumDesign(design)
        .atumFullScreenCover(item: $legalLinks.presented) { page in
            SafariView(url: page.url).ignoresSafeArea()
        }
    }

    @Environment(\.colorScheme) private var scheme

    private func welcome(_ presentation: WelcomePresentation) -> some View {
        // Busy is the Apple way in, so the tapped button's wait is scripted.
        S6WelcomeScreen(design: design, presentation: presentation,
                        busyEntry: presentation == .busy ? .apple : nil,
                        onSignIn: { _ in }, onOpenLegal: { _ in })
    }

    private var storeHost: some View {
        NavigationStack(path: $storePath) {
            StoreScreen(design: design, store: storePresentation,
                        onRefresh: {},
                        onOpenRoom: { roomID in storePath = NavigationPath([roomID]) },
                        loadingRevealAfter: AtumDebugLaunch.s6ClockZero)
            .navigationDestination(for: String.self) { _ in
                Text(verbatim: "Moon").accessibilityIdentifier("scripted.moon-chat")
            }
        }
    }

    private var accountHost: some View {
        Group {
            if signedOut {
                welcome(.idle)
            } else {
                NavigationStack {
                    AccountScreen(design: design,
                                  presentation: accountPresentation,
                                  actions: scriptedAccountActions)
                }
                // The browser page a device sign-out opens is only recorded here.
                .environment(\.openURL, OpenURLAction { url in
                    guard url.host == "account.atum.invalid" else { return .systemAction }
                    openedDeviceSignOut = url
                    return .handled
                })
                .overlay(alignment: .bottom) {
                    if openedDeviceSignOut != nil {
                        Text(verbatim: "device-sign-out-opened")
                            .font(.caption2)
                            .opacity(0.01)
                            .accessibilityIdentifier("scripted.device-sign-out-opened")
                    }
                }
            }
        }
    }

    private var scriptedDevices: Bool {
        scenario == .accountDevices || scenario == .accountDevicesFailed
    }

    /// Two synthetic sessions: a named Mac seen two hours ago and an unnamed
    /// one seen three days ago. The device IDs are never drawn.
    private func scriptedDeviceList() -> [AccountDevice]? {
        deviceReads.count += 1
        if scenario == .accountDevicesFailed && deviceReads.count == 1 { return nil }
        let now = Date()
        return [
            AccountDevice(id: "SCRIPTEDMAC", name: "MacBook Pro", lastSeen: now.addingTimeInterval(-2 * 3_600)),
            AccountDevice(id: "SCRIPTEDOLD", name: nil, lastSeen: now.addingTimeInterval(-3 * 86_400)),
        ]
    }

    /// A synthetic account registry; no real Mac or account. `lands`: the
    /// page reads first, then the sheet polls readiness; from the fourth
    /// combined read Antigravity is ready and the registry names its Mac.
    private func scriptedConnections() -> AccountConnections? {
        connectionReads.count += 1
        if scenario == .connectionsFailed && connectionReads.count == 1 { return nil }
        let landed = scenario == .connectionsLands && connectionReads.count >= 4
        let now: Int64 = 1_795_000_000_000
        func mac(_ id: String, _ name: String, stale: Bool = false) -> AccountConnectionDevice {
            AccountConnectionDevice(deviceServiceID: id, displayName: name, stale: stale, observedAt: now)
        }
        let book = mac("11111111-1111-4111-8111-11111111abcd", "MacBook Pro")
        let mini = mac("22222222-2222-4222-8222-22222222abcd", "Mac mini")
        return AccountConnections(connections: [
            AccountConnection(id: "codex", kind: .plan, status: .connected, devices: [book],
                              models: [AccountConnectionModel(id: "gpt-6.1", displayName: "GPT-6.1")]),
            AccountConnection(id: "claude", kind: .plan, status: .connected,
                              devices: [mac("22222222-2222-4222-8222-22222222abcd", "Mac mini", stale: true)],
                              models: [AccountConnectionModel(id: "claude-sonnet-5-5", displayName: "Claude Sonnet 5.5")]),
            AccountConnection(id: "antigravity", kind: .plan, status: landed ? .connected : .notConnected,
                              devices: landed ? [mini] : []),
            AccountConnection(id: "opencode_go", kind: .apiKey, status: .connected),
            AccountConnection(id: "owner_chats", kind: .tools, status: .connected),
            AccountConnection(id: "home_hub:strap-hub", kind: .tools, status: .notConnected),
        ])
    }

    private func scriptedReadiness() -> WorkPlanReadinessRead {
        guard scenario == .connectionsLands, connectionReads.count >= 4 else { return .unavailable }
        // The scripted grants stay live for the duration of the test.
        let now = Int64(Date().timeIntervalSince1970 * 1_000)
        let ready = """
            {"profile":"atum.work-plan-readiness/1","checkedAt":\(now),"plans":{
                "codex":{"state":"ready","validUntil":\(now + 600_000)},
                "claude":{"state":"ready","validUntil":\(now + 600_000)},
                "antigravity":{"state":"ready","validUntil":\(now + 600_000)}}}
            """
        return .available(try! NativeAPI.decode(WorkPlanReadiness.self, from: Data(ready.utf8)))
    }

    private var storePresentation: LiveProductStoreRead {
        switch scenario {
        case .storeFirstLoad:
            return .init(availability: .loading)
        case .storeUnavailable:
            return .init(availability: .unavailable)
        case .storeEmpty:
            return .init(availability: .empty, walletMicroProtons: 12_400_000_000)
        default:
            let featured = LiveProductStoreItem(
                id: "featured", kind: .skill,
                title: design.text("desktop.atum.discover.featuredSection"),
                summary: design.text("src.matrix.mobile-device-copy.mobileDeviceCopy.welcomeBody"),
                glyph: "◉", featured: true, price: scenario == .storePartial ? nil : "24"
            )
            let assistant = LiveProductStoreItem(
                id: "assistant", kind: .agent, title: "Atum",
                summary: design.text("src.matrix.mobile-device-copy.mobileDeviceCopy.welcomeBody"),
                glyph: "A", featured: false, price: "0"
            )
            let skill = LiveProductStoreItem(
                id: "skill", kind: .skill,
                title: design.text("desktop.atum.discover.skillsSection"),
                summary: design.text("src.matrix.mobile-device-copy.mobileDeviceCopy.welcomeBody"),
                glyph: "✦", featured: false, price: "12"
            )
            let pet = LiveProductStoreItem(
                id: "pet", kind: .pet,
                title: design.text("desktop.atum.discover.petsSection"),
                summary: design.text("src.matrix.mobile-device-copy.mobileDeviceCopy.welcomeBody"),
                glyph: "◌", featured: false, price: nil
            )
            let moon = LiveProductStoreApp(
                id: "moon", title: "Moon",
                subtitle: design.text("src.matrix.mobile-device-copy.mobileDeviceCopy.welcomeBody"),
                avatarCandidates: [], accent: scriptedMoon.brandAccentColor,
                isAvailable: true, isVerified: true, verification: .official,
                roomID: scenario == .storeOpenApp || scenario == .storeCatalog ? "moon-room" : nil
            )
            let andy = LiveProductStoreApp(
                id: "andy", title: "Andy",
                subtitle: design.text("src.matrix.mobile-device-copy.mobileDeviceCopy.welcomeBody"),
                avatarCandidates: [], accent: nil,
                isAvailable: true, isVerified: true, verification: .official,
                roomID: nil
            )
            return .init(availability: .ready,
                         walletMicroProtons: scenario == .storePartial ? nil : 12_400_000_000,
                         items: scenario == .storePartial ? [featured] : [featured, assistant, skill, pet],
                         apps: scenario == .storePartial ? [] : [moon, andy],
                         staleAvailability: scenario == .storeStale ? .offline
                            : (scenario == .storePartial ? .unavailable : nil))
        }
    }

    private var accountPresentation: AccountPresentation {
        let restore = !recoveryRestored && (scenario == .accountRestore
            || scenario == .recoveryRejected || scenario == .recoveryDone)
        let key = scenario == .accountKey || scenario == .signOutSaveKey
        return AccountPresentation(
            matrixUserID: "@an:atum.invalid", displayName: "An",
            offersHistoryRecovery: restore, holdsRecoveryKey: key,
            recoveryKeySavedOnThisPhone: false, signOutInProgress: false,
            signOutFailureToken: 0, version: "1.0.0 (202610130001)",
            directoryHandle: "annguyen",
            recoveryStatus: scriptedDevices ? .off : .unknown
        )
    }

    private var scriptedAccountActions: AccountActions {
        var actions = AccountActions(
            readNotificationState: { .on }, requestNotifications: { .on },
            openNotificationSettings: {}, openAppSettings: {},
            loadRecoveryKey: { .value("SYNTH ETIC RECO VERY KEY1") },
            markRecoveryKeySaved: {},
            restoreMessages: { _ in
                if scenario == .recoveryRejected { return .rejected }
                recoveryRestored = true
                return .restored
            },
            signOut: { _, _ in signedOut = true; return .signedOut },
            openWebPage: { legalLinks.open($0.absoluteString) },
            saveProfileName: { _ in .saved }
        )
        actions.phoneApprovals = phoneApprovals
        if scenario == .accountDeletion || scenario == .accountDeletionOff {
            let off = scenario == .accountDeletionOff
            actions.accountDeletion = AccountDeletionActions(
                makeService: { ScriptedAccountDeletionService(switchedOff: off) },
                signOut: { signedOut = true; return .signedOut },
                open: { _ in },
                // Scripted channels carry no bearer; keep the real Keychain out.
                custody: nil)
        }
        if scenario.isConnections {
            actions.accountConnections = AccountConnectionsActions(
                read: { scriptedConnections() },
                readReadiness: { scriptedReadiness() },
                makePoll: {
                    AccountPlanPoll(isCurrent: { !signedOut },
                                    readReadiness: {
                                        connectionReads.count += 1
                                        return scriptedReadiness()
                                    },
                                    readRegistry: { scriptedConnections() })
                },
                readConsent: { plan in
                    scenario == .connectionsInUse && plan == .codex && consentRevoked.count == 0
                },
                revokeConsent: { _ in
                    consentRevoked.count += 1
                    return true
                }
            )
        }
        if scriptedDevices {
            actions.loadDevices = { scriptedDeviceList() }
            actions.deviceSignOutURL = { deviceID in
                URL(string: "https://account.atum.invalid/account/?action=org.matrix.device_delete&device_id="
                    + deviceID)
            }
        }
        return actions
    }

    private var scriptedMoon: AppBotPresentation {
        AppBotPresentation(
            appID: "00000000-0000-4000-8000-893af8437b12", slug: "moon",
            botUserID: "@app-moon:atum.invalid", name: "Moon", subtitle: nil,
            avatarURL: URL(string: "https://atum.invalid/moon.png")!,
            avatarSHA256: String(repeating: "0", count: 64), accentHex: "#F4D35E",
            verification: .official, purchaseRouteID: "purchase", setupComplete: false
        )
    }
}

/// REL-DEL scripted deletion service: the frozen contract's shapes, no
/// network, no browser. The fresh sign-in returns at once.
@MainActor
final class ScriptedAccountDeletionService: AccountDeletionService {
    private let switchedOff: Bool
    init(switchedOff: Bool) { self.switchedOff = switchedOff }

    func status() async throws -> AccountDeletionHTTPReply {
        if switchedOff {
            return AccountDeletionHTTPReply(status: 503, body: Data(
                #"{"error":"matrix_503","details":{"reason":"deletion_unavailable"}}"#.utf8))
        }
        let nonce = String(repeating: "N", count: 43)
        return AccountDeletionHTTPReply(status: 200, body: Data("""
            {"state":"none","disclosure":{"protons":{"availableMicroProtons":240000000,"refundEligible":true}},\
            "blockers":[],"reauthNonce":"\(nonce)","reauthNonceExpiresAt":1791200600000}
            """.utf8))
    }
    func reauthenticate(nonce: String) async throws -> AccountDeletionReauthProof {
        AccountDeletionReauthProof(idToken: "header.payload.signature") {}
    }
    func openSubmission() async throws -> AccountDeletionSubmission { Channel() }
    func keep(_ receipt: AccountDeletionReceipt) throws {}

    @MainActor final class Channel: AccountDeletionSubmission {
        func send(_ body: Data) async throws -> AccountDeletionHTTPReply {
            AccountDeletionHTTPReply(status: 202, body: Data("""
                {"requestId":"1a2b3c4d-5e6f-4a7b-8c9d-0e1f2a3b4c5d","state":"in_progress",\
                "completesBy":1791286400000,"statusToken":"\(String(repeating: "S", count: 43))"}
                """.utf8))
        }
    }
}
#endif

