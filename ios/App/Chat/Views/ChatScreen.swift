import Accessibility
import AtumChat
import AtumNativeAPI
import QuickLook
import SwiftUI
import UIKit

/// App-drawn words for the exact account-marked Founder room (room-ID gated).
struct FounderIntroPresentation: Equatable, Sendable {
    let name: String
    let subtitle: String
    let intro: String

    static func exactRoom(roomID: String, founderRoomID: String?,
                          isFounderAccount: Bool, name: String,
                          subtitle: String, intro: String) -> Self? {
        guard !isFounderAccount, roomID == founderRoomID else { return nil }
        return Self(name: name, subtitle: subtitle, intro: intro)
    }
}

/// Reference-stable dependency container for `ChatScreen`, cached per
/// `(accountGeneration, sessionEpoch, roomID)` by `LiveChatHost` so parent
/// shell re-renders never reallocate 25+ action closures.
@MainActor
final class ChatScreenDependencies {
    var mediaAccess = ChatMediaAccess()
    var voiceNotes: ChatVoiceNotes?
    var thumbnailLoader: ChatThumbnailLoader?
    var loadAppBotComposerActions: (@MainActor @Sendable () async -> Void)?
    var onOpenAppBot: @MainActor @Sendable (String) -> Void = { _ in }
    var onOpenCompanyBoard: @MainActor (CompanyBoardLinkTarget) -> Void = { _ in }
    var onBeginAppBotSetup: @MainActor @Sendable (AppBotPresentation, AppBotSetupNotice?) -> Bool = { _, _ in false }
    var onOpenAppBotPage: @MainActor (AppBotPresentation, String, String?) -> AppBotPageRequest? = { _, _, _ in nil }
    var onOpenAppBotTerms: @MainActor @Sendable (URL) -> Void = { _ in }
    var conversationActions = ConversationChatActions()
    var onPresentationChanged: @MainActor (Bool) -> Void = { _ in }
    var baseInfoActions = ChatInfoActions()
    var personalExitRoom: (@MainActor (String, ChatExitAction) -> Void)?
    var personalSetIgnored: (@MainActor (String, Bool) async -> Bool)?
    var personalRename: ChatRenameActions?
    var openCompanyThread: (@MainActor (String?) -> Void)?
    var openGroupThread: (@MainActor (String?) -> Void)?
    var allowAIConsent: (@MainActor () -> Void)?

    init(mediaAccess: ChatMediaAccess = ChatMediaAccess(), voiceNotes: ChatVoiceNotes? = nil,
         thumbnailLoader: ChatThumbnailLoader? = nil,
         loadMatrixThumbnail: ((String, Int) async -> Data?)? = nil,
         onPresentationChanged: @escaping @MainActor (Bool) -> Void = { _ in }) {
        self.mediaAccess = mediaAccess
        self.voiceNotes = voiceNotes
        self.thumbnailLoader = thumbnailLoader ?? loadMatrixThumbnail.map(ChatThumbnailLoader.init)
        self.onPresentationChanged = onPresentationChanged
    }
}

/// Dynamic per-render presentation inputs for `ChatScreen`.
struct ChatScreenPresentation {
    var avatar: LiveProductAvatar? = nil
    var info: ChatInfoPresentation? = nil
    var teamSpaceChat = false
    var neutralRoomFace = false
    var infoActions = ChatInfoActions()
    var appBot: AppBotPresentation? = nil
    var appBotComposerReadKey: AppComposerReadKey? = nil
    var appBotCatalog = AppBotCatalogPresentation.empty
    var appBotChatChips: AppBotChatChipsContext? = nil
    var appOnboardingPresented = false
    var firstRunContext: FirstRunContext? = nil
    var founderIntro: FounderIntroPresentation? = nil
    var companyNotice: String? = nil
    var conversationChat: ConversationChatPresentation? = nil
    var dismissPresentationRequest: UInt64 = 0
    var thread: ChatThreadChrome? = nil
    var openThreads: ((String?) -> Void)? = nil
    var threadPanelPresented = false
    var lookActions: ChatLookActions? = nil
    var agentScreen: AgentScreenEntry? = nil
    var headerSeed: ChatHeaderSeed? = nil
    var transcriptAvailability: ChatTranscriptAvailability = .automatic
    var aiConsentAllow: (@MainActor () -> Void)? = nil
    var macPairingPresence: MacPairingPresence = .unknown
    var chatMemory: ChatMemoryScreenContext? = nil
    var companyBot: CompanyBotChatContext? = nil
}

