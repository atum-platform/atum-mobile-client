import Accessibility
import AtumChat
import AtumNativeAPI
import QuickLook
import SwiftUI
import UIKit

/// App-drawn words for the exact account-marked Founder room. The resolver is
/// deliberately room-ID based: a copied name, handle or avatar cannot produce
/// the card or its official mark.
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

/// The chat (plan §3.3), pushed from Home in a `NavigationStack` (B31): the
/// system back button and edge swipe, a title capsule with avatar and name,
/// the connection glyph (B30), the transcript, the jump pill floating above
/// the composer in one glass container (one bottom glass layer, §3.9), and the
/// empty-chat greeting.
///
/// It reads the store only through the frozen `ConversationStore` surface.
/// The rows' one `ChatActions` value is the store's, with the reaction tick
/// (`ChatHaptics`, B26) and every link tap routed to `ChatLinkRouter` (B17).
/// The long-press menu's and the failed-send mark's presentations (the
/// select-text sheet, the delete confirmation, the failed-send sheet) hang
/// here once, driven by one `MessageActionsPresenter` (B8, B20).
struct ChatScreen: View {
    let store: LiveConversationStore
    let design: LiveDesign
    /// The chat's avatar as Home shows it (§3.3, §3.9, §4.6): Atum's eclipse,
    /// the agent's photo, the catalog bot's avatar; nil for a monogram.
    var avatar: LiveProductAvatar? = nil
    var info: ChatInfoPresentation? = nil
    /// A team space chat outside a company channel's info: a company
    /// thread, the Team Space bot DM and "You" notes
    /// (`RoomRootDestination.flatTeamSpaceChat`). It reads as flat runs with
    /// Team Space faces too.
    var teamSpaceChat = false
    /// M1 (plan §3.1): true for an unverified bot-DM claim so the header,
    /// empty greeting and incoming rows render a neutral face.
    var neutralRoomFace = false
    var infoActions = ChatInfoActions()
    var appBot: AppBotPresentation? = nil
    /// Reads the app's manifest for the composer's `+` while this app chat is
    /// open, retrying a failed read (desktop `useAppBotComposerActions`).
    var loadAppBotComposerActions: (@MainActor @Sendable () async -> Void)? = nil
    /// What the `+` manifest read depends on: the room, the app and its
    /// version, whether the app is ready and still lacks that manifest, and
    /// whether the account can read it (`LiveAppModel.appComposerReadKey`).
    /// Nil: no read.
    var appBotComposerReadKey: AppComposerReadKey? = nil
    var appBotCatalog = AppBotCatalogPresentation.empty
    /// Bot API 1.3: this app chat's composer chips; nil draws none.
    var appBotChatChips: AppBotChatChipsContext? = nil
    var onOpenAppBot: @MainActor @Sendable (String) -> Void = { _ in }
    /// A tapped `#atum-board/…` link: Team space → that company → Board (and card).
    var onOpenCompanyBoard: @MainActor (CompanyBoardLinkTarget) -> Void = { _ in }
    var onBeginAppBotSetup: @MainActor @Sendable (AppBotPresentation, AppBotSetupNotice?) -> Bool = { _, _ in false }
    /// REQ-APP-PAGE-UNIFIED-LAUNCH-01: a chat route's page sheet request
    /// (`LiveAppModel.appRoutePage`), or nil when it cannot open here.
    var onOpenAppBotPage: @MainActor (AppBotPresentation, String, String?) -> AppBotPageRequest? = { _, _, _ in nil }
    var onOpenAppBotTerms: @MainActor @Sendable (URL) -> Void = { _ in }
    var appOnboardingPresented = false
    var mediaAccess = ChatMediaAccess()
    /// R17 VN2: the open chat's voice-note engine; nil draws no voice-note control.
    var voiceNotes: ChatVoiceNotes? = nil
    var loadMatrixThumbnail: ((String, Int) async -> Data?)? = nil
    /// The account's first-run greeting, only for the default assistant's open
    /// chat while the account-wide marker is unseen.
    var firstRunContext: FirstRunContext? = nil
    /// The empty exact Founder chat's local card. This is presentation, never
    /// a Matrix event or a message sent on the Founder's behalf.
    var founderIntro: FounderIntroPresentation? = nil
    /// The company channel's non-E2EE line, shown above the composer until
    /// the person's first message in this chat.
    var companyNotice: String? = nil
    /// A company DM or group DM: its own header menu (Add people, Hide), the privacy note, and
    /// on a read-only one a banner in place of the composer. Files are closed for now.
    var conversationChat: ConversationChatPresentation? = nil
    var conversationActions = ConversationChatActions()
    var dismissPresentationRequest: UInt64 = 0
    var onPresentationChanged: (Bool) -> Void = { _ in }
    /// TS-6b: this screen shows one thread (its own header, Follow, "Reply").
    var thread: ChatThreadChrome? = nil
    /// TS-6b: opens the room's thread panel (nil root: its list). Set on a Team
    /// Space channel or conversation, and (chat parity S4) on an eligible
    /// human group, where it pushes the thread; never inside a thread.
    var openThreads: ((String?) -> Void)? = nil
    /// The thread panel covers this chat, so nothing here is read meanwhile (B13).
    var threadPanelPresented = false
    /// W4-AH2: the room's look (background, bubbles, app panel) and its
    /// picker. Nil draws the plain phone chat.
    var lookActions: ChatLookActions? = nil
    /// W4-AG2: my private chat with a native agent offers its Screen.
    var agentScreen: AgentScreenEntry? = nil
    /// R16 lane C: the validated roster identity of the row that opened this
    /// chat (its name and face sources), so the title capsule and the room's
    /// face are on the first frame, before the room info resolves. The room
    /// info replaces it in place. Personal chats only: nil for company
    /// channels and conversations, which keep their own headers.
    var headerSeed: ChatHeaderSeed? = nil
    /// R16 lane C: lane A's word that this room has no local timeline to open
    /// (the room is missing on this session, or the SDK refused it). The
    /// transcript then shows no loading mark; `.automatic` derives the cold
    /// state from the rows.
    var transcriptAvailability: ChatTranscriptAvailability = .automatic
    /// REL-B2 (guideline 5.1.2(i)): set while this account has not allowed
    /// third-party AI processing and an assistant reads this chat (the
    /// person's assistant chat, a group or team room with an assistant
    /// member, a Chief of Staff room: `AIProviderConsentPolicy.gatesRoom`,
    /// decided by the host). The question takes the composer's place (the
    /// transcript stays readable, the back button stays) and Allow calls
    /// this. Nil: the normal composer.
    var aiConsentAllow: (@MainActor () -> Void)? = nil
    /// REQ-NF4B-COMPANION-BRIDGES-01: whether the account has a Mac linked
    /// (`LiveModelBootstrapStore.macPairingPresence`). Only `.confirmedNone`
    /// lets the private assistant chat offer the Mac app (Surfaces 3 and 4).
    var macPairingPresence: MacPairingPresence = .unknown
    /// REQ-AGENT-INCOGNITO-01: personal assistant room controller bound strictly
    /// to `(accountID, canonicalRoomID)`. Nil outside personal assistant rooms.
    var chatMemory: ChatMemoryScreenContext? = nil
    /// REQ-TEAMSPACE-BOT-PROFILE-HEADER-CLICK-01: the open company's bot in a
    /// verified Team Space chat (a channel, its threads, the bot's private DM).
    /// Its DM's header, greeting and panel show the bot's profile; its rows'
    /// face and name open it. Ignored under `neutralRoomFace`.
    var companyBot: CompanyBotChatContext? = nil
    /// Stable reference-boxed thumbnail loader (preferred over raw closure
    /// `loadMatrixThumbnail` so `LiveChatHost` re-renders never defeat row
    /// `.equatable()`).
    var thumbnailLoader: ChatThumbnailLoader? = nil

    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.showsConnectionGlyph) private var showsConnectionGlyph
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.protonTopUp) private var protonTopUp
    /// REQ-APPLE-INTEGRATIONS-01 Wave 3: nil unless `AppleSourcesFeatureFlag` is on.
    @Environment(\.atumAppleSources) private var appleSources
    /// B-S2: Gmail / Calendar approval cards; nil unless `AppRoot` installs it.
    @Environment(\.atumGoogleProposals) private var googleProposals
    @State private var links = ChatLinkRouter()
    @State private var chrome = ChatChrome()
    @State private var haptics = ChatHaptics()
    @State private var presenter = MessageActionsPresenter()
    @State private var appBotPresenter = AppBotPresenter()
    @State private var mediaPresenter = ChatMediaPresenter()
    /// Stable reference boxes so row environment values compare by identity
    /// and never defeat `ChatRowView.equatable()` across parent re-renders.
    @State private var fallbackThumbnailLoader = ChatThumbnailLoader { _, _ in nil }
    @State private var companyBotOpenAction = CompanyBotOpenAction()
    @Namespace private var mediaNamespace
    @State private var infoPresented = false
    @State private var pendingPanelOnboarding: (@MainActor () -> Void)?
    @State private var composerModelPresented = false
    @State private var addPeoplePresented = false
    @State private var agentScreenPresented = false
    /// HC-6: the chat's own search (desktop header search).
    @State private var search = ChatSearchSession()
    /// W4-AH2: the picker's preview, shared by the panel and the transcript.
    @State private var lookModel = ChatLookModel()
    /// Today, for the day dividers (B14): updated at midnight and when the
    /// app comes back, so a chat left open overnight relabels its days.
    @State private var today = Calendar.current.startOfDay(for: Date())
    /// Bridge latches retired while this chat is open, so the card leaves at
    /// once (the durable latch is `MacCompanionBridgeLatch`).
    @State private var retiredBridges: Set<String> = []
    /// Event ID of the Work consent notice whose card finished checking/showing
    /// and reached `.gone`, freeing the single composer card slot.
    @State private var workConsentGoneEventID: String?
    /// Native share sheet hosted at the ChatScreen level so Surface 4 can
    /// retire immediately once sharing completes without tearing down the sheet.
    @State private var macCompanionSharePresented = false
    /// REQ-APPLE-INTEGRATIONS-01 Wave 3: answered and timed-out Apple prompts.
    @State private var applePresenter = ApplePromptPresenter()
    /// REQ-AGENT-INCOGNITO-01: status sheet, turn-on/off confirmation, and
    /// retained protected-send guard (one `ChatMemoryHeldSend` across redraws).
    @State private var chatMemorySheetPresented = false
    @State private var chatMemoryConfirmation: ChatMemoryConfirmation?
    @State private var chatMemorySendGuard = ChatMemoryComposerSendGuard()
    /// The bot's profile sheet, opened from its face or name in a channel or thread.
    @State private var botProfilePresented = false
    @State private var pendingBotMessage: CompanyBotChatPolicy.Scope?

    var body: some View {
        let theme = ChatTheme(design: design)
        let actions = links.actions(for: store, base: haptics.actions(of: store))
        // B13: nothing is read while something covers the chat: the in-app
        // Safari page, the held-link line, a sheet or the delete confirmation.
        let covered = links.presented != nil || links.showsHeld || presenter.covers || infoPresented
            || composerModelPresented
            || appBotPresenter.covers || appOnboardingPresented || mediaPresenter.covers
            || threadPanelPresented || agentScreenPresented || macCompanionSharePresented
            || appleSheetCovers || chatMemorySheetPresented || chatMemoryConfirmation != nil
            || botProfilePresented
        let members = Dictionary(uniqueKeysWithValues: (info?.members ?? []).map { member in
            let sanitized = neutralRoomFace && !member.isCurrentUser
                ? ChatInfoMember(userID: member.userID, name: member.name, matrixAvatarURI: nil,
                                 isAssistant: member.isAssistant, isCurrentUser: member.isCurrentUser,
                                 isApp: member.isApp)
                : member
            return (sanitized.userID, sanitized)
        })
        let header = headerIdentity
        let roomFace = ChatFace.room(neutralRoomFace ? nil : (header == nil ? avatar : header?.avatar),
                                     matrixURI: neutralRoomFace ? nil : header?.matrixAvatarURI,
                                     sha256: neutralRoomFace ? nil : header?.avatarSHA256,
                                     candidates: neutralRoomFace ? [] : (header?.avatarCandidates ?? []),
                                     name: header?.title ?? store.title,
                                     kind: Self.avatarKind(store.kind), roomID: store.roomID)
        // W4-AH2: on a ground the chat column (not the bar) takes its tone.
        let look = lookContext?.shown(LookAppearance(scheme))
        let columnScheme = look?.ground.map { $0.tone.colorScheme } ?? scheme
        let resolvedThumbnailLoader = resolveThumbnailLoader()
        let _ = syncCompanyBotOpenAction()
        let canvas = chatCanvas(theme: theme, actions: actions, covered: covered, members: members,
                                header: header, roomFace: roomFace, look: look, columnScheme: columnScheme,
                                thumbnailLoader: resolvedThumbnailLoader)
        let withSheets = chatSheets(canvas, actions: actions, thumbnailLoad: resolvedThumbnailLoader?.load)
        let withWatchers = chatEventWatchers(withSheets, covered: covered)
        chatPresentationCovers(withWatchers, theme: theme)
    }

    private func resolveThumbnailLoader() -> ChatThumbnailLoader? {
        if let thumbnailLoader { return thumbnailLoader }
        guard let loadMatrixThumbnail else { return nil }
        fallbackThumbnailLoader.load = loadMatrixThumbnail
        return fallbackThumbnailLoader
    }

    private func syncCompanyBotOpenAction() {
        let hasBot = botContext != nil
        let isBotDM = botDM != nil
        let hasInfo = info != nil
        let presentInfo = $infoPresented
        let presentProfile = $botProfilePresented
        companyBotOpenAction.handler = {
            guard hasBot else { return }
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            if isBotDM, hasInfo {
                presentInfo.wrappedValue = true
            } else {
                presentProfile.wrappedValue = true
            }
        }
    }

    private func chatCanvas(theme: ChatTheme, actions: ChatActions, covered: Bool,
                            members: [String: ChatInfoMember], header: ChatHeaderIdentity?,
                            roomFace: ChatFace, look: ResolvedConversationLook?,
                            columnScheme: ColorScheme,
                            thumbnailLoader: ChatThumbnailLoader?) -> some View {
        TranscriptView(store: store, chrome: chrome, covered: covered, search: search,
                       availability: transcriptAvailability, appBotCatalog: appBotCatalog)
            .modifier(ChatLookScope(look: look))
            .overlay {
                Group {
                if store.isEmptyChat {
                    if let founderIntro {
                        FounderIntroCard(presentation: founderIntro, design: design)
                    } else if let firstRunContext {
                        // Typing in the real composer dismisses onboarding,
                        // but the greeting never writes, replaces or sends
                        // the draft; its host reads only `draftHasText`.
                        FirstRunGreetingHost(design: design, context: firstRunContext, store: store)
                    } else if let appBot {
                        AppBotHero(app: appBot, design: design)
                    } else if let company = info?.company {
                        // TS-9: an empty channel opens on its intro (desktop `ChannelIntro`).
                        CompanyChannelIntro(design: design, roomID: store.roomID, company: company,
                                            actions: infoActions.companyChannel)
                    } else if EmptyChatPolicy.content(for: store.kind) == .assistantGreeting {
                        EmptyChatGreeting(face: greetingFace(roomFace, thumbnailLoad: thumbnailLoader?.load),
                                          onPickStarter: conversationChat?.banner == nil && aiConsentGate == nil
                                              ? { store.pickStarter($0) } : nil)
                    } else {
                        EmptyChatNote()
                    }
                }
                }
                .modifier(ChatLookScope(look: look))
            }
            .safeAreaBar(edge: .bottom) {
                GlassEffectContainer(spacing: 12) {
                    // The composer pads itself (its people typing line sits
                    // above the pill); the pill sits above both.
                    VStack(spacing: 4) {
                        if let companyNotice {
                            Text(verbatim: companyNotice)
                                .font(.footnote)
                                .multilineTextAlignment(.center)
                                .foregroundStyle(theme.quiet(columnScheme))
                                .frame(maxWidth: .infinity)
                                .padding(.horizontal, 16)
                                .accessibilityIdentifier("chat.company.notice")
                        }
                        if let note = conversationChat?.note {
                            Text(verbatim: note)
                                .font(.footnote)
                                .multilineTextAlignment(.center)
                                .foregroundStyle(theme.quiet(columnScheme))
                                .frame(maxWidth: .infinity)
                                .padding(.horizontal, 16)
                                .accessibilityIdentifier("chat.conversation.note")
                        }
                        JumpPillHost(store: store, chrome: chrome)
                        if search.isOpen {
                            // HC-6: the search bar takes the composer's place while open.
                            ChatSearchBar(session: search, store: store, design: design)
                        } else {
                            // The notice shares the composer's stack (spacing 0) so its
                            // empty host, kept for the sheet, adds no gap above the composer.
                            VStack(spacing: 0) { composerArea(covered: covered) }
                        }
                    }
                }
                .modifier(ChatLookScope(look: look))
            }
            .background {
                ChatLookBackdrop(design: design, look: look, materialize: lookActions?.materialize,
                                 warm: lookActions?.warm)
            }
            // REQ-2026-12-06-04 Slice 2: photos and files dropped on the chat
            // (transcript or composer) go to the tray, by the `+`'s rules.
            .modifier(mediaDropTarget(covered: covered, scheme: columnScheme))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { chatToolbar(header: header, thumbnailLoad: thumbnailLoader?.load) }
            .toolbarVisibility(.hidden, for: .tabBar)
            // A company channel or conversation is Team Space: its faces are squircles (owner, 2026-12-01).
            .environment(\.atumAvatarSurface,
                         info?.company != nil || conversationChat != nil || teamSpaceChat ? .teamSpace : .personal)
            .environment(\.chatTheme, theme)
            .atumDesign(design)
            .environment(\.chatActions, actions)
            .environment(\.messageActions, presenter)
            .environment(\.chatOwnUserID, store.ownUserID)
            .environment(\.chatRoomAvatar, avatar)
            .environment(\.chatRoomFace, roomFace)
            .environment(\.chatMembers, members)
            .environment(\.chatLoadMatrixThumbnail, thumbnailLoader)
            .environment(\.appBotPresentation, appBot)
            .environment(\.appBotPresenter, appBotPresenter)
            .environment(\.appBotChatChips, appBotChatChips)
            .environment(\.chatMediaAccess, mediaAccess)
            .environment(\.chatAttachmentCapability, attachmentCapability)
            .environment(\.chatMediaPresenter, mediaPresenter)
            .environment(\.chatLocalMediaFiles, store.localMediaFiles)
            .environment(\.chatMediaRetryGeneration, store.mediaRetryGeneration)
            .environment(\.chatMediaNamespace, mediaNamespace)
            .environment(\.chatToday, today)
            .environment(\.chatReducesMotion, reduceMotion || ChatMotion.disabledForUITests)
            .environment(\.chatFlatRuns, info?.company != nil || conversationChat != nil || teamSpaceChat
                         || thread?.flatRuns == true)
            .environment(\.chatNeutralPeerFace, neutralRoomFace)
            .environment(\.chatCompanyBot, botContext.map { context in
                CompanyBotChatRows(context: context, openAction: companyBotOpenAction)
            })
    }

    @ToolbarContentBuilder private func chatToolbar(header: ChatHeaderIdentity?,
                                                    thumbnailLoad: ((String, Int) async -> Data?)?) -> some ToolbarContent {
        ToolbarItem(placement: .principal) {
            if let thread {
                ChatThreadTitle(design: design, chrome: thread)
            } else if let info, let company = info.company {
                CompanyChannelTitle(design: design, title: company.channelName, topic: info.topic) {
                    openPanel()
                }
            } else if let header {
                // One branch for the seed and the room info, so the
                // face keeps its photo while the info replaces the
                // seed (no blip, R16 lane C).
                ChatTitleCapsule(header: header, design: design,
                                 loadMatrixThumbnail: thumbnailLoad,
                                 onOpen: info == nil ? nil : { openPanel() },
                                 companyBot: botDM)
            } else {
                Text(verbatim: store.title)
                    .font(.headline)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
            }
        }
        // Offline only: the mark is its own item, split from the "…"
        // button by a fixed spacer, so iOS 26 does not fold it into
        // that button's glass group (where it lost its identity).
        if showsConnectionGlyph {
            ToolbarItem(placement: .topBarTrailing) {
                ConnectionGlyph(design: design)
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
        }
        // HC-6: the chat's search (desktop's header magnifier), in
        // personal chats. Company and conversation chats keep their
        // own header (lane 2).
        if let thread {
            ToolbarItem(placement: .topBarTrailing) {
                ChatThreadFollowButton(design: design, chrome: thread)
            }
        }
        if let memory = eligibleChatMemory, memory.controller.showsBadge {
            ToolbarItem(placement: .topBarTrailing) {
                ChatMemoryHeaderBadge(design: design, isShown: memory.controller.showsBadge) {
                    openChatMemorySheet()
                }
            }
            .sharedBackgroundVisibility(.hidden)
        }
        if thread == nil, Self.offersSearch(info: info, conversation: conversationChat), !search.isOpen {
            ToolbarItem(placement: .topBarTrailing) {
                Button { openSearch() } label: {
                    AtumVisualSystem(design: design).barIcon(.search)
                }
                .accessibilityLabel(ChatCopy.text(design, .searchChat))
                .accessibilityIdentifier("chat.search.open")
            }
        }
        // FlowPhone: a glass "…" on the trailing side opens the chat's
        // info and actions. Company and conversation chats keep their
        // own "…" menu below.
        if info != nil, info?.company == nil, conversationChat == nil {
            ToolbarItem(placement: .topBarTrailing) {
                if let memory = eligibleChatMemory, showsChatMemoryControls {
                    Menu {
                        Button(action: openPanel) {
                            Label { Text(verbatim: ChatCopy.text(design, .infoOpen)) } icon: {
                                Image(AtumVisualSystem(design: design).symbol(.info))
                            }
                        }
                        .accessibilityIdentifier("chat.more.info")
                        Section {
                            ChatMemoryMenuActions(
                                design: design,
                                status: memory.controller.status,
                                pause: { beginChatMemoryConfirmation(excluded: true, memory: memory) },
                                resume: { beginChatMemoryConfirmation(excluded: false, memory: memory) },
                                openStatus: { openChatMemorySheet() }
                            )
                        }
                    } label: {
                        AtumVisualSystem(design: design).barIcon(.moreHorizontal)
                    }
                    .accessibilityLabel(ChatCopy.text(design, .conversationOptions))
                    .accessibilityIdentifier("chat.more")
                } else {
                    Button { openPanel() } label: {
                        AtumVisualSystem(design: design).barIcon(.moreHorizontal)
                    }
                    // Desktop's "…" (`conversation-menu.tsx`): the chat's
                    // options, Background among them (W4-AH2).
                    .accessibilityLabel(ChatCopy.text(design, .conversationOptions))
                    .accessibilityIdentifier("chat.more")
                }
            }
        }
        if let conversation = conversationChat, conversation.canAddPeople || conversation.canHide {
            ToolbarItem(placement: .topBarTrailing) {
                conversationMenu(conversation)
            }
        }
        // TS-9: the channel's people and its own "…" menu (no Leave on the
        // 1.1 wire; Leave company is in the company menu, lane 2 D6).
        if let info, let company = info.company {
            ToolbarItem(placement: .topBarTrailing) {
                CompanyChannelMembersCapsule(design: design, company: company,
                                             loadMatrixThumbnail: thumbnailLoad) {
                    openPanel()
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                CompanyChannelMenu(design: design, info: info,
                                   setPinned: infoActions.setPinned, setMuted: infoActions.setMuted,
                                   openThreads: openThreads.map { open in { () -> Void in open(nil) } },
                                   admission: infoActions.companyChannel?.admission,
                                   loadMatrixThumbnail: thumbnailLoad) {
                    openPanel()
                }
            }
        }
    }

    private func chatSheets<Content: View>(_ content: Content, actions: ChatActions,
                                           thumbnailLoad: ((String, Int) async -> Data?)?) -> some View {
        content
            // W4-AG2: Watch on the working line, and the agent's Screen.
            .modifier(AgentScreenHost(entry: agentScreen, design: design, name: info?.title ?? store.title,
                                      working: store.agentWorking,
                                      presented: $agentScreenPresented))
            .messageActionSheets(presenter, design: design, actions: actions)
            .atumSheet(isPresented: $addPeoplePresented) {
                if let conversation = conversationChat, conversation.addPeopleMode == .convert {
                    // Group DM addendum (Mattermost "Convert to private channel"): one person,
                    // a channel name, and the history disclosure; the same room stays.
                    ConversationConvertSheet(
                        design: design, kept: conversation.kept,
                        people: conversationActions.people(conversation.companyID, Set(conversation.kept.refs)),
                        convert: { memberRef, name in
                            await conversationActions.convert(conversation.companyID, conversation.conversationID,
                                                              memberRef, name)
                        },
                        routeToRoom: { conversationActions.routeToRoom(conversation.companyID, $0) })
                        .atumDesign(design)
                } else if let conversation = conversationChat {
                    let kept = conversation.kept
                    ConversationPickerSheet(
                        design: design, mode: .add(kept, sourceID: conversation.conversationID),
                        people: conversationActions.people(conversation.companyID, Set(kept.refs)),
                        start: { picked in
                            // The whole larger set: the people already in, plus the new ones.
                            await conversationActions.addPeople(conversation.companyID,
                                                                conversation.conversationID,
                                                                kept.refs + picked)
                        },
                        routeToRoom: { conversationActions.routeToRoom(conversation.companyID, $0) })
                        .atumDesign(design)
                }
            }
            // The chat's side panel: a sheet with a medium and a large height
            // (M1). Not `.inspector`: attached here, on a screen pushed
            // inside the app's NavigationStack, it left the whole chat blank on
            // iPhone (CI 2026-11-06, every scripted chat). The iPad column waits
            // for an inspector placed outside the stack (M1 follow-up).
            .atumSheet(isPresented: $infoPresented, onDismiss: {
                // The root can present onboarding once this sheet has gone.
                let start = pendingPanelOnboarding
                pendingPanelOnboarding = nil
                start?()
            }) {
                if let info {
                    ChatPanelHost(design: design, info: neutralRoomFace ? info.withNeutralFace : info,
                                  actions: panelActions,
                                  loadMatrixThumbnail: thumbnailLoad,
                                  deskChat: panelActions.agentDesk == nil ? nil
                                      : AgentDeskChat(rows: store.snapshot.rows, media: mediaAccess),
                                  companyBot: botDM) {
                        infoPresented = false
                    }
                    .environment(\.appManageOnboard, { session, action in
                        guard infoPresented, let start = session.onboardingHandoff(for: action) else { return }
                        pendingPanelOnboarding = start
                        infoPresented = false
                    })
                    // No `.id` here: the panel closes on a room change
                    // (`panelScope`), and `.id` on a view whose body is a
                    // NavigationStack crashes on iOS 26 (M1 presentation fix).
                }
            }
            .onChange(of: panelScope) { old, new in
                // A panel never outlives its chat or its account.
                if !ChatPanelPolicy.staysOpen(from: old, to: new) {
                    pendingPanelOnboarding = nil
                    infoPresented = false
                    botProfilePresented = false
                    appBotPresenter.pageRequest = nil
                    chatMemorySheetPresented = false
                    chatMemoryConfirmation = nil
                }
            }
            // REQ-TEAMSPACE-BOT-PROFILE-HEADER-CLICK-01: the bot's profile card
            // (channels and threads; the DM opens its panel instead).
            .atumSheet(isPresented: $botProfilePresented, onDismiss: {
                guard CompanyBotChatPolicy.Scope.consumeMessage(&pendingBotMessage, current: botContext?.scope),
                      let open = botContext?.openDirectMessage else { return }
                Task { _ = await open() }
            }) {
                if let botContext {
                    CompanyBotProfileSheet(design: design, context: botContext, store: botContext.store,
                                           loadMatrixThumbnail: thumbnailLoad, message: {
                        pendingBotMessage = botContext.scope
                        botProfilePresented = false
                    }) {
                        botProfilePresented = false
                    }
                }
            }
            // Like the panel, the card never outlives its chat, account or company
            // (a thread has no panel scope, so it is watched here too).
            .onChange(of: botContext?.scope) { old, _ in
                pendingBotMessage = nil
                botProfilePresented = false
                if old != nil { infoPresented = false }
            }
            .onChange(of: eligibleChatMemory.map { ObjectIdentifier($0.controller) }) { _, _ in
                chatMemorySheetPresented = false
                chatMemoryConfirmation = nil
                chatMemorySendGuard.reset()
            }
            // REQ-APP-PAGE-UNIFIED-LAUNCH-01: a page opened from the chat is
            // the side panel's browser sheet (`ChatPanelHost.appPageSheet`):
            // presented at once on the app's look, with the `⋯` pages.
            .atumSheet(item: $appBotPresenter.pageRequest) { request in
                appPageSheet(request)
                    .onAppear { AtumDiagnostics.appPageOpened() }
                    .onDisappear { AtumDiagnostics.appPageClosed() }
            }
            .atumSheet(item: $appBotPresenter.continueRequest) { request in
                ContinueOnMacSheet(request: request, design: design) {
                    appBotPresenter.continueRequest = nil
                }
                .atumDesign(design)
            }
            .task(id: appBotComposerReadKey) {
                guard appBotComposerReadKey?.startsRead == true else { return }
                await loadAppBotComposerActions?()
            }
            // Invisible leaf watchers outside `ChatScreen.body` and `ChatComposer`
            // so streaming tokens/receipts never re-run the screen or composer.
            .background {
                ChatRowWatchers(store: store, appBotChatChips: appBotChatChips, search: search)
            }
    }

    private func chatEventWatchers<Content: View>(_ content: Content, covered: Bool) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                refreshToday()
            }
            .onAppear {
                appBotPresenter.openApp = onOpenAppBot
                appBotPresenter.beginSetup = onBeginAppBotSetup
                appBotPresenter.routePage = onOpenAppBotPage
                appBotPresenter.openTerms = onOpenAppBotTerms
                // "Reply in thread" only where the room has threads, and never in one.
                updateThreadAction()
            }
            // A group's thread reads attach after the chat opens (S4), and
            // leave with eligibility: the menu follows.
            .onChange(of: openThreads != nil) { _, _ in updateThreadAction() }
            // The room info (and so "this is Team Space") can resolve after the first frame.
            .onChange(of: info?.company != nil || conversationChat != nil) { _, _ in updateThreadAction() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { refreshToday() }
            }
            .onChange(of: covered, initial: true) { _, isCovered in
                onPresentationChanged(isCovered)
            }
            .onChange(of: dismissPresentationRequest) { _, _ in
                dismissPresentations()
            }
            .modifier(ChatLookSync(context: lookContext, model: lookModel,
                                   scope: store.ownUserID + "\u{1F}" + store.roomID))
            // REQ-WORK-CONSENT-UX-01: the fallback line's Allow, private assistant chat only.
            .environment(\.workConsentActions, workConsent)
            .onDisappear { onPresentationChanged(false) }
            .onAppear { links.openCompanyBoard = onOpenCompanyBoard }
            // Desktop's `role="status"`: an accepted Stop transition is read
            // once, and only while this chat is the one shown.
            .onAppear {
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
            .onDisappear { store.setTurnStopAnnouncement(nil) }
    }

    private func chatPresentationCovers<Content: View>(_ content: Content, theme: ChatTheme) -> some View {
        content
            .atumFullScreenCover(item: $links.presented) { page in
                if links.isAppChat {
                    // REL-B4: an app's links never reach its checkout.
                    AppContentBrowser(url: page.url, design: design) { links.presented = nil }
                        .ignoresSafeArea()
                } else {
                    SafariView(url: page.url).ignoresSafeArea()
                }
            }
            .atumFullScreenCover(item: $mediaPresenter.viewer) { request in
                MediaViewer(request: request, design: design, access: mediaAccess,
                            namespace: mediaNamespace) {
                    mediaPresenter.viewer = nil
                }
            }
            .quickLookPreview(Binding(
                get: { mediaPresenter.quickLookFile?.url },
                set: { if $0 == nil { mediaPresenter.quickLookFile = nil } }
            ))
            // REQ-COMPOSER-ATTACH-PASTE-FIX-01: the `+` menu's Photos and
            // Files present from the screen, each on its own anchor, never
            // from the composer inside `.safeAreaBar` (iOS 26 dropped them).
            .modifier(ChatMediaPickers(presenter: mediaPresenter, mediaComposer: store.mediaComposer,
                                       scope: attachmentCapability.scope))
            // REQ-APPLE-INTEGRATIONS-01 Wave 3: the Apple disclosure, confirm and picker sheets.
            .modifier(ApplePromptSheets(design: design, engine: appleEngine, presenter: applePresenter,
                                         roomID: store.roomID))
            // REQ-AGENT-INCOGNITO-01: memory status sheet and turn-on/off confirmations (all via `.atumSheet`).
            .modifier(ChatMemoryScreenHost(design: design, memory: eligibleChatMemory,
                                           sheetPresented: $chatMemorySheetPresented,
                                           confirmation: $chatMemoryConfirmation))
            .alert(theme.copy.text(.linkHeld), isPresented: $links.showsHeld) {
                Button(theme.copy.text(.dismiss), role: .cancel) {}
            }
            // Surface 4 is for accounts without a Mac: once one pairs, it is
            // retired for this account for good.
            .onChange(of: macPairingPresence, initial: true) { _, presence in
                guard presence == .paired else { return }
                let key = MacCompanionBridgeLatch.firstWinKey(accountID: store.ownUserID)
                if !isBridgeRetired(key) { retireBridge(key) }
            }
            .atumSheet(isPresented: $macCompanionSharePresented) {
                MacCompanionShareSheet(
                    subject: CompanionBridgeText.text(design, .shareSubject),
                    message: CompanionBridgeText.text(design, .shareMessage),
                    url: CompanionBridgePendingCopy.downloadURL
                ) { completed in
                    macCompanionSharePresented = false
                    if completed {
                        retireBridge(MacCompanionBridgeLatch.firstWinKey(accountID: store.ownUserID))
                    }
                }
                .presentationDetents([.medium, .large])
            }
    }

    private var showsProtonTopUpNotice: Bool {
        guard store.kind == .assistant, conversationChat?.banner == nil,
              let protonTopUp, let balance = protonTopUp.balance() else { return false }
        return ProtonTopUpPresentation.isOut(balance)
    }

    /// The Apple sources engine for this chat: assistant chats only, and only
    /// while `AppleSourcesFeatureFlag` is on (`AppRoot` installs it then).
    private var appleEngine: AppleSourcesEngine? {
        guard store.kind == .assistant, let appleSources, appleSources.isFeatureEnabled else { return nil }
        return appleSources
    }

    private var appleSheetCovers: Bool {
        // Only this room's prompt: another assistant's never shows here (Sol R1 P1 #3).
        ApplePromptSheetPolicy.covers(appleEngine.flatMap { applePresenter.prompt($0.prompts, room: store.roomID) },
                                      disclosurePromptID: applePresenter.disclosurePromptID)
    }

    private var workConsentOccupiesComposerSlot: Bool {
        guard workConsent != nil, let notice = store.workConsentNotice else { return false }
        return workConsentGoneEventID != notice.eventID
    }

    /// The composer's place: REL-B2's consent card in an unconsented
    /// assistant chat, a read-only banner, or the composer (with the top-up
    /// notice). Split out of `body` for the type checker.
    @ViewBuilder private func composerArea(covered: Bool) -> some View {
        if let allowAI = aiConsentGate {
            // REL-B2: nothing reaches the assistant until Allow.
            AIProviderConsentCard(design: design, placement: .chat, allow: allowAI)
        } else {
            // ST-5 (lane 4 W7): out of Protons, the same top-up as the Store.
            if store.kind == .assistant, conversationChat?.banner == nil {
                ProtonTopUpChatNotice(design: design)
            }
            // REQ-WORK-CONSENT-UX-01: the latest consent notice from this
            // chat's own assistant, as one calm card above the composer.
            if let workConsent, let notice = store.workConsentNotice {
                WorkConsentCard(design: design, notice: notice, actions: workConsent) { occupied in
                    if !occupied { workConsentGoneEventID = notice.eventID }
                }
                .id(notice.eventID)
            }
            // REQ-NF4B-COMPANION-BRIDGES-01: at most one card above the composer,
            // driven by actual visibility of top-up and Work consent cards.
            if !showsProtonTopUpNotice && !workConsentOccupiesComposerSlot {
                macCompanionBridge
            }
            // REQ-APPLE-INTEGRATIONS-01 Wave 3: the Apple consent card and its calm lines.
            if let appleEngine {
                ApplePromptCardSlot(design: design, engine: appleEngine, presenter: applePresenter,
                                    roomID: store.roomID)
            }
            // REQ-AGENT-CONTEXT-APPLE-GOOGLE-RELIABILITY-01 B-S2: assistant chats only.
            if store.kind == .assistant, !store.isClosed, let googleProposals,
               googleProposals.activeAccountID == store.ownUserID {
                GoogleProposalCardSlot(design: design, proposals: googleProposals, conversation: store)
                    .id(ObjectIdentifier(googleProposals))
                    .id(store.roomID)
            }
            if let banner = conversationChat?.banner {
                // Read-only is the platform's word: no composer, only the banner.
                ConversationReadOnlyBanner(text: banner, design: design)
            } else {
                if let memory = eligibleChatMemory {
                    ChatMemoryComposerBannerHost(
                        design: design,
                        store: store,
                        memory: memory,
                        sendGuard: chatMemorySendGuard
                    ) { callbackKey, resolution in
                        handleChatMemoryHoldResolution(callbackKey: callbackKey,
                                                       resolution: resolution,
                                                       memory: memory)
                    }
                }
                composer(modelVisible: !covered)
            }
        }
    }

    /// REQ-BOT-API-PHOTOS-ONLY-01: the one capability the `+`, the drop
    /// target and the paste handler read. A company conversation is closed;
    /// an app chat reads photos over the Bot API and text only otherwise,
    /// including before its app resolves (fail closed); every other chat
    /// takes photos and files.
    private var attachmentCapability: ChatAttachmentCapability {
        ChatAttachmentCapability.resolve(
            kind: store.kind, isConversation: conversationChat != nil,
            appTransport: appBot.map { $0.transportMode == .botAPI ? AppChatTransport.botAPI : .legacyTurn })
    }

    /// REQ-2026-12-06-04 Slice 2: whether a drop on this chat stages media,
    /// by the same room rules as the composer's `+` (`attachmentCapability`),
    /// never while editing, behind the consent card, under a sheet or the
    /// search bar, or while a voice note is being recorded.
    private func mediaDropTarget(covered: Bool, scheme: ColorScheme) -> ChatMediaDropTarget {
        let accepts = acceptsDroppedMedia(covered: covered)
        let scope = attachmentCapability.scope
        let store = store
        return ChatMediaDropTarget(accepts: accepts, scope: scope, design: design, scheme: scheme) { providers in
            store.mediaComposer.importItemProviders(providers, acceptsMedia: accepts, scope: scope)
        }
    }

    private func acceptsDroppedMedia(covered: Bool) -> Bool {
        MediaAttachmentIntakePolicy.canAcceptDroppedOrPastedMedia(
            attachmentsClosed: MediaAttachmentIntakePolicy.attachmentsClosed(
                kind: store.kind, scope: attachmentCapability.scope,
                isReadOnly: conversationChat?.banner != nil, isComposerHidden: search.isOpen),
            isEditing: store.editTarget != nil,
            aiConsentBlocked: aiConsentGate != nil,
            isCovered: covered,
            isVoiceNoteLedgeShown: mediaPresenter.voiceNoteLedgeShown)
    }

    /// REL-B2: the consent card's Allow, in any chat the host gates.
    private var aiConsentGate: (@MainActor () -> Void)? { aiConsentAllow }

    /// REQ-WORK-CONSENT-UX-01: Work consent actions only in the owner's own
    /// assistant chat (never a company room, the Chief of Staff room, a
    /// conversation or a thread). The
    /// timeline admits the notice by sender and room on its own side too.
    private var workConsent: WorkConsentActions? {
        guard store.admitsWorkConsent, info?.company == nil, conversationChat == nil, thread == nil
        else { return nil }
        return infoActions.assistantModels?.workConsent
    }

    /// Surfaces 3 and 4, only in the owner's own assistant chat (the Work
    /// consent fence) on a verified zero-Mac account: a Mac-action notice's
    /// card first, else the calm post-first-win card, each until Not now (or,
    /// for Surface 4, a hand-off or a Mac pairing).
    @ViewBuilder private var macCompanionBridge: some View {
        if macPairingPresence == .confirmedNone, store.admitsWorkConsent, info?.company == nil,
           conversationChat == nil, thread == nil {
            if let notice = store.macCompanionNotice,
               case let key = MacCompanionBridgeLatch.workActionKey(accountID: store.ownUserID,
                                                                     eventID: notice.eventID),
               !isBridgeRetired(key) {
                MacCompanionBridgeCard(design: design, surface: .workAction,
                                       dismiss: { retireBridge(key) })
                    .id(notice.eventID)
                    .motionTransition(.move(edge: .bottom).combined(with: .opacity))
            } else if case let key = MacCompanionBridgeLatch.firstWinKey(accountID: store.ownUserID),
                      FirstWinCompanionBridgePolicy.shows(allowed: true,
                                                          completedFirstReply: store.hasCompletedFirstAssistantReply,
                                                          retired: isBridgeRetired(key)) {
                MacCompanionBridgeCard(design: design, surface: .firstWin,
                                       dismiss: { retireBridge(key) },
                                       onShare: { macCompanionSharePresented = true },
                                       onHandedOff: { retireBridge(key) })
                    .motionTransition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    private func isBridgeRetired(_ key: String) -> Bool {
        retiredBridges.contains(key) || MacCompanionBridgeLatch().isRetired(key)
    }

    private func retireBridge(_ key: String) {
        MacCompanionBridgeLatch().retire(key)
        withMotion(.standard, reduceMotion: reduceMotion) { _ = retiredBridges.insert(key) }
    }

    /// The composer, split out of `body` so the type checker stays within its
    /// time limit (TS-6b's thread placeholder tipped the inline call over).
    private func composer(modelVisible: Bool) -> some View {
        let turnStop = store.kind == .assistant ? infoActions.assistantTurnStop : nil
        let memory = eligibleChatMemory
        return ChatComposer(store: store, design: design, haptics: haptics,
                            modelActions: infoActions.assistantModels,
                            modelDestinations: infoActions.assistantModelDestinations,
                            modelVisible: modelVisible,
                            modelPickerPresented: $composerModelPresented,
                            turnStopActions: turnStop,
                            placeholder: thread?.composerPlaceholder,
                            voiceNotes: thread == nil ? voiceNotes : nil,
                            interceptSend: {
                                guard let memory else { return false }
                                return interceptChatMemorySend(memory: memory)
                            })
    }

    /// Add people (a new conversation with the larger group; not on a read-only
    /// one) and Hide (the person's own view). No leave, delete or remove: who is in
    /// a conversation is the platform's.
    private func conversationMenu(_ conversation: ConversationChatPresentation) -> some View {
        let copy = ConversationCopy(design: design)
        return Menu {
            if conversation.canAddPeople {
                Button { addPeoplePresented = true } label: {
                    Label { Text(verbatim: copy.addPeople) } icon: {
                        Image(AtumVisualSystem(design: design).symbol(.users))
                    }
                }
                .accessibilityIdentifier("chat.conversation.addPeople")
            }
            if conversation.canHide {
                Button {
                    Task { await conversationActions.hide(conversation.companyID, conversation.conversationID) }
                } label: {
                    Label { Text(verbatim: copy.hide) } icon: { Image(AtumVisualSystem(design: design).symbol(.eyeOff)) }
                }
                .accessibilityIdentifier("chat.conversation.hide")
            }
        } label: {
            AtumVisualSystem(design: design).barIcon(.moreHorizontal)
        }
        .accessibilityLabel(copy.menu)
        .accessibilityIdentifier("chat.conversation.menu")
    }

    /// The panel's actions, with Report person from this chat's store (it
    /// knows the messages the person can be reported by) unless the host
    /// gave its own.
    private var panelActions: ChatInfoActions {
        var actions = infoActions
        actions.look = lookContext
        actions.chatMemory = showsChatMemoryControls ? eligibleChatMemory : nil
        if actions.reportPerson == nil {
            let store = store
            actions.reportPerson = { userID, reason in await store.reportPerson(userID, reason: reason) }
        }
        return actions
    }

    /// The assistant's face for its empty chat (desktop `--atum-avatar-lg`):
    /// the title capsule's own face, so Atum's logo, a photo or a mark
    /// look the same in both places.
    @ViewBuilder private func greetingFace(_ roomFace: ChatFace,
                                           thumbnailLoad: ((String, Int) async -> Data?)?) -> some View {
        if let botDM {
            CompanyBotLiveFace(context: botDM, store: botDM.store, size: 64, loadMatrixThumbnail: thumbnailLoad)
        } else if let info, !neutralRoomFace {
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

    /// The room's identity for the title capsule and the room's face: the
    /// room info once it resolves, else the roster seed for this very room
    /// (never another room's, never in a company conversation or a thread,
    /// which have their own headers). A company channel's title is drawn by
    /// its own branch before the capsule's.
    private var headerIdentity: ChatHeaderIdentity? {
        let base: ChatHeaderIdentity?
        if let info {
            base = ChatHeaderIdentity(info: info, privateBot: store.privateBot)
        } else if store.privateBot == nil, conversationChat == nil, thread == nil, let headerSeed, headerSeed.roomID == store.roomID {
            base = ChatHeaderIdentity(seed: headerSeed, kind: store.kind)
        } else {
            base = nil
        }
        return neutralRoomFace ? base?.withNeutralFace : base
    }

    /// W4-AH2: the room's look with the shared preview, when the chat has one.
    private var lookContext: ChatLookContext? {
        lookActions.map { ChatLookContext(actions: $0, model: lookModel) }
    }

    private var panelScope: ChatPanelPolicy.Scope? {
        info.map { ChatPanelPolicy.Scope(accountID: store.ownUserID, roomID: $0.roomID) }
    }

    /// Opens the side panel at its home. The composer's keyboard goes down
    /// first, so it never rides up with the sheet.
    private func openPanel() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        infoPresented = true
    }

    // MARK: REQ-TEAMSPACE-BOT-PROFILE-HEADER-CLICK-01 (the company bot)

    /// The company bot's context; never for an unverified bot-DM claim.
    private var botContext: CompanyBotChatContext? {
        neutralRoomFace ? nil : companyBot
    }

    /// The context when this chat is the bot's own private DM (with its panel).
    private var botDM: CompanyBotChatContext? {
        guard let botContext, botContext.isPrivateBotDM, thread == nil else { return nil }
        return botContext
    }

    /// The bot's face or name was tapped: its DM opens its own panel (the
    /// profile lives there); a channel or thread opens the profile card.
    private func openBotProfile() {
        guard botContext != nil else { return }
        if botDM != nil, info != nil {
            openPanel()
        } else {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            botProfilePresented = true
        }
    }

    /// Search is offered in every personal chat; a company channel or
    /// conversation has its own header (lane 2).
    static func offersSearch(info: ChatInfoPresentation?, conversation: ConversationChatPresentation?) -> Bool {
        info?.company == nil && conversation == nil
    }

    private func updateThreadAction() {
        presenter.openThread = thread == nil
            ? openThreads.map { open in { (rootID: String) -> Void in open(rootID) } } : nil
        // Team Space channel or conversation: Reply opens the thread (Mattermost mobile CRT).
        presenter.replyOpensThread = thread == nil && (info?.company != nil || conversationChat != nil)
    }

    private func openSearch() {
        presenter.actionsOverlay = nil
        search.open()
    }

    private func refreshToday() {
        let now = Calendar.current.startOfDay(for: Date())
        if now != today { today = now }
    }

    /// REQ-APP-PAGE-UNIFIED-LAUNCH-01: the same sheet, launch and look scope
    /// the side panel gives its pages, so the app's page base is the ground
    /// from the first frame while the signed launch mints.
    private func appPageSheet(_ request: AppBotPageRequest) -> some View {
        AppContentBrowser(
            design: design,
            launch: AppContentLaunch(
                routeID: request.routeID,
                pages: ChatPanelHost.launchPages(request.actions.current(false), locale: design.locale),
                accessibilityPrefix: "chat.app.page",
                mint: request.actions.launch,
                authority: request.actions.authority,
                withdrawn: request.actions.withdrawn,
                startParam: request.startParam
            ),
            isPresented: appBotPresenter.pageRequest?.id == request.id,
            close: { appBotPresenter.pageRequest = nil }
        )
        .presentationDetents([.large])
        // The panel's look scope (tone, accent, `\.lookPanelPage`) for the
        // target app, read for the window's appearance. The browser paints
        // the page base over the whole sheet, so the panel art behind it is
        // never materialized. The browser resolves its own route's declared
        // tone (v1.3), so the panel home's default is not applied here.
        .modifier(AppPanelLookScope(design: design, look: request.look(LookAppearance(scheme)),
                                    materialize: nil, appliesHome: false))
    }

    private func dismissPresentations() {
        pendingPanelOnboarding = nil
        pendingBotMessage = nil
        infoPresented = false
        botProfilePresented = false
        addPeoplePresented = false
        composerModelPresented = false
        agentScreenPresented = false
        chatMemorySheetPresented = false
        chatMemoryConfirmation = nil
        links.presented = nil
        links.showsHeld = false
        presenter.selectText = nil
        presenter.deleteRequest = nil
        presenter.failedSend = nil
        presenter.linkAfterSelectText = nil
        presenter.actionsOverlay = nil
        appBotPresenter.dismissAll()
        mediaPresenter.dismissAll()
    }

    // MARK: REQ-AGENT-INCOGNITO-01 (Chat memory)

    /// Personal assistant rooms only, bound strictly to `(accountID, canonicalRoomID)`.
    private var eligibleChatMemory: ChatMemoryScreenContext? {
        guard let chatMemory, !store.isClosed, chatMemory.isCurrent(),
              ChatMemoryShellPolicy.isPersonalAssistantRoom(
                  kind: store.kind,
                  admitsWorkConsent: store.admitsWorkConsent,
                  isCompanyRoom: info?.company != nil,
                  isConversationRoom: conversationChat != nil,
                  isTeamSpaceChat: teamSpaceChat,
                  isThread: thread != nil,
                  accountID: store.ownUserID,
                  roomID: store.roomID
              ),
              chatMemory.controller.accountID == store.ownUserID,
              chatMemory.controller.roomID == store.roomID,
              chatMemory.controller.isBound else {
            return nil
        }
        return chatMemory
    }

    /// Fail-closed visibility: hidden unless enforced `atum.chat-memory/1` is
    /// advertised for this room or a pause/toggle/replay is active.
    private var showsChatMemoryControls: Bool {
        guard let memory = eligibleChatMemory else { return false }
        return ChatMemoryShellPolicy.presentsControls(for: memory.controller.input)
    }

    private func openChatMemorySheet() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        chatMemorySheetPresented = true
    }

    private func beginChatMemoryConfirmation(excluded: Bool, memory: ChatMemoryScreenContext) {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        memory.controller.clearFeedback()
        if let confirmation = memory.controller.store.confirmation(for: memory.controller.key, excluded: excluded) {
            chatMemoryConfirmation = confirmation
        } else {
            chatMemorySheetPresented = true
        }
    }

    /// Captures the exact composer draft (text, reply/edit target, staged media)
    /// so a stale pre-send check or hold callback can never dispatch a changed draft.
    static func draftFingerprint(for store: LiveConversationStore) -> ChatMemoryDraftFingerprint {
        ChatMemoryDraftFingerprint(
            text: store.draft,
            replyTarget: store.replyTarget,
            editTarget: store.editTarget,
            attachmentIDs: store.mediaComposer.items.map(\.id)
        )
    }

    /// Gates protected text & media sends through `ChatMemoryStore.authorizeProtectedSend`.
    /// Returns `false` for unpaused / unenforced rooms so ordinary sends proceed
    /// untouched with zero extra network calls.
    private func interceptChatMemorySend(memory: ChatMemoryScreenContext) -> Bool {
        let controller = memory.controller
        guard eligibleChatMemory?.controller === controller else { return true }
        guard chatMemorySendGuard.shouldInterceptSend(store: controller.store, key: controller.key) else {
            return false
        }
        let key = controller.key
        let capturedDraft = Self.draftFingerprint(for: store)
        let conversationStore = store
        let sendGuard = chatMemorySendGuard
        let haptics = haptics
        let check = sendGuard.prepareProtectedSend(
            store: controller.store,
            key: key,
            draft: capturedDraft,
            currentKey: { [weak controller] in
                guard let controller, controller.isBound, memory.isCurrent(), !conversationStore.isClosed,
                      conversationStore.ownUserID == controller.accountID,
                      conversationStore.roomID == controller.roomID else {
                    return nil
                }
                return controller.key
            },
            currentDraft: { Self.draftFingerprint(for: conversationStore) }
        )
        Task { @MainActor in
            let action = await check()
            applyChatMemorySendAction(action, memory: memory, haptics: haptics)
        }
        return true
    }

    private func handleChatMemoryHoldResolution(callbackKey: ChatMemoryRoomKey,
                                                resolution: ChatMemoryHeldSend.Resolution,
                                                memory: ChatMemoryScreenContext) {
        let currentKey: ChatMemoryRoomKey? = eligibleChatMemory?.controller.key
        let currentDraft = Self.draftFingerprint(for: store)
        let action = chatMemorySendGuard.handleResolution(
            store: memory.controller.store,
            callbackKey: callbackKey,
            resolution: resolution,
            currentKey: currentKey,
            currentDraft: currentDraft
        )
        applyChatMemorySendAction(action, memory: memory, haptics: haptics)
    }

    private func applyChatMemorySendAction(_ action: ChatMemoryComposerSendGuard.Action,
                                           memory: ChatMemoryScreenContext,
                                           haptics: ChatHaptics) {
        switch action {
        case .dispatchProtectedSend, .dispatchOrdinarySend:
            guard eligibleChatMemory?.controller === memory.controller else { return }
            store.send(memoryGate: memory.controller.store.releaseStillCurrent(for: memory.controller.key))
            haptics.sent()
        case .openPauseConfirmation:
            beginChatMemoryConfirmation(excluded: true, memory: memory)
        case .openSignInAgain:
            memory.signInAgain()
        case .none:
            break
        }
    }

    /// B2, §3.3, U10: the empty state shows once the start of the room is
    /// reached: the assistant greeting in an assistant's chat, "No messages
    /// yet." elsewhere (HC-4, desktop `app.tsx` `Conversation`).
    static func isEmptyChat(rows: [ChatRow], pagination: PaginationState) -> Bool {
        guard !rows.contains(where: { $0.item.kind.isEventContent }) else { return false }
        return pagination == .idle(hitTimelineStart: true) || rows.contains { $0.item.kind == .timelineStart }
    }

    /// W4-AG2: the agent is typing or has a live working line (the synthetic
    /// typing footer), so the Screen's discovery follows the run (desktop `screenBusy`).
    static func agentWorking(_ rows: [ChatRow]) -> Bool {
        rows.contains { row in
            if case .typing = row.item.kind { return true }
            return false
        }
    }
}

/// The account list is the capability discovery surface. An absent room
/// must not trigger a second, speculative GET when the chat opens.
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

/// REQ-AGENT-INCOGNITO-01: leaf host for `ChatMemoryComposerStatusBanner` so
/// reading `store.draft` only runs while a pre-send check or held send is
/// active and never re-renders `ChatScreen.body` on ordinary keystrokes.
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
        .onChange(of: activeDraft) { _, current in
            guard let current else { return }
            sendGuard.sync(key: key, currentDraft: current)
        }
    }
}

/// The chat screen's watchers of the rows, out of its body and out of
/// `ChatComposer` (one concrete view, so the screen's long modifier chain stays
/// quick to type-check).
private struct ChatRowWatchers: View {
    let store: LiveConversationStore
    let appBotChatChips: AppBotChatChipsContext?
    let search: ChatSearchSession

    var body: some View {
        ZStack {
            if let appBotChatChips {
                AppBotChatChipsLifecycleHost(context: appBotChatChips, store: store)
            }
            ChatSearchRowsWatcher(store: store, search: search)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// HC-6: hands the open search the rows of a new timeline generation, as an
/// invisible leaf so the chat screen never tracks the snapshot.
private struct ChatSearchRowsWatcher: View {
    let store: LiveConversationStore
    let search: ChatSearchSession

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: store.snapshot.generation) { _, _ in
                search.rowsChanged(store.snapshot.rows)
            }
    }
}

/// Desktop parity for the empty Founder chat: raven, exact official account
/// mark, localized identity, and the owner's five-locale intro copy. It gives
/// way to the transcript as soon as any event content exists.
private struct FounderIntroCard: View {
    let presentation: FounderIntroPresentation
    let design: LiveDesign

    @Environment(\.colorScheme) private var scheme

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        VStack(spacing: 0) {
            FounderRavenAvatar(size: 56, fallbackName: presentation.name)
            HStack(spacing: 6) {
                Text(verbatim: presentation.name)
                    .font(.body.weight(.semibold))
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
/// The pill, from the transcript's mirror (never from the store's
/// per-frame follow state).
private struct JumpPillHost: View {
    let store: LiveConversationStore
    let chrome: ChatChrome

    var body: some View {
        JumpPillButton(pill: chrome.pill) { store.handle(.jumpTapped) }
    }
}
/// The first-run greeting's leaf: the only reader of `draftHasText` here, so
/// typing in an empty first-run chat re-renders this host (once, on the
/// empty ↔ text flip) and never `ChatScreen.body`.
private struct FirstRunGreetingHost: View {
    let design: LiveDesign
    let context: FirstRunContext
    let store: LiveConversationStore

    var body: some View {
        FirstRunGreetingView(design: design, context: context, draftHasText: store.draftHasText)
    }
}
/// R16 lane C: what the title capsule draws: the room info's identity, or,
/// before it resolves, the roster row's that opened the chat. Both carry the
/// same face sources, so the photo another surface decoded is on the first
/// frame and stays when the info arrives.
struct ChatHeaderIdentity {
    let roomID: String
    let title: String
    /// The one quiet line under the name, already normalized.
    let subtitle: String?
    let isAssistant: Bool
    let avatarKind: AtumAvatarKind
    var avatar: LiveProductAvatar?
    var matrixAvatarURI: String?
    var avatarSHA256: String?
    var avatarCandidates: [LiveProductRemoteArt]
    /// An app chat's seal; nil elsewhere.
    var appSeal: AppVerificationTier?
    var isApp: Bool
    var isFounder: Bool

    /// M1 (plan §3.1): neutral monogram face for an unverified bot-DM claim.
    var withNeutralFace: ChatHeaderIdentity {
        var copy = self
        copy.avatar = nil
        copy.matrixAvatarURI = nil
        copy.avatarSHA256 = nil
        copy.avatarCandidates = []
        copy.appSeal = nil
        copy.isApp = false
        copy.isFounder = false
        return copy
    }

    @MainActor init(info: ChatInfoPresentation, privateBot: CompanyBotIdentity? = nil) {
        roomID = info.roomID
        title = info.title
        subtitle = privateBot == nil ? ChatTitleCapsule.subtitle(info) : privateBot?.displayHandle
        isAssistant = privateBot != nil || info.kind == .assistant
        avatarKind = privateBot == nil ? info.avatarKind : .assistant
        avatar = info.avatar
        matrixAvatarURI = info.matrixAvatarURI
        avatarSHA256 = info.avatarSHA256
        avatarCandidates = info.avatarCandidates
        if case let .app(tier) = info.kind {
            isApp = true
            appSeal = tier
        } else {
            isApp = false
            appSeal = nil
        }
        isFounder = info.isFounder
    }

    init(seed: ChatHeaderSeed, kind: RoomKind) {
        roomID = seed.roomID
        title = seed.title
        subtitle = ChatTitleCapsule.oneLine(seed.subtitle)
        isAssistant = kind == .assistant
        avatarKind = seed.avatar == .eclipse ? .atum : ChatScreen.avatarKind(kind)
        avatar = seed.avatar
        matrixAvatarURI = seed.matrixAvatarURI
        avatarSHA256 = seed.avatarSHA256
        avatarCandidates = seed.avatarCandidates
        isApp = kind == .appBot
        appSeal = kind == .appBot ? seed.appVerification : nil
        isFounder = seed.isFounder
    }

    @MainActor var avatarSource: AtumAvatarSource {
        AtumAvatarSource(matrixURI: matrixAvatarURI, avatar: avatar, sha256: avatarSHA256,
                         declared: avatarCandidates)
    }
}

/// R16 lane C, lane B's input: the opened row's display identity, from the
/// same validated product row Home drew (`LiveProductRoom`). Display only: it
/// grants nothing, and the room info replaces it as soon as it resolves.
struct ChatHeaderSeed: Equatable {
    let roomID: String
    let title: String
    /// An assistant's title line or the Founder's line; nil for none.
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
        self.roomID = roomID
        self.title = title
        self.subtitle = subtitle
        self.avatar = avatar
        self.matrixAvatarURI = matrixAvatarURI
        self.avatarSHA256 = avatarSHA256
        self.avatarCandidates = avatarCandidates
        self.appVerification = appVerification
        self.isFounder = isFounder
    }

    /// The row the chat was opened from, with the same fields
    /// `chatInfoPresentation` later reads from it, so nothing changes when
    /// the info replaces the seed.
    init(room: LiveProductRoom, subtitle: String? = nil) {
        self.init(roomID: room.id, title: room.title, subtitle: subtitle, avatar: room.avatar,
                  matrixAvatarURI: room.matrixAvatarURL, avatarSHA256: room.avatarSHA256,
                  avatarCandidates: room.avatarCandidates,
                  appVerification: ChatInfoAppTier.presentation(room.appVerification),
                  isFounder: room.isFounder)
    }
}

/// R16 lane C, lane A's input: whether the room has a local timeline to show.
enum ChatTranscriptAvailability: Equatable, Sendable {
    /// No rows and the start not reached reads as waiting for the first rows.
    case automatic
    /// The room cannot be opened on this session: no loading mark.
    case unavailable
}

/// §3.3: the title capsule: avatar (32 pt) and name. From S2 it opens the
/// chat info sheet; while only the roster seed is known it draws the same
/// capsule and opens nothing yet.
struct ChatTitleCapsule: View {
    let header: ChatHeaderIdentity
    let design: LiveDesign
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?
    let onOpen: (() -> Void)?
    /// REQ-TEAMSPACE-BOT-PROFILE-HEADER-CLICK-01: the Team Space bot's private
    /// DM draws the bot's own face (its photo or the company's preset portrait).
    var companyBot: CompanyBotChatContext? = nil

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.assistantPlaces) private var places

    var body: some View {
        let subtitle = header.subtitle
        // Desktop `MatrixAgentTitlePlace` (`agent-home-control.tsx:970`): the
        // place icon right after an assistant's name; unknown draws nothing.
        let place = header.isAssistant ? places.place(header.roomID) : nil
        let placeLabel = place.map { AgentPlaceCopy.label($0, design: design) }
        Button(action: { onOpen?() }) {
            HStack(spacing: 8) {
                face
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 4) {
                        Text(verbatim: header.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        if header.isApp {
                            AppSeal(tier: header.appSeal, placement: .chatTitle)
                        } else if header.isFounder {
                            AppSeal(tier: .official, placement: .chatTitle, label: .officialAccount)
                        }
                        if let place {
                            AgentPlaceGlyph(place: place, design: design)
                        }
                    }
                    // HC-6 (desktop `data-matrix-agent-title`, the group
                    // header topic): one quiet line under the name. At the
                    // accessibility sizes the bar has no room for it; the
                    // panel and the large content viewer still show it.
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
        // The navigation bar caps its text size; a long press shows the name
        // large instead, as system bar titles do.
        .accessibilityShowsLargeContentViewer {
            Text(verbatim: [header.title, subtitle].compactMap { $0 }.joined(separator: "\n"))
        }
    }

    /// `ChatInfoAvatar`'s face, from either identity, keyed by the room ID
    /// so the seed's photo stays while the info replaces it.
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

    /// Desktop's header line under the name: an assistant's title (what it
    /// is for), the Founder's line, a group's topic. One line, never empty;
    /// people chats have none.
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
