import AtumChat
import AtumDesign
import AtumNativeAPI
import PhotosUI
import SwiftUI
import UIKit

struct ChatInfoMember: Identifiable, Equatable {
    let userID: String
    let name: String
    let matrixAvatarURI: String?
    let isAssistant: Bool
    let isCurrentUser: Bool
    /// A catalog app's bot (Moon, Andy): its face is a squircle, in a group too.
    var isApp = false

    var id: String { userID }

    /// Who they are, for Report (`ReportPolicy.mayReportPerson`).
    var reportMember: ReportPolicy.Member {
        if isApp { return .app }
        return isAssistant ? .assistant : .person
    }
}

/// Report person, asked from the panel or a Members row (HC-2).
struct ReportPersonRequest: Identifiable, Equatable {
    let userID: String
    var id: String { userID }
}

enum ChatInfoAppTier {
    static func presentation(_ value: LiveProductAppVerification?) -> AppVerificationTier? {
        switch value {
        case .official?: .official
        case .verified?: .verified
        case nil: nil
        }
    }
}

struct CompanyChatInfo: Equatable {
    let companyID: String
    let companyName: String
    let channelName: String
    let members: [CompanyMemberRow]
    let membersLoading: Bool
    let leavePending: Bool
    let notice: String
    /// The platform's member count for the channel (TS-9 capsule and details).
    var memberCount: Int? = nil
    /// The company's seeded default channel, whose purpose is the desktop's localized line.
    var isDefaultChannel = false
}

struct ChatInfoPresentation {
    enum Kind: Equatable {
        case assistant
        case app(AppVerificationTier?)
        case person
        case group(memberCount: Int)
    }

    let roomID: String
    let title: String
    let subtitle: String?
    let kind: Kind
    var avatar: LiveProductAvatar?
    var matrixAvatarURI: String?
    var avatarSHA256: String?
    var avatarCandidates: [LiveProductRemoteArt]
    let accent: Color?
    let isPinned: Bool
    let isMuted: Bool
    let roomIsEncrypted: Bool
    let pinLimitReached: Bool
    var members: [ChatInfoMember]

    /// M1 (plan §3.1): neutral monogram presentation for an unverified bot-DM claim.
    var isNeutralFace = false

    var withNeutralFace: ChatInfoPresentation {
        var copy = self
        copy.isNeutralFace = true
        copy.avatar = nil
        copy.matrixAvatarURI = nil
        copy.avatarSHA256 = nil
        copy.avatarCandidates = []
        copy.members = members.map { member in
            guard !member.isCurrentUser else { return member }
            return ChatInfoMember(userID: member.userID, name: member.name, matrixAvatarURI: nil,
                                  isAssistant: member.isAssistant, isCurrentUser: member.isCurrentUser,
                                  isApp: member.isApp)
        }
        return copy
    }
    let actionFailureToken: UInt64
    /// Present only while this chat is a company channel: the company roster
    /// replaces the Matrix member list and the leave path lives here.
    let company: CompanyChatInfo?
    /// The platform-named Founder's ordinary human chat. Only the exact
    /// account-marked room gets the filled official-account mark and handle.
    let isFounder: Bool
    let founderHandle: String?
    /// The account's default assistant. The card is the same one as any
    /// assistant's; the flag only selects the Atum face and the name rules.
    let isPrimaryAssistant: Bool
    /// The platform's bot-handle stem when `/agents` advertises one. The phone
    /// has no alias editor yet, so nil is an honest "not visible here".
    let botHandle: String?
    /// A group's `m.room.topic`, shown under its name.
    let topic: String?
    /// The room's `m.lowpriority` tag, and whether this chat offers the switch
    /// (`RosterProjection.offersLowPriority`).
    let isLowPriority: Bool
    let offersLowPriority: Bool

    init(roomID: String, title: String, subtitle: String? = nil, kind: Kind,
         avatar: LiveProductAvatar? = nil, matrixAvatarURI: String? = nil,
         avatarSHA256: String? = nil, avatarCandidates: [LiveProductRemoteArt] = [],
         accent: Color? = nil,
         isPinned: Bool = false, isMuted: Bool = false,
         roomIsEncrypted: Bool = false,
         pinLimitReached: Bool = false, members: [ChatInfoMember] = [],
         actionFailureToken: UInt64 = 0, company: CompanyChatInfo? = nil,
         isFounder: Bool = false, founderHandle: String? = nil,
         isPrimaryAssistant: Bool = false, botHandle: String? = nil,
         topic: String? = nil, isLowPriority: Bool = false, offersLowPriority: Bool = false) {
        self.topic = topic
        self.isLowPriority = isLowPriority
        self.offersLowPriority = offersLowPriority
        self.roomID = roomID
        self.title = title
        self.subtitle = subtitle
        self.kind = kind
        self.avatar = avatar
        self.matrixAvatarURI = matrixAvatarURI
        self.avatarSHA256 = avatarSHA256
        self.avatarCandidates = avatarCandidates
        self.accent = accent
        self.isPinned = isPinned
        self.isMuted = isMuted
        self.roomIsEncrypted = roomIsEncrypted
        self.pinLimitReached = pinLimitReached
        self.members = members
        self.actionFailureToken = actionFailureToken
        self.company = company
        self.isFounder = isFounder
        self.founderHandle = founderHandle
        self.isPrimaryAssistant = isPrimaryAssistant
        self.botHandle = botHandle
    }

    var avatarKind: AtumAvatarKind {
        if avatar == .eclipse { return .atum }
        return switch kind {
        case .assistant: .assistant
        case .app: .app
        case .person: .person
        case .group: .group
        }
    }

    func sortedMembers(locale: Locale) -> [ChatInfoMember] {
        members.sorted { left, right in
            if left.isCurrentUser != right.isCurrentUser { return left.isCurrentUser }
            let order = left.name.compare(right.name, options: [.caseInsensitive, .diacriticInsensitive],
                                          range: nil, locale: locale)
            if order != .orderedSame { return order == .orderedAscending }
            return left.userID < right.userID
        }
    }

    /// Which panel this chat gets (`ChatPanelPolicy`).
    var panelSurface: ChatPanelPolicy.Surface {
        if company != nil { return .teamSpace }
        return switch kind {
        case .assistant: .assistant
        case .app: .app
        case .person: .person
        case .group: .group
        }
    }

    var assistantAccessCopyKey: ChatCopyKey {
        roomIsEncrypted ? .infoAssistantAccessEncrypted : .infoAssistantAccessPlain
    }
}

