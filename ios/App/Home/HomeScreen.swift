import AtumChat
import AtumDesign
import AtumNativeAPI
import SwiftUI
import UIKit

enum HomeLoadState: Hashable {
    case loading
    case ready
    case empty
    case offline
    case error
}

/// A display-safe Home row. Matrix objects and catalog clients remain outside
/// this boundary; the live and scripted adapters both produce the same value.
struct HomeRow: Identifiable, Equatable {
    enum Kind: Equatable {
        case atum
        case assistant
        case app
        case person
        case group
        case invitation

        var avatarKind: AtumAvatarKind {
            switch self {
            case .atum: .atum
            case .assistant: .assistant
            case .app: .app
            case .person, .invitation: .person
            case .group: .group
            }
        }

        var roomKind: RoomKind {
            switch self {
            case .atum, .assistant: .assistant
            case .app: .appBot
            case .person, .invitation: .person
            case .group: .group
            }
        }

        var isAssistant: Bool { self == .atum || self == .assistant }
    }

    let id: String
    let roomID: String
    fileprivate(set) var kind: Kind
    fileprivate(set) var name: String
    var avatarURL: URL?
    var matrixAvatarURL: String?
    var avatarSHA256: String?
    var avatarCandidates: [LiveProductRemoteArt]
    /// A named assistant's coloured shape, drawn while it has no photo.
    var mark: AgentMark?
    var verification: AppVerificationTier?
    var preview: RowPreview.Display
    var latestEventAt: Date?
    /// The live newest event is a delivery notice; the preview is the last
    /// real message from the snapshot.
    var latestWasDeliveryNotice: Bool
    var badgeInput: Badge.Input
    var isPinned: Bool
    var isMuted: Bool
    var canOpen: Bool
    /// An active agent whose chat room has not reached this phone yet.
    var isWaitingForRoom: Bool
    /// A catalog app with no chat yet: tapping starts it, and no room action
    /// (unread, mute, pin) applies to a room that does not exist.
    var awaitsStart: Bool
    /// The exact account-marked Founder room. Only this row uses the local
    /// approved raven; every other person keeps the ordinary human avatar.
    var isFounder: Bool
    /// Live only. A nil value means the roster row is idle.
    var typing: RosterTypingState?
    var isWorking: Bool { kind.isAssistant && typing != nil }
    /// A group's joined-and-invited members, for Start chat's "N members"
    /// caption. Live only, like `isWorking`.
    var memberCount: Int?
    /// HC-7: the room's `m.lowpriority` tag, for the long-press toggle. Live
    /// rows only (a cached row reads false until the live list arrives).
    var isLowPriority = false
    var previewRoomID: String?
    var previewState: RosterPreview.State?
    var previewIdentity: RosterPreview.Identity?
    var localPreviewFallbackState: RosterPreview.State?
    var assistantID: String?
    var assistantPrincipal: String?
    var assistantMatrixUserID: String?
    /// A one-to-one chat's other member (never a room ID) and their bare,
    /// directory-verified handle. Live only, like `memberCount`.
    var partnerUserID: String?
    var handle: String?

    /// HC-7: Low priority, Rename and Block apply to ordinary person and
    /// group chats (desktop `lowPriorityEligible`, `personalChatActions`);
    /// the Founder chat is the app's.
    var isPersonalChat: Bool { (kind == .person || kind == .group) && !isFounder }

    init(id: String, roomID: String? = nil, kind: Kind, name: String,
         avatarURL: URL? = nil, matrixAvatarURL: String? = nil,
         avatarSHA256: String? = nil,
         avatarCandidates: [LiveProductRemoteArt] = [],
         mark: AgentMark? = nil,
         verification: AppVerificationTier? = nil,
         preview: RowPreview.Display? = nil, latestEventAt: Date? = nil,
         latestWasDeliveryNotice: Bool = false,
         badgeInput: Badge.Input = .init(), isPinned: Bool = false,
         isMuted: Bool = false, canOpen: Bool = true,
         isWaitingForRoom: Bool = false,
         awaitsStart: Bool = false, isFounder: Bool = false) {
        self.id = id
        self.roomID = roomID ?? id
        self.kind = kind
        self.name = name
        self.avatarURL = avatarURL
        self.matrixAvatarURL = matrixAvatarURL
        self.avatarSHA256 = avatarSHA256
        self.avatarCandidates = avatarCandidates
        self.mark = kind == .assistant ? mark : nil
        self.verification = verification
        self.preview = preview ?? RowPreview.Display(prefix: .none, value: .empty, sendState: .sent)
        self.latestEventAt = latestEventAt
        self.latestWasDeliveryNotice = latestWasDeliveryNotice
        // An agent row's routine background activity draws no quiet dot,
        // bold name, "new messages" label or Unread-filter match
        // (REQ-AGENT-GRAY-DOT-REMOVE-01); the kind decides, not each caller.
        var badgeInput = badgeInput
        badgeInput.isAgent = kind.isAssistant
        self.badgeInput = badgeInput
        self.isPinned = isPinned
        self.isMuted = isMuted
        self.canOpen = canOpen
        self.isWaitingForRoom = isWaitingForRoom
        self.awaitsStart = awaitsStart
        self.isFounder = isFounder
    }

    var badge: Badge { Badge.mark(for: badgeInput) }
    var isInvitation: Bool { kind == .invitation }

    func showsRosterTime(searching: Bool = false) -> Bool {
        let showsHandle = kind == .person && !isFounder
            && PersonHandleText.chatRow(handle, name: name, hasMessages: preview.value != .empty,
                                        searching: searching) != nil
        return RowTime.showsRosterTime(latestEventAt: latestEventAt, preview: preview.value,
                                       showsHandle: showsHandle, isWaitingForRoom: isWaitingForRoom,
                                       awaitsStart: awaitsStart)
    }

    /// Applies the session's live-only facts to rows that may have come from
    /// the cached chat list (HC-3, HC-5).
    static func applyingLive(_ rows: [HomeRow], typingByRoom: [String: RosterTypingState] = [:],
                             memberCounts: [String: Int],
                             partners: [String: String] = [:],
                             handle: (String) -> String? = { _ in nil }) -> [HomeRow] {
        return rows.map { row in
            var row = row
            row.typing = row.canOpen && !row.isInvitation && !row.isWaitingForRoom && !row.awaitsStart
                ? typingByRoom[row.roomID] : nil
            if row.kind == .group { row.memberCount = memberCounts[row.roomID] }
            // The Founder's row carries the app's own identity line instead.
            if row.kind == .person, !row.isFounder, let partner = partners[row.roomID] {
                row.partnerUserID = partner
                row.handle = handle(partner)
            }
            return row
        }
    }
    /// Desktop `MainAgentBadge`: Start chat stars the main assistant only.
    var showsMainAssistantBadge: Bool { kind == .atum }

    /// What `ChatExitPolicy` calls this row.
    var exitRoom: ChatExitPolicy.Room {
        switch kind {
        case .atum, .assistant: .assistant
        case .app: .appBot
        case .person: isFounder ? .founder : .person
        case .group: .group
        case .invitation: .invitation
        }
    }

    /// The Founder's local draft: a row that presents an empty chat and makes the room only
    /// when the first message is sent. It is never a room destination.
    var isFounderDraft: Bool { roomID == MobileFounderPolicy.draftRowID }

    init(snapshot row: ChatListSnapshot.Room) {
        let kind: Kind = switch row.kind {
        case .atum: .atum
        case .assistant: .assistant
        case .app: .app
        case .person: .person
        case .group: .group
        case .invitation: .invitation
        }
        let verification: AppVerificationTier? = switch row.verification {
        case .official: .official
        case .verified: .verified
        case nil: nil
        }
        self.init(
            id: row.id, roomID: row.roomID, kind: kind, name: row.name,
            avatarURL: row.avatarURL.flatMap(URL.init(string:)),
            matrixAvatarURL: row.matrixAvatarURL,
            avatarSHA256: row.avatarSHA256,
            avatarCandidates: row.avatarCandidates.compactMap { candidate in
                URL(string: candidate.url).map {
                    LiveProductRemoteArt(url: $0, sha256: candidate.sha256)
                }
            },
            mark: row.mark.flatMap { value in
                guard let shape = AgentMarkShape(rawValue: value.shape),
                      let color = AgentMarkColor(rawValue: value.color) else { return nil }
                return AgentMark(shape: shape, color: color)
            },
            verification: verification,
            preview: row.preview,
            latestEventAt: row.latestEventAt,
            latestWasDeliveryNotice: row.latestWasDeliveryNotice,
            badgeInput: Badge.Input(highlights: row.highlightCount,
                                    notifications: row.notificationCount,
                                    hasUnreadActivity: row.unreadCount > 0,
                                    isMarkedUnread: row.isMarkedUnread,
                                    isMuted: row.isMuted),
            isPinned: row.isPinned, isMuted: row.isMuted, canOpen: row.canOpen,
            isWaitingForRoom: row.isWaitingForRoom,
            awaitsStart: row.awaitsStart, isFounder: row.isFounder
        )
        previewRoomID = row.previewRoomID
        previewState = row.previewState
        previewIdentity = row.previewIdentity
        assistantID = row.assistantID
        assistantPrincipal = row.assistantPrincipal
        assistantMatrixUserID = row.assistantMatrixUserID
    }

    /// The exact state a cold launch paints. Only already-displayable fields
    /// are stored; no SDK object, token or per-account secret.
    var snapshotRow: ChatListSnapshot.Room {
        let kind: ChatListSnapshot.Kind = switch kind {
        case .atum: .atum
        case .assistant: .assistant
        case .app: .app
        case .person: .person
        case .group: .group
        case .invitation: .invitation
        }
        let verification: ChatListSnapshot.Verification? = switch verification {
        case .official: .official
        case .verified: .verified
        case nil: nil
        }
        var snapshot = ChatListSnapshot.Room(
            id: id, roomID: roomID, kind: kind, name: name,
            verification: verification,
            avatarURL: avatarURL?.absoluteString,
            matrixAvatarURL: matrixAvatarURL,
            avatarSHA256: avatarSHA256,
            avatarCandidates: avatarCandidates.map {
                .init(url: $0.url.absoluteString, sha256: $0.sha256)
            },
            mark: mark.map { .init(shape: $0.shape.rawValue, color: $0.color.rawValue) },
            // A send that was still local when the list settled is not a
            // durable state; never resurrect "sending"/"not sent" on launch.
            preview: RowPreview.Display(prefix: preview.prefix, value: preview.value,
                                        sendState: .sent),
            latestEventAt: latestEventAt,
            latestWasDeliveryNotice: latestWasDeliveryNotice,
            previewRoomID: previewRoomID, previewState: previewState, previewIdentity: previewIdentity,
            unreadCount: badgeInput.hasUnreadActivity ? max(1, badgeInput.notifications) : 0,
            notificationCount: badgeInput.notifications,
            highlightCount: badgeInput.highlights,
            isMarkedUnread: badgeInput.isMarkedUnread,
            isPinned: isPinned, isMuted: isMuted, canOpen: canOpen,
            isWaitingForRoom: isWaitingForRoom,
            awaitsStart: awaitsStart, isFounder: isFounder,
            assistantPrincipal: assistantPrincipal, assistantMatrixUserID: assistantMatrixUserID
        )
        snapshot.assistantID = assistantID
        if let localPreviewFallbackState {
            snapshot.discardPreview()
            snapshot.previewState = localPreviewFallbackState
        }
        return snapshot
    }
    var canDeleteAppRoom: Bool { kind == .app && !roomID.hasPrefix("app:") }

    /// The row knows it has a face to show, even before its bytes arrive.
    /// Those rows get a neutral tile, never their initial.
    var hasAvatarSource: Bool {
        isFounder || avatarURL != nil || matrixAvatarURL != nil || !avatarCandidates.isEmpty
    }

    init(product room: LiveProductRoom, locale: Locale) {
        let kind: Kind
        if room.isInvitation {
            kind = .invitation
        } else {
            switch room.kind {
            case .agent:
                if room.isAppBotRoom || room.id.hasPrefix("app:") { kind = .app }
                else if room.assistant?.isDefault == true { kind = .atum }
                else { kind = .assistant }
            case .people: kind = .person
            case .group: kind = .group
            }
        }
        let preview = RowPreview.display(
            for: RowPreview.Event(content: room.previewContent, isOwn: room.latestIsOwn,
                                  senderName: room.latestSenderName, roomKind: kind.roomKind,
                                  isInvitation: room.isInvitation,
                                  sendState: room.latestSendState),
            locale: locale
        )
        let avatarURL: URL? = switch room.avatar {
        case let .photo(url, _): url
        case .eclipse, .mark, .symbol, .monogram, .none: nil
        }
        let verification: AppVerificationTier? = switch room.appVerification {
        case .official: .official
        case .verified: .verified
        case nil: nil
        }
        self.init(
            id: room.id, kind: kind, name: room.title, avatarURL: avatarURL,
            matrixAvatarURL: room.matrixAvatarURL,
            avatarSHA256: room.avatarSHA256,
            avatarCandidates: room.avatarCandidates,
            mark: room.avatar?.agentMark,
            verification: verification,
            preview: preview, latestEventAt: room.latestEventAt,
            latestWasDeliveryNotice: room.latestWasDeliveryNotice,
            badgeInput: Badge.Input(highlights: room.highlightCount,
                                    notifications: room.notificationCount,
                                    hasUnreadActivity: room.unreadCount > 0,
                                    isMarkedUnread: room.isMarkedUnread,
                                    isMuted: room.isMuted),
            isPinned: room.isPinned, isMuted: room.isMuted, canOpen: room.canOpen,
            isWaitingForRoom: room.isAwaitingRoom,
            awaitsStart: room.awaitsStart, isFounder: room.isFounder
        )
        previewRoomID = room.previewRoomID
        assistantID = room.assistant?.id
        previewState = room.previewState
        previewIdentity = room.previewIdentity
        localPreviewFallbackState = room.localPreviewFallbackState
        isLowPriority = room.isLowPriority
    }

}

extension ChatListSnapshot {
    /// Keep live-only Home fields on current rows while applying the same
    /// assistant retention policy as the saved projection.
    static func retainingAuthoritativeRows(in live: [HomeRow], cachedRows cached: [Room]) -> [HomeRow] {
        guard !cached.isEmpty else { return live }
        let displayed = authoritative(cached: cached, live: live.map(\.snapshotRow))
        let liveByID = Dictionary(live.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return displayed.map { saved in
            guard var row = liveByID[saved.id], row.roomID == saved.roomID else {
                return HomeRow(snapshot: saved)
            }
            if saved.isAssistantConversation, !row.kind.isAssistant {
                let assistant = HomeRow(snapshot: saved)
                row.kind = assistant.kind
                row.name = assistant.name
                row.avatarURL = assistant.avatarURL
                row.mark = assistant.mark
                row.assistantID = assistant.assistantID
                row.assistantPrincipal = assistant.assistantPrincipal
                row.assistantMatrixUserID = assistant.assistantMatrixUserID
            }
            // A local echo is visible but deliberately absent from the
            // durable snapshot. Let its live rendering stand.
            if row.localPreviewFallbackState == nil, row.preview.sendState == .sent,
               row.previewState == .unresolved || row.preview.value == .empty {
                row.preview = saved.preview
                row.latestEventAt = saved.latestEventAt
                row.previewState = saved.previewState
                row.previewIdentity = saved.previewIdentity
            }
            return row
        }
    }
}

struct HomePresentation: Equatable {
    var state: HomeLoadState
    var rows: [HomeRow] {
        didSet {
            roomIDsSignature = HomeRosterOrderSignature(rows, id: \.roomID)
            appIconCount = Self.computeAppIconCount(rows: rows, companyAppIconRows: companyAppIconRows)
        }
    }
    var showsNotificationPrompt: Bool
    var showsDomainReauthentication: Bool
    var domainReauthenticationBusy: Bool
    var actionFailureToken: UInt64
    var pinnedRoomCount: Int
    /// Company channels' share of the app-icon count (Team Space mentions),
    /// by the same rule as the rows.
    var companyAppIconRows: [Badge.AppIconRow] {
        didSet {
            appIconCount = Self.computeAppIconCount(rows: rows, companyAppIconRows: companyAppIconRows)
        }
    }
    /// Precomputed order-sensitive signature of `rows.map(\.roomID)` so
    /// `HomeScreen.body` never allocates a `[String]` per body evaluation.
    private(set) var roomIDsSignature: HomeRosterOrderSignature
    /// Precomputed foreground app-icon count: Home's rows plus company channels.
    private(set) var appIconCount: Int
    /// Chat parity S15: replaced rooms whose joined, confirming replacement
    /// is also listed. The list leaves them out; search still finds them,
    /// so the earlier history stays reachable (desktop #160).
    var hiddenUpgradePredecessors: Set<String> = []
    /// R16 lane C: where `rows` came from. Lane B sets `.cached` while the
    /// rows are the account's disk snapshot (or lane A's initial cached room
    /// list), `.live` once a live publication replaced them.
    var rowsProvenance: HomeRowsProvenance = .live

    init(state: HomeLoadState, rows: [HomeRow] = [],
         showsNotificationPrompt: Bool = false,
         showsDomainReauthentication: Bool = false,
         domainReauthenticationBusy: Bool = false,
         actionFailureToken: UInt64 = 0, pinnedRoomCount: Int? = nil,
         companyAppIconRows: [Badge.AppIconRow] = []) {
        self.state = state
        self.companyAppIconRows = companyAppIconRows
        self.rows = rows
        self.showsNotificationPrompt = showsNotificationPrompt
        self.showsDomainReauthentication = showsDomainReauthentication
        self.domainReauthenticationBusy = domainReauthenticationBusy
        self.actionFailureToken = actionFailureToken
        self.pinnedRoomCount = pinnedRoomCount ?? rows.filter(\.isPinned).count
        self.roomIDsSignature = HomeRosterOrderSignature(rows, id: \.roomID)
        self.appIconCount = Self.computeAppIconCount(rows: rows, companyAppIconRows: companyAppIconRows)
    }

    private static func computeAppIconCount(rows: [HomeRow], companyAppIconRows: [Badge.AppIconRow]) -> Int {
        Badge.appIconCount(rows.map { row in
            Badge.AppIconRow(input: row.badgeInput, isListed: true,
                             isJoined: !row.isInvitation, isHidden: false)
        } + companyAppIconRows)
    }
}

/// The roster's rows in their three blocks (S3), from one pass over the rows.
struct HomeRosterSections: Equatable {
    /// Every listed row's ID, in order: what the list animates.
    let ids: [String]
    let assistants: [HomeRow]
    /// Active chats only; invitations live in the Requests inbox above them
    /// (Element X's separate invites). `RosterProjection` keeps the live
    /// order apart too; this split also covers cached first-paint rows.
    let chats: [HomeRow]
    let requests: [HomeRow]

    init(rows: [HomeRow], hiding hidden: Set<String> = []) {
        var ids = [String](), assistants = [HomeRow](), chats = [HomeRow](), requests = [HomeRow]()
        ids.reserveCapacity(rows.count)
        for row in rows where hidden.isEmpty || !hidden.contains(row.roomID) {
            ids.append(row.id)
            if row.kind.isAssistant {
                assistants.append(row)
            } else if row.isInvitation {
                requests.append(row)
            } else {
                chats.append(row)
            }
        }
        self.ids = ids
        self.assistants = assistants
        self.chats = chats
        self.requests = requests
    }