/// Main chat screen pushed from Home in a `NavigationStack`.
struct ChatScreen: View {
    let store: LiveConversationStore
    let design: LiveDesign
    var presentation = ChatScreenPresentation()
    var dependencies = ChatScreenDependencies()

    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.showsConnectionGlyph) private var showsConnectionGlyph
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.protonTopUp) private var protonTopUp
    @Environment(\.atumAppleSources) private var appleSources
    @Environment(\.atumGoogleProposals) private var googleProposals
    @State private var links = ChatLinkRouter()
    @State private var chrome = ChatChrome()
    @State private var haptics = ChatHaptics()
    @State private var presenter = MessageActionsPresenter()
    @State private var appBotPresenter = AppBotPresenter()
    @State private var mediaPresenter = ChatMediaPresenter()
    @State private var companyBotOpenAction = CompanyBotOpenAction()
    @Namespace private var mediaNamespace
    @State private var infoPresented = false
    @State private var pendingPanelOnboarding: (@MainActor () -> Void)?
    @State private var composerModelPresented = false
    @State private var addPeoplePresented = false
    @State private var agentScreenPresented = false
    @State private var search = ChatSearchSession()
    @State private var lookModel = ChatLookModel()
    @State private var today = Calendar.current.startOfDay(for: Date())
    @State private var retiredBridges: Set<String> = []
    @State private var workConsentGoneEventID: String?
    @State private var macCompanionSharePresented = false
    @State private var applePresenter = ApplePromptPresenter()
    @State private var chatMemorySheetPresented = false
    @State private var chatMemoryConfirmation: ChatMemoryConfirmation?
    @State private var chatMemorySendGuard = ChatMemoryComposerSendGuard()
    @State private var botProfilePresented = false
    @State private var pendingBotMessage: CompanyBotChatPolicy.Scope?

    var body: some View {
        let theme = ChatTheme(design: design)
        let actions = links.actions(for: store, base: haptics.actions(of: store))
        let covered = isCovered
        let members = sanitizedMembers
        let header = headerIdentity
        let roomFace = ChatFace.room(presentation.neutralRoomFace ? nil : (header == nil ? presentation.avatar : header?.avatar),
                                     matrixURI: presentation.neutralRoomFace ? nil : header?.matrixAvatarURI,
                                     sha256: presentation.neutralRoomFace ? nil : header?.avatarSHA256,
                                     candidates: presentation.neutralRoomFace ? [] : (header?.avatarCandidates ?? []),
                                     name: header?.title ?? store.title,
                                     kind: Self.avatarKind(store.kind), roomID: store.roomID)
        let look = lookContext?.shown(LookAppearance(scheme))
        let columnScheme = look?.ground.map { $0.tone.colorScheme } ?? scheme
        let thumbnailLoader = dependencies.thumbnailLoader
        let _ = syncCompanyBotOpenAction()
        let canvas = chatCanvas(theme: theme, actions: actions, covered: covered, members: members,
                                header: header, roomFace: roomFace, look: look, columnScheme: columnScheme,
                                thumbnailLoader: thumbnailLoader)
        let withSheets = chatSheets(canvas, actions: actions, thumbnailLoad: thumbnailLoader?.load)
        let withWatchers = chatEventWatchers(withSheets, covered: covered)
        chatFeatureOverlays(withWatchers, theme: theme)
    }

    private var isCovered: Bool {
        links.presented != nil || links.showsHeld || presenter.covers || infoPresented
            || composerModelPresented || appBotPresenter.covers || presentation.appOnboardingPresented
            || mediaPresenter.covers || presentation.threadPanelPresented || agentScreenPresented
            || macCompanionSharePresented || appleSheetCovers || chatMemorySheetPresented
            || chatMemoryConfirmation != nil || botProfilePresented
    }

    private var sanitizedMembers: [String: ChatInfoMember] {
        Dictionary(uniqueKeysWithValues: (presentation.info?.members ?? []).map { member in
            let sanitized = presentation.neutralRoomFace && !member.isCurrentUser
                ? ChatInfoMember(userID: member.userID, name: member.name, matrixAvatarURI: nil,
                                 isAssistant: member.isAssistant, isCurrentUser: member.isCurrentUser,
                                 isApp: member.isApp)
                : member
            return (sanitized.userID, sanitized)
        })
    }

    private func syncCompanyBotOpenAction() {
        let hasBot = botContext != nil, isBotDM = botDM != nil, hasInfo = presentation.info != nil
        let presentInfo = $infoPresented, presentProfile = $botProfilePresented
        companyBotOpenAction.handler = {
            guard hasBot else { return }
            Self.resignKeyboard()
            if isBotDM, hasInfo { presentInfo.wrappedValue = true } else { presentProfile.wrappedValue = true }
        }
    }

    private func chatCanvas(theme: ChatTheme, actions: ChatActions, covered: Bool,
                            members: [String: ChatInfoMember], header: ChatHeaderIdentity?,
                            roomFace: ChatFace, look: ResolvedConversationLook?,
                            columnScheme: ColorScheme,
                            thumbnailLoader: ChatThumbnailLoader?) -> some View {
        let isTeamSpace = presentation.info?.company != nil || presentation.conversationChat != nil || presentation.teamSpaceChat
        let rowEnvironment = ChatRowEnvironment(
            theme: theme, actions: actions, messageActions: presenter, ownUserID: store.ownUserID,
            roomFace: roomFace, members: members, loadMatrixThumbnail: thumbnailLoader,
            appBot: presentation.appBot, appBotPresenter: appBotPresenter,
            mediaAccess: dependencies.mediaAccess, attachmentCapability: attachmentCapability,
            mediaPresenter: mediaPresenter, localMediaFiles: store.localMediaFiles,
            mediaRetryGeneration: store.mediaRetryGeneration, mediaNamespace: mediaNamespace,
            today: today, reducesMotion: reduceMotion || ChatMotion.disabledForUITests,
            flatRuns: isTeamSpace || presentation.thread?.flatRuns == true,
            neutralPeerFace: presentation.neutralRoomFace,
            companyBot: botContext.map { CompanyBotChatRows(context: $0, openAction: companyBotOpenAction) },
            ownMacNames: ownMacs?.macNames ?? [:], workConsent: workConsent
        )
        return TranscriptView(store: store, chrome: chrome, covered: covered, search: search,
                              availability: presentation.transcriptAvailability, appBotCatalog: presentation.appBotCatalog)
            .modifier(ChatLookScope(look: look))
            .overlay { emptyOverlay(roomFace: roomFace, thumbnailLoad: thumbnailLoader?.load).modifier(ChatLookScope(look: look)) }
            .safeAreaBar(edge: .bottom) {
                GlassEffectContainer(spacing: 12) {
                    VStack(spacing: 4) {
                        if let companyNotice = presentation.companyNotice {
                            footerNotice(companyNotice, color: theme.quiet(columnScheme), id: "chat.company.notice")
                        }
                        if let note = presentation.conversationChat?.note {
                            footerNotice(note, color: theme.quiet(columnScheme), id: "chat.conversation.note")
                        }
                        JumpPillHost(store: store, chrome: chrome)
                        if search.isOpen {
                            ChatSearchBar(session: search, store: store, design: design)
                        } else {
                            VStack(spacing: 0) { composerArea(covered: covered) }
                        }
                    }
                }
                .modifier(ChatLookScope(look: look))
            }
            .background {
                ChatLookBackdrop(design: design, look: look,
                                 materialize: presentation.lookActions?.materialize, warm: presentation.lookActions?.warm)
            }
            .modifier(mediaDropTarget(covered: covered, scheme: columnScheme))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { chatToolbar(header: header, thumbnailLoad: thumbnailLoader?.load) }
            .toolbarVisibility(.hidden, for: .tabBar)
            .atumDesign(design)
            .environment(\.atumAvatarSurface, isTeamSpace ? .teamSpace : .personal)
            .environment(\.appBotChatChips, presentation.appBotChatChips)
            .environment(\.chatRowEnvironment, rowEnvironment)
    }

    @ViewBuilder private func emptyOverlay(roomFace: ChatFace,
                                           thumbnailLoad: ((String, Int) async -> Data?)?) -> some View {
        if store.isEmptyChat {
            if let founderIntro = presentation.founderIntro {
                FounderIntroCard(presentation: founderIntro, design: design)
            } else if let firstRunContext = presentation.firstRunContext {
                FirstRunGreetingHost(design: design, context: firstRunContext, store: store)
            } else if let appBot = presentation.appBot {
                AppBotHero(app: appBot, design: design)
            } else if let company = presentation.info?.company {
                CompanyChannelIntro(design: design, roomID: store.roomID, company: company,
                                    actions: presentation.infoActions.companyChannel)
            } else if EmptyChatPolicy.content(for: store.kind) == .assistantGreeting {
                EmptyChatGreeting(face: greetingFace(roomFace, thumbnailLoad: thumbnailLoad),
                                  onPickStarter: presentation.conversationChat?.banner == nil && presentation.aiConsentAllow == nil
                                      ? { store.pickStarter($0) } : nil)
            } else {
                EmptyChatNote()
            }
        }
    }

    private func footerNotice(_ text: String, color: Color, id: String) -> some View {
        Text(verbatim: text)
            .font(.footnote)
            .multilineTextAlignment(.center)
            .foregroundStyle(color)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16)
            .accessibilityIdentifier(id)
    }

    @ToolbarContentBuilder private func chatToolbar(header: ChatHeaderIdentity?,
                                                    thumbnailLoad: ((String, Int) async -> Data?)?) -> some ToolbarContent {
        ToolbarItem(placement: .principal) {
            if let thread = presentation.thread {
                ChatThreadTitle(design: design, chrome: thread)
            } else if let info = presentation.info, let company = info.company {
                CompanyChannelTitle(design: design, title: company.channelName, topic: info.topic) { openPanel() }
            } else if let header {
                ChatTitleCapsule(header: header, design: design, loadMatrixThumbnail: thumbnailLoad,
                                 onOpen: presentation.info == nil ? nil : { openPanel() }, companyBot: botDM)
            } else {
                Text(verbatim: store.title).font(.headline).lineLimit(1).accessibilityAddTraits(.isHeader)
            }
        }
        if showsConnectionGlyph {
            ToolbarItem(placement: .topBarTrailing) { ConnectionGlyph(design: design) }
                .sharedBackgroundVisibility(.hidden)
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
        }
        if let thread = presentation.thread {
            ToolbarItem(placement: .topBarTrailing) { ChatThreadFollowButton(design: design, chrome: thread) }
        }
        if let memory = eligibleChatMemory, memory.controller.showsBadge {
            ToolbarItem(placement: .topBarTrailing) {
                ChatMemoryHeaderBadge(design: design, isShown: memory.controller.showsBadge) { openChatMemorySheet() }
            }
            .sharedBackgroundVisibility(.hidden)
        }
        if presentation.thread == nil, Self.offersSearch(info: presentation.info, conversation: presentation.conversationChat), !search.isOpen {
            ToolbarItem(placement: .topBarTrailing) {
                Button { presenter.actionsOverlay = nil; search.open() } label: {
                    AtumVisualSystem(design: design).barIcon(.search)
                }
                .accessibilityLabel(ChatCopy.text(design, .searchChat))
                .accessibilityIdentifier("chat.search.open")
            }
        }
        if presentation.info != nil, presentation.info?.company == nil, presentation.conversationChat == nil {
            ToolbarItem(placement: .topBarTrailing) { moreToolbarControl }
        }
        if let conversation = presentation.conversationChat, conversation.canAddPeople || conversation.canHide {
            ToolbarItem(placement: .topBarTrailing) { conversationMenu(conversation) }
        }
        if let info = presentation.info, let company = info.company {
            ToolbarItem(placement: .topBarTrailing) {
                CompanyChannelMembersCapsule(design: design, company: company,
                                             loadMatrixThumbnail: thumbnailLoad) { openPanel() }
            }
            ToolbarItem(placement: .topBarTrailing) {
                CompanyChannelMenu(design: design, info: info,
                                   setPinned: presentation.infoActions.setPinned, setMuted: presentation.infoActions.setMuted,
                                   openThreads: presentation.openThreads.map { open in { () -> Void in open(nil) } },
                                   admission: presentation.infoActions.companyChannel?.admission,
                                   loadMatrixThumbnail: thumbnailLoad) { openPanel() }
            }
        }
    }

    @ViewBuilder private var moreToolbarControl: some View {
        let visual = AtumVisualSystem(design: design)
        if let memory = eligibleChatMemory, showsChatMemoryControls {
            Menu {
                Button(action: openPanel) {
                    Label { Text(verbatim: ChatCopy.text(design, .infoOpen)) } icon: { Image(visual.symbol(.info)) }
                }
                .accessibilityIdentifier("chat.more.info")
                Section {
                    ChatMemoryMenuActions(
                        design: design, status: memory.controller.status,
                        pause: { beginChatMemoryConfirmation(excluded: true, memory: memory) },
                        resume: { beginChatMemoryConfirmation(excluded: false, memory: memory) },
                        openStatus: { openChatMemorySheet() }
                    )
                }
            } label: { visual.barIcon(.moreHorizontal) }
                .accessibilityLabel(ChatCopy.text(design, .conversationOptions))
                .accessibilityIdentifier("chat.more")
        } else {
            Button(action: openPanel) { visual.barIcon(.moreHorizontal) }
                .accessibilityLabel(ChatCopy.text(design, .conversationOptions))
                .accessibilityIdentifier("chat.more")
        }
    }

    private func chatSheets<Content: View>(_ content: Content, actions: ChatActions,
                                           thumbnailLoad: ((String, Int) async -> Data?)?) -> some View {
        let conversationActions = dependencies.conversationActions
        return content
            .modifier(AgentScreenHost(entry: presentation.agentScreen, design: design,
                                      name: presentation.info?.title ?? store.title,
                                      working: store.agentWorking, presented: $agentScreenPresented))
            .messageActionSheets(presenter, design: design, actions: actions)
            .atumSheet(isPresented: $addPeoplePresented) {
                if let conversation = presentation.conversationChat, conversation.addPeopleMode == .convert {
                    ConversationConvertSheet(
                        design: design, kept: conversation.kept,
                        people: conversationActions.people(conversation.companyID, Set(conversation.kept.refs)),
                        convert: { await conversationActions.convert(conversation.companyID, conversation.conversationID, $0, $1) },
                        routeToRoom: { conversationActions.routeToRoom(conversation.companyID, $0) })
                        .atumDesign(design)
                } else if let conversation = presentation.conversationChat {
                    let kept = conversation.kept
                    ConversationPickerSheet(
                        design: design, mode: .add(kept, sourceID: conversation.conversationID),
                        people: conversationActions.people(conversation.companyID, Set(kept.refs)),
                        start: { await conversationActions.addPeople(conversation.companyID, conversation.conversationID, kept.refs + $0) },
                        routeToRoom: { conversationActions.routeToRoom(conversation.companyID, $0) })
                        .atumDesign(design)
                }
            }
            .atumSheet(isPresented: $infoPresented, onDismiss: {
                let start = pendingPanelOnboarding; pendingPanelOnboarding = nil; start?()
            }) {
                if let info = presentation.info {
                    ChatPanelHost(design: design, info: presentation.neutralRoomFace ? info.withNeutralFace : info,
                                  actions: panelActions, loadMatrixThumbnail: thumbnailLoad,
                                  deskChat: panelActions.agentDesk == nil ? nil : AgentDeskChat(rows: store.snapshot.rows, media: dependencies.mediaAccess),
                                  companyBot: botDM) { infoPresented = false }
                    .environment(\.appManageOnboard, { session, action in
                        guard infoPresented, let start = session.onboardingHandoff(for: action) else { return }
                        pendingPanelOnboarding = start; infoPresented = false
                    })
                }
            }
            .onChange(of: panelScope) { old, new in
                if !ChatPanelPolicy.staysOpen(from: old, to: new) {
                    pendingPanelOnboarding = nil; infoPresented = false; botProfilePresented = false
                    appBotPresenter.pageRequest = nil; chatMemorySheetPresented = false; chatMemoryConfirmation = nil
                }
            }
            .atumSheet(isPresented: $botProfilePresented, onDismiss: {
                guard CompanyBotChatPolicy.Scope.consumeMessage(&pendingBotMessage, current: botContext?.scope),
                      let open = botContext?.openDirectMessage else { return }
                Task { _ = await open() }
            }) {
                if let botContext {
                    CompanyBotProfileSheet(design: design, context: botContext, store: botContext.store,
                                           loadMatrixThumbnail: thumbnailLoad, message: {
                        pendingBotMessage = botContext.scope; botProfilePresented = false
                    }) { botProfilePresented = false }
                }
            }
            .onChange(of: botContext?.scope) { old, _ in
                pendingBotMessage = nil; botProfilePresented = false
                if old != nil { infoPresented = false }
            }
            .onChange(of: eligibleChatMemory.map { ObjectIdentifier($0.controller) }) { _, _ in
                chatMemorySheetPresented = false; chatMemoryConfirmation = nil; chatMemorySendGuard.reset()
            }
            .atumSheet(item: $appBotPresenter.pageRequest) { request in
                appPageSheet(request)
                    .onAppear { AtumDiagnostics.appPageOpened() }
                    .onDisappear { AtumDiagnostics.appPageClosed() }
            }
            .atumSheet(item: $appBotPresenter.continueRequest) { request in
                ContinueOnMacSheet(request: request, design: design) { appBotPresenter.continueRequest = nil }
                    .atumDesign(design)
            }
            .task(id: presentation.appBotComposerReadKey) {
                guard presentation.appBotComposerReadKey?.startsRead == true else { return }
                await dependencies.loadAppBotComposerActions?()
            }
            .background {
                ZStack {
                    if let appBotChatChips = presentation.appBotChatChips {
                        AppBotChatChipsLifecycleHost(context: appBotChatChips, store: store)
                    }
                    ChatSearchRowsWatcher(store: store, search: search)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }

    private func chatEventWatchers<Content: View>(_ content: Content, covered: Bool) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                refreshToday()
            }
            .onAppear {
                appBotPresenter.openApp = dependencies.onOpenAppBot
                appBotPresenter.beginSetup = dependencies.onBeginAppBotSetup
                appBotPresenter.routePage = dependencies.onOpenAppBotPage
                appBotPresenter.openTerms = dependencies.onOpenAppBotTerms
                links.openCompanyBoard = dependencies.onOpenCompanyBoard
                updateThreadAction()
                let design = design
                store.setTurnStopAnnouncement { [weak store = store] announcement in
                    guard store?.canPresentTurnStop == true else { return }
                    let key: ChatCopy.Key = switch announcement {
                    case .stopping: .turnStopping
                    case .refused: .turnStopRefused
                    case .scheduledStopped: .scheduledStopped
                    }
                    AccessibilityNotification.Announcement(ChatCopy.text(design, key)).post()
                }
            }
            .onDisappear {
                mediaPresenter.cancelPendingQuickLook()
                dependencies.onPresentationChanged(false)
                store.setTurnStopAnnouncement(nil)
            }
            .onChange(of: presentation.openThreads != nil) { _, _ in updateThreadAction() }
            .onChange(of: presentation.info?.company != nil || presentation.conversationChat != nil) { _, _ in updateThreadAction() }
            .onChange(of: scenePhase) { _, phase in if phase == .active { refreshToday() } }
            .onChange(of: covered, initial: true) { _, isCovered in dependencies.onPresentationChanged(isCovered) }
            .onChange(of: covered || addPeoplePresented) { _, covered in
                // A sheet can leave its underlying file row mounted throughout a download.
                if covered { mediaPresenter.cancelPendingQuickLook() }
            }
            .onChange(of: presentation.dismissPresentationRequest) { _, _ in dismissPresentations() }
            .modifier(ChatLookSync(context: lookContext, model: lookModel,
                                   scope: store.ownUserID + "\u{1F}" + store.roomID))
            .background { if let ownMacs { ServedMacNames(chat: store, macs: ownMacs) } }
    }

    private func chatFeatureOverlays<Content: View>(_ content: Content, theme: ChatTheme) -> some View {
        content
            .atumFullScreenCover(item: $links.presented) { page in
                if links.isAppChat {
                    AppContentBrowser(url: page.url, design: design) { links.presented = nil }.ignoresSafeArea()
                } else {
                    SafariView(url: page.url).ignoresSafeArea()
                }
            }
            .atumFullScreenCover(item: $mediaPresenter.viewer) { request in
                MediaViewer(request: request, design: design, access: dependencies.mediaAccess,
                            namespace: mediaNamespace) { mediaPresenter.viewer = nil }
            }
            .quickLookPreview(Binding(get: { mediaPresenter.quickLookFile?.url },
                                      set: { if $0 == nil { mediaPresenter.quickLookFile = nil } }))
            .modifier(ChatMediaPickers(presenter: mediaPresenter, mediaComposer: store.mediaComposer,
                                       scope: attachmentCapability.scope))
            .modifier(ApplePromptSheets(design: design, engine: appleEngine, presenter: applePresenter, roomID: store.roomID))
            .modifier(ChatMemoryScreenHost(design: design, memory: eligibleChatMemory,
                                           sheetPresented: $chatMemorySheetPresented, confirmation: $chatMemoryConfirmation))
            .alert(theme.copy.text(.linkHeld), isPresented: $links.showsHeld) {
                Button(theme.copy.text(.dismiss), role: .cancel) {}
            }
            .onChange(of: presentation.macPairingPresence, initial: true) { _, presence in
                guard presence == .paired else { return }
                let key = MacCompanionBridgeLatch.firstWinKey(accountID: store.ownUserID)
                if !isBridgeRetired(key) { retireBridge(key) }
            }
            .atumSheet(isPresented: $macCompanionSharePresented) {
                AtumActivityShareSheet(items: [
                    AtumShareMessage(url: CompanionBridgePendingCopy.downloadURL,
                                     subject: CompanionBridgeText.text(design, .shareSubject),
                                     message: CompanionBridgeText.text(design, .shareMessage))
                ]) { completed in
                    macCompanionSharePresented = false
                    if completed { retireBridge(MacCompanionBridgeLatch.firstWinKey(accountID: store.ownUserID)) }
                }
                .presentationDetents([.medium, .large])
            }
    }

    private var showsProtonTopUpNotice: Bool {
        guard store.kind == .assistant, presentation.conversationChat?.banner == nil,
              let protonTopUp, let balance = protonTopUp.balance() else { return false }
        return ProtonTopUpPresentation.isOut(balance)
    }

    private var appleEngine: AppleSourcesEngine? {
        guard store.kind == .assistant, let appleSources, appleSources.isFeatureEnabled else { return nil }
        return appleSources
    }

    private var appleSheetCovers: Bool {
        ApplePromptSheetPolicy.covers(appleEngine.flatMap { applePresenter.prompt($0.prompts, room: store.roomID) },
                                      disclosurePromptID: applePresenter.disclosurePromptID)
    }

    private var workConsentOccupiesComposerSlot: Bool {
        guard workConsent != nil, let notice = store.workConsentNotice else { return false }
        return workConsentGoneEventID != notice.eventID
    }

    @ViewBuilder private func composerArea(covered: Bool) -> some View {
        if let allowAI = presentation.aiConsentAllow {
            AIProviderConsentCard(design: design, placement: .chat, allow: allowAI)
        } else {
            ChatFeatureComposerCards(
                store: store, design: design, isReadOnly: presentation.conversationChat?.banner != nil,
                workConsent: workConsent, showsProtonTopUpNotice: showsProtonTopUpNotice,
                workConsentOccupiesSlot: workConsentOccupiesComposerSlot,
                macPairingPresence: presentation.macPairingPresence,
                isCompanyOrThread: presentation.info?.company != nil || presentation.conversationChat != nil || presentation.thread != nil,
                appleEngine: appleEngine, applePresenter: applePresenter, googleProposals: googleProposals,
                isBridgeRetired: { isBridgeRetired($0) }, retireBridge: { retireBridge($0) },
                onWorkConsentGone: { workConsentGoneEventID = $0 }, onShareMac: { macCompanionSharePresented = true }
            )
            if let banner = presentation.conversationChat?.banner {
                ConversationReadOnlyBanner(text: banner, design: design)
            } else {
                if let memory = eligibleChatMemory {
                    ChatMemoryComposerBannerHost(design: design, store: store, memory: memory,
                                                 sendGuard: chatMemorySendGuard) { callbackKey, resolution in
                        handleChatMemoryHoldResolution(callbackKey: callbackKey, resolution: resolution, memory: memory)
                    }
                }
                composer(modelVisible: !covered)
            }
        }
    }

    private var attachmentCapability: ChatAttachmentCapability {
        ChatAttachmentCapability.resolve(
            kind: store.kind, isConversation: presentation.conversationChat != nil,
            appTransport: presentation.appBot.map { $0.transportMode == .botAPI ? AppChatTransport.botAPI : .legacyTurn })
    }

    private func mediaDropTarget(covered: Bool, scheme: ColorScheme) -> ChatMediaDropTarget {
        let accepts = MediaAttachmentIntakePolicy.canAcceptDroppedOrPastedMedia(
            attachmentsClosed: MediaAttachmentIntakePolicy.attachmentsClosed(
                kind: store.kind, scope: attachmentCapability.scope,
                isReadOnly: presentation.conversationChat?.banner != nil, isComposerHidden: search.isOpen),
            isEditing: store.editTarget != nil, aiConsentBlocked: presentation.aiConsentAllow != nil,
            isCovered: covered, isVoiceNoteLedgeShown: mediaPresenter.voiceNoteLedgeShown)
        let scope = attachmentCapability.scope, store = store
        return ChatMediaDropTarget(accepts: accepts, scope: scope, design: design, scheme: scheme) { providers in
            store.mediaComposer.importItemProviders(providers, acceptsMedia: accepts, scope: scope)
        }
    }

    private var workConsent: WorkConsentActions? {
        guard store.admitsWorkConsent, presentation.info?.company == nil,
              presentation.conversationChat == nil, presentation.thread == nil else { return nil }
        return presentation.infoActions.assistantModels?.workConsent
    }

    /// The owner's Macs, for "Answered on" in their private assistant chat.
    private var ownMacs: WorkRelayPriorityStore? {
        guard store.admitsWorkConsent, presentation.info?.company == nil,
              presentation.conversationChat == nil, presentation.thread == nil else { return nil }
        return presentation.infoActions.assistantModels?.ownMacs?.store
    }

    private func isBridgeRetired(_ key: String) -> Bool {
        retiredBridges.contains(key) || MacCompanionBridgeLatch().isRetired(key)
    }

    private func retireBridge(_ key: String) {
        MacCompanionBridgeLatch().retire(key)
        withMotion(.standard, reduceMotion: reduceMotion) { _ = retiredBridges.insert(key) }
    }

    private func composer(modelVisible: Bool) -> some View {
        let memory = eligibleChatMemory
        return ChatComposer(store: store, design: design, haptics: haptics,
                            modelActions: presentation.infoActions.assistantModels,
                            modelDestinations: presentation.infoActions.assistantModelDestinations,
                            modelVisible: modelVisible, modelPickerPresented: $composerModelPresented,
                            turnStopActions: store.kind == .assistant ? presentation.infoActions.assistantTurnStop : nil,
                            placeholder: presentation.thread?.composerPlaceholder,
                            voiceNotes: presentation.thread == nil ? dependencies.voiceNotes : nil,
                            interceptSend: { memory.map { interceptChatMemorySend(memory: $0) } ?? false })
    }

    private func conversationMenu(_ conversation: ConversationChatPresentation) -> some View {
        let copy = ConversationCopy(design: design)
        let visual = AtumVisualSystem(design: design)
        let conversationActions = dependencies.conversationActions
        return Menu {
            if conversation.canAddPeople {
                Button { addPeoplePresented = true } label: {
                    Label { Text(verbatim: copy.addPeople) } icon: { Image(visual.symbol(.users)) }
                }
                .accessibilityIdentifier("chat.conversation.addPeople")
            }
            if conversation.canHide {
                Button {
                    Task { await conversationActions.hide(conversation.companyID, conversation.conversationID) }
                } label: {
                    Label { Text(verbatim: copy.hide) } icon: { Image(visual.symbol(.eyeOff)) }
                }
                .accessibilityIdentifier("chat.conversation.hide")
            }
        } label: { visual.barIcon(.moreHorizontal) }
            .accessibilityLabel(copy.menu)
            .accessibilityIdentifier("chat.conversation.menu")
    }

    private var panelActions: ChatInfoActions {
        var actions = presentation.infoActions
        actions.look = lookContext
        actions.chatMemory = showsChatMemoryControls ? eligibleChatMemory : nil
        if actions.reportPerson == nil {
            let store = store
            actions.reportPerson = { userID, reason in await store.reportPerson(userID, reason: reason) }
        }
        return actions
    }

    @ViewBuilder private func greetingFace(_ roomFace: ChatFace,
                                           thumbnailLoad: ((String, Int) async -> Data?)?) -> some View {
        if let botDM {
            CompanyBotLiveFace(context: botDM, store: botDM.store, size: 64, loadMatrixThumbnail: thumbnailLoad)
        } else if let info = presentation.info, !presentation.neutralRoomFace {
            ChatInfoAvatar(info: info, size: 64, loadMatrixThumbnail: thumbnailLoad)
        } else {
            ChatFaceView(face: roomFace, size: 64)
        }
    }

    static func avatarKind(_ kind: RoomKind) -> AtumAvatarKind {
        switch kind {
        case .assistant: .assistant
        case .appBot: .app
        case .person: .person
        case .group: .group
        }
    }

    private var headerIdentity: ChatHeaderIdentity? {
        let base: ChatHeaderIdentity?
        if let info = presentation.info {
            base = ChatHeaderIdentity(info: info, privateBot: store.privateBot)
        } else if store.privateBot == nil, presentation.conversationChat == nil, presentation.thread == nil,
                  let headerSeed = presentation.headerSeed, headerSeed.roomID == store.roomID {
            base = ChatHeaderIdentity(seed: headerSeed, kind: store.kind)
        } else {
            base = nil
        }
        return presentation.neutralRoomFace ? base?.withNeutralFace : base
    }

    private var lookContext: ChatLookContext? { presentation.lookActions.map { ChatLookContext(actions: $0, model: lookModel) } }
    private var panelScope: ChatPanelPolicy.Scope? { presentation.info.map { ChatPanelPolicy.Scope(accountID: store.ownUserID, roomID: $0.roomID) } }
    private var botContext: CompanyBotChatContext? { presentation.neutralRoomFace ? nil : presentation.companyBot }
    private var botDM: CompanyBotChatContext? {
        guard let botContext, botContext.isPrivateBotDM, presentation.thread == nil else { return nil }
        return botContext
    }

    private func openPanel() { Self.resignKeyboard(); infoPresented = true }

    private static func resignKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    static func offersSearch(info: ChatInfoPresentation?, conversation: ConversationChatPresentation?) -> Bool {
        info?.company == nil && conversation == nil
    }

    private func updateThreadAction() {
        presenter.openThread = presentation.thread == nil ? presentation.openThreads.map { open in { (rootID: String) -> Void in open(rootID) } } : nil
        presenter.replyOpensThread = presentation.thread == nil && (presentation.info?.company != nil || presentation.conversationChat != nil)
    }

    private func refreshToday() {
        let now = Calendar.current.startOfDay(for: Date())
        if now != today { today = now }
    }

    private func appPageSheet(_ request: AppBotPageRequest) -> some View {
        AppContentBrowser(
            design: design,
            launch: AppContentLaunch(
                routeID: request.routeID,
                pages: ChatPanelHost.launchPages(request.actions.current(false), locale: design.locale),
                accessibilityPrefix: "chat.app.page",
                mint: request.actions.launch, authority: request.actions.authority,
                withdrawn: request.actions.withdrawn, startParam: request.startParam
            ),
            isPresented: appBotPresenter.pageRequest?.id == request.id,
            close: { appBotPresenter.pageRequest = nil }
        )
        .presentationDetents([.large])
        .modifier(AppPanelLookScope(design: design, look: request.look(LookAppearance(scheme)),
                                    materialize: nil, appliesHome: false))
    }

    private func dismissPresentations() {
        pendingPanelOnboarding = nil; pendingBotMessage = nil
        infoPresented = false; botProfilePresented = false; addPeoplePresented = false
        composerModelPresented = false; agentScreenPresented = false
        chatMemorySheetPresented = false; chatMemoryConfirmation = nil
        links.presented = nil; links.showsHeld = false
        presenter.selectText = nil; presenter.deleteRequest = nil; presenter.failedSend = nil
        presenter.linkAfterSelectText = nil; presenter.actionsOverlay = nil
        appBotPresenter.dismissAll(); mediaPresenter.dismissAll()
    }

    // MARK: Chat memory

    private var eligibleChatMemory: ChatMemoryScreenContext? {
        guard let chatMemory = presentation.chatMemory, !store.isClosed, chatMemory.isCurrent(),
              ChatMemoryShellPolicy.isPersonalAssistantRoom(
                  kind: store.kind, admitsWorkConsent: store.admitsWorkConsent,
                  isCompanyRoom: presentation.info?.company != nil, isConversationRoom: presentation.conversationChat != nil,
                  isTeamSpaceChat: presentation.teamSpaceChat, isThread: presentation.thread != nil,
                  accountID: store.ownUserID, roomID: store.roomID),
              chatMemory.controller.accountID == store.ownUserID,
              chatMemory.controller.roomID == store.roomID,
              chatMemory.controller.isBound else { return nil }
        return chatMemory
    }

    private var showsChatMemoryControls: Bool {
        eligibleChatMemory.map { ChatMemoryShellPolicy.presentsControls(for: $0.controller.input) } ?? false
    }

    private func openChatMemorySheet() { Self.resignKeyboard(); chatMemorySheetPresented = true }

    private func beginChatMemoryConfirmation(excluded: Bool, memory: ChatMemoryScreenContext) {
        Self.resignKeyboard()
        memory.controller.clearFeedback()
        if let confirmation = memory.controller.store.confirmation(for: memory.controller.key, excluded: excluded) {
            chatMemoryConfirmation = confirmation
        } else {
            chatMemorySheetPresented = true
        }
    }

    static func draftFingerprint(for store: LiveConversationStore) -> ChatMemoryDraftFingerprint {
        ChatMemoryDraftFingerprint(text: store.draft, replyTarget: store.replyTarget,
                                   editTarget: store.editTarget, attachmentIDs: store.mediaComposer.items.map(\.id))
    }

    private func interceptChatMemorySend(memory: ChatMemoryScreenContext) -> Bool {
        let controller = memory.controller
        guard eligibleChatMemory?.controller === controller else { return true }
        guard chatMemorySendGuard.shouldInterceptSend(store: controller.store, key: controller.key) else { return false }
        let conversationStore = store, haptics = haptics
        let check = chatMemorySendGuard.prepareProtectedSend(
            store: controller.store, key: controller.key, draft: Self.draftFingerprint(for: store),
            currentKey: { [weak controller] in
                guard let controller, controller.isBound, memory.isCurrent(), !conversationStore.isClosed,
                      conversationStore.ownUserID == controller.accountID,
                      conversationStore.roomID == controller.roomID else { return nil }
                return controller.key
            },
            currentDraft: { Self.draftFingerprint(for: conversationStore) }
        )
        Task { @MainActor in applyChatMemorySendAction(await check(), memory: memory, haptics: haptics) }
        return true
    }

    private func handleChatMemoryHoldResolution(callbackKey: ChatMemoryRoomKey,
                                                resolution: ChatMemoryHeldSend.Resolution,
                                                memory: ChatMemoryScreenContext) {
        let action = chatMemorySendGuard.handleResolution(
            store: memory.controller.store, callbackKey: callbackKey, resolution: resolution,
            currentKey: eligibleChatMemory?.controller.key, currentDraft: Self.draftFingerprint(for: store))
        applyChatMemorySendAction(action, memory: memory, haptics: haptics)
    }

    private func applyChatMemorySendAction(_ action: ChatMemoryComposerSendGuard.Action,
                                           memory: ChatMemoryScreenContext, haptics: ChatHaptics) {
        switch action {
        case .dispatchProtectedSend, .dispatchOrdinarySend:
            guard eligibleChatMemory?.controller === memory.controller else { return }
            store.send(memoryGate: memory.controller.store.releaseStillCurrent(for: memory.controller.key))
            haptics.sent()
        case .openPauseConfirmation: beginChatMemoryConfirmation(excluded: true, memory: memory)
        case .openSignInAgain: memory.signInAgain()
        case .none: break
        }
    }

    static func isEmptyChat(rows: [ChatRow], pagination: PaginationState) -> Bool {
        guard !rows.contains(where: { $0.item.kind.isEventContent }) else { return false }
        return pagination == .idle(hitTimelineStart: true) || rows.contains { $0.item.kind == .timelineStart }
    }

    static func agentWorking(_ rows: [ChatRow]) -> Bool {
        rows.contains { if case .typing = $0.item.kind { return true }; return false }
    }
}