struct ChatInfoActions {
    var setPinned: ((String, Bool) -> Void)?
    var setMuted: ((String, Bool) -> Void)?
    var deleteAppRoom: ((String) -> Void)?
    /// Leave company. No longer offered from a channel (lane 2 D6): on the 1.1
    /// wire desktop's channel menu has no exit; Leave company lives in the
    /// company menu. Kept for hosts that still pass it.
    var leaveCompany: ((String) -> Void)?
    var assistantDefinition: AssistantDefinitionActions?
    var assistantModels: AssistantModelActions?
    var assistantModelDestinations: AssistantModelDestinationActions?
    var assistantHome: AssistantHomeActions?
    var assistantAvatar: AssistantAvatarActions?
    var assistantPresentation: AssistantPresentationActions?
    var assistantRoutines: AssistantRoutineActions?
    /// The card's bot handle editor (AS-5); nil keeps the read-only line.
    var assistantHandles: AssistantHandleActions?
    /// "Delete {name}…" for a non-primary assistant (AS-4).
    var assistantRetire: AssistantRetireActions?
    /// After a confirmed retirement: the host leaves the chat.
    var onAssistantRetired: (() -> Void)?
    /// Opens the Store on the shelf the card's Skills row leads to
    /// (desktop's `openShelf`). Nil in hosts without a Store.
    var openStore: ((StoreSectionKind) -> Void)?
    /// "Delete chat" / "Leave group" (`ChatExitPolicy`), confirmed first.
    var exitRoom: ((String, ChatExitAction) -> Void)?
    /// Matrix ignore for a person in this chat's people.
    var setIgnored: ((String, Bool) async -> Bool)?
    /// Report person (user ID, optional reason), beside Block; true once
    /// sent. Nil hides Report (the chat screen supplies it from its store).
    var reportPerson: ((String, String?) async -> Bool)?
    /// The signed-in account is the Founder: the Founder chat is kept.
    var viewerIsFounder = false
    /// Matrix `m.lowpriority` for a person or group chat.
    var setLowPriority: ((String, Bool) -> Void)?
    /// The panel's facts that need a read of their own (the room's start, its
    /// people's power levels, the Team Spaces you share): read when the panel
    /// opens, never on the chat's own path. Nil where the host has none.
    var loadDetails: ((String) async -> ChatInfoDetails?)?
    /// Remove, ban or unban someone in a group (Matrix kick, ban, unban).
    var moderateMember: ((String, String, ChatMemberAction) async -> Bool)?
    /// Stop for my assistant's turn in progress (review C1). Nil in every
    /// host that cannot reach the platform's stop route, and then the
    /// composer offers no Stop at all (never a dead button).
    var assistantTurnStop: AssistantTurnStopActions?
    /// Opens the Shared section's photos, files and links; nil hides it.
    var sharedCollections: SharedCollectionsOpener?
    /// A company channel's own reads (intro facts, pinned messages; TS-9).
    var companyChannel: CompanyChannelActions?
    /// An app chat's declared pages (AS-11, `AppPanelPagesSection`); nil hides them.
    var appPanel: AppPanelActions?
    /// An app chat's standard Account and Settings sections (account-settings
    /// plan slice 1, `AppManageSections`); nil hides them.
    var appManage: AppManagePort?
    /// The agent's own page in its 1:1 chat (W4-E3, desktop #51); nil hides it.
    var agentDesk: AgentDeskActions?
    /// HC-7: Rename a person or group chat (desktop conversation menu).
    var rename: ChatRenameActions?
    /// S3: the room's Matrix notification mode. When set, the four-choice
    /// Notifications menu replaces the binary mute switch and tile.
    var notifications: ChatNotificationActions?
    /// Members' verified @handles, on the line under each name (desktop
    /// `MatrixMembers`). Nil shows none.
    var handles: PersonHandleLookup?
    /// Chat parity S4: an eligible group's three newest threads and All
    /// threads (M2); nil hides the section (DMs, assistants, apps, Notes).
    var groupThreads: GroupThreadsPanelActions? = nil
    /// Chat parity S5: a person or group chat's shared pinned messages; nil
    /// hides the row.
    var roomPins: RoomPinsPanelActions? = nil
    /// W4-AH2: the chat's background picker (desktop conversation menu's
    /// "Background"); nil hides the row.
    var look: ChatLookContext?
    /// REQ-AGENT-INCOGNITO-01: personal assistant room memory controls when
    /// `atum.chat-memory/1` is enforced; nil hides the section.
    var chatMemory: ChatMemoryScreenContext? = nil
    /// REQ-CONTACT-MANAGEMENT-01: "Personal contact" in a one-to-one Personal
    /// chat with a person (never an assistant, app, group or Team Space
    /// room). Nil hides the section.
    var personalContact: PersonalContactInfoActions? = nil
    /// W4 M3b: who may message the owner's own personal assistant (contact
    /// reach, access policy, blocks, outside visitors). Nil for every other
    /// chat (Team Space, people, apps) and while the route is off.
    var assistantReachability: AssistantReachabilityContext? = nil
}

/// REQ-AGENT-INCOGNITO-01: account- and room-bound controller shared across
/// `ChatScreen`, the memory settings sheet, and `ChatInfoSheet`.
@MainActor
struct ChatMemoryScreenContext {
    let controller: ChatMemoryRoomController
    let isCurrent: @MainActor () -> Bool
    let signInAgain: @MainActor () -> Void
}

/// S3 notification modes (`docs/ports/chat-parity-notifications.md`, UI contract).
/// `session` is nil until the Matrix session is ready and has synced once; the
/// row then shows disabled.
struct ChatNotificationActions {
    struct Session {
        /// The session's identity: the sheet's observation restarts when it changes.
        let id: ObjectIdentifier
        /// Delivers every changed snapshot on the main actor until cancelled.
        let observe: @MainActor (String, @MainActor (ChatNotificationSettings) -> Void) async throws -> Void
        let set: @MainActor (String, ChatNotificationChoice) async throws -> Void
        /// A quieter legacy Team Space channel level for an inherited room.
        let legacyLevel: @MainActor (String) async -> ChatNotificationMode?
    }

    var session: Session?
}

/// What the panel reads when it opens. Every field may be unknown; an unknown
/// one is left out of the panel, never guessed.
struct ChatInfoDetails: Equatable {
    struct Member: Equatable, Identifiable {
        let userID: String
        let name: String
        let matrixAvatarURI: String?
        let power: Int64
        let membership: ChatMemberModeration.Membership
        var id: String { userID }
    }

    /// When the chat began: its `m.room.create` event's time.
    var startedAt: Date?
    /// The Team Spaces whose rooms both of you are joined to, by name.
    var teamSpaces: [String] = []
    /// The account's ignore list (`m.ignored_user_list`).
    var ignoredUserIDs: Set<String> = []
    /// The room's power levels as they apply to you; nil leaves only Block.
    var moderation: ChatMemberModeration?
    /// Everyone the Members page lists with their power: joined, invited and banned.
    var members: [Member] = []
}

enum AssistantDefinitionLoadResult {
    case value(AgentDefinitionSnapshot)
    case failed
}

enum AssistantDefinitionSaveResult {
    case saved(AgentDefinitionSnapshot)
    case conflict(AgentDefinitionSnapshot?)
    case failed
}

struct AssistantDefinitionActions {
    let read: () async -> AssistantDefinitionLoadResult
    let save: (AgentDefinitionSnapshot, PortableAssistantDefinition) async -> AssistantDefinitionSaveResult
    /// The platform's own rename, fenced by the same revisions as the other
    /// definition writes. Nil where the host cannot rename.
    var rename: ((AgentDefinitionSnapshot, String) async -> AssistantRenameResult)?
}

enum AssistantRenameResult {
    case renamed(AgentDefinitionSnapshot)
    case refused(AssistantNameRefusal)
    case conflict(AgentDefinitionSnapshot?)
    case failed
}

typealias AssistantModelLoadResult = PhoneModelPickerReadResult<ManagedModelSnapshot>

enum AssistantModelSaveResult {
    case saved(ManagedModelSnapshot)
    case conflict(ManagedModelSnapshot?)
    case failed
}