    /// The roster without the old rooms an upgrade replaced.
    static func listed(_ rows: [HomeRow], hiding hidden: Set<String>) -> [HomeRow] {
        hidden.isEmpty ? rows : rows.filter { !hidden.contains($0.roomID) }
    }
}

/// REQ-CHATS-DISCOVER-FOOTER-01 (owner, 14 Dec 2026): the quiet Discover row
/// at the end of the Chats rows, as Start chat ends its list with New
/// assistant. Personal space only (a company space draws no Discover tab,
/// `RootTabs`), and only once the roster has loaded: never over the loading
/// or failed states, nor while offline, where Discover could not load either.
enum HomeDiscoverFooterPolicy {
    static func shows(isCompany: Bool, state: HomeLoadState, sections: HomeRosterSections) -> Bool {
        guard !isCompany, !sections.ids.isEmpty else { return false }
        switch state {
        case .ready, .empty: return true
        case .loading, .offline, .error: return false
        }
    }
}

/// R16 lane C: whether Home's rows are the cached first paint or a live
/// publication. The cached rows are replaced in place, without animating the
/// move, so the first live list never slides rows around (Element X swaps its
/// cached list for the live one the same way: behaviour matched, not code).
enum HomeRowsProvenance: Hashable, Sendable {
    case cached
    case live
}

/// R16 lane C: the row order the list animates. Nil until the list has been
/// live for one update, so the cached → live swap (and any reorder that
/// arrives with it) lands without motion; later live reorders animate as
/// before.
enum HomeRowMotion {
    static func animatedOrder(ids: [String], liveSettled: Bool) -> [String]? {
        liveSettled ? ids : nil
    }
}

/// The Founder's local draft: words and the one send that makes the chat. It is not a room
/// destination, so it never goes through `openRoom`.
struct FounderDraftActions {
    let name: String
    let subtitle: String
    let intro: String
    let unready: String
    let send: @MainActor (String) async -> Bool
}

struct HomeActions {
    var openRoom: (String) -> Void
    var joinInvitation: ((String) async -> Bool)?
    var refresh: () async -> Void
    var rowsShown: (() -> Void)?
    var setAppIconBadge: ((Int) async -> Void)?
    var loadMatrixThumbnail: ((String, Int) async -> Data?)?
    var answerNotificationPrompt: ((Bool) -> Void)?
    var reauthenticateDomain: (() -> Void)?
    var setUnread: ((String, Bool) -> Void)?
    var setPinned: ((String, Bool) -> Void)?
    var setMuted: ((String, Bool) -> Void)?
    var deleteAppRoom: ((String) -> Void)?
    var declineInvitation: ((String) -> Void)?
    var addFriend: ((String) async -> HomeAddFriendResult)?
    var peopleDiscovery: HomePeopleDiscoveryActions?
    /// Home search's Channels, Messages and Files (desktop roster global
    /// search). Nil hides all three.
    var globalSearch: HomeGlobalSearchActions?
    /// ML3 S1/S2: personal messages, measured company coverage, the
    /// device-only private scope and exact-event opening. Nil (scripted
    /// hosts, no live session) keeps People, Channels, Messages and Files.
    var messageSearch: HomeMessageSearchActions?
    /// Verified handles for one-to-one chat rows (desktop `roomHandle`).
    /// Nil shows no handle and asks for none.
    var handles: PersonHandleLookup?
    var newGroup: HomeGroupActions?
    var newAssistant: HomeAssistantActions?
    /// S9 Private at creation (ML5). Nil, or not ready, draws no Private row.
    var privateChat: PrivateChatActions?
    var founderDraft: FounderDraftActions?
    /// "Delete chat" / "Leave group" (`ChatExitPolicy`), confirmed first.
    var exitRoom: ((String, ChatExitAction) -> Void)?
    /// The signed-in account is the Founder: the Founder chat is kept.
    var viewerIsFounder: Bool
    /// An app row's "Info": the official app's read-only card (AS-11, desktop
    /// `RosterAppMenu` → `AppCard`). Nil for a row that is not an app.
    var appInfo: ((String) -> AppCardPresentation?)?
    /// HC-7: the long-press's Low priority, Rename and Block (desktop
    /// `RosterRoomMenu`). Nil hides each.
    var setLowPriority: ((String, Bool) -> Void)?
    var rename: ChatRenameActions?
    /// The other person of a person chat, the one Block applies to.
    var blockablePeer: ((String) -> String?)?
    var blockedUserIDs: (() async -> Set<String>)?
    var setBlocked: ((String, Bool) async -> Bool)?
    /// Messaging slice 2: tapping a request opens the safe invite preview,
    /// never a join. Nil falls back to `joinInvitation` / `declineInvitation`
    /// behind the same preview (`invitePreviewActions(for:)`).
    var invitePreview: HomeInvitePreviewActions?
    /// REQ-CONTACT-MANAGEMENT-01: Personal Contacts. Nil (Contacts off for
    /// this account, not answered yet, or no live session) hides the header
    /// button and Start chat's row: no dead button, no error banner.
    var personalContacts: PersonalContactsActions?

    init(openRoom: @escaping (String) -> Void,
         joinInvitation: ((String) async -> Bool)? = nil,
         refresh: @escaping () async -> Void,
         rowsShown: (() -> Void)? = nil,
         setAppIconBadge: ((Int) async -> Void)? = nil,
         loadMatrixThumbnail: ((String, Int) async -> Data?)? = nil,
         answerNotificationPrompt: ((Bool) -> Void)? = nil,
         reauthenticateDomain: (() -> Void)? = nil,
         setUnread: ((String, Bool) -> Void)? = nil,
         setPinned: ((String, Bool) -> Void)? = nil,
         setMuted: ((String, Bool) -> Void)? = nil,
         deleteAppRoom: ((String) -> Void)? = nil,
         declineInvitation: ((String) -> Void)? = nil,
         addFriend: ((String) async -> HomeAddFriendResult)? = nil,
         peopleDiscovery: HomePeopleDiscoveryActions? = nil,
         newGroup: HomeGroupActions? = nil,
         newAssistant: HomeAssistantActions? = nil,
         founderDraft: FounderDraftActions? = nil,
         exitRoom: ((String, ChatExitAction) -> Void)? = nil,
         viewerIsFounder: Bool = false,
         appInfo: ((String) -> AppCardPresentation?)? = nil) {
        self.exitRoom = exitRoom
        self.viewerIsFounder = viewerIsFounder
        self.appInfo = appInfo
        self.openRoom = openRoom
        self.joinInvitation = joinInvitation
        self.refresh = refresh
        self.rowsShown = rowsShown
        self.setAppIconBadge = setAppIconBadge
        self.loadMatrixThumbnail = loadMatrixThumbnail
        self.answerNotificationPrompt = answerNotificationPrompt
        self.reauthenticateDomain = reauthenticateDomain
        self.setUnread = setUnread
        self.setPinned = setPinned
        self.setMuted = setMuted
        self.deleteAppRoom = deleteAppRoom
        self.declineInvitation = declineInvitation
        self.addFriend = addFriend
        self.peopleDiscovery = peopleDiscovery
        self.newGroup = newGroup
        self.newAssistant = newAssistant
        self.founderDraft = founderDraft
    }

    var hasCreationActions: Bool {
        addFriend != nil || newGroup != nil || newAssistant != nil
    }

    /// The preview's operations for one request row. A host without the
    /// session's preview read still gets the preview (seeded from the row,
    /// no inviter known), with Accept and Decline mapped onto its join and
    /// decline actions; nothing joins until Accept.
    func invitePreviewActions(for row: HomeRow) -> HomeInvitePreviewActions? {
        if let invitePreview { return invitePreview }
        guard joinInvitation != nil || declineInvitation != nil else { return nil }
        let join = joinInvitation
        let decline = declineInvitation
        let name = row.name
        return HomeInvitePreviewActions(
            load: { roomID in .success(InvitePreview.Details(roomID: roomID, roomName: name)) },
            accept: { roomID in await join?(roomID) ?? false },
            decline: { roomID in
                guard let decline else { return false }
                decline(roomID)
                return true
            },
            // No inviter is known on this path, so the preview never offers it.
            declineAndBlock: { _, _, _ in false }
        )
    }
}

/// S2's signed-in Home root. It renders only immutable presentation values;
/// ordering lives in `RosterProjection`, and every mutation returns through
/// `HomeActions` to the session adapter.
struct HomeScreen: View {
    let design: LiveDesign
    let router: Router
    /// The signed-in person's display name or handle, used only for the
    /// top-left account avatar's monogram (or its accessibility label).
    var accountName: String = ""
    /// The person's own Matrix avatar, so a photo set in Settings shows here too.
    var accountAvatarURL: String? = nil
    let presentation: HomePresentation
    let actions: HomeActions
    var dismissPresentationRequest: UInt64 = 0
    var onPresentationChanged: (Bool) -> Void = { _ in }

    /// ML3: Home's one search per live session (`GlobalChatSearch`); it owns
    /// the field's text, scope, every source query and the shown results.
    @State private var search: HomeSearchController?
    @State private var openingHitID: ChatSearchEventTarget?
    /// SRCH1: the full-screen search covers Chats (owner, 1 Dec 2026).
    @State private var searchPresented = false
    @State private var searchTab = HomeChatsSearchTab.chats
    /// Sections opened with "See all", by `HomeChatsSearchSection.key(in:)`.
    @State private var searchExpanded = Set<String>()
    /// Rooms opened from search, most recent first (this Home only).
    @State private var searchOpened = [String]()
    /// SMALL1: the Unread or Favourites chip chosen on the empty Chats tab.
    @State private var searchQuickFilter: ChatRoomListFilter?
    /// Set when a result opens from search, so the router's dismisses for that
    /// open (staging, then opening) keep the search for Back (review r1 P2).
    /// Cleared when Back returns to the Chats root or the search ends.
    @State private var openingFromSearch = false
    @FocusState private var searchFocused: Bool
    @State private var accountArt: AtumAvatarArt?
    @State private var startChatPresented = false
    @State private var contactsPresented = false
    @State private var founderDraftPresented = false
    @State private var showsDelayedLoadingMark = false
    /// R16 lane C: the list has been live for at least one update.
    @State private var liveRowsSettled = false
    @State private var markedFirstHomeFrame = false
    @State private var scrollRequest = 0
    /// Messaging slice 2: the open invite preview (a tapped request).
    @State private var invitePreview: HomeInvitePreviewModel?
    /// The Requests banner starts open so a new request is seen; the person
    /// can fold it away for this Home.
    @State private var requestsExpanded = true
    @State private var actionFailure = 0
    @State private var pendingDeleteRoomID: String?
    @State private var pendingExit: HomePendingExit?
    /// The official app card an app row's "Info" opened.
    @State private var appCard: AppCardPresentation?
    /// HC-7: Rename's alert, Block's confirmation and who is blocked now.
    @State private var renameRequest: ChatRenameRequest?
    @State private var pendingBlock: HomePendingBlock?
    @State private var blockedUserIDs = Set<String>()
    /// The person or file being opened from Home search.
    @State private var openingPersonID: String?
    @State private var openingResultID: String?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.protonTopUp) private var protonTopUp
    @State private var protonTopUpPresented = false

    private let topID = "home.top"

    var body: some View {
        homeBody
            .protonTopUpSheet(design: design, isPresented: $protonTopUpPresented)
    }