// MARK: - Extracted Feature Hosts & Header Views

private struct ChatFeatureComposerCards: View {
    let store: LiveConversationStore
    let design: LiveDesign
    let isReadOnly: Bool
    let workConsent: WorkConsentActions?
    let showsProtonTopUpNotice: Bool
    let workConsentOccupiesSlot: Bool
    let macPairingPresence: MacPairingPresence
    let isCompanyOrThread: Bool
    let appleEngine: AppleSourcesEngine?
    let applePresenter: ApplePromptPresenter
    let googleProposals: GoogleProposalsStore?
    let isBridgeRetired: (String) -> Bool
    let retireBridge: (String) -> Void
    let onWorkConsentGone: (String) -> Void
    let onShareMac: () -> Void

    var body: some View {
        if store.kind == .assistant, !isReadOnly { ProtonTopUpChatNotice(design: design) }
        if let workConsent, let notice = store.workConsentNotice {
            WorkConsentCard(design: design, notice: notice, actions: workConsent) { occupied in
                if !occupied { onWorkConsentGone(notice.eventID) }
            }
            .id(notice.eventID)
        }
        if !showsProtonTopUpNotice && !workConsentOccupiesSlot,
           macPairingPresence == .confirmedNone, store.admitsWorkConsent, !isCompanyOrThread {
            if let notice = store.macCompanionNotice,
               case let key = MacCompanionBridgeLatch.workActionKey(accountID: store.ownUserID, eventID: notice.eventID),
               !isBridgeRetired(key) {
                MacCompanionBridgeCard(design: design, surface: .workAction, dismiss: { retireBridge(key) })
                    .id(notice.eventID)
                    .motionTransition(.move(edge: .bottom).combined(with: .opacity))
            } else if case let key = MacCompanionBridgeLatch.firstWinKey(accountID: store.ownUserID),
                      FirstWinCompanionBridgePolicy.shows(allowed: true,
                                                          completedFirstReply: store.hasCompletedFirstAssistantReply,
                                                          retired: isBridgeRetired(key)) {
                MacCompanionBridgeCard(design: design, surface: .firstWin, dismiss: { retireBridge(key) },
                                       onShare: onShareMac, onHandedOff: { retireBridge(key) })
                    .motionTransition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        if let appleEngine {
            ApplePromptCardSlot(design: design, engine: appleEngine, presenter: applePresenter, roomID: store.roomID)
        }
        if store.kind == .assistant, !store.isClosed, let googleProposals,
           googleProposals.activeAccountID == store.ownUserID {
            GoogleProposalCardSlot(design: design, proposals: googleProposals, conversation: store)
                .id(ObjectIdentifier(googleProposals))
                .id(store.roomID)
        }
    }
}

private struct ChatMemoryScreenHost: ViewModifier {
    let design: LiveDesign
    let memory: ChatMemoryScreenContext?
    @Binding var sheetPresented: Bool
    @Binding var confirmation: ChatMemoryConfirmation?

    func body(content: Content) -> some View {
        if let memory {
            content
                .chatMemorySettingsSheet(isPresented: $sheetPresented, design: design,
                                         controller: memory.controller, signInAgain: memory.signInAgain)
                .atumSheet(item: $confirmation) { item in
                    ChatMemoryConfirmSheet(design: design, confirmation: item, controller: memory.controller)
                }
        } else {
            content
        }
    }
}

private struct ChatMemoryComposerBannerHost: View {
    let design: LiveDesign
    let store: LiveConversationStore
    let memory: ChatMemoryScreenContext
    let sendGuard: ChatMemoryComposerSendGuard
    let onResolution: ChatMemoryHoldHandler

    var body: some View {
        let key = memory.controller.key
        let notice = sendGuard.bannerNotice(for: memory.controller.store, key: key)
        let activeDraft = (sendGuard.heldSend != nil || sendGuard.isCheckingStatus)
            ? ChatScreen.draftFingerprint(for: store) : nil
        let heldSend = activeDraft.flatMap { sendGuard.activeHeldSend(for: key, currentDraft: $0) }
        Group {
            if let notice {
                ChatMemoryComposerStatusBanner(design: design, notice: notice)
            } else if let heldSend {
                ChatMemoryComposerStatusBanner(design: design, heldSend: heldSend) { key, resolution in
                    guard sendGuard.heldSend === heldSend else { return }
                    onResolution(key, resolution)
                }
            }
        }
        .onChange(of: activeDraft) { _, current in if let current { sendGuard.sync(key: key, currentDraft: current) } }
    }
}

private struct ChatSearchRowsWatcher: View {
    let store: LiveConversationStore
    let search: ChatSearchSession
    var body: some View {
        Color.clear.onChange(of: store.snapshot.generation) { _, _ in search.rowsChanged(store.snapshot.rows) }
    }
}

private struct FounderIntroCard: View {
    let presentation: FounderIntroPresentation
    let design: LiveDesign
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let atum = AtumVisualSystem(design: design)
        VStack(spacing: 0) {
            FounderRavenAvatar(size: 56, fallbackName: presentation.name)
            HStack(spacing: 6) {
                Text(verbatim: presentation.name).font(.body.weight(.semibold))
                AppSeal(tier: .official, placement: .chatTitle, label: .officialAccount)
            }
            .padding(.top, 16)
            Text(verbatim: presentation.subtitle)
                .font(.subheadline)
                .foregroundStyle(atum.color(.muted, scheme: scheme))
                .padding(.top, 2)
            Text(verbatim: presentation.intro)
                .font(.subheadline)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .padding(.top, 16)
                .accessibilityIdentifier("chat.founderIntro.text")
        }
        .frame(maxWidth: 416)
        .padding(.horizontal, 24)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("chat.founderIntro")
    }
}

private struct JumpPillHost: View {
    let store: LiveConversationStore
    let chrome: ChatChrome
    var body: some View { JumpPillButton(pill: chrome.pill) { store.handle(.jumpTapped) } }
}

private struct FirstRunGreetingHost: View {
    let design: LiveDesign
    let context: FirstRunContext
    let store: LiveConversationStore
    var body: some View { FirstRunGreetingView(design: design, context: context, draftHasText: store.draftHasText) }
}

struct ChatHeaderIdentity {
    let roomID: String
    let title: String
    let subtitle: String?
    let isAssistant: Bool
    let avatarKind: AtumAvatarKind
    var avatar: LiveProductAvatar?
    var matrixAvatarURI: String?
    var avatarSHA256: String?
    var avatarCandidates: [LiveProductRemoteArt]
    var appSeal: AppVerificationTier?
    var isApp: Bool
    var isFounder: Bool

