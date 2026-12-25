import AtumChat
import AtumNativeAPI
import SwiftUI

/// What every chat row reads from the environment (plan §2.6 "Rendering"):
/// the design, the copy, the row actions and the few view-only interactions.
/// Rows never rebuild closures in `body` and never reach for the store.

/// The design bundle and the chat's words for one chat screen.
@MainActor
struct ChatTheme: Equatable {
    let design: LiveDesign
    let copy: ChatCopy
    /// The app's language for dates and times (B14, B16): the copy's locale,
    /// never the device locale.
    let locale: Locale

    init(design: LiveDesign) {
        self.design = design
        copy = ChatCopy(design: design)
        locale = Locale(identifier: design.locale)
    }

    nonisolated static func == (lhs: ChatTheme, rhs: ChatTheme) -> Bool {
        lhs.design === rhs.design && lhs.locale == rhs.locale
    }

    func color(_ role: String, _ scheme: ColorScheme) -> Color { design.color(role, scheme: scheme) }

    /// Secondary words in the chat (sender lines, times, day dividers,
    /// quotes, "đã sửa", delivery words, notices, placeholders): `soft`. The
    /// accessibility audit fails `muted` at these small sizes; `muted` stays
    /// for glyphs, rules and the typing dots.
    func quiet(_ scheme: ColorScheme) -> Color { design.color("soft", scheme: scheme) }

    /// "14:05": the centred time label and the time in a row's
    /// accessibility label, in the app's language.
    func time(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(locale))
    }
}

/// View-only interactions a row hands up to the screen: no store state.
/// (The failed-send mark and the menu present through the screen's
/// `MessageActionsPresenter`, environment `messageActions`.) The transcript
/// writes one value made once (`ChatRowInteractionsRelay`): fresh closures
/// on every pass would re-render every row that reads it.
struct ChatRowInteractions {
    /// B21: a quote was tapped; the transcript scrolls to the original if it
    /// is loaded.
    var showOriginal: @MainActor (String) -> Void = { _ in }
    /// A long message is about to open with Show more (`MessageFold`); the
    /// transcript keeps it where it is on screen and stops following the
    /// bottom, so the revealed text extends below.
    var opening: @MainActor (String) -> Void = { _ in }
    /// A long message was folded with Show less (`MessageFold`); the
    /// transcript brings its top back if it had scrolled away.
    var folded: @MainActor (String) -> Void = { _ in }
}

/// Reference-stable box for the Matrix thumbnail loader closure so
/// `EnvironmentValues` compares by object identity (`===`) and unrelated
/// parent re-renders never defeat `ChatRowView.equatable()`.
@MainActor
final class ChatThumbnailLoader: Equatable {
    var load: (String, Int) async -> Data?

    init(_ load: @escaping (String, Int) async -> Data?) {
        self.load = load
    }

    func callAsFunction(_ uri: String, _ pixelSide: Int) async -> Data? {
        await load(uri, pixelSide)
    }

    nonisolated static func == (lhs: ChatThumbnailLoader, rhs: ChatThumbnailLoader) -> Bool {
        lhs === rhs
    }
}

/// Unified chat-row environment installed once by `ChatScreen` and bridged
/// into recycled `UIHostingConfiguration` cells via native `Equatable` diffing.
/// Closure structs (`actions`, `mediaAccess`, `interactions`, `openURL`) are
/// intentionally excluded from equality so unchanged parent passes skip row
/// invalidation, matching `ChatThumbnailLoader`'s reference-stability contract.
struct ChatRowEnvironment: Equatable {
    var theme: ChatTheme?
    var actions: ChatActions = .none
    var messageActions: MessageActionsPresenter?
    var ownUserID = ""
    var roomFace: ChatFace?
    var members: [String: ChatInfoMember] = [:]
    var loadMatrixThumbnail: ChatThumbnailLoader?
    var appBot: AppBotPresentation?
    var appBotPresenter: AppBotPresenter?
    var mediaAccess = ChatMediaAccess()
    var attachmentCapability: ChatAttachmentCapability = .all
    var mediaPresenter: ChatMediaPresenter?
    var localMediaFiles: [String: URL] = [:]
    var mediaRetryGeneration: UInt64 = 0
    var mediaNamespace: Namespace.ID?
    var today = Calendar.current.startOfDay(for: Date())
    var reducesMotion = false
    var flatRuns = false
    var neutralPeerFace = false
    var companyBot: CompanyBotChatRows?
    var look: ResolvedConversationLook?
    var bubbleLook: ChatBubbleLook?
    var sendAccent: LookAccentFill?
    var ownMacNames: [String: String] = [:]
    var workConsent: WorkConsentActions?
    var seenSlotRowID: String?
    /// Identity of the transcript's `ChatRowInteractionsRelay` installed onto
    /// recycled `UIHostingConfiguration` cells. Compared by reference (`===`)
    /// so `ChatScreen`'s inherited `nil`-relay environment never compares equal
    /// to a cell's live relay (which would otherwise drop `interactions` and
    /// `openURL`), while unchanged renders of the same transcript stay equal.
    var interactionsRelay: ChatRowInteractionsRelay?
    var interactions = ChatRowInteractions()
    var openURL: OpenURLAction?

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.theme == rhs.theme
            && lhs.messageActions === rhs.messageActions
            && lhs.ownUserID == rhs.ownUserID
            && lhs.roomFace == rhs.roomFace
            && lhs.members == rhs.members
            && lhs.loadMatrixThumbnail == rhs.loadMatrixThumbnail
            && lhs.appBot == rhs.appBot
            && lhs.appBotPresenter === rhs.appBotPresenter
            && lhs.attachmentCapability == rhs.attachmentCapability
            && lhs.mediaPresenter === rhs.mediaPresenter
            && lhs.localMediaFiles == rhs.localMediaFiles
            && lhs.mediaRetryGeneration == rhs.mediaRetryGeneration
            && lhs.mediaNamespace == rhs.mediaNamespace
            && lhs.today == rhs.today
            && lhs.reducesMotion == rhs.reducesMotion
            && lhs.flatRuns == rhs.flatRuns
            && lhs.neutralPeerFace == rhs.neutralPeerFace
            && lhs.companyBot == rhs.companyBot
            && lhs.look == rhs.look
            && lhs.bubbleLook == rhs.bubbleLook
            && lhs.sendAccent == rhs.sendAccent
            && lhs.ownMacNames == rhs.ownMacNames
            && (lhs.workConsent != nil) == (rhs.workConsent != nil)
            && lhs.seenSlotRowID == rhs.seenSlotRowID
            && lhs.interactionsRelay === rhs.interactionsRelay
    }
}

extension EnvironmentValues {
    @Entry var chatRowEnvironment = ChatRowEnvironment()
    /// The pushed Team Space chat's bot context, for the chat's company thread
    /// sheet (`CompanyThreadView` hands it to its own `ChatScreen`).
    @Entry var companyBotChatContext: CompanyBotChatContext? = nil
}

enum ChatMotion {
    /// The UI-test flag (Debug only): perpetual animations (the typing dots)
    /// would keep XCUITest from ever seeing the app idle.
    static let disabledForUITests: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains(AtumLaunchArguments.noAnimationsFlag)
        #else
        return false
        #endif
    }()
}
