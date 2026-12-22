import AtumChat
import AtumTelemetry
import SwiftUI

/// One-line crash/hang breadcrumbs for app code (the "where" of a Sentry
/// report). Every call takes closed kinds only: never message text, a name,
/// a user, room or event ID, or a URL. Calls are cheap, safe from any thread,
/// and do nothing while crash reports are off or Sentry is not configured.
/// The allow-list and throttle live in `AtumTelemetry/DiagnosticBreadcrumbs`.
enum AtumDiagnostics {
    private static var trail: DiagnosticTrail { .shared }

    // MARK: nav

    /// A panel (the chat side panel) was presented over the current screen.
    static func panelOpened() { trail.pushOverlay(.panel) }
    static func panelClosed() { trail.popOverlay(.panel) }
    /// An app page (the in-app browser sheet) was presented.
    static func appPageOpened() { trail.pushOverlay(.appPage) }
    static func appPageClosed() { trail.popOverlay(.appPage) }

    static func chatKind(_ kind: RoomKind?, company: Bool) -> DiagnosticChatKind {
        if company { return .company }
        switch kind {
        case .assistant: return .agent
        case .appBot: return .appBot
        case .person: return .person
        case .group: return .group
        case nil: return .unknown
        }
    }

    // MARK: chat

    /// The person tapped send; `following` is the open chat's transcript
    /// follow state at that moment.
    static func sendTapped(media: Bool, following: Bool) {
        trail.record(.sendTapped(following: following, media: media))
    }

    /// The transcript started or stopped following the newest row. Repeats of
    /// the same state are dropped.
    static func transcriptFollowChanged(_ following: Bool) {
        trail.record(.transcriptFollow(following: following))
    }

    /// Why a scroll-to-bottom was requested.
    enum ScrollReason {
        /// New rows while following.
        case follow
        /// The jump pill.
        case jump
        /// The chat opened.
        case open
        /// The person's own send.
        case send
    }

    /// The store asked the transcript to scroll to the bottom.
    static func transcriptScrollToBottom(animated: Bool, reason: ScrollReason) {
        let value: DiagnosticScrollReason = switch reason {
        case .follow: .follow
        case .jump: .jump
        case .open: .open
        case .send: .send
        }
        trail.record(.transcriptScrollToBottom(value, animated: animated))
    }

    static func replyStreaming(started: Bool) {
        trail.record(.replyStreaming(started: started))
    }

    // MARK: scene, sync

    static func scenePhase(_ phase: ScenePhase) {
        let value: DiagnosticScenePhase = switch phase {
        case .active: .active
        case .background: .background
        default: .inactive
        }
        trail.record(.scenePhase(value))
    }

    static func syncState(_ state: SessionLifecyclePolicy.SyncState) {
        let value: DiagnosticSyncState = switch state {
        case .idle: .idle
        case .running: .running
        case .terminated: .terminated
        case .error: .error
        case .offline: .offline
        }
        trail.record(.syncState(value))
    }

    // MARK: net, session, push, recovery (mirrors of LiveFlowLog lines)

    /// `code` is a closed class from `LiveAuthDiagnostics.code`.
    static func requestFailed(phase: String, code: String) {
        trail.record(.requestFailed(phase: phase, code: code))
    }

    /// `stage`, `outcome` and `code` are closed snake_case tokens from code
    /// (the `LiveFlowLog` sets); a value that is not one is dropped.
    static func sessionFlow(stage: String, outcome: String, code: String? = nil) {
        trail.record(.flow(.session, stage: stage, outcome: outcome, code: code))
    }

    static func recoveryFlow(stage: String, outcome: String, code: String? = nil) {
        trail.record(.flow(.recovery, stage: stage, outcome: outcome, code: code))
    }

    static func pushFlow(stage: String, outcome: String, code: String? = nil) {
        trail.record(.flow(.push, stage: stage, outcome: outcome, code: code))
    }

    static func chatFlow(stage: String, outcome: String, code: String? = nil) {
        trail.record(.flow(.chat, stage: stage, outcome: outcome, code: code))
    }
}

/// Reports the shell's base screen (tab, open chat kind, Settings) to the
/// diagnostic trail from a leaf view, so the root's body takes no new
/// dependency: only this empty view re-renders when the screen changes.
struct DiagnosticScreenReader: View {
    let router: Router
    let model: LiveAppModel

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: screen, initial: true) { _, screen in
                DiagnosticTrail.shared.setBaseScreen(screen)
            }
    }

    private var screen: DiagnosticScreen {
        guard case .signedIn = model.stage else {
            if case .booting = model.stage { return .launch }
            return .signIn
        }
        if router.isAccountPresented { return .settings }
        switch router.selectedTab {
        case .home:
            if router.spaceSwitchEnabled && router.spaceScope.isCompany {
                return router.teamSpaceRoomID == nil ? .teamSpace : .chat(.company)
            }
            guard router.homeRoomID != nil else { return .home }
            return .chat(AtumDiagnostics.chatKind(model.conversation?.kind, company: false))
        case .teamSpace:
            return router.teamSpaceRoomID == nil ? .teamSpace : .chat(.company)
        case .store:
            return .store
        case .drive:
            return .drive
        case .work, .companyWork:
            return .work
        // REQ-TEAMSPACE-BOTTOM-NAV-WORK-01: a company space's Board and Marketplace tabs.
        case .companyBoard, .companyMarketplace:
            return .teamSpace
        }
    }
}