    var withNeutralFace: ChatHeaderIdentity {
        var copy = self
        copy.avatar = nil; copy.matrixAvatarURI = nil; copy.avatarSHA256 = nil
        copy.avatarCandidates = []; copy.appSeal = nil; copy.isApp = false; copy.isFounder = false
        return copy
    }

    @MainActor init(info: ChatInfoPresentation, privateBot: CompanyBotIdentity? = nil) {
        roomID = info.roomID; title = info.title
        subtitle = privateBot == nil ? ChatTitleCapsule.subtitle(info) : privateBot?.displayHandle
        isAssistant = privateBot != nil || info.kind == .assistant
        avatarKind = privateBot == nil ? info.avatarKind : .assistant
        avatar = info.avatar; matrixAvatarURI = info.matrixAvatarURI
        avatarSHA256 = info.avatarSHA256; avatarCandidates = info.avatarCandidates
        if case let .app(tier) = info.kind { isApp = true; appSeal = tier } else { isApp = false; appSeal = nil }
        isFounder = info.isFounder
    }

    init(seed: ChatHeaderSeed, kind: RoomKind) {
        roomID = seed.roomID; title = seed.title; subtitle = ChatTitleCapsule.oneLine(seed.subtitle)
        isAssistant = kind == .assistant
        avatarKind = seed.avatar == .eclipse ? .atum : ChatScreen.avatarKind(kind)
        avatar = seed.avatar; matrixAvatarURI = seed.matrixAvatarURI
        avatarSHA256 = seed.avatarSHA256; avatarCandidates = seed.avatarCandidates
        isApp = kind == .appBot; appSeal = kind == .appBot ? seed.appVerification : nil
        isFounder = seed.isFounder
    }