struct AssistantModelActions {
    let matrixAccountID: String
    let read: () async -> AssistantModelLoadResult
    /// Effort-only changes supply the ready Work read whose revision must still match.
    let save: @MainActor (ManagedModelSnapshot, String, ManagedModelEffort, NativeID,
                          WorkModelSelectionSnapshot?, @escaping NativeDispatchGate) async -> AssistantModelSaveResult
    /// This room and assistant in the same account session as the read.
    var faceKey: ModelPickerPreferencesStore.AgentScope? = nil
    var isCurrent: NativeDispatchGate = { true }
    /// The owner's private assistant chat's Work consent card and the
    /// fallback line's Allow (REQ-WORK-CONSENT-UX-01). Nil: neither is drawn.
    var workConsent: WorkConsentActions? = nil
    /// The owner's Mac priority and Mac names, in their own private assistant
    /// chat only (REQ-MULTIMAC-T3-FAILOVER-01).
    var ownMacs: OwnMacAccess? = nil
}

typealias AssistantModelDestinationLoadResult = PhoneModelPickerReadResult<ManagedModelDestinationSnapshot>

enum AssistantModelDestinationSaveResult {
    case cancelled
    case saved(ManagedModelDestinationSnapshot)
    /// A conflict may carry the latest authoritative snapshot. Transport,
    /// old-provider and flag-off refusals carry nil; none is ever "saved".
    case refused(ManagedModelDestinationSnapshot?)
    /// A ChatGPT write whose consent no longer held when re-checked (a
    /// revision-conflict retry or a refusal): nothing was retried, and the
    /// picker returns to the training-off card with this fresh status.
    case consentRequired(ChatGPTTrainingStatus, latest: ManagedModelDestinationSnapshot?)
}

struct AssistantModelDestinationActions {
    let matrixAccountID: String
    let isCurrent: NativeDispatchGate
    let read: () async -> AssistantModelDestinationLoadResult
    let readOffer: () async -> AssistantModelLoadResult
    let save: @MainActor (ManagedModelDestinationSnapshot, ManagedModelDestinationID, String,
                          ManagedModelEffort?, NativeID) async -> AssistantModelDestinationSaveResult
    /// The cloud's subscription models (`PhoneModelPicker.swift`). Nil where the host has none.
    var subscriptions: AssistantSubscriptionActions?
    /// Binds the assistant's Work reads and writes to this owner's picker scope.
    var makeWorkSelection: (@MainActor () -> PhoneModelPickerWorkSelection?)?
    /// The same key as `AssistantModelActions.faceKey`.
    var faceKey: ModelPickerPreferencesStore.AgentScope? = nil
    /// Shared account-scoped model bootstrap store (Slice 3A). Nil in scripted hosts.
    var bootstrapStore: LiveModelBootstrapStore? = nil
    /// Agent principal for keying into `bootstrapStore`.
    var agentPrincipal: NativeID? = nil
    /// Optional per-load budget factory (default `nil` uses `PhoneModelPickerRead()`).
    var makeBootstrapBudget: (@MainActor () -> PhoneModelPickerRead)? = nil
}

enum AssistantAvatarSaveResult { case saved, failed }

struct AssistantAvatarActions {
    let save: (AgentAvatarImage?) async -> AssistantAvatarSaveResult
}

enum AssistantPresentationLoadResult {
    case value(AgentPresentationSnapshot)
    case failed
}

enum AssistantPresentationSaveResult {
    case saved(AgentPresentationSnapshot)
    case conflict(AgentPresentationSnapshot?)
    case failed
}

struct AssistantPresentationActions {
    let read: () async -> AssistantPresentationLoadResult
    let save: (AgentPresentationSnapshot, String?, AgentMark) async -> AssistantPresentationSaveResult
}

/// The panel's home page (`ChatPanelHost`): who the chat is with, the chat's
/// own settings, then its actions. Person and group chats follow the desktop's
/// conversation info panel; the assistant's home *is* its card; app and
/// Team Space chats keep their own sections.
struct ChatInfoHome: View {
    let design: LiveDesign
    let info: ChatInfoPresentation
    let actions: ChatInfoActions
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?
    var details: ChatInfoDetails?
    let close: () -> Void
    let open: (ChatPanelPolicy.Page) -> Void
    /// Reads the panel's details again after a change they show (Block).
    var reload: () -> Void = {}
    /// The panel's Shared scope owner (`ChatPanelHost`); nil hides the section.
    var sharedCollections: SharedCollectionsController? = nil
    /// REQ-TEAMSPACE-BOT-PROFILE-HEADER-CLICK-01: the open company's bot when
    /// this panel belongs to a verified Team Space chat (nil elsewhere).
    var companyBot: CompanyBotChatContext? = nil

    @Environment(\.lookPanelBase) private var panelBase
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var confirmation: SheetConfirmation?
    @State private var reporting: ReportPersonRequest?
    @State private var renameRequest: ChatRenameRequest?
    /// S3: the room's notification mode as the SDK last reported it.
    @State private var notificationState = ChatNotificationMenuState()
    @State private var notificationGeneration = UUID()

    private enum SheetConfirmation: Equatable {
        case deleteApp
        case exit(ChatExitAction)
        case ignore(userID: String, name: String)
    }

    /// What `ChatExitPolicy` calls this chat.
    private var exitRoom: ChatExitPolicy.Room {
        if info.company != nil { return .teamSpace }
        switch info.kind {
        case .assistant: return .assistant
        case .app: return .appBot
        case .person: return info.isFounder ? .founder : .person
        case .group: return .group
        }
    }

    private var exitAction: ChatExitAction? {
        guard actions.exitRoom != nil else { return nil }
        return ChatExitPolicy.action(for: exitRoom, viewerIsFounder: actions.viewerIsFounder)
    }

    private func mayIgnore(_ member: ChatInfoMember) -> Bool {
        actions.setIgnored != nil
            && ChatExitPolicy.mayIgnore(memberIsAssistant: member.isAssistant,
                                        memberIsSelf: member.isCurrentUser,
                                        in: exitRoom, viewerIsFounder: actions.viewerIsFounder)
    }

    /// A person chat's other person, when they may be ignored.
    private var ignorablePeer: ChatInfoMember? {
        guard exitRoom == .person || exitRoom == .founder else { return nil }
        return info.members.first { mayIgnore($0) }
    }

    /// A person chat's other person, when they may be reported (desktop
    /// `person-info-panel.tsx`: Report sits above Block). A group's people are
    /// reported from its Members page.
    private var reportablePeer: ChatInfoMember? {
        guard actions.reportPerson != nil, exitRoom == .person || exitRoom == .founder else { return nil }
        return info.members.first {
            ReportPolicy.mayReportPerson($0.reportMember, isSelf: $0.isCurrentUser, in: exitRoom,
                                         viewerIsFounder: actions.viewerIsFounder)
        }
    }

    /// A personal chat (a person or a group of people, not a Team Space room):
    /// the desktop's conversation info layout.
    private var isPersonal: Bool {
        guard info.company == nil, botDM == nil else { return false }
        switch info.kind {
        case .person, .group: return true
        case .assistant, .app: return false
        }
    }

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    private var kit: AtumKit { design.kit }
    private var ink: Color { atum.color(.ink, scheme: scheme) }

    /// The header's chat name. Explicit, as every other row's ink: on an app's
    /// look (`AppPanelLookScope`) the panel's scheme follows the ground's tone,
    /// but an uncoloured name in the List's UIKit cell draws the window's
    /// primary, near-white on a light ground in Dark Mode (r17 owner report).
    /// Desktop parity: `app-bots/panel.tsx` puts the whole panel in the
    /// ground's `ak-light`/`ak-dark`, so the name takes the ground's ink.
    static func titleInk(_ atum: AtumVisualSystem, scheme: ColorScheme) -> Color {
        atum.color(.ink, scheme: scheme)
    }

    /// The panel's grouped rows keep the panel's own cell colour on the sheet.
    private var rowBackground: Color { atum.color(.cell, scheme: scheme) }