    // Split into three typed steps so the compiler checks each chain on its own.
    @ViewBuilder private var homeCore: some View {
        ZStack {
            // One container, not a `Group`: the bar below must attach once.
            ZStack {
                if presentation.rows.isEmpty {
                    emptyContent
                } else {
                    roster
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // HDR1: the header is a system bar over the roster, not a row above
            // it, so the rows scroll beneath it under the system soft scroll
            // edge (`atumDesign`) instead of stopping at a straight cut.
            .safeAreaBar(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    header
                    if presentation.showsDomainReauthentication {
                        HomeDomainReauthenticationCard(
                            design: design,
                            busy: presentation.domainReauthenticationBusy,
                            action: actions.reauthenticateDomain
                        )
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                    }
                }
                // The bar's content is hosted apart from the roster too.
                .accessibilityHidden(searchPresented)
            }
            // Keep the list mounted for its scroll position. Hide the covered layer
            // so the system audit cannot compare its text against the search screen.
            .opacity(searchPresented ? 0 : 1)
            .allowsHitTesting(!searchPresented)
            .accessibilityHidden(searchPresented)
            if searchPresented {
                searchScreen
                    .transition(.opacity)
            }
        }
        .motion(.quick, value: searchPresented)
        .background(atum.color(.ground, scheme: scheme).ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        // The search is full screen: the root tab bar steps aside for its own.
        .toolbarVisibility(searchPresented ? .hidden : .automatic, for: .tabBar)
        .atumSheet(isPresented: $startChatPresented) {
            HomeStartChatSheet(design: design,
                               rows: presentation.rows,
                               actions: actions,
                               onOpenFounderDraft: {
                                   startChatPresented = false
                                   founderDraftPresented = true
                               },
                               onOpenContacts: {
                                   startChatPresented = false
                                   contactsPresented = true
                               }) {
                startChatPresented = false
            }
        }
        .atumSheet(isPresented: $contactsPresented) {
            if let contacts = actions.personalContacts {
                PersonalContactsListView(design: design, actions: contacts) {
                    contactsPresented = false
                }
            } else {
                // Contacts switched off while the sheet was on its way.
                Color.clear.onAppear { contactsPresented = false }
            }
        }
        .atumSheet(item: $appCard) { card in
            AppCardSheet(design: design, card: card, loadMatrixThumbnail: actions.loadMatrixThumbnail,
                         open: {
                             appCard = nil
                             actions.openRoom(card.rowID)
                         },
                         close: { appCard = nil })
        }
        .atumSheet(item: $invitePreview) { model in
            HomeInvitePreviewSheet(design: design, model: model,
                                   loadMatrixThumbnail: actions.loadMatrixThumbnail,
                                   close: {
                                       if Self.shouldDismissInvitePreview(model, current: invitePreview) {
                                           invitePreview = nil
                                       }
                                   })
        }
        .atumSheet(isPresented: $founderDraftPresented) {
            if let draft = actions.founderDraft {
                FounderDraftSheet(design: design, draft: draft) {
                    founderDraftPresented = false
                }
            } else {
                // The chat appeared on another device while the draft was open.
                Color.clear.onAppear { founderDraftPresented = false }
            }
        }
    }

    private var homeLifecycle: some View {
        homeCore
        .task(id: presentation.state) {
            showsDelayedLoadingMark = false
            guard presentation.state == .loading, presentation.rows.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            showsDelayedLoadingMark = true
        }
        .task(id: presentation.state == .ready && !presentation.rows.isEmpty) {
            if presentation.state == .ready, !presentation.rows.isEmpty {
                if !markedFirstHomeFrame {
                    markedFirstHomeFrame = true
                    ProbeLog.mark(.homeFirstFrame)
                }
                actions.rowsShown?()
            }
        }
        .task(id: waitingRow?.id) {
            guard waitingRow != nil else { return }
            await actions.refresh()
        }
        // One controller per live session: a new session (or a source that
        // became available) replaces it, and the old one stops every query.
        .onChange(of: actions.searchKey, initial: true) { _, _ in
            search?.close()
            search = HomeSearchController(sources: actions.searchSources(),
                                          companyEligibility: actions.globalSearch?.eligibility)
            search?.setForeground(scenePhase == .active)
        }
        .onChange(of: actions.globalSearch?.eligibility) { _, eligibility in
            search?.updateCompanyEligibility(eligibility)
        }
        // A join, leave or local delete: drop hits whose room went away now,
        // and ask the open query again for rooms that arrived.
        .onChange(of: presentation.roomIDsSignature) { _, _ in
            search?.revalidate()
            if HomePeopleSearchPolicy.term(query) != nil { search?.refresh() }
        }
        .onDisappear { search?.setForeground(false) }
        .onAppear { search?.setForeground(scenePhase == .active) }
        .onChange(of: scenePhase) { old, new in
            search?.setForeground(new == .active)
            guard old != .active, new == .active, waitingRow != nil else { return }
            Task { await actions.refresh() }
        }
        .task(id: HomeBadgeUpdate(state: presentation.state, count: appIconBadge,
                                  isActive: scenePhase == .active)) {
            await updateAppIconBadge()
        }
        .onAppear {
            router.onHomeRootRetap = { scrollRequest &+= 1 }
        }
        .onDisappear {
            router.onHomeRootRetap = {}
        }
        .sensoryFeedback(.error, trigger: actionFailure)
        .sensoryFeedback(.error, trigger: presentation.actionFailureToken) { old, new in
            router.homeRoomID == nil && old != new
        }
        .onChange(of: presentation.actionFailureToken) { old, new in
            guard router.homeRoomID == nil, old != new else { return }
            AccessibilityNotification.Announcement(copy(.errorGeneric)).post()
        }
        .onChange(of: dismissPresentationRequest) { _, _ in
            pendingDeleteRoomID = nil
            startChatPresented = false
            invitePreview = nil
            appCard = nil
            founderDraftPresented = false
            contactsPresented = false
            // A chat pushed from search keeps the search for Back; a routed chat
            // (a notification) returns to Chats, not to an old search.
            if searchPresented && !openingFromSearch { endSearch() }
        }
        .onChange(of: router.homeRoomID) { _, roomID in
            if roomID == nil { openingFromSearch = false }
        }
        // A new query starts with every section collapsed again.
        .onChange(of: query) { _, _ in searchExpanded = [] }
        .onChange(of: searchTab) { old, new in
            searchTabChanged(from: old, to: new)
        }
    }

    private var homeBody: some View {
        homeLifecycle
        .confirmationDialog(pendingExit.map { exitText($0.action, delete: "src.matrix.chat-copy.copies.deleteChatTitle",
                                                        leave: "src.matrix.chat-copy.copies.leaveTitle") } ?? "",
                            isPresented: Binding(get: { pendingExit != nil },
                                                 set: { if !$0 { pendingExit = nil } }),
                            titleVisibility: .visible, presenting: pendingExit) { exit in
            Button(exitText(exit.action, delete: HomeCopyKey.deleteChat.rawValue, leave: "desktop.dm.group.leave"),
                   role: .destructive) {
                pendingExit = nil
                actions.exitRoom?(exit.roomID, exit.action)
            }
            Button(copy(.cancel), role: .cancel) { pendingExit = nil }
        } message: { exit in
            Text(exitText(exit.action, delete: "src.matrix.chat-copy.copies.deleteChatBody",
                          leave: "src.matrix.chat-copy.copies.leaveBody"))
        }
        .onChange(of: pendingDeleteRoomID != nil || startChatPresented || founderDraftPresented
                  || invitePreview != nil || contactsPresented, initial: true) { _, active in
            onPresentationChanged(active)
        }
        .onDisappear { onPresentationChanged(false) }
        .confirmationDialog(copy(.deleteChatTitle),
                            isPresented: Binding(
                                get: { pendingDeleteRoomID != nil },
                                set: { if !$0 { pendingDeleteRoomID = nil } }
                            ), titleVisibility: .visible) {
            Button(copy(.deleteChat), role: .destructive) {
                guard let roomID = pendingDeleteRoomID else { return }
                pendingDeleteRoomID = nil
                actions.deleteAppRoom?(roomID)
            }
            Button(copy(.cancel), role: .cancel) { pendingDeleteRoomID = nil }
        } message: {
            if let row = presentation.rows.first(where: { $0.roomID == pendingDeleteRoomID }) {
                Text(copy(.deleteBotChatBody, [.text(row.name)]))
            }
        }
        // HC-7: Block (desktop `blockPersonTitle` / `blockPersonBody`) and Rename.
        .confirmationDialog(design.text(ChatCopyKey.blockPersonTitle.rawValue),
                            isPresented: Binding(get: { pendingBlock != nil },
                                                 set: { if !$0 { pendingBlock = nil } }),
                            titleVisibility: .visible, presenting: pendingBlock) { block in
            Button(design.text(ChatCopyKey.blockPerson.rawValue), role: .destructive) {
                pendingBlock = nil
                Task {
                    if await actions.setBlocked?(block.userID, true) == true {
                        blockedUserIDs.insert(block.userID)
                    } else {
                        actionFailure &+= 1
                    }
                }
            }
            Button(copy(.cancel), role: .cancel) { pendingBlock = nil }
        } message: { _ in
            Text(design.text(ChatCopyKey.blockPersonBody.rawValue))
        }
        .chatRenameAlert($renameRequest, design: design) { request, name in
            await actions.rename?.save(request, name) ?? false
        }
        .task(id: presentation.state == .ready) {
            guard presentation.state == .ready, let load = actions.blockedUserIDs else { return }
            blockedUserIDs = await load()
        }
    }

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    /// HC-7: the long-press's personal-chat items for one row.
    private func personalMenu(for row: HomeRow) -> HomeRowPersonalMenu {
        guard row.isPersonalChat, !row.isInvitation, !row.isFounderDraft else { return HomeRowPersonalMenu() }
        let peer = row.kind == .person ? actions.blockablePeer?(row.roomID) : nil
        return HomeRowPersonalMenu(
            setLowPriority: actions.setLowPriority,
            rename: actions.rename.map { rename in
                { roomID in
                    Task {
                        guard let request = await rename.request(roomID) else { return }
                        renameRequest = request
                    }
                }
            },
            block: peer.flatMap { peer in
                actions.setBlocked.map { setBlocked in
                    HomeRowPersonalMenu.Block(isBlocked: blockedUserIDs.contains(peer)) {
                        if blockedUserIDs.contains(peer) {
                            // Unblock needs no confirmation (desktop).
                            Task {
                                if await setBlocked(peer, false) { blockedUserIDs.remove(peer) }
                            }
                        } else {
                            pendingBlock = HomePendingBlock(roomID: row.roomID, userID: peer)
                        }
                    }
                }
            })
    }

    private func exitText(_ action: ChatExitAction, delete: String, leave: String) -> String {
        design.text(action == .deleteChat ? delete : leave)
    }
    /// Home's one header row, in place of a navigation bar and its title (no
    /// screen titles on the phone, owner 29 Nov 2026; no bell, desktop
    /// 783600a7: the account face carries what waits). Left to right: the
    /// account face (44 circle), the Kit search capsule, the glass
    /// Preferences (44) and the glass plus (44).
    /// SRCH1 (owner, 1 Dec 2026): the roster filter funnel is gone, and the
    /// capsule opens the full-screen search instead of searching in place;
    /// Unread and Favourites stay there. RD-1 (owner, 12 Dec 2026): where the
    /// filter sat, Preferences opens this screen's own settings.
    /// At accessibility sizes the face, Preferences and plus sit on their own
    /// row above it.
    private var header: some View {
        let accessible = dynamicTypeSize.isAccessibilitySize
        return VStack(spacing: 8) {
            if accessible {
                HStack(spacing: 10) {
                    accountButton
                    Spacer(minLength: 0)
                    contactsButton
                    preferencesButton
                    createButton
                }
            }
            HStack(spacing: 10) {
                if !accessible { accountButton }
                searchTrigger
                if !accessible {
                    contactsButton
                    preferencesButton
                    createButton
                }
            }
        }
        .phoneRootHeaderInsets(atum.kit)
        // No opaque ground behind the row (HDR1): an opaque band here was a
        // ledge over the scrolled roster. `phoneRootHeaderInsets` lays the
        // translucent ground veil (`PhoneRootHeaderSurface`), invisible at
        // rest; with the system soft scroll edge it fades the rows beneath.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("phone.rootHeader")
    }

    /// The Kit search capsule as a button: the magnifier and "Search", spoken
    /// as "Search everything" (desktop's aria-label). It opens the search.
    private var searchTrigger: some View {
        Button(action: beginSearch) {
            HStack(spacing: atum.kit.space(.s2)) {
                Image(atum.symbol(.search))
                    .font(.callout.weight(.light))
                    .accessibilityHidden(true)
                Text(verbatim: copy(.searchPlaceholder))
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.body)
            .foregroundStyle(atum.color(.muted, scheme: scheme))
            .padding(.horizontal, atum.kit.space(.s3))
            .frame(maxWidth: .infinity, minHeight: atum.kit.phoneControlHeight(.regular))
            .background(atum.kitColor(.fillQuiet, scheme: scheme), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(copy(.search))
        .accessibilityIdentifier("home.search.open")
    }

    /// The field's text belongs to the search controller (its input token
    /// drops a keystroke from a replaced scope).
    private var query: String { search?.query ?? "" }
    private var scope: GlobalChatSearchScope { search?.scope ?? .plain }

    /// Local room-name matching uses the plain scope only: a private term
    /// never filters the roster or Team Space channels.
    private var rosterQuery: String { scope == .plain ? query : "" }

    private func beginSearch() {
        router.settleSpaceRestore()
        searchTab = .chats
        searchExpanded = []
        searchQuickFilter = nil
        searchPresented = true
    }

    /// Close (X): the controller goes back to plain with the field cleared
    /// and device work stopped; the next search opens on Chats.
    /// The app icon badge follows the roster count while the app is active
    /// and the roster has loaded.
    private func updateAppIconBadge() async {
        guard scenePhase == .active else { return }
        let state = presentation.state
        guard state != .loading, state != .error else { return }
        guard let setAppIconBadge = actions.setAppIconBadge else { return }
        await setAppIconBadge(appIconBadge)
    }

    /// Leaving the Messages tab while in private scope returns to plain search.
    private func searchTabChanged(from old: HomeChatsSearchTab, to new: HomeChatsSearchTab) {
        guard let controller = search else { return }
        let scope: GlobalChatSearchScope? = HomeChatsSearchPolicy.scopeAfterLeaving(old, to: new, scope: controller.scope)
        if let scope { controller.select(scope) }
    }

    private func endSearch() {
        openingFromSearch = false
        search?.dismiss()
        searchFocused = false
        searchPresented = false
        searchExpanded = []
        searchQuickFilter = nil
    }

    /// The controller clears the field before anything is typed in the new
    /// scope (#119's `select`, which also fences the old scope's input), and
    /// the field takes focus so the new scope is searched by typing.
    private func selectSearchScope(_ next: GlobalChatSearchScope) {
        guard let search else { return }
        search.select(next)
        searchFocused = true
    }

    private var searchWords: HomeSearchWords { HomeSearchWords(design: design) }

    /// The account face: Settings, and what needs the person, as desktop's
    /// rail account carries both since its bell went (desktop 783600a7,
    /// `HomeAccountFace`). There is no separate bell on the phone.
    private var accountButton: some View {
        HomeAccountFace(design: design, name: accountName, art: accountArt, items: attentionItems,
                        settingsOpen: router.isAccountPresented,
                        openSettings: { router.presentAccount() }) { kind in
            switch kind {
            case .signIn: actions.reauthenticateDomain?()
            case .protons: protonTopUpPresented = true
            }
        }
        .task(id: accountAvatarURL) {
            accountArt = nil
            guard let uri = accountAvatarURL, let load = actions.loadMatrixThumbnail else { return }
            let side = AtumAvatar.thumbnailPixelSide(for: HomeAccountFace.size)
            guard let data = await load(uri, side), !Task.isCancelled else { return }
            accountArt = await AtumAvatarArt.load(data: data, pixelSide: side)
        }
    }

    private var attentionItems: [AttentionBellPolicy.Kind] {
        AttentionBellPolicy.items(.init(signInRequired: presentation.showsDomainReauthentication,
                                        freshSpendable: protonTopUp?.balance()))
    }

    /// RD-1 (owner, 12 Dec 2026): the screen's Preferences beside the plus,
    /// on the sliders glyph; the gear stays with the account face and its
    /// global Settings. It opens the Chat entrance, Settings › Chat
    /// (`AccountSettingsRoute.Entrance.chat`, `AccountSettingsDetail.chatContent`),
    /// with Back to the index, as Drive's "…" opens Settings › Drive.
    /// Spoken "Preferences, Chat" (`RedesignCopy.screenPreferences`, locked
    /// 13 Dec 2026), the value the title of the section it opens.
    private var preferencesButton: some View {
        PhoneRootHeaderPreferences(design: design, section: .chat, identifier: "home.preferences") {
            router.presentSettings(entrance: .chat)
        }
    }

    /// Desktop #48: New chat is the Kit's plus icon button to the right of
    /// the roster search (`MatrixStartChatButton`, Phosphor `plus`), same
    /// action and spoken name as before.
    @ViewBuilder private var createButton: some View {
        if canStartChat {
            Button { startChatPresented = true } label: {
                // A text style, held to the 44 pt glass circle it sits in.
                Image(atum.symbol(.plus))
                    .font(.title3.weight(.light))
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(atum.color(.ink, scheme: scheme))
            .modifier(LiveGlass(design: design, radius: 22))
            .accessibilityLabel(copy(.startChat))
            .accessibilityIdentifier("home.create")
        }
    }

    /// REQ-CONTACT-MANAGEMENT-01: Contacts, the glass circle beside the plus.
    /// Shown only while the account's Contacts answered and is on.
    @ViewBuilder private var contactsButton: some View {
        if actions.personalContacts != nil {
            Button { contactsPresented = true } label: {
                Image(atum.symbol(.user))
                    .font(.title3.weight(.light))
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(atum.color(.ink, scheme: scheme))
            .modifier(LiveGlass(design: design, radius: 22))
            .accessibilityLabel(Text(verbatim: PersonalContactsCopy.text(.title, design: design)))
            .accessibilityIdentifier("home.contacts")
        }
    }

    private var canStartChat: Bool {
        actions.hasCreationActions || presentation.rows.contains { !$0.isInvitation && $0.canOpen }
    }

    /// The roster, without the old rooms an upgrade replaced. SRCH1 took
    /// the S16 list filter out with the funnel (owner, 1 Dec 2026): the
    /// roster is always every chat, and search lives in its own screen.
    private var filteredRows: [HomeRow] {
        HomeRosterSections.listed(presentation.rows, hiding: presentation.hiddenUpgradePredecessors)
    }


    /// An active agent whose room has not arrived yet. Its row appears once,
    /// requests a roster/sync refresh, and asks again on every foreground
    /// return until the room exists.
    private var waitingRow: HomeRow? {
        presentation.rows.first(where: \.isWaitingForRoom)
    }

    private var appIconBadge: Int { presentation.appIconCount }

    private var roster: some View {
        // S3: the rows are split once per body pass, not once per use.
        let sections = HomeRosterSections(rows: presentation.rows,
                                          hiding: presentation.hiddenUpgradePredecessors)
        return ScrollViewReader { proxy in
            TimelineView(.periodic(from: .now, by: 60)) { clock in
                List {
                    if presentation.showsNotificationPrompt {
                        HomeNotificationCard(design: design,
                                             onAnswer: actions.answerNotificationPrompt)
                            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .id(topID)
                            .accessibilityHidden(searchPresented)
                    }

                    requestsSection(sections.requests, now: clock.date,
                                    isTop: !presentation.showsNotificationPrompt)
                    section(copy(.assistants), id: "assistants", rows: sections.assistants, now: clock.date,
                            isTop: !presentation.showsNotificationPrompt && sections.requests.isEmpty)
                    // Desktop parity: the roster labels its second block
                    // "Chats" too. Without it apps and people read as more
/** Preserve user-visible identity, state and recovery behavior across connection changes. */
                    section(copy(.chats), id: "chats", rows: sections.chats, now: clock.date,
                            isTop: !presentation.showsNotificationPrompt && sections.assistants.isEmpty
                                && sections.requests.isEmpty)
                    discoverFooter(sections)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(atum.color(.ground, scheme: scheme))
                // TOUCH1 (spec X10): a drag of the room list hides the search keyboard at once.
                .scrollDismissesKeyboard(.immediately)
                .refreshable { await actions.refresh() }
                .animation(reduceMotion || scenePhase != .active ? nil : .default,
                           value: HomeRowMotion.animatedOrder(ids: sections.ids,
                                                              liveSettled: liveRowsSettled))
                .onChange(of: presentation.rowsProvenance, initial: true) { _, provenance in
                    liveRowsSettled = provenance == .live
                }
                .accessibilityIdentifier("home.list")
                .modifier(HomeDebugBadgeValue(value: appIconBadge))
                .onChange(of: scrollRequest) { _, _ in
                    if reduceMotion {
                        proxy.scrollTo(topID, anchor: .top)
                    } else {
                        withAnimation { proxy.scrollTo(topID, anchor: .top) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func section(_ title: String, id: String, rows: [HomeRow], now: Date, isTop: Bool) -> some View {
        if !rows.isEmpty {
            // A plain row, not a `Section` header: transparent List headers
            // stick over the first row on scroll, which is the overlap the
            // owner saw ("Assistants" drawn across the first assistant). An
            // ordinary row scrolls away with the content and keeps the
            // hierarchy without painting over a face.
            Text(verbatim: title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(atum.color(.muted, scheme: scheme))
                .textCase(nil)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, isTop ? 6 : 12)
                .padding(.bottom, 2)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("home.section.\(id)")
                // R16 lane C: the section's own ID, not its first row's: a
                // row moving to the top must not remake (and flash) the label.
                .id(isTop ? topID : "home.header.\(id)")
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .accessibilityHidden(searchPresented)
            // The full-screen search covers the roster. Meant to take each
            // row out of the accessibility tree there, but the hosted run on
            // ff57d0b8 (46586548709) still listed the roster's cells under
            // the search, so tests tell the layers apart by identifier
            // (`home.roster.row.*` / `home.search.row.*`), not by label.
            ForEach(rows) { row in
                rowButton(row, now: now)
            }
            .accessibilityHidden(searchPresented)
        }
    }

    /// REQ-CHATS-DISCOVER-FOOTER-01: the end-of-Chats Discover row. The
    /// compass sits in the avatar's column so the label lines up with the
    /// chat names above it; the chevron says it leads somewhere. It stays
    /// mounted under the full-screen search (the covered roster is already
    /// transparent and untouchable) so the list's scroll position holds.
    @ViewBuilder
    private func discoverFooter(_ sections: HomeRosterSections) -> some View {
        if HomeDiscoverFooterPolicy.shows(isCompany: router.spaceScope.isCompany,
                                          state: presentation.state, sections: sections) {
            let title = design.text("desktop.matrixShell.discover")
            Button {
                router.settleSpaceRestore()
                router.select(tab: .store)
            } label: {
                HStack(spacing: atum.kit.space(.s3)) {
                    Image(atum.symbol(.compass))
                        .font(.title3.weight(.light))
                        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                        // The 52 pt avatar column of `HomeRowView`.
                        .frame(width: 52)
                        .accessibilityHidden(true)
                    Text(verbatim: title)
                        .font(.body)
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(atum.symbol(.chevronRight))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: title))
            .accessibilityIdentifier("home.chats.discover")
            .id("home.footer.discover")
            .listRowInsets(EdgeInsets(top: atum.kit.space(.s1), leading: atum.kit.space(.s4),
                                      bottom: atum.kit.space(.s4), trailing: atum.kit.space(.s4)))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .accessibilityHidden(searchPresented)
        }
    }

    /// The collapsible Requests (N) inbox: invitations apart from the active
    /// chats. Its header folds the rows; a tapped row opens the safe invite
    /// preview (never a join).
    @ViewBuilder
    private func requestsSection(_ requestRows: [HomeRow], now: Date, isTop: Bool) -> some View {
        if !requestRows.isEmpty {
            let title = RequestsInboxCopy.text(.requests, design: design)
            let countText = requestRows.count > 99 ? "99+" : String(requestRows.count)
            Button {
                requestsExpanded.toggle()
            } label: {
                HStack(spacing: atum.kit.space(.s2)) {
                    Text(verbatim: title)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                    Text(verbatim: countText)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(atum.color(.onInk, scheme: scheme))
                        .padding(.horizontal, atum.kit.space(.s2))
                        .background(atum.color(.ink, scheme: scheme), in: Capsule())
                    Spacer(minLength: 0)
                    Image(atum.symbol(requestsExpanded ? .chevronDown : .chevronRight))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                }
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, isTop ? atum.kit.space(.s1) : atum.kit.space(.s3))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(title), \(countText)")
            .accessibilityHint(RequestsInboxCopy.text(requestsExpanded ? .requestsCollapse : .requestsExpand,
                                                      design: design))
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("home.section.requests")
            .id(isTop ? topID : "home.header.requests")
            .listRowInsets(EdgeInsets(top: 0, leading: atum.kit.space(.s5), bottom: 0, trailing: atum.kit.space(.s5)))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .accessibilityHidden(searchPresented)
            if requestsExpanded {
                ForEach(requestRows) { row in
                    rowButton(row, now: now)
                }
                .accessibilityHidden(searchPresented)
            }
        }
    }

    /// Whether `candidate` still matches the currently presented invite preview,
    /// so a late action completion from a dismissed preview cannot dismiss a
    /// newer preview sheet.
    static func shouldDismissInvitePreview(_ candidate: HomeInvitePreviewModel,
                                           current: HomeInvitePreviewModel?) -> Bool {
        guard let active = current else { return false }
        return active.id == candidate.id && active.roomID == candidate.roomID
    }

    /// Opens the safe invite preview for a request row. Accept joins and
    /// opens the chat only from the preview's own button.
    private func openInvitePreview(_ row: HomeRow) {
        guard invitePreview == nil, let previewActions = actions.invitePreviewActions(for: row) else { return }
        let model = HomeInvitePreviewModel(row: row, actions: previewActions)
        model.onDismiss = { [weak model] in
            guard let model, Self.shouldDismissInvitePreview(model, current: invitePreview) else { return }
            invitePreview = nil
        }
        model.onBlocked = { blockedUserIDs.insert($0) }
        model.onActionFailed = { [weak model] in
            guard let model, Self.shouldDismissInvitePreview(model, current: invitePreview) else { return }
            actionFailure &+= 1
        }
        invitePreview = model
    }

    private func rowButton(_ row: HomeRow, now: Date, fromSearch: Bool = false) -> some View {
        decoratedRow(Button {
            guard row.canOpen else { return }
            if row.isInvitation {
                // Never `join()` on tap (Messaging slice 2): preview first.
                if fromSearch { recordOpenedFromSearch(row.roomID) }
                openInvitePreview(row)
            } else if row.isFounderDraft {
                founderDraftPresented = true
            } else {
                if fromSearch { recordOpenedFromSearch(row.roomID) }
                actions.openRoom(row.roomID)
            }
        } label: {
            rowView(row, now: now, searching: fromSearch)
        }
        .disabled(!row.canOpen || (row.isInvitation && invitePreview != nil))
        // Not drawn: the search layer's row and the roster's row under it
        // share a label, so UI tests address each by its layer.
        .accessibilityIdentifier((fromSearch ? "home.search.row." : "home.roster.row.") + row.roomID), row: row)
        .accessibilityHidden(searchPresented && !fromSearch)
    }

    private func rowView(_ row: HomeRow, now: Date, searching: Bool) -> some View {
        HomeRowView(design: design, row: row, now: now,
                    loadMatrixThumbnail: actions.loadMatrixThumbnail,
                    isJoining: invitePreview?.phase == .acting(.accept) && invitePreview?.roomID == row.roomID,
                    isSearching: searching && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .equatable()
            .requestingHandles(row.partnerUserID.map { [$0] } ?? [], from: actions.handles)
    }

    private func decoratedRow<Content: View>(_ content: Content, row: HomeRow) -> some View {
        content
        .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
        .listRowBackground(Color.clear)
        .listRowSeparatorTint(atum.color(.frame, scheme: scheme))
        .tint(atum.color(.ink, scheme: scheme))
        .modifier(HomeRowActionsModifier(design: design, row: row,
                                         pinnedCount: presentation.pinnedRoomCount,
                                         actions: actions,
                                         requestDeleteAppRoom: actions.deleteAppRoom == nil ? nil : {
                                             pendingDeleteRoomID = $0
                                         },
                                         requestExit: actions.exitRoom == nil ? nil : { roomID, action in
                                             pendingExit = HomePendingExit(roomID: roomID, action: action)
                                         },
                                         requestAppInfo: actions.appInfo == nil ? nil : { rowID in
                                             appCard = actions.appInfo?(rowID)
                                         },
                                         personal: personalMenu(for: row)))
    }

    @ViewBuilder private var emptyContent: some View {
        switch presentation.state {
        case .loading:
            ZStack {
                atum.color(.ground, scheme: scheme).ignoresSafeArea()
                if showsDelayedLoadingMark {
                    AtomWait()
                        .frame(width: 28, height: 28)
                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                        .accessibilityLabel(copy(.loading))
                        .accessibilityIdentifier("home.loading")
                }
            }
        case .offline:
            // Kit state: one glyph in ink-4, one line.
            VStack(spacing: 12) {
                Image(atum.symbol(.cloudOff))
                    .font(.largeTitle.weight(.light))
                    .foregroundStyle(atum.kitColor(.ink4, scheme: scheme))
                    .accessibilityHidden(true)
                Text(copy(.offline))
                    .font(.subheadline)
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .error:
            ContentUnavailableView {
                Text(copy(.loadFailed))
            } actions: {
                Button(copy(.retry)) { Task { await actions.refresh() } }
                    .buttonStyle(AtumCompactButtonStyle(atum: atum, scheme: scheme, size: .regular))
            }
        case .ready, .empty:
            ScrollView {
                ContentUnavailableView {
                    VStack(spacing: 0) {
                        LiveEclipseMark()
                            .frame(width: 72, height: 72)
                        Text(copy(.emptyTitle))
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(atum.color(.ink, scheme: scheme))
                            .multilineTextAlignment(.center)
                            .padding(.top, 20)
                        Text(copy(.emptyBody))
                            .font(.subheadline)
                            .foregroundStyle(atum.color(.muted, scheme: scheme))
                            .multilineTextAlignment(.center)
                            .padding(.top, 8)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 32)
                .padding(.top, 96)
            }
            .refreshable { await actions.refresh() }
            .accessibilityIdentifier("home.empty")
        }
    }

    // MARK: SRCH1 full-screen search (ML3 S1/S2 engine, mockup M1 results)

    private var shown: HomeSearchShown { search?.shown ?? .empty }

    /// Desktop `globalPeople`: nobody you already have a direct chat with.
    private var shownPeople: [HomeGroupCandidate] {
        let directRoom = actions.peopleDiscovery?.directRoom
        return HomePeopleSearchPolicy.shown(shown.people) { directRoom?($0) != nil }
    }

    /// Desktop `globalChannels`: Team Space rooms whose name holds the query
    /// (plain scope only: local matching never sees a private term).
    private var shownChannels: [HomeSearchChannel] {
        HomeGlobalSearchPolicy.channels(actions.globalSearch?.channels ?? [], query: rosterQuery)
    }

    /// Desktop `globalSearching`: from the first keystroke of a long enough
    /// query until every source has answered, debounce included.
    private var globalSearching: Bool { search?.isPending ?? false }

    private var hasQuery: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var searchLocale: Locale { Locale(identifier: design.locale) }

    /// The search layer over Chats: the field and its close button at the
    /// top, the selected tab's results, and the floating tab bar the results
    /// scroll under. Opening a chat pushes it over the search, so Back comes
    /// back here; Close returns to the roster where it was.
    private var searchScreen: some View {
        VStack(spacing: 0) {
            searchHeaderRow
            TimelineView(.periodic(from: .now, by: 60)) { clock in
                List {
                    switch searchTab {
                    case .chats: chatsTab(now: clock.date)
                    case .assistants, .apps: rosterTab(searchTab, now: clock.date)
                    case .messages: messagesTab(now: clock.date)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .scrollDismissesKeyboard(.immediately)
                .background(atum.color(.ground, scheme: scheme))
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    HomeChatsSearchTabBar(design: design, tabs: HomeChatsSearchTab.allCases,
                                          selection: $searchTab, title: tabTitle)
                }
                .accessibilityIdentifier("home.list")
            }
        }
        .background(atum.color(.ground, scheme: scheme).ignoresSafeArea())
        // After the layer is in the hierarchy, so the field can take focus.
        .onAppear { DispatchQueue.main.async { searchFocused = true } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.search.screen")
    }

    /// The Kit search field and the glass close button (44) beside it.
    private var searchHeaderRow: some View {
        HStack(spacing: atum.kit.space(.s2)) {
            HomeSearchField(query: search?.text ?? .constant(""),
                            prompt: scope == .deviceOnly ? searchWords.text(.phonePrivatePlaceholder)
                                : copy(.searchPlaceholder),
                            label: copy(.search), focused: $searchFocused)
            Button(action: endSearch) {
                // A text style, held to the 44 pt glass circle it sits in (as the plus).
                Image(atum.symbol(.close))
                    .font(.title3.weight(.light))
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(atum.color(.ink, scheme: scheme))
            .modifier(LiveGlass(design: design, radius: 22))
            .accessibilityLabel(copy(.closeSearch))
            .accessibilityIdentifier("home.search.close")
        }
        .padding(.horizontal, atum.kit.space(.s4))
        .padding(.top, 2)
        .padding(.bottom, atum.kit.space(.s2))
        .background(atum.color(.ground, scheme: scheme))
    }

    private func tabTitle(_ tab: HomeChatsSearchTab) -> String {
        switch tab {
        case .chats: copy(.chats)
        case .assistants: copy(.assistants)
        case .apps: copy(.apps)
        case .messages: copy(.messages)
        }
    }

    /// Chats. Empty field: the faces row (favourites, then recent activity)
    /// and Recent chats. Typing: the roster's matches, then People and
    /// Channels and teams (desktop's global search block), each collapsed to
    /// three with "See all" when more than one has something.
    @ViewBuilder private func chatsTab(now: Date) -> some View {
        if !hasQuery {
            quickFilterChips
        }
        if !hasQuery, let filter = searchQuickFilter {
            // SMALL1: a chosen chip lists its chats in place of the faces
            // and recents, under the chip's own name.
            let rows = HomeChatsSearchPolicy.quickFiltered(filteredRows, by: filter)
            rosterSection(searchWords.filter(filter), section: .chats, rows: rows, collapses: false, now: now)
            if rows.isEmpty { noResultsRow(coverage: nil) }
        } else if !hasQuery {
            let faces = HomeChatsSearchPolicy.faces(filteredRows)
            if !faces.isEmpty {
                HomeChatsSearchFaces(design: design, rows: faces,
                                     loadMatrixThumbnail: actions.loadMatrixThumbnail, open: openFace)
                    .padding(.vertical, atum.kit.space(.s2))
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            let recents = HomeChatsSearchPolicy.recents(filteredRows, opened: searchOpened,
                                                        excluding: Set(faces.map(\.id)))
            rosterSection(copy(.recentChats), section: .recent, rows: recents, collapses: false, now: now)
        } else {
            searchingLine
            let matches = HomeChatsSearchPolicy.matches(filteredRows, query: rosterQuery, locale: searchLocale)
            let people = shownPeople
            let channels = shownChannels
            let collapses = HomeChatsSearchPolicy.collapses(
                sectionCount: [matches.count, people.count, channels.count].filter { $0 > 0 }.count)
            rosterSection(copy(.chats), section: .chats, rows: matches, collapses: collapses, now: now)
            peopleResults(people, collapses: collapses)
            channelResults(channels, collapses: collapses)
            if !globalSearching, matches.isEmpty, people.isEmpty, channels.isEmpty {
                noResultsRow(coverage: nil)
            }
        }
    }

    /// SMALL1: Unread and Favourites, the S16 filters the funnel held, as
    /// quick chips at the top of the empty Chats tab.
    @ViewBuilder private var quickFilterChips: some View {
        let chips = HomeChatsSearchPolicy.quickFilterChips(filteredRows, selected: searchQuickFilter)
        if !chips.isEmpty {
            HomeChatsSearchQuickFilters(design: design, filters: chips, selected: searchQuickFilter,
                                        title: { searchWords.filter($0) }) { tapped in
                searchQuickFilter = HomeChatsSearchPolicy.toggled(searchQuickFilter, tapping: tapped)
            }
            .padding(.top, atum.kit.space(.s2))
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    /// Assistants or Apps: every one while the field is empty (an app not
    /// started yet included), the roster's matches while typing.
    @ViewBuilder private func rosterTab(_ tab: HomeChatsSearchTab, now: Date) -> some View {
        let all = HomeChatsSearchPolicy.rows(filteredRows, in: tab)
        let rows = hasQuery ? HomeChatsSearchPolicy.matches(all, query: rosterQuery, locale: searchLocale) : all
        rosterSection(tabTitle(tab), section: tab == .apps ? .apps : .assistants, rows: rows,
                      collapses: false, now: now)
        if hasQuery, rows.isEmpty { noResultsRow(coverage: nil) }
    }

    /// Messages: the Plain chats / Private · This device scope (it lived in
    /// the funnel until SRCH1) on top, then hits grouped by chat, Files, and
    /// the one coverage line of a finished search.
    @ViewBuilder private func messagesTab(now: Date) -> some View {
        if search?.offersDeviceScope == true { scopePicker }
        if hasQuery {
            searchingLine
            let files = shown.files
            let collapses = HomeChatsSearchPolicy.collapses(
                sectionCount: [shown.messages.count, files.count].filter { $0 > 0 }.count)
            messageResults(collapses: collapses, now: now)
            eventResults(.files, results: files, collapses: collapses)
            if let coverage = shown.coverage {
                if shown.messages.isEmpty, files.isEmpty {
                    noResultsRow(coverage: coverage)
                } else {
                    HomeSearchCoverageLine(design: design, line: coverage)
                        .padding(.vertical, atum.kit.space(.s4))
                        .listRowInsets(EdgeInsets(top: 0, leading: atum.kit.space(.s5), bottom: 0,
                                                  trailing: atum.kit.space(.s5)))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
        }
    }

    /// S2's scope as a native segmented choice. Choosing clears the field
    /// before anything is typed in the new scope and focuses it.
    private var scopePicker: some View {
        Picker(selection: Binding(get: { scope }, set: { selectSearchScope($0) })) {
            Text(verbatim: searchWords.text(.plain)).tag(GlobalChatSearchScope.plain)
            Text(verbatim: searchWords.text(.device)).tag(GlobalChatSearchScope.deviceOnly)
        } label: {
            Text(verbatim: searchWords.text(.searchIn))
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("home.search.scope")
        .padding(.vertical, atum.kit.space(.s2))
        .listRowInsets(EdgeInsets(top: 0, leading: atum.kit.space(.s4), bottom: 0, trailing: atum.kit.space(.s4)))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    @ViewBuilder private var searchingLine: some View {
        if globalSearching {
            Text(verbatim: copy(.searching))
                .font(.footnote)
                .foregroundStyle(atum.color(.muted, scheme: scheme))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, atum.kit.space(.s2))
                .accessibilityIdentifier("home.people.searching")
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
    }

    /// The items a section draws now and whether it offers "See all".
    private func visibleItems<Item>(_ items: [Item], section: HomeChatsSearchSection,
                                    collapses: Bool) -> (shown: [Item], seeAll: Bool) {
        HomeChatsSearchPolicy.visible(items, collapses: collapses,
                                      expanded: searchExpanded.contains(section.key(in: searchTab)))
    }

    private func sectionHeader(_ title: String, section: HomeChatsSearchSection, seeAll: Bool) -> some View {
        let key = section.key(in: searchTab)
        var expand: (() -> Void)?
        if seeAll { expand = { _ = searchExpanded.insert(key) } }
        return HomeChatsSearchSectionHeader(design: design, title: title, id: section.rawValue,
                                            seeAllTitle: seeAll ? copy(.seeAll) : nil, seeAll: expand)
            .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 16))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }

    @ViewBuilder private func rosterSection(_ title: String, section: HomeChatsSearchSection, rows: [HomeRow],
                                            collapses: Bool, now: Date) -> some View {
        if !rows.isEmpty {
            let visible = visibleItems(rows, section: section, collapses: collapses)
            sectionHeader(title, section: section, seeAll: visible.seeAll)
            ForEach(visible.shown) { row in
                rowButton(row, now: now, fromSearch: true)
            }
        }
    }

    private func openFace(_ row: HomeRow) {
        recordOpenedFromSearch(row.roomID)
        actions.openRoom(row.roomID)
    }

    private func recordOpenedFromSearch(_ roomID: String) {
        openingFromSearch = searchPresented
        searchOpened = HomeChatsSearchPolicy.recordOpened(roomID, in: searchOpened)
    }

    /// A result that opened outside Chats (a Team Space channel or company
    /// message) ends the search; a chat pushed over it leaves it for Back.
    private func searchOpenSettled() {
        if router.selectedTab != .home { endSearch() }
    }

    @ViewBuilder private func channelResults(_ channels: [HomeSearchChannel], collapses: Bool) -> some View {
        if !channels.isEmpty {
            let visible = visibleItems(channels, section: .channels, collapses: collapses)
            sectionHeader(copy(.channels), section: .channels, seeAll: visible.seeAll)
            ForEach(visible.shown) { channel in
                // Desktop selects the room; a Team Space room opens in Team Space.
                Button {
                    actions.openRoom(channel.roomID)
                    searchOpenSettled()
                } label: {
                    HomeSearchChannelRow(design: design, channel: channel)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("home.channels.\(channel.roomID)")
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
    }

    /// M1: Messages, one card per chat, newest hit first; personal, company
    /// and device hits share one shape. The roster's name and face win.
    @ViewBuilder private func messageResults(collapses: Bool, now: Date) -> some View {
        if !shown.messages.isEmpty {
            let visible = visibleItems(shown.messages, section: .messages, collapses: collapses)
            sectionHeader(copy(.messages), section: .messages, seeAll: visible.seeAll)
            ForEach(visible.shown) { group in
                let row = presentation.rows.first { $0.roomID == group.roomID && !$0.isInvitation }
                let name = row?.name ?? group.hits.first?.roomName ?? ""
                HomeMessageGroupCard(design: design, group: group, roomName: name, query: query,
                                     time: { HomeTimeText.text(date: Date(timeIntervalSince1970: TimeInterval($0) / 1000),
                                                               now: now, design: design) },
                                     disabled: openingHitID != nil, open: openHit) {
                    if let row {
                        HomeAvatar(row: row, size: 24, loadMatrixThumbnail: actions.loadMatrixThumbnail)
                    } else {
                        AtumAvatar(kind: .group, name: name, size: 24)
                    }
                }
                .listRowInsets(EdgeInsets(top: atum.kit.space(.s1), leading: atum.kit.space(.s4),
                                          bottom: atum.kit.space(.s1), trailing: atum.kit.space(.s4)))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
    }

    /// Exact event placement (contract "Exact event placement"): the hit is
    /// rechecked against the scope it was found in, then its room opens at
    /// the event (a thread reply in its thread). A newer query or a closed
    /// search makes a late answer silent; a real failure is the generic error.
    private func openHit(_ hit: HomeMessageHit) {
        guard let search, openingHitID == nil else { return }
        let generation = search.generation
        let navigation = router.claimNavigation()
        let scope = search.scope
        openingHitID = hit.id
        Task { @MainActor in
            let opened: Bool
            if let messages = actions.messageSearch {
                opened = await messages.open(hit, scope, navigation) { search.isCurrent(generation) }
            } else if case let .company(result) = hit.origin, let global = actions.globalSearch {
                opened = await global.open(result, navigation) { search.isCurrent(generation) }
            } else {
                opened = false
            }
            openingHitID = nil
            if opened {
                recordOpenedFromSearch(hit.target.roomID)
                searchOpenSettled()
            } else if search.isCurrent(generation) {
                actionFailure &+= 1
                AccessibilityNotification.Announcement(copy(.errorGeneric)).post()
            }
        }
    }

    @ViewBuilder private func eventResults(_ section: HomeGlobalSearchSection, results: [CompanySearchResult],
                                           collapses: Bool) -> some View {
        if !results.isEmpty {
            let kind: HomeChatsSearchSection = section == .files ? .files : .messages
            let visible = visibleItems(results, section: kind, collapses: collapses)
            sectionHeader(copy(section == .files ? .files : .messages), section: kind, seeAll: visible.seeAll)
            ForEach(visible.shown) { result in
                Button { openResult(result) } label: {
                    HomeSearchEventRow(design: design, result: result, section: section)
                }
                .buttonStyle(.plain)
                .disabled(openingResultID != nil)
                .accessibilityIdentifier("home.\(section.rawValue).\(result.eventID)")
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
    }

    /// Desktop `openGlobalEvent`: the message is checked again, then its room
    /// opens. A failure is the generic error, as there.
    private func openResult(_ result: CompanySearchResult) {
        guard let global = actions.globalSearch, let search, openingResultID == nil else { return }
        let generation = search.generation
        let navigation = router.claimNavigation()
        openingResultID = result.id
        Task { @MainActor in
            let opened = await global.open(result, navigation) { search.isCurrent(generation) }
            openingResultID = nil
            if opened {
                searchOpenSettled()
            } else if search.isCurrent(generation) {
                actionFailure &+= 1
                AccessibilityNotification.Announcement(copy(.errorGeneric)).post()
            }
        }
    }

    @ViewBuilder private func peopleResults(_ people: [HomeGroupCandidate], collapses: Bool) -> some View {
        if !people.isEmpty {
            let visible = visibleItems(people, section: .people, collapses: collapses)
            sectionHeader(copy(.people), section: .people, seeAll: visible.seeAll)
            ForEach(visible.shown) { person in
                Button { openPerson(person) } label: {
                    HomeDiscoveryPersonRow(design: design, person: person,
                                           load: actions.peopleDiscovery?.loadMatrixThumbnail,
                                           handles: actions.peopleDiscovery?.handles,
                                           avatarSize: 52)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(openingPersonID != nil)
                .accessibilityIdentifier("home.people.\(person.id)")
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
    }

    /// Desktop `openGlobalPerson`: the direct chat with them, made if it does
    /// not exist yet, then opened. A failure is the generic error, as there.
    private func openPerson(_ person: HomeGroupCandidate) {
        guard let discovery = actions.peopleDiscovery, openingPersonID == nil else { return }
        openingPersonID = person.id
        Task { @MainActor in
            let result = await discovery.open(person.id)
            openingPersonID = nil
            if case let .openRoom(roomID) = result {
                recordOpenedFromSearch(roomID)
                actions.openRoom(roomID)
            } else {
                actionFailure &+= 1
                AccessibilityNotification.Announcement(copy(.errorGeneric)).post()
            }
        }
    }

    /// M1 decision 6: one line, one hint, and the coverage line again so the
    /// person knows what was searched.
    private func noResultsRow(coverage: ChatSearchCoverageLine?) -> some View {
        ContentUnavailableView {
            Label(copy(.emptySearch), image: atum.symbol(.search))
        } description: {
            Text(copy(.emptySearchHint))
        } actions: {
            if let coverage {
                HomeSearchCoverageLine(design: design, line: coverage)
            }
        }
        .foregroundStyle(atum.color(.soft, scheme: scheme))
        .padding(.top, atum.kit.space(.s6))
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .accessibilityIdentifier("home.search.empty")
    }

    private func copy(_ key: HomeCopyKey, _ arguments: [AtumCopy.Argument] = []) -> String {
        design.text(key.rawValue, arguments: arguments)
    }
}

/// Home search's People section: desktop's roster global search
/// (`apps/desktop/src/matrix/roster-global-search.ts`, rendered in
/// `app.tsx`'s roster). While the Home search holds two or more characters it
/// asks the people directory once per query, 250 ms after typing stops, and
/// shows the people found that are not already one of your chats.
enum HomePeopleSearchPolicy {
    /// Desktop asks from two characters (`[...text].length < 2`, code points).
    static let minimumLength = 2
    /// Desktop's `createMatrixRosterGlobalSearch(bridges, delay = 250)`.
    static let debounce: Duration = .milliseconds(250)

    /// The trimmed query the directory is asked for, or nil while it is too
    /// short to ask.
    static func term(_ query: String) -> String? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.count >= minimumLength ? text : nil
    }

    /// Desktop's `globalPeople`: people only (the model already leaves out
    /// this account, its assistants and app bots), and nobody you already
    /// have a direct chat with (`directRoomWith`). Each identity once.
    static func shown(_ found: [HomeGroupCandidate],
                      hasDirectChat: (String) -> Bool) -> [HomeGroupCandidate] {
        var seen = Set<String>()
        return found.filter { person in
            person.kind == .person && !hasDirectChat(person.id) && seen.insert(person.id).inserted
        }
    }
}

extension HomeRow {
    /// S16's view of a row: a real, openable joined room (no invitation,
    /// draft or waiting agent), its badge input and
    /// its `m.favourite` tag (`isPinned`).
    var filterRow: ChatRoomListFilter.Row {
        ChatRoomListFilter.Row(
            hasRoom: canOpen && !isInvitation && !isFounderDraft && !awaitsStart
                && !isWaitingForRoom,
            badge: badgeInput, isFavourite: isPinned)
    }
}

enum HomeSearch {
    static func normalize(_ source: String, locale: Locale) -> String {
        source.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: locale)
            .replacingOccurrences(of: "đ", with: "d")
            .replacingOccurrences(of: "Đ", with: "D")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private struct HomeBadgeUpdate: Equatable {
    let state: HomeLoadState
    let count: Int
    let isActive: Bool
}

/// The Kit search field (`.ak-field--search`): a full-radius capsule on
/// `fill-quiet` with no ring, the magnifier (16, light) and placeholder in
/// ink-3, the query in `.body` ink; 44 pt tall on the phone (Kit regular
/// control height). `prompt` is the placeholder drawn in the field, `label`
/// its spoken name (desktop's `placeholder` and `aria-label`). HDR1: the
/// same field leads Discover's and Drive's root header rows
/// (`PhoneRootHeader`), with their own `identifier`.
struct HomeSearchField: View {
    @Binding var query: String
    let prompt: String
    let label: String
    var focused: FocusState<Bool>.Binding
    var identifier = "home.search"
    /// Return's action before editing ends (Team Space's message search).
    var submit: (() -> Void)? = nil
    @Environment(\.atum) private var atum
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let atum {
            HStack(spacing: 8) {
                // The text style beside the field's, so it scales with the prompt.
                Image(atum.symbol(.search))
                    .font(.callout.weight(.light))
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .accessibilityHidden(true)
                // Vertical, so the prompt wraps instead of clipping at large
                // text sizes (the accessibility audit); Return never adds a line.
                TextField(text: $query,
                          prompt: Text(verbatim: prompt).foregroundStyle(atum.color(.muted, scheme: scheme)),
                          axis: .vertical) {
                    EmptyView()
                }
                .lineLimit(1...3)
                .onChange(of: query) { _, value in
                    guard value.contains("\n") else { return }
                    query = value.replacingOccurrences(of: "\n", with: "")
                    focused.wrappedValue = false
                    submit?()
                    // Return ends editing as Cancel does (SMALL1): inside a
                    // root `safeAreaBar` the focus binding alone can leave
                    // the field first responder with the keyboard up.
                    Self.endEditing()
                }
                .focused(focused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityLabel(label)
                .accessibilityIdentifier(identifier)
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(atum.symbol(.close))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .accessibilityLabel(Text(verbatim: label))
                    .accessibilityIdentifier(identifier + ".clear")
                }
            }
            .font(.body)
            .foregroundStyle(atum.color(.ink, scheme: scheme))
            .padding(.horizontal, atum.kit.space(.s3))
            .frame(maxWidth: .infinity, minHeight: atum.kit.phoneControlHeight(.regular))
            .background(atum.kitColor(.fillQuiet, scheme: scheme), in: Capsule())
        }
    }

    /// Ends editing in the field: the keyboard goes down and the field gives
    /// up first responder, as the focus binding intends.
    @MainActor static func endEditing() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

/// What Start chat pushes.
private enum HomeStartChatRoute: Hashable {
    /// Add friend, with the @name typed in the sheet's search (nil from the
    /// footer button).
    case addFriend(String?)
    case newGroup
}

private struct HomeStartChatSheet: View {
    let design: LiveDesign
    let rows: [HomeRow]
    let actions: HomeActions
    let onOpenFounderDraft: () -> Void
    /// REQ-CONTACT-MANAGEMENT-01: closes this sheet and opens Contacts.
    var onOpenContacts: () -> Void = {}
    let dismiss: () -> Void

    /// A pushed screen (Add friend with the typed @name, New group).
    @State private var path = [HomeStartChatRoute]()
    @State private var findingAddress = false
    @State private var findAddressFailed = false
    @Environment(\.dismiss) private var systemDismiss
    @Environment(\.colorScheme) private var scheme

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                // REQ-CONTACT-MANAGEMENT-01: Contacts first, beside the
                // creation actions, while not searching.
                if !isSearching, actions.personalContacts != nil {
                    Section { contactsRow }
                }
                // Desktop `start-chat.tsx`: Assistants · People (people, then
                // groups, then an inline "New group") · Apps.
                section(.assistants, rows: assistants)
                section(.people, rows: people + groups) {
                    if !isSearching, actions.newGroup != nil { newGroupRow }
                }
                section(.apps, rows: apps)
                if let findable = query.findable, canFindPeople {
                    Section { findRow(findable) }
                }
            }
            .overlay {
                if isSearching, pickable.isEmpty, query.findable == nil || !canFindPeople {
                    ContentUnavailableView {
                        Text(verbatim: copy(.noMatches))
                    } description: {
                        if canFindPeople { Text(verbatim: copy(.noMatchesHint)) }
                    }
                    .accessibilityIdentifier("home.startChat.noMatches")
                }
            }
            .navigationDestination(for: HomeStartChatRoute.self) { route in
                destination(route)
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(atum.color(.ground, scheme: scheme))
            // TOUCH1 (spec X11): a drag hides the search keyboard at once.
            .scrollDismissesKeyboard(.immediately)
            .phoneScreenName(copy(.startTitle))
            .searchable(text: $queryText, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: Text(verbatim: copy(.startSearch)))
            // Return picks the first row, else finds the typed @name (desktop).
            .onSubmit(of: .search) { submitSearch() }
            .safeAreaInset(edge: .bottom, spacing: 0) { creationActions }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { close() }
                        .accessibilityLabel(copy(.cancel))
                }
            }
        }
        .atumDesign(visual: atum)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("home.startChat")
    }

    @ViewBuilder
    private func section(_ key: StartChatCopyKey, rows: [HomeRow]) -> some View {
        section(key, rows: rows) { EmptyView() }
    }

    @ViewBuilder
    private func section<Extra: View>(_ key: StartChatCopyKey, rows: [HomeRow],
                                      @ViewBuilder extra: () -> Extra) -> some View {
        let extra = extra()
        let hasExtra = !isSearching && key == .people && actions.newGroup != nil
        if !rows.isEmpty || hasExtra {
            Section(copy(key)) {
                ForEach(rows) { row in
                    Button {
                        if row.isFounderDraft {
                            close()
                            onOpenFounderDraft()
                        } else {
                            close()
                            actions.openRoom(row.roomID)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            // Home's own face: photos, marks, Atum's logo,
                            // the raven and app tiles (desktop `start-chat.tsx`).
                            HomeAvatar(row: row, size: 36,
                                       loadMatrixThumbnail: actions.loadMatrixThumbnail)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(verbatim: row.name)
                                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                                        .lineLimit(1)
                                    if row.showsMainAssistantBadge { mainAssistantBadge }
                                }
                                if let caption = caption(for: row) {
                                    Text(verbatim: caption)
                                        .font(.caption)
                                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 8)
                        }
                        .frame(minHeight: 44)
                        .accessibilityElement(children: .combine)
                    }
                    .disabled(!row.canOpen && !row.isFounderDraft)
                    .accessibilityIdentifier("home.startChat.row.\(row.id)")
                    .requestingHandles(row.partnerUserID.map { [$0] } ?? [], from: actions.handles)
                }
                extra
            }
        }
    }

    /// Desktop's captions: a person's @handle (`PersonHandleLine`), a
    /// group's "N members", and an assistant whose chat is still on its way
    /// says so ("Getting ready") instead of being left out.
    private func caption(for row: HomeRow) -> String? {
        if row.kind == .person, !row.isFounder {
            return PersonHandleText.line(row.handle, name: row.name)
        }
        if row.kind == .group, let count = row.memberCount {
            return design.text(StartChatCopyKey.members.rawValue,
                               arguments: [.number(Int64(max(1, count)))])
        }
        if row.kind.isAssistant, row.isWaitingForRoom {
            let preview = HomePreviewText.text(row.preview, design: design)
            return preview.isEmpty ? nil : preview
        }
        return nil
    }

    private var newGroupRow: some View {
        NavigationLink(value: HomeStartChatRoute.newGroup) {
            HStack(spacing: 12) {
                Image(atum.symbol(.users))
                    .font(.body)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .frame(width: 36, height: 36)
                    .background(atum.kitColor(.fillQuiet, scheme: scheme), in: Circle())
                    .accessibilityHidden(true)
                Text(verbatim: copy(.newGroup))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
            }
            .frame(minHeight: 44)
        }
        .accessibilityIdentifier("home.startChat.newGroup")
    }

    private var contactsRow: some View {
        Button {
            close()
            onOpenContacts()
        } label: {
            HStack(spacing: atum.kit.space(.s3)) {
                Image(atum.symbol(.user))
                    .font(.body)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .frame(width: 36, height: 36)
                    .background(atum.kitColor(.fillQuiet, scheme: scheme), in: Circle())
                    .accessibilityHidden(true)
                Text(verbatim: PersonalContactsCopy.text(.title, design: design))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                Spacer(minLength: 0)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("home.startChat.contacts")
    }

    /// "Find @x on Atum": an @name goes to Add friend, already searching; a
    /// full Matrix address is opened directly, as desktop accepts it quietly.
    private func findRow(_ findable: String) -> some View {
        Button { find() } label: {
            HStack(spacing: 12) {
                Group {
                    if findingAddress {
                        ProgressView()
                    } else {
                        Image(atum.symbol(.search))
                            .font(.body)
                            .foregroundStyle(atum.color(.ink, scheme: scheme))
                    }
                }
                .frame(width: 36, height: 36)
                .background(atum.kitColor(.fillQuiet, scheme: scheme), in: Circle())
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: copy(.findOnAtum, [.text(findable)]))
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .lineLimit(1)
                    if findAddressFailed {
                        Text(verbatim: copy(.startFailed))
                            .font(.caption)
                            .foregroundStyle(atum.color(.danger, scheme: scheme))
                    }
                }
            }
            .frame(minHeight: 44)
        }
        .disabled(findingAddress)
        .accessibilityIdentifier("home.startChat.find")
    }

    @ViewBuilder private func destination(_ route: HomeStartChatRoute) -> some View {
        switch route {
        case let .addFriend(handle):
            if let addFriend = actions.addFriend {
                HomeAddFriendView(design: design, submit: addFriend, discovery: actions.peopleDiscovery,
                                  initialHandle: handle, privateChat: actions.privateChat) { roomID in
                    close()
                    actions.openRoom(roomID)
                }
            }
        case .newGroup:
            if let newGroup = actions.newGroup {
                HomeNewGroupView(design: design, actions: newGroup, privateChat: actions.privateChat) { roomID in
                    close()
                    actions.openRoom(roomID)
                }
            }
        }
    }

    private var canFindPeople: Bool { actions.addFriend != nil }
    private var isSearching: Bool { query != .empty }

    private func submitSearch() {
        if let first = pickable.first {
            close()
            if first.isFounderDraft { onOpenFounderDraft() } else { actions.openRoom(first.roomID) }
        } else if query.findable != nil, canFindPeople {
            find()
        }
    }

    private func find() {
        switch query {
        case let .handle(handle):
            path.append(.addFriend(handle))
        case let .matrixID(userID):
            guard let discovery = actions.peopleDiscovery, !findingAddress else { return }
            findingAddress = true
            findAddressFailed = false
            Task { @MainActor in
                let result = await discovery.open(userID)
                findingAddress = false
                if case let .openRoom(roomID) = result {
                    close()
                    actions.openRoom(roomID)
                } else {
                    findAddressFailed = true
                }
            }
        case .empty, .text:
            break
        }
    }

    private var mainAssistantBadge: some View {
        Image(atum.symbol(.starFilled))
            .font(.footnote)
            .foregroundStyle(atum.kitColor(.ink3, scheme: scheme))
            .accessibilityIdentifier("home.startChat.mainAssistant")
            .accessibilityLabel(Text(verbatim: design.text(StartChatCopyKey.mainAgent.rawValue)))
    }

    @ViewBuilder private var creationActions: some View {
        if actions.addFriend != nil || actions.newAssistant != nil {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    creationActionViews
                }
                VStack(spacing: 8) { creationActionViews }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(atum.color(.ground, scheme: scheme))
            .overlay(alignment: .top) {
                Rectangle().fill(atum.color(.frame, scheme: scheme)).frame(height: 0.5)
            }
        }
    }

    @ViewBuilder private var creationActionViews: some View {
        if let newAssistant = actions.newAssistant {
            NavigationLink {
                AssistantNewSheet(design: design, actions: newAssistant, close: close) { roomID in
                    close()
                    actions.openRoom(roomID)
                }
            } label: {
                creationLabel(.newAssistant, glyph: .plus)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("home.startChat.newAssistant")
        }
        if actions.addFriend != nil {
            NavigationLink(value: HomeStartChatRoute.addFriend(nil)) {
                creationLabel(.addFriend, glyph: .userCircle)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("home.startChat.addFriend")
        }
    }

    private func creationLabel(_ key: StartChatCopyKey, glyph: AtumGlyph) -> some View {
        Label(copy(key), image: atum.symbol(glyph))
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .frame(minHeight: 44)
    }

    /// The typed text, and what it means (`StartChatQuery`).
    @State private var queryText = ""
    private var query: StartChatQuery { StartChatQuery.parse(queryText) }

    private var visibleRows: [HomeRow] {
        let locale = Locale(identifier: design.locale)
        let needle = HomeSearch.normalize(queryText, locale: locale)
        return rows.filter { row in
            // Every assistant is listed, one whose chat is still on its way
            // too (desktop lists every projected agent); it opens once ready.
            !row.isInvitation && (row.canOpen || (row.kind.isAssistant && row.isWaitingForRoom))
                && (needle.isEmpty || HomeSearch.normalize(row.name, locale: locale).contains(needle)
                    || PersonHandleText.matches(row.handle, needle: needle))
        }
    }

    /// What Return picks: the first row that opens, in the sheet's order.
    private var pickable: [HomeRow] {
        (assistants + people + groups + apps).filter { $0.canOpen || $0.isFounderDraft }
    }

    private var assistants: [HomeRow] { visibleRows.filter(\.kind.isAssistant) }
    private var people: [HomeRow] { visibleRows.filter { $0.kind == .person } }
    private var groups: [HomeRow] { visibleRows.filter { $0.kind == .group } }
    private var apps: [HomeRow] { visibleRows.filter { $0.kind == .app } }

    private func copy(_ key: StartChatCopyKey, _ arguments: [AtumCopy.Argument] = []) -> String {
        design.text(key.rawValue, arguments: arguments)
    }

    private func close() {
        dismiss()
        systemDismiss()
    }
}

private struct HomeAddFriendView: View {
    let design: LiveDesign
    let submit: (String) async -> HomeAddFriendResult
    var discovery: HomePeopleDiscoveryActions? = nil
    /// HC-5: Start chat's "Find @x on Atum" arrives with the @name typed and
    /// the search already started, as desktop's `onFindPerson(query)`.
    var initialHandle: String? = nil
    var privateChat: PrivateChatActions? = nil
    let openRoom: (String) -> Void

    private enum Presentation: Equatable {
        case idle
        case searching
        case notFound(String)
        case notMessageable
        case rateLimited(Int?)
        case searchFailed
        case startFailed
        /// S9: a private start was refused with one line.
        case privateRefused(PrivateChatCreateResult)
    }

    @State private var makePrivate = false
    @State private var privateShown = false

    @State private var matches = [HomeGroupCandidate]()
    @State private var directoryFailed = false
    @State private var query = ""
    @State private var presentation: Presentation = .idle
    @State private var request: Task<Void, Never>?
    @State private var startsWhenFilled = false
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var handle: String? { HomeAddFriendPolicy.handle(query)?.rawValue }

    var body: some View {
        Form {
            Section {
                Text(copy(.addFriendBody))
                    .foregroundStyle(atum.color(.muted, scheme: scheme))

                TextField(copy(.handlePlaceholder), text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($focused)
                    .accessibilityLabel(copy(.handleLabel))
                    .accessibilityIdentifier("home.addFriend.handle")
                    .onSubmit { start() }
            } header: {
                Text(copy(.handleLabel))
            }

            Section {
                Button { start() } label: {
                    HStack(spacing: 8) {
                        if presentation == .searching { ProgressView() }
                        Text(actionLabel)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 44)
                }
                .disabled(handle == nil || presentation == .searching)
                .accessibilityIdentifier("home.addFriend.find")
            }

            PrivateChatOptionSection(design: design, shown: privateShown, isOn: $makePrivate,
                                     disabled: presentation == .searching)

            // A private chat starts only from an exact handle lookup, so the
            // directory suggestions step aside while Private is on.
            if !matches.isEmpty, !makePrivate {
                Section(copy(.people)) {
                    ForEach(matches) { person in
                        Button {
                            guard let discovery, presentation != .searching else { return }
                            presentation = .searching
                            request = Task { @MainActor in
                                let result = await discovery.open(person.id)
                                guard !Task.isCancelled else { return }
                                if case let .openRoom(roomID) = result { openRoom(roomID) }
                                else { presentation = .startFailed }
                            }
                        } label: {
                            HomeDiscoveryPersonRow(design: design, person: person, load: discovery?.loadMatrixThumbnail,
                                                   handles: discovery?.handles)
                        }
                        .disabled(presentation == .searching)
                    }
                }
            }
            if directoryFailed {
                Text(copy(.searchFailed)).foregroundStyle(atum.color(.danger, scheme: scheme))
            }
            if let notice {
                Section {
                    Text(notice)
                        .foregroundStyle(noticeIsFailure
                            ? atum.color(.danger, scheme: scheme)
                            : atum.color(.muted, scheme: scheme))
                        .accessibilityIdentifier("home.addFriend.notice")
                }
            }
        }
        .privateChatReadiness(privateChat, shown: $privateShown, isOn: $makePrivate)
        .scrollContentBackground(.hidden)
        .background(atum.color(.ground, scheme: scheme))
        .phoneScreenName(copy(.addFriendTitle))
        .task(id: query) {
            matches = []
            directoryFailed = false
            guard let discovery, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            let found = await discovery.search(query)
            guard !Task.isCancelled else { return }
            matches = found ?? []
            directoryFailed = found == nil
        }
        .onAppear {
            if let initialHandle, query.isEmpty {
                // The search starts once the typed @name has landed (below),
                // so the edit that puts it there does not cancel it.
                startsWhenFilled = true
                query = initialHandle
            } else {
                focused = true
            }
        }
        .onChange(of: query) { _, _ in
            request?.cancel()
            request = nil
            presentation = .idle
            if startsWhenFilled {
                startsWhenFilled = false
                start()
            }
        }
        .onDisappear {
            request?.cancel()
            request = nil
        }
    }

    private var actionLabel: String {
        guard presentation != .searching else { return copy(.searching) }
        guard let handle else { return copy(.find) }
        return copy(.findOnAtum, [.text(handle)])
    }

    private var notice: String? {
        switch presentation {
        case .idle, .searching: nil
        case let .notFound(handle): copy(.notFound, [.text(handle)])
        case .notMessageable: copy(.noAddress)
        case let .rateLimited(seconds?): copy(.rateLimited, [.number(Int64(max(0, seconds)))])
        case .rateLimited(nil): copy(.rateLimitedSoon)
        case .searchFailed: copy(.searchFailed)
        case .startFailed: copy(.startFailed)
        case let .privateRefused(result): result.notice(SecurityCopy(design: design)) ?? copy(.startFailed)
        }
    }

    private var noticeIsFailure: Bool {
        switch presentation {
        case .idle, .searching: false
        default: true
        }
    }

    private func start() {
        guard let handle, presentation != .searching else { return }
        request?.cancel()
        presentation = .searching
        if makePrivate, let privateChat {
            request = Task { @MainActor in
                let result = await privateChat.createDirect(handle)
                guard !Task.isCancelled else { return }
                request = nil
                switch result {
                case let .openRoom(roomID): openRoom(roomID)
                case let .notFound(handle): presentation = .notFound(handle)
                case let .rateLimited(seconds): presentation = .rateLimited(seconds)
                case .failed: presentation = .startFailed
                case .peopleOnly, .notReady: presentation = .privateRefused(result)
                }
            }
            return
        }
        request = Task { @MainActor in
            let result = await submit(handle)
            guard !Task.isCancelled else { return }
            request = nil
            switch result {
            case let .openRoom(roomID): openRoom(roomID)
            case let .notFound(handle): presentation = .notFound(handle)
            case .notMessageable: presentation = .notMessageable
            case let .rateLimited(seconds): presentation = .rateLimited(seconds)
            case .searchFailed: presentation = .searchFailed
            case .startFailed: presentation = .startFailed
            }
        }
    }

    private func copy(_ key: StartChatCopyKey,
                      _ arguments: [AtumCopy.Argument] = []) -> String {
        design.text(key.rawValue, arguments: arguments)
    }
}
/** Preserve user-visible identity, state and recovery behavior across connection changes. */
/// transcript in this app only. The first message makes the one chat and its invitation; until
/// then nothing exists on the server.
struct FounderDraftSheet: View {
    let design: LiveDesign
    let draft: FounderDraftActions
    let dismiss: () -> Void

    @State private var text = ""
    @State private var sending = false
    @State private var failed = false
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var placeholder: String {
        design.text("desktop.atum.composer.placeholderFor", arguments: [.text(draft.name)])
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(spacing: 10) {
                    FounderRavenAvatar(size: 72, fallbackName: draft.name)
                    HStack(spacing: 4) {
                        Text(verbatim: draft.name)
                            .font(.title3.weight(.semibold))
                        AppSeal(tier: .official, placement: .chatTitle, label: .officialAccount)
                    }
                    Text(verbatim: draft.subtitle)
                        .font(.subheadline)
                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                    Text(verbatim: draft.intro)
                        .font(.body)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .padding(.top, 6)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 24)
                .padding(.top, 28)

                Spacer(minLength: 24)

                if failed {
                    Text(verbatim: draft.unready)
                        .font(.footnote)
                        .foregroundStyle(atum.color(.danger, scheme: scheme))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, 6)
                        .accessibilityIdentifier("home.founderDraft.notice")
                }
                HStack(alignment: .bottom, spacing: 8) {
                    TextField(placeholder, text: $text, axis: .vertical)
                        .lineLimit(1...5)
                        .textFieldStyle(.plain)
                        .focused($focused)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(atum.color(.cell, scheme: scheme), in: Capsule())
                        .accessibilityLabel(Text(verbatim: placeholder))
                        .accessibilityIdentifier("home.founderDraft.composer")
                    Button(design.text("desktop.common.send")) { send() }
                        .buttonStyle(.borderedProminent)
                        .tint(atum.color(.ink, scheme: scheme))
                        .disabled(sending || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("home.founderDraft.send")
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
            .background(atum.color(.ground, scheme: scheme).ignoresSafeArea())
            .phoneScreenName(Text(verbatim: draft.name))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                        .accessibilityLabel(Text(verbatim: design.text("src.matrix.founder.founder-copy.FOUNDER_COPY.close")))
                }
            }
            .accessibilityIdentifier("home.founderDraft")
        }
        .onAppear { focused = true }
    }

    private func send() {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, !sending else { return }
        sending = true
        failed = false
        Task { @MainActor in
            let sent = await draft.send(body)
            sending = false
            if sent {
                dismiss()
            } else {
                failed = true
            }
        }
    }
}

private struct HomeNewGroupView: View {
    let design: LiveDesign
    let actions: HomeGroupActions
    var privateChat: PrivateChatActions? = nil
    let openRoom: (String) -> Void

    /// S9: off by default; the request UUID survives retries of one intent.
    @State private var makePrivate = false
    @State private var privateShown = false
    @State private var privateIntent: PhoneTrustPrivateGroupIntent?
    @State private var privateNotice: String?

    private enum LookupPresentation: Equatable {
        case idle, searching, notMessageable, failed
        case notFound(String)
        case rateLimited(Int?)
    }

    @State private var name = ""
    @State private var query = ""
    @State private var selected = Set<String>()
    @State private var discovered = [HomeGroupCandidate]()
    @State private var directoryMatches = [HomeGroupCandidate]()
    @State private var lookupPresentation: LookupPresentation = .idle
    @State private var lookupTask: Task<Void, Never>?
    @State private var creationTask: Task<Void, Never>?
    @State private var creating = false
    @State private var createFailed = false
    @FocusState private var nameFocused: Bool
    @Environment(\.colorScheme) private var scheme

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    ZStack {
                        AtumAvatar.shape(for: .group, size: 44).fill(atum.color(.cell, scheme: scheme))
                        Image(atum.symbol(.users))
                            .foregroundStyle(atum.color(.muted, scheme: scheme))
                    }
                    .frame(width: 44, height: 44)
                    .accessibilityHidden(true)
                    TextField(copy(.groupNamePlaceholder), text: $name)
                        .focused($nameFocused)
                        .accessibilityLabel(copy(.groupName))
                        .accessibilityIdentifier("home.newGroup.name")
                }
            }

            Section {
                TextField(copy(.handlePlaceholder), text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .accessibilityLabel(copy(.handleLabel))
                    .accessibilityIdentifier("home.newGroup.handle")
                    .onSubmit { lookup() }
                Button { lookup() } label: {
                    HStack(spacing: 8) {
                        if lookupPresentation == .searching { ProgressView() }
                        Text(lookupActionLabel)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: 44)
                }
                .disabled(findableHandle == nil || lookupPresentation == .searching
                          || selected.count >= HomeGroupPolicy.maximumInvites)
                .accessibilityIdentifier("home.newGroup.find")
                if let lookupNotice {
                    Text(lookupNotice)
                        .foregroundStyle(atum.color(.danger, scheme: scheme))
                        .accessibilityIdentifier("home.newGroup.lookupNotice")
                }
            } header: {
                Text(copy(.nameOnly))
            }

            if !people.isEmpty {
                Section(copy(.people)) {
                    ForEach(people) { candidateRow($0) }
                }
            }

            PrivateChatOptionSection(design: design, shown: privateShown, isOn: $makePrivate,
                                     disabled: creating)

            Section {
                // A private group's history starts at join; the shared-history
                // line describes only the plain default.
                if !makePrivate {
                    Text(copy(.historyShared))
                        .foregroundStyle(atum.color(.muted, scheme: scheme))
                }
                if let privateNotice {
                    Text(privateNotice)
                        .foregroundStyle(atum.color(.danger, scheme: scheme))
                        .accessibilityIdentifier("home.newGroup.privateNotice")
                }
                if selected.count >= HomeGroupPolicy.maximumInvites {
                    Text(copy(.groupFull))
                        .foregroundStyle(atum.color(.danger, scheme: scheme))
                }
                if createFailed {
                    Text(copy(.groupFailed))
                        .foregroundStyle(atum.color(.danger, scheme: scheme))
                        .accessibilityIdentifier("home.newGroup.failure")
                }
            }
        }
        .privateChatReadiness(privateChat, shown: $privateShown, isOn: $makePrivate)
        .scrollContentBackground(.hidden)
        .background(atum.color(.ground, scheme: scheme))
        .phoneScreenName(copy(.groupCreateTitle))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button { create() } label: {
                HStack(spacing: 8) {
                    if creating { ProgressView() }
                    Text(creating ? copy(.creating) : copy(.createGroup))
                }
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!canCreate)
            .accessibilityIdentifier("home.newGroup.create")
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(atum.color(.ground, scheme: scheme))
            .overlay(alignment: .top) {
                Rectangle().fill(atum.color(.frame, scheme: scheme)).frame(height: 0.5)
            }
        }
        .task(id: query) {
            directoryMatches = []
            guard let search = actions.search, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            let found = await search(query)
            guard !Task.isCancelled else { return }
            directoryMatches = found ?? []
            if found == nil { lookupPresentation = .failed }
        }
        .onAppear { nameFocused = true }
        .onChange(of: HomeNewGroupResetInput(name: name, makePrivate: makePrivate)) { _, _ in
            createFailed = false
            privateNotice = nil
        }
        .onChange(of: query) { _, _ in
            lookupTask?.cancel()
            lookupTask = nil
            lookupPresentation = .idle
        }
        .onDisappear {
            lookupTask?.cancel()
            creationTask?.cancel()
        }
    }

    private struct HomeNewGroupResetInput: Equatable {
        let name: String
        let makePrivate: Bool
    }

    private var candidates: [HomeGroupCandidate] {
        var seen = Set<String>()
        return (directoryMatches + discovered + actions.candidates).filter { seen.insert($0.id).inserted }
    }

    private var people: [HomeGroupCandidate] { candidates.filter { $0.kind == .person } }
    private var selectedCandidates: [HomeGroupCandidate] {
        candidates.filter { selected.contains($0.id) }
    }
    private var findableHandle: String? { HomeAddFriendPolicy.handle(query)?.rawValue }
    private var canCreate: Bool {
        !creating && HomeGroupPolicy.name(typed: name, selected: selectedCandidates) != nil
    }

    private func candidateRow(_ candidate: HomeGroupCandidate) -> some View {
        let isSelected = selected.contains(candidate.id)
        let canSelect = HomeGroupPolicy.canSelect(candidate, selected: selectedCandidates)
        return Button {
            createFailed = false
            nameFocused = false
            if isSelected { selected.remove(candidate.id) }
            else if canSelect {
                if !discovered.contains(where: { $0.id == candidate.id }) { discovered.append(candidate) }
                selected.insert(candidate.id)
            }
        } label: {
            HStack(spacing: 12) {
                HomeDiscoveryPersonRow(design: design, person: candidate, load: actions.loadMatrixThumbnail,
                                       handles: actions.handles)
                Spacer(minLength: 8)
                if isSelected {
                    Image(atum.symbol(.check))
                        .foregroundStyle(atum.color(.actionStrong, scheme: scheme))
                }
            }
            .frame(minHeight: 44)
        }
        .disabled(!isSelected && !canSelect)
        .accessibilityIdentifier("home.newGroup.member.\(candidate.id)")
    }

    private var lookupActionLabel: String {
        guard lookupPresentation != .searching else { return copy(.searching) }
        guard let handle = findableHandle else { return copy(.find) }
        return copy(.findOnAtum, [.text(handle)])
    }

    private var lookupNotice: String? {
        switch lookupPresentation {
        case .idle, .searching: nil
        case let .notFound(handle): copy(.notFound, [.text(handle)])
        case .notMessageable: copy(.noAddress)
        case let .rateLimited(seconds?): copy(.rateLimited, [.number(Int64(max(0, seconds)))])
        case .rateLimited(nil): copy(.rateLimitedSoon)
        case .failed: copy(.searchFailed)
        }
    }

    private func lookup() {
        guard let handle = findableHandle, lookupPresentation != .searching else { return }
        lookupTask?.cancel()
        lookupPresentation = .searching
        lookupTask = Task { @MainActor in
            let result = await actions.lookup(handle)
            guard !Task.isCancelled else { return }
            lookupTask = nil
            switch result {
            case let .candidate(candidate):
                if !candidates.contains(where: { $0.id == candidate.id }) {
                    discovered.append(candidate)
                }
                if HomeGroupPolicy.canSelect(candidate, selected: selectedCandidates) {
                    selected.insert(candidate.id)
                }
                query = ""
                lookupPresentation = .idle
            case let .notFound(handle): lookupPresentation = .notFound(handle)
            case .notMessageable: lookupPresentation = .notMessageable
            case let .rateLimited(seconds): lookupPresentation = .rateLimited(seconds)
            case .failed: lookupPresentation = .failed
            }
        }
    }

    private func create() {
        guard canCreate else { return }
        lookupTask?.cancel()
        creationTask?.cancel()
        creating = true
        createFailed = false
        privateNotice = nil
        let members = selectedCandidates
        if makePrivate, let privateChat,
           let groupName = HomeGroupPolicy.name(typed: name, selected: members) {
            let memberIDs = Set(members.map(\.id))
            var intent = privateIntent ?? PhoneTrustPrivateGroupIntent(name: groupName, memberIDs: memberIDs)
            let requestID = intent.requestID(name: groupName, memberIDs: memberIDs)
            privateIntent = intent
            creationTask = Task { @MainActor in
                let result = await privateChat.createGroup(groupName, members, requestID)
                guard !Task.isCancelled else { return }
                creationTask = nil
                creating = false
                switch result {
                case let .openRoom(roomID): openRoom(roomID)
                case .peopleOnly, .notReady: privateNotice = result.notice(SecurityCopy(design: design))
                case .notFound, .rateLimited, .failed: createFailed = true
                }
            }
            return
        }
        creationTask = Task { @MainActor in
            let result = await actions.create(name, members)
            guard !Task.isCancelled else { return }
            creationTask = nil
            creating = false
            switch result {
            case let .openRoom(roomID): openRoom(roomID)
            case .failed: createFailed = true
            }
        }
    }

    private func copy(_ key: StartChatCopyKey,
                      _ arguments: [AtumCopy.Argument] = []) -> String {
        design.text(key.rawValue, arguments: arguments)
    }
}

private struct HomeDebugBadgeValue: ViewModifier {
    let value: Int

    @ViewBuilder func body(content: Content) -> some View {
        #if DEBUG
        content.accessibilityValue("badge:\(value)")
        #else
        content
        #endif
    }
}

/// One roster row. `Equatable` (S3), so a row whose drawn inputs did not
/// change is skipped when Home's body runs again: the list wraps it in
/// `.equatable()`.
struct HomeRowView: View, Equatable {
    let design: LiveDesign
    let row: HomeRow
    let now: Date
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?
    let isJoining: Bool
    let isSearching: Bool
    /// The loader is a closure over the session, so it cannot be compared;
    /// only whether there is one can change what is drawn.
    private let loadsThumbnails: Bool

    init(design: LiveDesign, row: HomeRow, now: Date,
         loadMatrixThumbnail: ((String, Int) async -> Data?)?,
         isJoining: Bool, isSearching: Bool = false) {
        self.design = design
        self.row = row
        self.now = now
        self.loadMatrixThumbnail = loadMatrixThumbnail
        self.isJoining = isJoining
        self.isSearching = isSearching
        loadsThumbnails = loadMatrixThumbnail != nil
    }

    /// Everything the body draws from its stored values. The clock counts by
    /// the minute: the row shows a clock time or a day, never seconds, and
    /// the list's timeline hands a new `Date` on every pass. The environment
    /// (text size, scheme, assistant places) is tracked by SwiftUI apart
    /// from this.
    nonisolated static func == (lhs: HomeRowView, rhs: HomeRowView) -> Bool {
        lhs.design === rhs.design && lhs.row == rhs.row
            && clockMinute(lhs.now) == clockMinute(rhs.now)
            && lhs.isJoining == rhs.isJoining && lhs.isSearching == rhs.isSearching
            && lhs.loadsThumbnails == rhs.loadsThumbnails
    }

    nonisolated static func clockMinute(_ date: Date) -> Int {
        Int((date.timeIntervalSinceReferenceDate / 60).rounded(.down))
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var scheme
    @Environment(\.assistantPlaces) private var places

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                accessibleLayout
            } else {
                compactLayout
            }
        }
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(.isButton)
        .modifier(HomeRowDebugValue(isJoining: isJoining, isTyping: shownTyping != nil, showsTime: showsTime))
        .agentPlaceRead(roomID: row.kind.isAssistant ? row.roomID : nil)
    }

    /// Desktop's roster adornment (`roster-conversations.tsx:1200`): where
    /// an assistant is working, after its name. Unknown draws nothing.
    private var place: AgentPlaceProjection? {
        row.kind.isAssistant ? places.place(row.roomID) : nil
    }

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var messageText: String { HomePreviewText.text(row.preview, design: design) }
    /// A person's @handle stands in for the latest message while the chat
    /// is empty, and while searching (desktop `chatRowHandle`).
    private var handleLine: String? {
        guard row.kind == .person, !row.isFounder else { return nil }
        return PersonHandleText.chatRow(row.handle, name: row.name,
                                        hasMessages: !messageText.isEmpty, searching: isSearching)
    }
    private var previewText: String { handleLine ?? messageText }
    private var timeText: String {
        guard let date = row.latestEventAt else { return "" }
        return HomeTimeText.text(date: date, now: now, design: design)
    }

    /// Telegram's two lines, as desktop's roster draws them (#227, #245,
    /// #250): the name and its seal, then the time of the shown message;
    /// under them, the typing dots or the preview, then the muted bell, the
    /// badge and, for an assistant, where it works, flush under the time.
    private var compactLayout: some View {
        HStack(spacing: 12) {
            // The chat list's rows draw Atum's logo inset, as the desktop's
            // `roster-conversations.tsx` rows pass `inset`.
            HomeAvatar(row: row, size: 52, loadMatrixThumbnail: loadMatrixThumbnail)
                .environment(\.atumAvatarBrandInset, true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(verbatim: row.name)
                        .font(nameFont)
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .lineLimit(1)
                    if row.verification != nil {
                        AppSeal(tier: row.verification)
                            .accessibilityHidden(true)
                    }
                    Spacer(minLength: 8)
                    timeOrJoining
                }
                HStack(spacing: 6) {
                    secondLine(lineLimit: 1)
                    Spacer(minLength: 8)
                    trailingMarks
                }
            }
            .alignmentGuide(.listRowSeparatorLeading) { dimension in dimension[.leading] }
        }
    }

    /// The same order at accessibility sizes, stacked so nothing clips: the
    /// name, the typing dots or the preview, then the time and the marks.
    private var accessibleLayout: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                HomeAvatar(row: row, size: 52, loadMatrixThumbnail: loadMatrixThumbnail)
                    .environment(\.atumAvatarBrandInset, true)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(verbatim: row.name)
                        .font(nameFont)
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .lineLimit(2)
                    if row.verification != nil {
                        AppSeal(tier: row.verification)
                            .accessibilityHidden(true)
                    }
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                secondLine(lineLimit: 2)
            }
            HStack(spacing: 8) {
                timeOrJoining
                trailingMarks
            }
        }
    }

    /// Desktop `RosterTypingIndicator` in place of the preview and its send
    /// state while someone types (never while searching); else the preview.
    @ViewBuilder private func secondLine(lineLimit: Int) -> some View {
        if let typing = shownTyping {
            RosterTypingIndicator(design: design, typing: typing, lineLimit: lineLimit)
        } else {
            if row.isWaitingForRoom {
                ProgressView()
                    .controlSize(.mini)
                    .accessibilityHidden(true)
            } else if handleLine == nil {
                sendStateGlyph
            }
            Text(verbatim: previewText.isEmpty ? " " : previewText)
                .font(.subheadline)
                .foregroundStyle(atum.color(.muted, scheme: scheme))
                .lineLimit(lineLimit)
        }
    }

    /// The muted bell, the badge, then an assistant's place in a badge-wide
    /// slot whose trailing edge meets the time's above it.
    @ViewBuilder private var trailingMarks: some View {
        if row.isMuted {
            Image(atum.symbol(.bellOff))
                .font(.footnote)
                .foregroundStyle(atum.color(.muted, scheme: scheme))
                .accessibilityHidden(true)
        }
        HomeBadgeView(design: design, badge: row.badge, pinned: row.isPinned)
        if let place {
            AgentPlaceGlyph(place: place, design: design)
                .frame(minWidth: Self.placeSlot, alignment: .trailing)
        }
    }

    /// The badge pill's own minimum width.
    private static let placeSlot: CGFloat = 20

    @ViewBuilder private var sendStateGlyph: some View {
        switch row.preview.sendState {
        case .sent:
            EmptyView()
        case .sending:
            Image(atum.symbol(.clock))
                .font(.caption)
                .foregroundStyle(atum.color(.muted, scheme: scheme))
                .accessibilityHidden(true)
        case .cannotBeSent:
            Image(atum.symbol(.alertCircle))
                .font(.caption)
                .foregroundStyle(atum.color(.danger, scheme: scheme))
                .accessibilityHidden(true)
        }
    }

    /// Joining shows Atum's atom; otherwise the time of the shown message,
    /// only while it dates one (`HomeRow.showsRosterTime`). Typing never
    /// takes the time's place.
    @ViewBuilder private var timeOrJoining: some View {
        if isJoining {
            AtomWait()
                .frame(width: 14, height: 14)
                .foregroundStyle(atum.color(.muted, scheme: scheme))
                .accessibilityHidden(true)
        } else if showsTime {
            Text(verbatim: timeText)
                .font(.footnote.weight(.medium).monospacedDigit())
                .foregroundStyle(timeColor)
                .lineLimit(1)
        }
    }

    private var showsTime: Bool { !timeText.isEmpty && row.showsRosterTime(searching: isSearching) }

    /// Desktop shows no typing while searching: the list then finds, it does
    /// not report.
    private var shownTyping: RosterTypingState? { isSearching ? nil : row.typing }

    /// Desktop `roomTyping`: a 1:1 chat, an app bot or an assistant says the
    /// row's own name is typing; a group names its typers with the
    /// one/some/many copy, and "many" while their names are still loading.
    private var typingLabel: String? {
        guard let typing = shownTyping else { return nil }
        guard row.kind == .group else {
            return ChatCopy.text(design, ChatCopy.Key.typingOne, [.text(row.name)])
        }
        return TypingCopyText.text(typing.names.isEmpty ? .many : TypingNames.line(typing.names), design: design)
    }

    /// Times are medium ink-2 whatever the row's state: thin footnote digits
    /// failed the contrast audit. The badge and the name's weight carry unread.
    private var timeColor: Color { atum.color(.soft, scheme: scheme) }

    /// Semibold while the row has unread activity, regular once read.
    private var nameFont: Font {
        row.badge == .none ? .body : .body.weight(.semibold)
    }

    private var accessibilityLabel: String {
        var parts = [row.name]
        if let place { parts.append(AgentPlaceCopy.label(place, design: design)) }
        if row.kind == .app {
            parts.append(design.text(row.verification == .verified
                                     ? HomeCopyKey.partnerApp.rawValue
                                     : HomeCopyKey.firstPartyApp.rawValue))
        } else if row.kind == .person, row.verification == .official {
            parts.append(design.text("src.matrix.founder.founder-copy.FOUNDER_COPY.officialAccount"))
        }
        switch row.badge {
        case let .mention(count):
            parts.append(design.text(HomeCopyKey.unread.rawValue, arguments: [.number(Int64(count))]))
            parts.append(design.text(HomeCopyKey.mentions.rawValue))
        case let .count(count):
            parts.append(design.text(HomeCopyKey.unread.rawValue, arguments: [.number(Int64(count))]))
        case .dot, .quietDot:
            parts.append(design.text(HomeCopyKey.newMessages.rawValue))
        case .none:
            break
        }
        if row.isMuted { parts.append(design.text(HomeCopyKey.muted.rawValue)) }
        if row.isPinned { parts.append(design.text(HomeCopyKey.pinned.rawValue)) }
        if let typingLabel {
            // The dots replace the preview and its send state on screen.
            parts.append(typingLabel)
        } else {
            switch handleLine == nil ? row.preview.sendState : .sent {
            case .sending: parts.append(design.text(HomeCopyKey.pending.rawValue))
            case .cannotBeSent: parts.append(design.text(HomeCopyKey.notSent.rawValue))
            case .sent: break
            }
            if !previewText.isEmpty { parts.append(previewText) }
        }
        if isJoining { parts.append(design.text(HomeCopyKey.loading.rawValue)) }
        else if showsTime { parts.append(timeText) }
        return parts.joined(separator: ", ")
    }
}

/// Debug-only row facts for UI tests: "joining", "typing" and "time",
/// joined with ";" (empty when none applies).
private struct HomeRowDebugValue: ViewModifier {
    let isJoining: Bool
    let isTyping: Bool
    let showsTime: Bool

    @ViewBuilder func body(content: Content) -> some View {
        #if DEBUG
        content.accessibilityValue([isJoining ? "joining" : nil, isTyping ? "typing" : nil, showsTime ? "time" : nil]
            .compactMap { $0 }.joined(separator: ";"))
        #else
        content
        #endif
    }
}

/// The one face Home draws for a row. Settings > Assistants draws it too, so an
/// assistant looks the same in both places.
struct HomeAvatar: View {
    let row: HomeRow
    let size: CGFloat
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?

    var body: some View {
        Group {
            if row.isFounder {
                FounderRavenAvatar(size: size, fallbackName: row.name)
            } else {
                // `AtumAvatarArtMemo` replaces the row-only cache Home kept:
                // a rebuilt row (a list diff, a scroll back, an account
                // refresh) wears its photo on its first frame, and the chat
                // opened from it reads the same entry. The 72 pt thumbnail
                // whatever the size, so the copy is sharp enough there too.
                AtumSourcedAvatar(kind: row.kind.avatarKind, name: row.name, mark: row.mark,
                                  placeholder: row.hasAvatarSource ? .neutral : .monogram,
                                  size: size, source: row.avatarSource, identity: row.id,
                                  pixelSide: AtumAvatar.thumbnailPixelSide(for: 72),
                                  loadMatrixThumbnail: loadMatrixThumbnail)
            }
        }
    }
}

extension HomeRow {
    /// The row's photo sources: the same `AtumAvatarSource` the chat's title
    /// builds from the room, so both read one memo entry.
    @MainActor var avatarSource: AtumAvatarSource {
        AtumAvatarSource(matrixURI: matrixAvatarURL,
                         avatar: avatarURL.map { LiveProductAvatar.photo(url: $0, fallback: name) },
                         sha256: avatarSHA256, declared: avatarCandidates)
    }
}

struct HomeBadgeView: View {
    let design: LiveDesign
    let badge: Badge
    let pinned: Bool

    @ScaledMetric(relativeTo: .caption) private var dotSize = 10.0
    @ScaledMetric(relativeTo: .caption) private var quietDotSize = 8.0
    @Environment(\.colorScheme) private var scheme

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    @ViewBuilder var body: some View {
        switch badge {
        case let .mention(count): pill(count, fill: atum.color(.danger, scheme: scheme),
                                      text: atum.color(.onDanger, scheme: scheme))
        case let .count(count): pill(count, fill: atum.color(.ink, scheme: scheme),
                                    text: atum.color(.onInk, scheme: scheme))
        case .dot:
            Circle().fill(atum.color(.ink, scheme: scheme)).frame(width: dotSize, height: dotSize)
        case .quietDot:
            Circle().fill(atum.color(.muted, scheme: scheme)).frame(width: quietDotSize, height: quietDotSize)
        case .none where pinned:
            Image(atum.symbol(.pinFilled))
                .font(.footnote)
                .foregroundStyle(atum.color(.muted, scheme: scheme))
        case .none:
            EmptyView()
        }
    }

    private func pill(_ count: Int, fill: Color, text: Color) -> some View {
        Text(verbatim: Badge.pillText(count))
            .font(.caption.weight(.semibold).monospacedDigit())
            .foregroundStyle(text)
            .padding(.horizontal, 6)
            .frame(minWidth: 20, minHeight: 20)
            .background(fill, in: Capsule())
    }
}

private struct HomeDomainReauthenticationCard: View {
    let design: LiveDesign
    let busy: Bool
    let action: (() -> Void)?

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(DomainRecoveryPendingCopy.text(locale: design.locale))
                .font(.subheadline)
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(design.text("src.matrix.launch-copy.copies.signInAgain")) {
                action?()
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.regular)
            .tint(atum.color(.ink, scheme: scheme))
            .foregroundStyle(atum.color(.onInk, scheme: scheme))
            .frame(minHeight: 44)
            .disabled(busy || action == nil)
            .accessibilityIdentifier("home.domain.sign-in")
        }
        .padding(16)
        .background(atum.color(.cell, scheme: scheme),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityIdentifier("home.domain.card")
    }
}

/// Owner-approved phone line pending its shared atum-app export. It stays one
/// sentence in every shipped locale and is the card's only explanatory copy.
private enum DomainRecoveryPendingCopy {
    static func text(locale: String) -> String {
        switch locale {
        case "vi": "Đăng nhập lại để thấy trợ lý của bạn"
        case "ja": "アシスタントを見るには、もう一度サインインしてください"
        case "zh": "重新登录即可查看你的助手"
        case "zh-Hant": "重新登入即可查看你的助理"
        default: "Sign in again to see your assistants"
        }
    }
}

private struct HomeNotificationCard: View {
    let design: LiveDesign
    let onAnswer: ((Bool) -> Void)?

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(design.text(HomeCopyKey.notificationTitle.rawValue))
                .font(.body.weight(.semibold))
                .foregroundStyle(atum.color(.ink, scheme: scheme))
            Text(design.text(HomeCopyKey.notificationHelp.rawValue))
                .font(.footnote)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
            HStack(spacing: 10) {
                Button(design.text(HomeCopyKey.allow.rawValue)) { onAnswer?(true) }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.regular)
                    .tint(atum.color(.ink, scheme: scheme))
                    .foregroundStyle(atum.color(.onInk, scheme: scheme))
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("live-notifications-allow")
                Button(design.text(HomeCopyKey.notNow.rawValue)) { onAnswer?(false) }
                    .buttonStyle(.borderless)
                    .font(.subheadline)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("live-notifications-not-now")
            }
        }
        .padding(16)
        .background(atum.color(.cell, scheme: scheme),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// A Delete chat / Leave group waiting for its confirmation.
struct HomePendingExit: Equatable {
    let roomID: String
    let action: ChatExitAction
}

enum HomeRowActionPolicy {
    static func canOfferPin(row: HomeRow, pinnedCount: Int) -> Bool {
        row.isPinned || pinnedCount < RosterProjection.pinLimit
    }

    static func offersDelete(row: HomeRow, hasDeleteAction: Bool) -> Bool {
        row.canDeleteAppRoom && hasDeleteAction
    }

    /// The row's Matrix exit (`ChatExitPolicy`): Delete chat for a person,
    /// Leave group for a group; nothing for assistants, apps, the Founder chat
    /// of the Founder, invitations, drafts and rows that are not rooms yet.
    static func exitAction(row: HomeRow, viewerIsFounder: Bool, hasAction: Bool) -> ChatExitAction? {
        guard hasAction, !row.awaitsStart, !row.isFounderDraft,
              !row.isWaitingForRoom, !row.roomID.hasPrefix("app:") else { return nil }
        return ChatExitPolicy.action(for: row.exitRoom, viewerIsFounder: viewerIsFounder)
    }

    /// "Info" on an app's row: its chat, or a catalog app not started yet.
    static func offersAppInfo(row: HomeRow, hasAction: Bool) -> Bool {
        hasAction && row.kind == .app && !row.isInvitation
    }
}

/// HC-7: a Home row's personal-chat menu items, built by the screen (which
/// holds the Rename alert, the Block confirmation and who is blocked).
struct HomeRowPersonalMenu {
    struct Block {
        let isBlocked: Bool
        let toggle: () -> Void
    }

    var setLowPriority: ((String, Bool) -> Void)?
    var rename: ((String) -> Void)?
    var block: Block?

    var hasItems: Bool { setLowPriority != nil || rename != nil || block != nil }
}

private struct HomePendingBlock: Identifiable, Equatable {
    let roomID: String
    let userID: String
    var id: String { roomID }
}

private struct HomeRowActionsModifier: ViewModifier {
    let design: LiveDesign
    let row: HomeRow
    let pinnedCount: Int
    let actions: HomeActions
    let requestDeleteAppRoom: ((String) -> Void)?
    var requestExit: ((String, ChatExitAction) -> Void)? = nil
    /// "Info" on an app row (desktop `RosterAppMenu`).
    var requestAppInfo: ((String) -> Void)? = nil
    var personal = HomeRowPersonalMenu()

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var hasBadge: Bool { row.badge != .none }
    private var exitAction: ChatExitAction? {
        HomeRowActionPolicy.exitAction(row: row, viewerIsFounder: actions.viewerIsFounder,
                                       hasAction: requestExit != nil)
    }
    private func exitTitle(_ action: ChatExitAction) -> String {
        design.text(action == .deleteChat ? HomeCopyKey.deleteChat.rawValue : "desktop.dm.group.leave")
    }
    private var canOfferPin: Bool { HomeRowActionPolicy.canOfferPin(row: row, pinnedCount: pinnedCount) }
    private var offersDelete: Bool {
        HomeRowActionPolicy.offersDelete(row: row, hasDeleteAction: requestDeleteAppRoom != nil)
    }
    private var hasMenuAction: Bool {
        if row.isInvitation { return actions.declineInvitation != nil }
        return actions.setUnread != nil || actions.setPinned != nil || actions.setMuted != nil
            || offersDelete || exitAction != nil || offersAppInfo || personal.hasItems
    }
    private var offersAppInfo: Bool {
        HomeRowActionPolicy.offersAppInfo(row: row, hasAction: requestAppInfo != nil)
    }

    private var appInfoButton: some View {
        Button { requestAppInfo?(row.id) } label: {
            Label(design.text(AppCardCopy.menuInfo), image: atum.symbol(.info))
        }
        .accessibilityIdentifier("home.row.app-info")
    }

    @ViewBuilder func body(content: Content) -> some View {
        if row.awaitsStart || row.isFounderDraft {
            // No room exists behind a draft: no unread, mute, pin or membership action may
            // be sent for it.
            notStarted(content)
        } else {
            interactive(content)
        }
    }

    @ViewBuilder
    private func notStarted(_ content: Content) -> some View {
        if offersAppInfo {
            // A catalog app with no chat yet keeps its card (desktop wraps its
            // catalog row in `RosterAppMenu` too); still no room operation.
            content
                .contextMenu { appInfoButton }
                .accessibilityAction(named: Text(design.text(AppCardCopy.menuInfo))) {
                    requestAppInfo?(row.id)
                }
        } else {
            // No room exists behind a draft or a not-started app, so no
            // unread, mute, pin, delete or membership operation may be sent.
            content
        }
    }

    @ViewBuilder
    private func interactive(_ content: Content) -> some View {
        let swipeContent = content
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                if !row.isInvitation, let setUnread = actions.setUnread {
                    Button {
                        setUnread(row.roomID, !hasBadge)
                    } label: {
                        Label(design.text(hasBadge ? HomeCopyKey.markRead.rawValue : HomeCopyKey.markUnread.rawValue),
                              image: atum.symbol(hasBadge ? .mailOpened : .mail))
                    }
                    .tint(atum.color(.actionStrong, scheme: scheme))
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if let exitAction, let requestExit {
                    Button(role: .destructive) { requestExit(row.roomID, exitAction) } label: {
                        Label(exitTitle(exitAction),
                              image: atum.symbol(exitAction == .deleteChat ? .trash : .logOut))
                    }
                    .tint(atum.kitColor(.danger, scheme: scheme))
                }
                if !row.isInvitation, let setMuted = actions.setMuted {
                    Button {
                        setMuted(row.roomID, !row.isMuted)
                    } label: {
                        Label(design.text(row.isMuted ? HomeCopyKey.unmute.rawValue : HomeCopyKey.mute.rawValue),
                              image: atum.symbol(row.isMuted ? .bell : .bellOff))
                    }
                    .tint(atum.color(.actionQuiet, scheme: scheme))
                }
                if !row.isInvitation, canOfferPin, let setPinned = actions.setPinned {
                    Button {
                        setPinned(row.roomID, !row.isPinned)
                    } label: {
                        Label(design.text(row.isPinned ? HomeCopyKey.unpin.rawValue : HomeCopyKey.pin.rawValue),
                              image: atum.symbol(row.isPinned ? .pinOff : .pin))
                    }
                    .tint(atum.color(.actionStrong, scheme: scheme))
                }
            }
        let accessibleContent = applyingAccessibilityActions(to: swipeContent)
            .accessibilityActions {
                if offersAppInfo {
                    Button(design.text(AppCardCopy.menuInfo)) { requestAppInfo?(row.id) }
                }
                if let exitAction, let requestExit {
                    Button(exitTitle(exitAction)) { requestExit(row.roomID, exitAction) }
                }
            }
        if hasMenuAction {
            accessibleContent.contextMenu { menuItems }
        } else {
            accessibleContent
        }
    }

    @ViewBuilder
    private func applyingAccessibilityActions<Content: View>(to content: Content) -> some View {
        if row.isInvitation {
            if let decline = actions.declineInvitation {
                content.accessibilityAction(named: Text(design.text(HomeCopyKey.declineInvite.rawValue))) {
                    decline(row.roomID)
                }
            } else {
                content
            }
        } else if canOfferPin {
            let standard = content
                .accessibilityAction(named: Text(design.text(
                    hasBadge ? HomeCopyKey.markRead.rawValue : HomeCopyKey.markUnread.rawValue
                ))) {
                    actions.setUnread?(row.roomID, !hasBadge)
                }
                .accessibilityAction(named: Text(design.text(
                    row.isPinned ? HomeCopyKey.unpin.rawValue : HomeCopyKey.pin.rawValue
                ))) {
                    actions.setPinned?(row.roomID, !row.isPinned)
                }
                .accessibilityAction(named: Text(design.text(
                    row.isMuted ? HomeCopyKey.unmute.rawValue : HomeCopyKey.mute.rawValue
                ))) {
                    actions.setMuted?(row.roomID, !row.isMuted)
                }
            if offersDelete, let requestDeleteAppRoom {
                standard.accessibilityAction(named: Text(design.text(HomeCopyKey.deleteChat.rawValue))) {
                    requestDeleteAppRoom(row.roomID)
                }
            } else {
                standard
            }
        } else {
            let standard = content
                .accessibilityAction(named: Text(design.text(
                    hasBadge ? HomeCopyKey.markRead.rawValue : HomeCopyKey.markUnread.rawValue
                ))) {
                    actions.setUnread?(row.roomID, !hasBadge)
                }
                .accessibilityAction(named: Text(design.text(
                    row.isMuted ? HomeCopyKey.unmute.rawValue : HomeCopyKey.mute.rawValue
                ))) {
                    actions.setMuted?(row.roomID, !row.isMuted)
                }
            if offersDelete, let requestDeleteAppRoom {
                standard.accessibilityAction(named: Text(design.text(HomeCopyKey.deleteChat.rawValue))) {
                    requestDeleteAppRoom(row.roomID)
                }
            } else {
                standard
            }
        }
    }

    @ViewBuilder private var menuItems: some View {
        if row.isInvitation {
            if let decline = actions.declineInvitation {
                Button(role: .destructive) { decline(row.roomID) } label: {
                    Text(design.text(HomeCopyKey.declineInvite.rawValue))
                }
            }
        } else {
            if offersAppInfo {
                appInfoButton
                Divider()
            }
            if let setUnread = actions.setUnread {
                Button { setUnread(row.roomID, !hasBadge) } label: {
                    Label(design.text(hasBadge ? HomeCopyKey.markRead.rawValue : HomeCopyKey.markUnread.rawValue),
                          image: atum.symbol(hasBadge ? .mailOpened : .mail))
                }
            }
            if let rename = personal.rename {
                Button { rename(row.roomID) } label: {
                    Label(design.text(ChatCopyKey.rename.rawValue), image: atum.symbol(.pencil))
                }
                .accessibilityIdentifier("home.row.rename")
            }
            if let setPinned = actions.setPinned {
                if canOfferPin {
                    Button { setPinned(row.roomID, !row.isPinned) } label: {
                        Label(design.text(row.isPinned ? HomeCopyKey.unpin.rawValue : HomeCopyKey.pin.rawValue),
                              image: atum.symbol(row.isPinned ? .pinOff : .pin))
                    }
                } else {
                    Button {} label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Label(design.text(HomeCopyKey.pin.rawValue), image: atum.symbol(.pin))
                            Text(design.text(HomeCopyKey.pinLimit.rawValue))
                                .font(.caption)
                        }
                    }
                    .disabled(true)
                    .accessibilityValue(design.text(HomeCopyKey.pinLimit.rawValue))
                }
            }
            if let setLowPriority = personal.setLowPriority {
                // A checkmark toggle, as iOS menus show a state: no separate
                // "Remove low priority" words are needed.
                Toggle(isOn: Binding(get: { row.isLowPriority },
                                     set: { setLowPriority(row.roomID, $0) })) {
                    Label(design.text(ChatCopyKey.lowPriority.rawValue), image: atum.symbol(.chevronDown))
                }
                .accessibilityIdentifier("home.row.lowPriority")
            }
            if let setMuted = actions.setMuted {
                Button { setMuted(row.roomID, !row.isMuted) } label: {
                    Label(design.text(row.isMuted ? HomeCopyKey.unmute.rawValue : HomeCopyKey.mute.rawValue),
                          image: atum.symbol(row.isMuted ? .bell : .bellOff))
                }
            }
            if let block = personal.block {
                Button(role: block.isBlocked ? nil : .destructive) { block.toggle() } label: {
                    Label(design.text(block.isBlocked ? ChatCopyKey.unblockPerson.rawValue
                                                      : ChatCopyKey.blockPerson.rawValue),
                          image: atum.symbol(.userCircle))
                }
                .accessibilityIdentifier("home.row.block")
            }
            if offersDelete, let requestDeleteAppRoom {
                Divider()
                Button(role: .destructive) { requestDeleteAppRoom(row.roomID) } label: {
                    Text(design.text(HomeCopyKey.deleteChat.rawValue))
                }
            }
            if let exitAction, let requestExit {
                Divider()
                Button(role: .destructive) { requestExit(row.roomID, exitAction) } label: {
                    Label(exitTitle(exitAction),
                          image: atum.symbol(exitAction == .deleteChat ? .trash : .logOut))
                }
                .accessibilityIdentifier("home.row.exit." + exitAction.rawValue)
            }
        }
    }
}

private enum HomePreviewText {
    @MainActor
    static func text(_ preview: RowPreview.Display, design: LiveDesign) -> String {
        let value: String = switch preview.value {
        case let .text(text), let .appNotice(text): text
        case .photo: design.text(HomeCopyKey.previewPhoto.rawValue)
        case .video: design.text(HomeCopyKey.previewVideo.rawValue)
        case .audio: design.text(HomeCopyKey.previewAudio.rawValue)
        case let .file(name?): design.text(HomeCopyKey.previewFileNamed.rawValue, arguments: [.text(name)])
        case .file(nil): design.text(HomeCopyKey.previewFile.rawValue)
        case .sticker: design.text(HomeCopyKey.previewSticker.rawValue)
        case .redacted: design.text(HomeCopyKey.redacted.rawValue)
        case .waitingForDecryption: design.text(HomeCopyKey.previewWaiting.rawValue)
        case .invitation: design.text(HomeCopyKey.previewInvite.rawValue)
        case .empty: ""
        }
        guard !value.isEmpty else { return value }
        return switch preview.prefix {
        case .none: value
        case .currentUser:
            design.text(HomeCopyKey.previewByline.rawValue,
                        arguments: [.text(design.text(HomeCopyKey.you.rawValue)), .text(value)])
        case let .sender(name):
            design.text(HomeCopyKey.previewByline.rawValue, arguments: [.text(name), .text(value)])
        }
    }
}

private enum HomeTimeText {
    @MainActor
    static func text(date: Date, now: Date, design: LiveDesign) -> String {
        let locale = Locale(identifier: design.locale)
        switch RowTime.display(for: date, now: now, calendar: .current, locale: locale) {
        case .justNow, .relative:
            // FlowPhone: today reads as a clock time ("09:41"), as on the
            // desktop roster, never "3 minutes ago".
            return date.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(locale))
        case .yesterday, .weekday, .date:
            return DayLabel.text(for: date, now: now, calendar: .current, locale: locale)
        }
    }
}

private enum HomeCopyKey: String {
    case assistants = "desktop.atum.roster.assistants"
    case chats = "desktop.atum.roster.title"
    /// The top-left avatar opens Settings, so that is what it is called.
    case settings = "desktop.atum.settings.title"
    case search = "desktop.atum.roster.search"
    case searchPlaceholder = "desktop.atum.roster.searchPlaceholder"
    case startChat = "desktop.atum.roster.startChat"
    case emptySearch = "desktop.atum.roster.emptySearch"
    case emptySearchHint = "desktop.atum.roster.emptySearchHint"
    /// Home search's People section and its pending line (desktop roster).
    case people = "desktop.atum.roster.people"
    case searching = "desktop.atum.roster.searching"
    /// Home search's Channels, Messages and Files headers (desktop roster).
    case channels = "desktop.atum.roster.channels"
    case messages = "desktop.atum.roster.messages"
    case files = "desktop.atum.roster.files"
    /// SRCH1's full-screen search: its Apps tab, Recent chats, See all and
    /// the close button's spoken name, all from the pinned export.
    case apps = "desktop.atum.roster.apps"
    case recentChats = "src.matrix.group-picker-copy.copies.recent"
    case seeAll = "src.matrix.person-info-copy.copy.seeAll"
    case closeSearch = "src.matrix.chat-search-copy.copies.close"
    case loadFailed = "desktop.atum.roster.loadFailed"
    case retry = "src.matrix.chat-copy.copies.retry"
    case offline = "src.matrix.chat-copy.copies.errorOffline"
    case loading = "desktop.common.loading"
    case emptyTitle = "src.matrix.mobile-copy.mobileChatCopy.home.emptyTitle"
    case emptyBody = "src.matrix.mobile-copy.mobileChatCopy.home.emptyBody"
    case justNow = "src.matrix.mobile-copy.mobileChatCopy.home.justNow"
    case previewByline = "src.matrix.mobile-copy.mobileChatCopy.home.preview.byline"
    case previewPhoto = "src.matrix.mobile-copy.mobileChatCopy.home.preview.photo"
    case previewVideo = "src.matrix.mobile-copy.mobileChatCopy.home.preview.video"
    case previewAudio = "src.matrix.mobile-copy.mobileChatCopy.home.preview.audio"
    case previewFile = "src.matrix.mobile-copy.mobileChatCopy.home.preview.file"
    case previewFileNamed = "src.matrix.mobile-copy.mobileChatCopy.home.preview.fileNamed"
    case previewSticker = "src.matrix.mobile-copy.mobileChatCopy.home.preview.sticker"
    case previewWaiting = "src.matrix.mobile-copy.mobileChatCopy.home.preview.waiting"
    case previewInvite = "src.matrix.mobile-copy.mobileChatCopy.home.preview.invite"
    case declineInvite = "src.matrix.mobile-copy.mobileChatCopy.home.declineInvite"
    case mentions = "src.matrix.mobile-copy.mobileChatCopy.home.mentions"
    case newMessages = "src.matrix.mobile-copy.mobileChatCopy.home.newMessages"
    case muted = "src.matrix.mobile-copy.mobileChatCopy.home.muted"
    case pinned = "src.matrix.mobile-copy.mobileChatCopy.home.pinned"
    case redacted = "src.matrix.mobile-copy.mobileChatCopy.placeholder.redacted"
    case you = "desktop.dm.you"
    case unread = "desktop.atum.roster.unread"
    case firstPartyApp = "desktop.atum.roster.badgeFirstParty"
    case partnerApp = "desktop.atum.roster.badgePartner"
    case pending = "src.matrix.copy.copies.pending"
    case notSent = "src.matrix.chat-copy.copies.notSent"
    case errorGeneric = "src.matrix.chat-copy.copies.errorGeneric"
    case markRead = "src.matrix.chat-copy.copies.markRead"
    case markUnread = "src.matrix.chat-copy.copies.markUnread"
    case pin = "src.matrix.chat-copy.copies.pin"
    case unpin = "src.matrix.chat-copy.copies.unpin"
    case mute = "src.matrix.chat-copy.copies.mute"
    case unmute = "src.matrix.chat-copy.copies.unmute"
    case deleteChat = "src.matrix.chat-copy.copies.deleteChat"
    case deleteChatTitle = "src.matrix.chat-copy.copies.deleteChatTitle"
    case deleteBotChatBody = "src.matrix.chat-copy.copies.deleteBotChatBody"
    case pinLimit = "desktop.atum.roster.pinLimit"
    case notificationTitle = "src.matrix.mobile-copy.mobilePhoneCopy.notificationTitle"
    case notificationHelp = "src.matrix.mobile-copy.mobilePhoneCopy.notificationHelp"
    case allow = "src.matrix.mobile-copy.mobilePhoneCopy.allow"
    case notNow = "src.matrix.mobile-copy.mobilePhoneCopy.notNow"
    case cancel = "src.matrix.chat-copy.copies.cancel"
}

private enum StartChatCopyKey: String {
    case mainAgent = "src.matrix.mobile-copy.mobileScreensCopy.shell.mainAgent"
    case startTitle = "src.matrix.roster-create-copy.copies.startTitle"
    case startSearch = "src.matrix.roster-create-copy.copies.startSearch"
    case assistants = "src.matrix.roster-create-copy.copies.assistants"
    case people = "src.matrix.roster-create-copy.copies.people"
    case groups = "src.matrix.roster-create-copy.copies.groups"
    case apps = "src.matrix.roster-create-copy.copies.apps"
    case addFriend = "src.matrix.roster-create-copy.copies.addFriend"
    case addFriendTitle = "src.matrix.roster-create-copy.copies.addFriendTitle"
    case addFriendBody = "src.matrix.roster-create-copy.copies.addFriendBody"
    case handleLabel = "src.matrix.roster-create-copy.copies.handleLabel"
    case handlePlaceholder = "src.matrix.roster-create-copy.copies.handlePlaceholder"
    case find = "src.matrix.roster-create-copy.copies.find"
    case findOnAtum = "src.matrix.roster-create-copy.copies.findOnAtum"
    case noMatches = "src.matrix.roster-create-copy.copies.noMatches"
    case noMatchesHint = "src.matrix.roster-create-copy.copies.noMatchesHint"
    case members = "src.matrix.roster-create-copy.copies.members"
    case searching = "src.matrix.roster-create-copy.copies.searching"
    case notFound = "src.matrix.roster-create-copy.copies.notFound"
    case noAddress = "src.matrix.roster-create-copy.copies.noAddress"
    case rateLimited = "src.matrix.roster-create-copy.copies.rateLimited"
    case rateLimitedSoon = "src.matrix.roster-create-copy.copies.rateLimitedSoon"
    case searchFailed = "src.matrix.roster-create-copy.copies.searchFailed"
    case startFailed = "src.matrix.roster-create-copy.copies.startFailed"
    case newGroup = "src.matrix.roster-create-copy.copies.newGroup"
    case createGroup = "src.matrix.roster-create-copy.copies.createGroup"
    case creating = "src.matrix.roster-create-copy.copies.creating"
    case groupFailed = "src.matrix.roster-create-copy.copies.groupFailed"
    case historyShared = "src.matrix.roster-create-copy.copies.historyShared"
    case nameOnly = "src.matrix.roster-create-copy.copies.nameOnly"
    case groupCreateTitle = "src.matrix.group-picker-copy.copies.createTitle"
    case groupName = "src.matrix.group-picker-copy.copies.groupName"
    case groupNamePlaceholder = "src.matrix.group-picker-copy.copies.groupNamePlaceholder"
    case groupFull = "src.matrix.group-picker-copy.copies.block.full"
    case newAssistant = "src.matrix.roster-create-copy.copies.newAssistant"
    case assistantIntro = "src.matrix.roster-create-copy.copies.assistantIntro"
    case assistantName = "src.matrix.roster-create-copy.copies.assistantName"
    case assistantNamePlaceholder = "src.matrix.roster-create-copy.copies.assistantNamePlaceholder"
    case createAssistant = "src.matrix.roster-create-copy.copies.createAssistant"
    case assistantCloudDisclosure = "src.matrix.roster-create-copy.copies.assistantCloudDisclosure"
    case assistantStarting = "src.matrix.roster-create-copy.copies.assistantStarting"
    case assistantUnavailable = "src.matrix.roster-create-copy.copies.assistantUnavailable"
    case assistantCreateFailed = "src.matrix.roster-create-copy.copies.assistantCreateFailed"
    case retry = "src.matrix.chat-copy.copies.retry"
    case cancel = "src.matrix.chat-copy.copies.cancel"
}

/// The existing Kit face and text stack, shared by discovery and group pickers.
/// Handles stay here; chat names and messages never consume this enrichment.
struct HomeDiscoveryPersonRow: View {
    let design: LiveDesign
    let person: HomeGroupCandidate
    let load: ((String, Int) async -> Data?)?
    /// The cache's handle for someone whose answer carried none (desktop
    /// `person.handle ?? knownHandles[person.userId]`).
    var handles: PersonHandleLookup? = nil
    /// Home search's People rows use the roster's 52 pt face (desktop draws
    /// them at the roster's avatar size); the pickers keep 36.
    var avatarSize: CGFloat = 36
    @State private var art: AtumAvatarArt?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        HStack(spacing: 12) {
            AtumAvatar(kind: person.kind == .assistant ? .assistant : .person,
                       name: person.name, art: art, size: avatarSize)
            VStack(alignment: .leading, spacing: 4) {
                // At accessibility sizes the name wraps instead of clipping,
                // as the Home row's accessible layout does.
                Text(verbatim: person.name).font(.body)
                    .foregroundStyle(atum.color(.ink, scheme: scheme)).lineLimit(lineLimit)
                // Desktop `PersonHandleLine`: never a handle that only
                // repeats the name above it.
                if let handle = shownHandle {
                    Text(verbatim: handle).font(.caption).foregroundStyle(atum.color(.muted, scheme: scheme))
                        .lineLimit(lineLimit)
                }
            }
        }
        .frame(minHeight: 44)
        // One element read as "name, @handle", like the Home row: the
        // avatar's initial is drawn to the face, not read on its own.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [person.name, shownHandle].compactMap { $0 }.joined(separator: ", ")))
        .requestingHandles(person.kind == .person ? [person.id] : [], from: handles)
        .task(id: person.avatarURL) {
            art = nil
            guard let uri = person.avatarURL, let load,
                  let bytes = await load(uri, AtumAvatar.thumbnailPixelSide(for: avatarSize)),
                  !Task.isCancelled else { return }
            art = await AtumAvatarArt.load(data: bytes, pixelSide: AtumAvatar.thumbnailPixelSide(for: avatarSize))
        }
    }

    private var lineLimit: Int { dynamicTypeSize.isAccessibilitySize ? 3 : 1 }

    private var shownHandle: String? {
        let handle = person.handle ?? (person.kind == .person ? handles?.handle(person.id) : nil)
        return PersonHandleText.line(handle, name: person.name)
    }
}

/// Asks the directory for the handles of the people a row shows, when the row
/// appears and again every `VerifiedHandleStore.refreshInterval` while it
/// stays on screen (desktop `useMatrixHandleContacts`' visible-list timer).
/// The store pools, deduplicates and budgets the reads; rendering never waits.
private struct HandleRequest: ViewModifier {
    let userIDs: [String]
    let lookup: PersonHandleLookup?

    func body(content: Content) -> some View {
        content.task(id: userIDs) {
            guard let lookup, !userIDs.isEmpty else { return }
            while !Task.isCancelled {
                lookup.request(userIDs)
                do { try await Task.sleep(for: .seconds(VerifiedHandleStore.refreshInterval)) } catch { return }
            }
        }
    }
}

extension View {
    func requestingHandles(_ userIDs: [String], from lookup: PersonHandleLookup?) -> some View {
        modifier(HandleRequest(userIDs: userIDs, lookup: lookup))
    }
}