    @MainActor var avatarSource: AtumAvatarSource {
        AtumAvatarSource(matrixURI: matrixAvatarURI, avatar: avatar, sha256: avatarSHA256, declared: avatarCandidates)
    }
}

struct ChatHeaderSeed: Equatable {
    let roomID: String
    let title: String
    let subtitle: String?
    let avatar: LiveProductAvatar?
    let matrixAvatarURI: String?
    let avatarSHA256: String?
    let avatarCandidates: [LiveProductRemoteArt]
    let appVerification: AppVerificationTier?
    let isFounder: Bool

    init(roomID: String, title: String, subtitle: String? = nil, avatar: LiveProductAvatar? = nil,
         matrixAvatarURI: String? = nil, avatarSHA256: String? = nil,
         avatarCandidates: [LiveProductRemoteArt] = [], appVerification: AppVerificationTier? = nil,
         isFounder: Bool = false) {
        self.roomID = roomID; self.title = title; self.subtitle = subtitle
        self.avatar = avatar; self.matrixAvatarURI = matrixAvatarURI
        self.avatarSHA256 = avatarSHA256; self.avatarCandidates = avatarCandidates
        self.appVerification = appVerification; self.isFounder = isFounder
    }

    init(room: LiveProductRoom, subtitle: String? = nil) {
        self.init(roomID: room.id, title: room.title, subtitle: subtitle, avatar: room.avatar,
                  matrixAvatarURI: room.matrixAvatarURL, avatarSHA256: room.avatarSHA256,
                  avatarCandidates: room.avatarCandidates,
                  appVerification: ChatInfoAppTier.presentation(room.appVerification),
                  isFounder: room.isFounder)
    }
}

enum ChatTranscriptAvailability: Equatable, Sendable { case automatic, unavailable }

struct ChatTitleCapsule: View {
    let header: ChatHeaderIdentity
    let design: LiveDesign
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?
    let onOpen: (() -> Void)?
    var companyBot: CompanyBotChatContext? = nil

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.assistantPlaces) private var places