    var body: some View {
        Group {
            if isAssistantInfo, botDM == nil {
                // The assistant's info sheet *is* the assistant card: one
                // screen, every field edited where it stands. No profile
                // summary and no "Edit assistant" step.
                assistantSection
            } else {
                // One system inset-grouped list, as Settings draws its pages
                // (UX polish P2, audit issue 6): section headers, footers and
                // row highlights are the system's, not hand-drawn cards.
                List {
                    headerSection
                    if let botDM {
                        companyBotSections(botDM)
                    } else if isPersonal {
                        personalSections
                    } else {
                        channelSections
                    }
                }
                .listStyle(.insetGrouped)
                .listSectionSpacing(.compact)
                // One side margin for the list's groups and the full-width
                // sections it hosts (`panelEmbeddedRow`), so their edges line up.
                .contentMargins(.horizontal, kit.space(.s4), for: .scrollContent)
                .scrollContentBackground(.hidden)
                .scrollDismissesKeyboard(.immediately)
            }
        }
        .background(atum.color(.ground, scheme: scheme).opacity(0.001))
        .phoneScreenName(panelTitle)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                ChatPanelCloseButton(design: design, close: close)
            }
        }
        // The bot's DM: read its profile again as the panel opens, so a rename
        // made elsewhere (Settings, another device, the server) lands in place.
        .task(id: botDM?.companyID) {
            guard let botDM else { return }
            await botDM.actions.refresh(companyID: botDM.companyID)
        }
        // W4 M3b: read the assistant's reach settings once the panel opens
        // (the entry stays hidden until an authoritative answer arrives).
        .task(id: assistantReachabilityKey) {
            guard let reach = assistantReachability else { return }
            await reach.prepare()
        }
        // On an app's ground the home's bar takes the ground's tone and ink.
        .modifier(AppPanelBarScope(design: design))
        .confirmationDialog(confirmationTitle, isPresented: isConfirming,
                            titleVisibility: .visible, presenting: confirmation) { confirmation in
            switch confirmation {
            case .deleteApp:
                Button(copy(.deleteChat), role: .destructive) {
                    actions.deleteAppRoom?(info.roomID)
                    close()
                }
            case let .exit(action):
                Button(exitTitle(action), role: .destructive) {
                    actions.exitRoom?(info.roomID, action)
                    close()
                }
            case let .ignore(userID, _):
                Button(design.text(Self.blockKey), role: .destructive) {
                    Task {
                        _ = await actions.setIgnored?(userID, true)
                        reload()
                    }
                }
            }
            Button(copy(.cancel), role: .cancel) {}
        } message: { confirmation in
            switch confirmation {
            case .deleteApp:
                Text(copy(.deleteBotChatBody, [.text(info.title)]))
            case let .exit(action):
                Text(design.text(action == .deleteChat ? "src.matrix.chat-copy.copies.deleteChatBody"
                                                       : "src.matrix.chat-copy.copies.leaveBody"))
            case .ignore:
                Text(design.text("src.matrix.chat-copy.copies.blockPersonBody"))
            }
        }
        .atumSheet(item: $reporting) { request in
            ReportSheet(design: design, subject: .person) { reason in
                await actions.reportPerson?(request.userID, reason) ?? false
            }
        }

        .task(id: notificationObservation) { await observeNotifications() }
        .sensoryFeedback(.error, trigger: notificationState.failedChoice) { _, new in new != nil }
        .sensoryFeedback(.error, trigger: info.actionFailureToken)
        .onChange(of: info.actionFailureToken) { old, new in
            guard old != new else { return }
            AccessibilityNotification.Announcement(copy(.errorGeneric)).post()
        }
    }

    /// The bar's title: "Conversation info" / "Group info" in a personal chat,
    /// as on the desktop; none elsewhere (the header names the chat).
    private var panelTitle: String {
        guard isPersonal else { return "" }
        if case .group = info.kind { return design.text(PersonInfoKey.groupInfo) }
        return design.text(PersonInfoKey.conversationInfo)
    }

    // MARK: Sections

    /// Who the chat is with, centred on the panel's ground above the groups
    /// (the Settings profile header pattern).
    private var headerSection: some View {
        Section {
            headerContent
                .frame(maxWidth: .infinity)
                .background {
                    if isAppInfo, let panelBase {
                        EllipticalGradient(colors: [panelBase, panelBase.opacity(0)],
                                           center: UnitPoint(x: 0.5, y: 0.75),
                                           startRadiusFraction: 0.12, endRadiusFraction: 0.5)
                    }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: kit.space(.s6), bottom: 0, trailing: kit.space(.s6)))
        }
    }

    /// Person and group chats: the desktop's conversation info panel order.
    @ViewBuilder private var personalSections: some View {
        if case let .group(memberCount) = info.kind {
            Section { membersRow(count: memberCount) }
                .listRowBackground(rowBackground)
        }
        if let groupThreads = actions.groupThreads {
            GroupThreadsInfoSection(design: design, actions: groupThreads, members: memberLookup,
                                    rowBackground: rowBackground, close: close)
        }
        if let roomPins = actions.roomPins {
            Section { RoomPinsInfoRow(design: design, live: roomPins.live) }
                .listRowBackground(rowBackground)
        }
        if let contact = personalContactPeer {
            PersonalContactChatInfoSection(design: design, peerUserID: contact.peerUserID,
                                           peerName: contact.name, actions: contact.contacts,
                                           rowBackground: rowBackground)
        }
        if case .person = info.kind, let spaces = details?.teamSpaces, !spaces.isEmpty {
            teamSpacesSection(spaces)
        }
        conversationSection
        if let sharedCollections, actions.sharedCollections != nil, SharedCollectionsSection.applies(to: info) {
            Section {
                SharedCollectionsSection(design: design, info: info, open: actions.sharedCollections,
                                         controller: sharedCollections, seeAll: { open(.shared($0)) })
                    .panelEmbeddedRow(bleed: kit.space(.s4))
            }
        }
        assistantAccessSection
        exitSection
    }

    /// The Team Space bot's private DM (`privateCos`): the bot's profile (the
    /// owner's way into its editor), then the conversation's own controls. No
    /// Report, Block or Delete: the company's bot is not a person here.
    @ViewBuilder private func companyBotSections(_ bot: CompanyBotChatContext) -> some View {
        CompanyBotChatProfileSection(design: design, context: bot, store: bot.store)
        conversationSection
        if let sharedCollections, actions.sharedCollections != nil, SharedCollectionsSection.applies(to: info) {
            Section {
                SharedCollectionsSection(design: design, info: info, open: actions.sharedCollections,
                                         controller: sharedCollections, seeAll: { open(.shared($0)) })
                    .panelEmbeddedRow(bleed: kit.space(.s4))
            }
        }
        assistantAccessSection
    }

    /// The header's identity: the bot's private DM is the bot (its face,
    /// canonical name, handle and company); every other chat keeps its own.
    @ViewBuilder private var headerContent: some View {
        if let botDM {
            CompanyBotIdentityHeader(design: design, context: botDM, store: botDM.store,
                                     loadMatrixThumbnail: loadMatrixThumbnail)
        } else {
            header
        }
    }

    /// The bot's DM context, only for its own private DM.
    private var botDM: CompanyBotChatContext? {
        companyBot?.isPrivateBotDM == true ? companyBot : nil
    }

    /// App and Team Space chats keep their own sections between the header
    /// and the chat's controls.
    @ViewBuilder private var channelSections: some View {
        if case .app = info.kind, let appPanel = actions.appPanel {
            Section {
                AppPanelPagesSection(design: design, appName: info.title, actions: appPanel,
                                     open: open, backToChat: close)
                    .panelEmbeddedRow(bleed: kit.space(.s4))
            }
        }
        if case .app = info.kind {
            AppManageSections(design: design, rowBackground: rowBackground)
        }
        Section {
            actionTiles
                .panelEmbeddedRow(bleed: kit.space(.s4))
        }
        if actions.look != nil {
            Section { ChatLookOptionsRow(design: design) }
                .listRowBackground(rowBackground)
        }
        assistantAccessSection
        if let company = info.company {
            Section {
                CompanyChannelInfoSection(design: design, info: info, company: company,
                                          startedAt: details?.startedAt,
                                          actions: actions.companyChannel,
                                          loadMatrixThumbnail: loadMatrixThumbnail)
                    .panelEmbeddedRow(bleed: kit.space(.s4))
            }
        }
        // Slice 2 (plan §6 order): About after the conversation controls, before Delete chat.
        if case .app = info.kind {
            AppManageAboutSection(design: design, appName: info.title, rowBackground: rowBackground)
            deleteSection
        }
        exitSection
    }

    // MARK: Personal chats (desktop)

    private var memberLookup: [String: ChatInfoMember] {
        Dictionary(info.members.map { ($0.userID, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The person a one-to-one Personal chat is with, when the host offers
    /// "Personal contact" and the panel agrees it is a person (not you, an
    /// assistant or an app's bot).
    private var personalContactPeer: (peerUserID: String, name: String, contacts: PersonalContactsActions)? {
        guard case .person = info.kind, info.company == nil, !info.isNeutralFace,
              let contact = actions.personalContact else { return nil }
        let member = info.members.first { $0.userID == contact.peerUserID }
        if let member, member.isAssistant || member.isApp || member.isCurrentUser { return nil }
        return (contact.peerUserID, member?.name ?? info.title, contact.contacts)
    }

    /// "N members" opens the group's Members page inside the panel.
    private func membersRow(count: Int) -> some View {
        NavigationLink(value: ChatPanelPolicy.Page.members) {
            HStack(spacing: kit.space(.s3)) {
                Image(atum.symbol(.users))
                Text(design.text(PersonInfoKey.members, arguments: [.number(Int64(count))]))
            }
            .foregroundStyle(ink)
        }
        .accessibilityIdentifier("info.members.open")
    }

    private func teamSpacesSection(_ spaces: [String]) -> some View {
        Section {
            ForEach(Array(spaces.enumerated()), id: \.offset) { _, name in
                HStack(spacing: kit.space(.s3)) {
                    Image(atum.symbol(.briefcase))
                    Text(verbatim: name)
                }
                .foregroundStyle(ink)
                // A container per row, so the name stays its own text.
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("info.team-spaces")
            }
        } header: {
            Text(verbatim: design.text(PersonInfoKey.teamSpaces))
        }
        .listRowBackground(rowBackground)
    }

    /// The conversation's own facts and switches: encryption, when it began,
    /// pin, mute and (for an ordinary chat) low priority.
    private var conversationSection: some View {
        Section {
            factRow(glyph: .shield,
                    text: design.text(info.roomIsEncrypted ? PersonInfoKey.encrypted : PersonInfoKey.notEncrypted),
                    id: "info.encryption")
            if let startedAt = details?.startedAt {
                factRow(glyph: .clock,
                        text: design.text(PersonInfoKey.started, arguments: [.text(startedDate(startedAt))]),
                        id: "info.started")
            }
            switchRow(glyph: info.isPinned ? .pinFilled : .pin, title: copy(.pin),
                      isOn: info.isPinned, isEnabled: info.isPinned || !info.pinLimitReached,
                      id: "info.pin") { actions.setPinned?(info.roomID, $0) }
            if actions.notifications != nil {
                notificationRow
            } else {
                switchRow(glyph: info.isMuted ? .bellOff : .bell, title: design.text(PersonInfoKey.muteNotifications),
                          isOn: info.isMuted, isEnabled: actions.setMuted != nil,
                          id: "info.mute") { actions.setMuted?(info.roomID, $0) }
            }
            if info.offersLowPriority, actions.setLowPriority != nil {
                switchRow(glyph: .chevronDown, title: design.text(PersonInfoKey.lowPriority),
                          isOn: info.isLowPriority, isEnabled: true,
                          id: "info.low-priority") { actions.setLowPriority?(info.roomID, $0) }
            }
            if let rename = actions.rename, !info.isFounder {
                renameRow(rename)
            }
            if actions.look != nil {
                ChatLookOptionsRow(design: design)
            }
        } header: {
            Text(verbatim: design.text(PersonInfoKey.conversation))
                .accessibilityIdentifier("info.conversation")
        } footer: {
            if !info.isPinned, info.pinLimitReached {
                Text(copy(.pinLimit))
            }
        }
        .listRowBackground(rowBackground)
    }

    /// HC-7: Rename (desktop conversation menu): your own name for the chat,
    /// or the group's name for everyone when you may name it.
    private func renameRow(_ rename: ChatRenameActions) -> some View {
        Button {
            let roomID = info.roomID
            Task {
                guard let request = await rename.request(roomID) else { return }
                renameRequest = request
            }
        } label: {
            HStack(spacing: kit.space(.s3)) {
                Image(atum.symbol(.pencil))
                Text(copy(.rename))
            }
            .foregroundStyle(ink)
        }
        .accessibilityIdentifier("info.rename")
        // On the row, so the panel's own dialogs (Block, Delete) keep their
        // presentation host to themselves.
        .chatRenameAlert($renameRequest, design: design) { request, name in
            await rename.save(request, name)
        }
    }

    private func factRow(glyph: AtumGlyph, text: String, id: String) -> some View {
        HStack(spacing: kit.space(.s3)) {
            Image(atum.symbol(glyph))
            Text(verbatim: text)
        }
        .foregroundStyle(ink)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(id)
    }

    private func switchRow(glyph: AtumGlyph, title: String, isOn: Bool, isEnabled: Bool,
                           id: String, set: @escaping (Bool) -> Void) -> some View {
        Toggle(isOn: Binding(get: { isOn }, set: { set($0) })) {
            HStack(spacing: kit.space(.s3)) {
                Image(atum.symbol(glyph))
                Text(verbatim: title)
            }
        }
        .tint(atum.color(.actionStrong, scheme: scheme))
        .foregroundStyle(ink)
        .disabled(!isEnabled)
        .accessibilityIdentifier(id)
    }

    private func startedDate(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .long, time: .omitted)
            .locale(Locale(identifier: design.locale)))
    }

    private var header: some View {
        VStack(spacing: kit.space(.s2)) {
            headerAvatar
            HStack(spacing: kit.space(.s2)) {
                Text(verbatim: info.title)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Self.titleInk(atum, scheme: scheme))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                if case let .app(verification) = info.kind {
                    AppSeal(tier: verification, placement: .chatTitle)
                } else if info.isFounder {
                    AppSeal(tier: .official, placement: .chatTitle, label: .officialAccount)
                }
            }
            if let subtitle = info.subtitle {
                // Over app artwork, use the same high-contrast ink as the title.
                Text(verbatim: subtitle)
                    .font(isAppInfo ? Font.subheadline.weight(.medium) : Font.subheadline)
                    .foregroundStyle(atum.color(isAppInfo ? .ink : .soft, scheme: scheme))
                    .multilineTextAlignment(.center)
            }
            if info.isFounder, let handle = info.founderHandle {
                Text(verbatim: "@" + handle)
                    .font(.footnote)
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .accessibilityIdentifier("chat.info.founder.handle")
            }
            if isPersonal, case .group = info.kind, let topic = info.topic, !topic.isEmpty {
                Text(verbatim: topic)
                    .font(.subheadline)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .accessibilityIdentifier("info.topic")
            }
            if let kindLine {
                Text(kindLine)
                    .font(.subheadline)
                    .foregroundStyle(atum.color(isAppInfo ? .ink : .soft, scheme: scheme))
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// A concentric rim separates an app icon from its declared artwork.
    @ViewBuilder private var headerAvatar: some View {
        let side: CGFloat = 72
        if isAppInfo {
            let rim = kit.space(.s1)
            let plate = RoundedRectangle(cornerRadius: side * AtumAppIconShape.cornerRatio + rim, style: .continuous)
            ChatInfoAvatar(info: info, size: side, loadMatrixThumbnail: loadMatrixThumbnail)
                .padding(rim)
                .background(rowBackground, in: plate)
                .atumKitElevation(.one, in: plate)
        } else {
            ChatInfoAvatar(info: info, size: side, loadMatrixThumbnail: loadMatrixThumbnail)
        }
    }

    /// Pin and Mute for app and Team Space chats: two tiles under the header
    /// (desktop's quick actions), side by side or stacked at accessibility sizes.
    @ViewBuilder private var actionTiles: some View {
        let tiles = Group {
            infoAction(isEnabled: info.isPinned || !info.pinLimitReached,
                       glyph: info.isPinned ? .pinOff : .pin,
                       label: info.isPinned ? .unpin : .pin,
                       id: "info.pin") {
                actions.setPinned?(info.roomID, !info.isPinned)
            }
            if actions.notifications != nil {
                notificationTile
            } else {
                infoAction(isEnabled: true,
                           glyph: info.isMuted ? .bell : .bellOff,
                           label: info.isMuted ? .unmute : .mute,
                           id: "info.mute") {
                    actions.setMuted?(info.roomID, !info.isMuted)
                }
            }
        }
        VStack(spacing: kit.space(.s2)) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: kit.space(.s3)) { tiles }
            } else {
                HStack(spacing: kit.space(.s3)) { tiles }
            }
            if !info.isPinned, info.pinLimitReached {
                Text(copy(.pinLimit))
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .multilineTextAlignment(.center)
            }
            if actions.notifications != nil, let line = notificationState.quietLine {
                notificationQuietLine(line)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, kit.space(.s4))
    }

    // MARK: Notifications (S3)

    /// The observation restarts for a new session or room (UI contract).
    private struct NotificationObservation: Equatable {
        let session: ObjectIdentifier?
        let roomID: String
        let isOffered: Bool
    }

    private var notificationObservation: NotificationObservation {
        NotificationObservation(session: actions.notifications?.session?.id, roomID: info.roomID,
                                isOffered: actions.notifications != nil && !isAssistantInfo)
    }

    /// Follows the room's mode until the sheet closes or the session changes.
    /// A sync from another client (desktop, Element X) updates the row in place.
    private func observeNotifications() async {
        notificationGeneration = UUID()
        let generation = notificationGeneration
        guard notificationObservation.isOffered, let session = actions.notifications?.session else {
            notificationState = ChatNotificationMenuState()
            return
        }
        notificationState = ChatNotificationMenuState(isAvailable: true)
        let roomID = info.roomID
        do {
            try await session.observe(roomID) { snapshot in
                guard notificationGeneration == generation, !Task.isCancelled else { return }
                notificationState.receive(snapshot)
                readLegacyLevel(session, roomID: roomID)
            }
        } catch {
            // The room or session is unavailable: the row stays, disabled.
        }
        guard !Task.isCancelled, notificationGeneration == generation else { return }
        notificationState.becomeUnavailable()
    }

    /// An inherited Team Space room can still be narrowed by a pre-parity channel level.
    private func readLegacyLevel(_ session: ChatNotificationActions.Session, roomID: String) {
        guard let snapshot = notificationState.settings, snapshot.isInherited else { return }
        let generation = notificationGeneration
        Task {
            let level = await session.legacyLevel(roomID)
            guard notificationGeneration == generation else { return }
            notificationState.receiveLegacyChannel(level, for: snapshot)
        }
    }

    /// Writes one choice. The confirmed snapshot stays on screen until sync
    /// reports the change; a failure leaves the same choice open to retry.
    private func chooseNotification(_ option: ChatNotificationMenuOption) {
        guard let session = actions.notifications?.session,
              let attempt = notificationState.begin(option) else { return }
        let roomID = info.roomID
        let generation = notificationGeneration
        Task {
            do {
                try await session.set(roomID, option.choice)
            } catch {
                guard notificationGeneration == generation else { return }
                notificationState.finish(attempt, succeeded: false)
                AccessibilityNotification.Announcement(notificationText(.failed)).post()
                return
            }
            guard notificationGeneration == generation else { return }
            notificationState.finish(attempt, succeeded: true)
            // Retiring a legacy level alone leaves the push rules as they were,
            // so no new snapshot arrives: read the level again.
            readLegacyLevel(session, roomID: roomID)
            try? await Task.sleep(for: .seconds(10))
            guard notificationGeneration == generation else { return }
            notificationState.stopWaiting(attempt)
        }
    }

    /// The export's value once pinned, else desktop #155's (PENDING-COPY).
    private func notificationText(_ key: ChatNotificationCopyKey) -> String {
        if design.copy.contains(key.rawValue) { return design.text(key.rawValue) }
        return ChatNotificationPendingCopy.text(key, locale: design.locale)
    }

    /// The desktop menu's four choices, each with its one-line hint; the
    /// current one is checked. Picking the checked one again retries a failure.
    @ViewBuilder private var notificationOptions: some View {
        ForEach(ChatNotificationMenuOption.allCases) { option in
            Toggle(isOn: Binding(get: { notificationState.selected == option },
                                 set: { _ in chooseNotification(option) })) {
                Text(verbatim: notificationText(option.title))
                if let hint = notificationState.hint(for: option) {
                    Text(verbatim: notificationText(hint))
                }
            }
            .accessibilityIdentifier("info.notifications." + option.rawValue)
        }
    }

    private var notificationGlyph: AtumGlyph {
        notificationState.displayedMode == .off ? .bellOff : .bell
    }

    private var notificationValue: String? {
        notificationState.value.map(notificationText)
    }

    /// Person and group chats: one row in the conversation group, with its
    /// value at the trailing edge and one quiet line under the title.
    private var notificationRow: some View {
        Menu { notificationOptions } label: {
            HStack(spacing: kit.space(.s3)) {
                Image(atum.symbol(notificationGlyph))
                VStack(alignment: .leading, spacing: kit.space(.s1)) {
                    Text(verbatim: notificationText(.notifications))
                    if let line = notificationState.quietLine {
                        notificationQuietLine(line)
                    }
                }
                Spacer(minLength: kit.space(.s2))
                if notificationState.isWorking || notificationState.isLoading {
                    ProgressView()
                } else if let value = notificationValue {
                    Text(verbatim: value)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                }
            }
            .foregroundStyle(ink)
            .contentShape(Rectangle())
        }
        .disabled(!notificationState.isEnabled)
        .accessibilityLabel(notificationText(.notifications))
        .accessibilityValue(notificationValue ?? "")
        .accessibilityHint(notificationState.quietLine.map(notificationText) ?? "")
        .accessibilityIdentifier("info.notifications")
    }

    /// App and Team Space chats: the second tile names the current mode and
    /// opens the same choices. Its quiet line sits under the tiles.
    private var notificationTile: some View {
        Menu { notificationOptions } label: {
            VStack(spacing: kit.space(.s2)) {
                Group {
                    if notificationState.isWorking || notificationState.isLoading {
                        ProgressView()
                    } else {
                        Image(atum.symbol(notificationGlyph))
                    }
                }
                .font(.title3)
                Text(verbatim: notificationValue ?? notificationText(.notifications))
                    .font(.footnote)
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(ink)
            .frame(maxWidth: .infinity, minHeight: 64)
            .background(rowBackground,
                        in: RoundedRectangle(cornerRadius: kit.phoneRadius(.sm), style: .continuous))
        }
        .disabled(!notificationState.isEnabled)
        .opacity(notificationState.isEnabled || notificationState.isWorking ? 1 : 0.4)
        .accessibilityLabel(notificationText(.notifications))
        .accessibilityValue(notificationValue ?? "")
        .accessibilityHint(notificationState.quietLine.map(notificationText) ?? "")
        .accessibilityIdentifier("info.notifications")
    }

    private func notificationQuietLine(_ key: ChatNotificationCopyKey) -> some View {
        Text(verbatim: notificationText(key))
            .font(.footnote)
            .foregroundStyle(atum.color(key == .failed ? .danger : .soft, scheme: scheme))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("info.notifications.line")
    }

    private func infoAction(isEnabled: Bool, glyph: AtumGlyph, label: ChatCopyKey,
                            id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: kit.space(.s2)) {
                Image(atum.symbol(glyph)).font(.title3)
                Text(copy(label)).font(.footnote)
            }
            .foregroundStyle(ink)
            .frame(maxWidth: .infinity, minHeight: 64)
            .background(rowBackground,
                        in: RoundedRectangle(cornerRadius: kit.phoneRadius(.sm), style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityIdentifier(id)
    }

    private var assistantAccessSection: some View {
        Section {
            VStack(alignment: .leading, spacing: kit.space(.s2)) {
                HStack(spacing: kit.space(.s3)) {
                    Image(atum.symbol(.keyRound))
                    Text(copy(.infoAssistantAccessTitle))
                        .font(.footnote.weight(.semibold))
                }
                .foregroundStyle(ink)

                Text(copy(info.assistantAccessCopyKey))
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, kit.space(.s1))
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("info.assistant-access")
        }
        .listRowBackground(rowBackground)
    }

    private var isAssistantInfo: Bool {
        if case .assistant = info.kind { return true }
        return false
    }

    private var isAppInfo: Bool {
        if case .app = info.kind { return true }
        return false
    }

    private var assistantSection: some View {
        AssistantCard(
            design: design,
            identity: AssistantCardIdentity(
                roomID: info.roomID,
                name: info.title,
                title: info.subtitle,
                botHandle: info.botHandle,
                isPrimary: info.isPrimaryAssistant,
                avatar: info.avatar,
                matrixAvatarURI: info.matrixAvatarURI,
                avatarSHA256: info.avatarSHA256,
                avatarCandidates: info.avatarCandidates
            ),
            entry: .chatInfo,
            definition: actions.assistantDefinition,
            models: actions.assistantModels,
            home: actions.assistantHome,
            modelDestinations: actions.assistantModelDestinations,
            avatar: actions.assistantAvatar,
            routines: actions.assistantRoutines,
            loadMatrixThumbnail: loadMatrixThumbnail,
            onMessage: { close() },
            onOpenStore: actions.openStore.map { openStore in { shelf in close(); openStore(shelf) } },
            handles: actions.assistantHandles,
            retire: actions.assistantRetire,
            onRetired: {
                close()
                actions.onAssistantRetired?()
            },
            chatOptions: hasAssistantChatOptions ? assistantChatOptions : nil
        )
    }

    private var showsAssistantChatMemory: Bool {
        guard info.company == nil, info.kind == .assistant, let memory = actions.chatMemory,
              memory.controller.roomID == info.roomID, memory.isCurrent(), memory.controller.isBound else {
            return false
        }
        return ChatMemoryShellPolicy.presentsControls(for: memory.controller.input)
    }

    private var hasAssistantChatOptions: Bool {
        showsAssistantChatMemory || actions.look != nil || assistantReachability != nil
    }

    /// The owner's own personal assistant only (never Team Space or an app).
    private var assistantReachability: AssistantReachabilityContext? {
        guard info.company == nil, info.kind == .assistant, let reach = actions.assistantReachability,
              reach.isCurrent() else { return nil }
        return reach
    }

    private var assistantReachabilityKey: String {
        assistantReachability.map { "\(info.roomID)|\($0.taskKey)" } ?? ""
    }

    @ViewBuilder private var assistantChatOptions: some View {
        if showsAssistantChatMemory, let memory = actions.chatMemory {
            Section {
                ChatMemoryDetailsSection(design: design, controller: memory.controller,
                                         signInAgain: memory.signInAgain)
                    .buttonStyle(.borderless)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
            }
        }
        if let reach = assistantReachability {
            // Observes the store itself: shows nothing until it may.
            AssistantReachabilityEntrySection(design: design, context: reach, rowBackground: rowBackground)
        }
        if actions.look != nil {
            Section { ChatLookOptionsRow(design: design) }
                .listRowBackground(rowBackground)
        }
    }


    private var isConfirming: Binding<Bool> {
        Binding(get: { confirmation != nil },
                set: { if !$0 { confirmation = nil } })
    }

    private var confirmationTitle: String {
        switch confirmation {
        case .deleteApp: copy(.deleteChatTitle)
        case let .exit(action):
            design.text(action == .deleteChat ? "src.matrix.chat-copy.copies.deleteChatTitle"
                                              : "src.matrix.chat-copy.copies.leaveTitle")
        case .ignore:
            design.text("src.matrix.chat-copy.copies.blockPersonTitle")
        case nil: ""
        }
    }

    /// Block and Unblock (Matrix `m.ignored_user_list`), with the desktop's words.
    static let blockKey = "src.matrix.chat-copy.copies.blockPerson"
    static let unblockKey = "src.matrix.chat-copy.copies.unblockPerson"

    private func exitTitle(_ action: ChatExitAction) -> String {
        design.text(action == .deleteChat ? "src.matrix.chat-copy.copies.deleteChat" : "desktop.dm.group.leave")
    }

    /// Report and Block the other person (person chats) and Delete chat /
    /// Leave group, in one quiet group at the end, as on the desktop. Block is
    /// undone in place.
    @ViewBuilder private var exitSection: some View {
        if reportablePeer != nil || ignorablePeer != nil || exitAction != nil {
            Section {
                if let peer = reportablePeer {
                    // PENDING-COPY:src.matrix.chat-copy.copies.reportPerson
                    actionRow(glyph: .alertCircle, title: ReportCopy.text(design, .reportPerson),
                              tone: .ink, id: "info.report") {
                        reporting = ReportPersonRequest(userID: peer.userID)
                    }
                }
                if let peer = ignorablePeer {
                    let blocked = details?.ignoredUserIDs.contains(peer.userID) == true
                    actionRow(glyph: .eyeOff, title: design.text(blocked ? Self.unblockKey : Self.blockKey),
                              tone: .ink, id: blocked ? "info.unblock" : "info.block") {
                        if blocked {
                            Task {
                                _ = await actions.setIgnored?(peer.userID, false)
                                reload()
                            }
                        } else {
                            confirmation = .ignore(userID: peer.userID, name: peer.name)
                        }
                    }
                }
                if let exitAction {
                    actionRow(glyph: exitAction == .deleteChat ? .trash : .logOut,
                              title: exitTitle(exitAction), tone: .danger,
                              id: "info.exit." + exitAction.rawValue) {
                        confirmation = .exit(exitAction)
                    }
                }
            }
            .listRowBackground(rowBackground)
        }
    }

    private func actionRow(glyph: AtumGlyph, title: String, tone: AtumColorRole, id: String,
                           action: @escaping () -> Void) -> some View {
        Button(role: tone == .danger ? .destructive : nil, action: action) {
            HStack(spacing: kit.space(.s3)) {
                Image(atum.symbol(glyph))
                Text(verbatim: title)
            }
            .foregroundStyle(atum.color(tone, scheme: scheme))
        }
        .accessibilityIdentifier(id)
    }

    private var deleteSection: some View {
        Section {
            Button(role: .destructive) { confirmation = .deleteApp } label: {
                HStack(spacing: kit.space(.s3)) {
                    Image(atum.symbol(.trash))
                    Text(copy(.deleteChat))
                }
                .foregroundStyle(atum.color(.danger, scheme: scheme))
            }
            .accessibilityIdentifier("info.delete")
        }
        .listRowBackground(rowBackground)
    }

    private var kindLine: String? {
        switch info.kind {
        case .assistant: copy(.infoKindAssistant)
        case let .app(verification?): copy(verification == .verified ? .partnerApp : .firstPartyApp)
        case .app(nil): nil
        case .person: nil
        case let .group(memberCount):
            // A personal group says its count on the Members row instead.
            isPersonal ? nil : copy(.infoMemberCount, [.number(Int64(memberCount))])
        }
    }

    private func copy(_ key: ChatCopyKey, _ arguments: [AtumCopy.Argument] = []) -> String {
        ChatCopy.text(design, key, arguments)
    }

}

enum AssistantAvatarPhoto {
    enum Failure: Error { case unreadable, tooLarge }

    /// Bakes orientation, crops a square and re-encodes without source
    /// metadata. The provider's hard boundary is 2 MiB; progressively smaller
    /// renders avoid uploading an image it will necessarily reject.
    @MainActor static func prepare(_ data: Data) throws -> AgentAvatarImage {
        guard !data.isEmpty, let source = UIImage(data: data) else { throw Failure.unreadable }
        return try prepare(source)
    }

    /// `crop` is the square someone framed (the account photo's crop screen),
    /// in the source's points; nil takes the centred square, as before.
    @MainActor static func prepare(_ source: UIImage, crop: CGRect? = nil) throws -> AgentAvatarImage {
        let width = source.size.width
        let height = source.size.height
        guard width > 0, height > 0 else { throw Failure.unreadable }
        let square: CGRect
        let wanted: CGFloat
        if let crop {
            let side = min(crop.width, crop.height)
            guard side.isFinite, side > 0, crop.minX.isFinite, crop.minY.isFinite else {
                throw Failure.unreadable
            }
            square = CGRect(x: crop.minX, y: crop.minY, width: side, height: side)
            wanted = side
        } else {
            let side = min(width, height)
            square = CGRect(x: (width - side) / 2, y: (height - side) / 2, width: side, height: side)
            wanted = max(width, height)
        }
        let first = max(64, min(1_024, Int(wanted.rounded(.up))))
        let sides = Array(Set([first, min(first, 768), min(first, 512)])).sorted(by: >)
        for side in sides {
            let size = CGFloat(side)
            let scale = size / square.width
            let draw = CGSize(width: width * scale, height: height * scale)
            let origin = CGPoint(x: -square.minX * scale, y: -square.minY * scale)
            let format = UIGraphicsImageRendererFormat()
            format.opaque = true
            format.scale = 1
            let rendered = UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format)
                .image { context in
                    UIColor.black.setFill()
                    context.cgContext.fill(CGRect(x: 0, y: 0, width: size, height: size))
                    source.draw(in: CGRect(origin: origin, size: draw))
                }
            for quality in [0.86, 0.72, 0.56] {
                guard let encoded = rendered.jpegData(compressionQuality: quality) else { continue }
                if encoded.count <= 2 * 1_024 * 1_024 {
                    return try AgentAvatarImage(type: .jpeg, data: encoded)
                }
            }
        }
        throw Failure.tooLarge
    }
}

struct ChatInfoAvatar: View {
    let info: ChatInfoPresentation
    let size: CGFloat
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?

    var body: some View {
        if info.isFounder {
            FounderRavenAvatar(size: size, fallbackName: info.title)
        } else {
            // Seeded from the memo: the Home row's photo is on the title's
            // first frame (before 25 Nov 2026 it started blank every time the
            // view was made, so the face blinked as the chat opened).
            AtumSourcedAvatar(kind: info.avatarKind, name: info.title, mark: info.avatar?.agentMark,
                              size: size, source: info.avatarSource, identity: info.roomID,
                              loadMatrixThumbnail: loadMatrixThumbnail)
        }
    }
}

extension ChatInfoPresentation {
    @MainActor var avatarSource: AtumAvatarSource {
        AtumAvatarSource(matrixURI: matrixAvatarURI, avatar: avatar, sha256: avatarSHA256,
                         declared: avatarCandidates)
    }
}

/// A member's face: circles for people and assistants, a squircle for an
/// app's bot (STYLE.md §5).
struct ChatInfoMemberAvatar: View {
    let member: ChatInfoMember
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?
    @State private var art: AtumAvatarArt?

    var body: some View {
        AtumAvatar(kind: .member(isApp: member.isApp, isAssistant: member.isAssistant),
                   name: member.name, art: art, size: 32)
            .task(id: member.matrixAvatarURI) {
                art = nil
                guard let uri = member.matrixAvatarURI, let loadMatrixThumbnail,
                      let data = await loadMatrixThumbnail(uri, AtumAvatar.thumbnailPixelSide(for: 32)),
                      !Task.isCancelled else { return }
                let loaded = await AtumAvatarArt.load(data: data, pixelSide: AtumAvatar.thumbnailPixelSide(for: 32))
                guard !Task.isCancelled else { return }
                art = loaded
            }
    }
}

/// The conversation info panel's words, exported from the desktop's
/// `person-info-copy.ts`.
enum PersonInfoKey {
    private static let prefix = "src.matrix.person-info-copy.copy."
    static let conversationInfo = prefix + "conversationInfo"
    static let groupInfo = prefix + "groupInfo"
    static let showInfo = prefix + "showInfo"
    static let closeInfo = prefix + "closeInfo"
    static let teamSpaces = prefix + "teamSpaces"
    static let conversation = prefix + "conversation"
    static let encrypted = prefix + "encrypted"
    static let notEncrypted = prefix + "notEncrypted"
    static let started = prefix + "started"
    static let members = prefix + "members"
    static let muteNotifications = prefix + "muteNotifications"
    static let lowPriority = prefix + "lowPriority"
    static let back = prefix + "back"
    static let loading = prefix + "loading"
    static let failed = prefix + "failed"
    static let tryAgain = prefix + "tryAgain"
}

extension View {
    /// A section another view draws in full (Shared, an app's pages, a Team
    /// Space channel's details) inside the panel's grouped list: no row
    /// background or insets, and widened by the list's side margin so its own
    /// 16 pt edges line up with the list's groups. Its buttons stay where they
    /// are drawn, so a tap never runs every button in the row.
    func panelEmbeddedRow(bleed: CGFloat) -> some View {
        buttonStyle(.borderless)
            .padding(.horizontal, -bleed)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
    }
}