    var body: some View {
        let subtitle = header.subtitle
        let place = header.isAssistant ? places.place(header.roomID) : nil
        let placeLabel = place.map { AgentPlaceCopy.label($0, design: design) }
        Button(action: { onOpen?() }) {
            HStack(spacing: 8) {
                face
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 4) {
                        Text(verbatim: header.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        if header.isApp {
                            AppSeal(tier: header.appSeal, placement: .chatTitle)
                        } else if header.isFounder {
                            AppSeal(tier: .official, placement: .chatTitle, label: .officialAccount)
                        }
                        if let place { AgentPlaceGlyph(place: place, design: design) }
                    }
                    if let subtitle, !typeSize.isAccessibilitySize {
                        Text(verbatim: subtitle)
                            .font(.caption)
                            .foregroundStyle(AtumVisualSystem(design: design).color(.muted, scheme: scheme))
                            .lineLimit(1)
                            .accessibilityIdentifier("chat.title.subtitle")
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(header.title)
        .accessibilityValue([subtitle, placeLabel].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint(onOpen == nil ? "" : ChatCopy.text(design, .infoOpen))
        .accessibilityRemoveTraits(onOpen == nil ? .isButton : [])
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("chat.title")
        .agentPlaceRead(roomID: header.isAssistant ? header.roomID : nil)
        .accessibilityShowsLargeContentViewer {
            Text(verbatim: [header.title, subtitle].compactMap { $0 }.joined(separator: "\n"))
        }
    }

    @ViewBuilder private var face: some View {
        if let companyBot {
            CompanyBotLiveFace(context: companyBot, store: companyBot.store, size: 32,
                               loadMatrixThumbnail: loadMatrixThumbnail)
        } else if header.isFounder {
            FounderRavenAvatar(size: 32, fallbackName: header.title)
        } else {
            AtumSourcedAvatar(kind: header.avatarKind, name: header.title, mark: header.avatar?.agentMark,
                              size: 32, source: header.avatarSource, identity: header.roomID,
                              loadMatrixThumbnail: loadMatrixThumbnail)
        }
    }

    static func subtitle(_ info: ChatInfoPresentation) -> String? {
        let raw: String? = switch info.kind {
        case .assistant: info.subtitle
        case .group: info.topic
        case .person: info.isFounder ? info.subtitle : nil
        case .app: nil
        }
        return oneLine(raw)
    }

    static func oneLine(_ raw: String?) -> String? {
        let line = raw?.components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return line?.isEmpty == false ? line : nil
    }
}
