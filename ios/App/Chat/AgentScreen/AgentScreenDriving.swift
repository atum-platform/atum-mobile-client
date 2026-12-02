import AtumChat
import AtumDesign
import AtumNativeAPI
import CoreGraphics
import SwiftUI

/// What the Screen page drives: the W4-AG1 engine (`AgentScreen`) in the app,
/// a scripted source in Debug UI captures. Both feed the one mapping in
/// `AgentScreenPresentation`.
@MainActor
protocol AgentScreenDriving: AnyObject {
    var snapshot: AgentScreenSnapshot { get }
    var frame: AgentScreenFrame? { get }
    var isStopped: Bool { get }
    func discover(follow: Bool) async
    func watch() async
    func reconnect() async
    func takeControl() async
    func handBack() async
    func handBackAndContinue() async
    func forceRelease() async
    func closeViewer()
    @discardableResult func sendInput(_ input: AgentScreenInput) -> Bool
    @discardableResult func sendKeys(_ keysyms: [UInt32]) -> Bool
}

extension AgentScreen: AgentScreenDriving {}

/// The chat's way to its agent's Screen. Offered only in my private chat with
/// a native (Hermes) agent; the engine itself re-checks the room and owner.
struct AgentScreenEntry {
    struct Viewer: Hashable {
        let roomID: String
        let conversation: ObjectIdentifier
        let account: ObjectIdentifier
        let matrixGeneration: UUID
        let ownerUserID: String
        let deviceID: String
        let agentPrincipal: NativeID
        let agentUserID: String
    }

    enum Identity: Hashable {
        case live(Viewer)
        #if DEBUG
        case scripted(String)
        #endif
    }

    let identity: Identity
    let load: @MainActor () async -> (any AgentScreenDriving)?
}

extension EnvironmentValues {
    /// Watch on the agent's working line (desktop `typing-indicator.tsx:73-77`):
    /// set only while the Screen is available for this chat.
    @Entry var agentScreenWatch: (@MainActor () -> Void)? = nil
}

/// The Screen's words: the pinned wave 4m keys, and the two phone-only words
/// pending the next export (`AgentScreenPhonePendingCopy`).
@MainActor
enum AgentScreenText {
    static func text(_ design: LiveDesign, _ key: AgentScreenCopyKey, name: String = "") -> String {
        design.text(key.exportKey, arguments: key.takesName ? [.text(name)] : [])
    }

    // PENDING-COPY:shared.matrix-phone-agent-screen-copy.copy.keyboard
    // PENDING-COPY:shared.matrix-phone-agent-screen-copy.copy.continueInChat
    static func pending(_ design: LiveDesign, _ key: AgentScreenPhonePendingCopy.Key, name: String = "") -> String {
        if design.copy.contains(key.exportKey) {
            return design.text(key.exportKey, arguments: key.takesName ? [.text(name)] : [])
        }
        return AgentScreenPhonePendingCopy.text(key, locale: design.locale, name: key.takesName ? name : nil)
    }

    static func line(_ design: LiveDesign, _ line: AgentScreenPresentation.Line, name: String) -> String {
        switch line {
        case .watch: text(design, .watchLine, name: name)
        case .control: text(design, .controlLine, name: name)
        case .forceHint: text(design, .handBackForceHint)
        case .controlMoved: text(design, .controlMoved)
        case .continueInChat: pending(design, .continueInChat, name: name)
        }
    }
}

/// An RGBX framebuffer as an opaque image (alpha skipped, sRGB).
enum AgentScreenImage {
    static func make(_ frame: AgentScreenFrame) -> CGImage? {
        guard frame.width > 0, frame.height > 0, frame.pixels.count == frame.width * frame.height * 4,
              let provider = CGDataProvider(data: frame.pixels as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: frame.width, height: frame.height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: frame.width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

extension LiveAppModel {
    /// The Screen entry for the open chat with a native agent (W4-AG2). The
    /// engine (`agentScreen(roomID:)`) refuses anything but my private,
    /// invite-only assistant room on this device.
    func agentScreenEntry(roomID: String) -> AgentScreenEntry? {
        // REL-B2: the Screen's Ask reaches the agent, so no entry until Allow.
        guard !signOutInProgress, AIProviderConsentPolicy.allowsAssistantContent(aiProviderConsent),
              let conversation, conversation.roomID == roomID, conversation.kind == .assistant,
              let ticket = liveMatrix?.runtime.ticket, let desk = agentDeskContext(roomID: roomID),
              desk.agent.runsOnHermes, let agentUserID = desk.agent.matrixUser?.rawValue else { return nil }
        let identity = AgentScreenEntry.Identity.live(.init(
            roomID: roomID, conversation: ObjectIdentifier(conversation), account: ObjectIdentifier(desk.client),
            matrixGeneration: ticket.generation, ownerUserID: ticket.session.userID, deviceID: ticket.session.deviceID,
            agentPrincipal: desk.agent.principal, agentUserID: agentUserID))
        return AgentScreenEntry(identity: identity) { [weak self] in
            guard let self, agentScreenEntry(roomID: roomID)?.identity == identity else { return nil }
            // F3: opening the Screen hands the agent this device's view; the
            // account's Allow is read from the server now, not from a cache.
            guard await aiConsentFreshAnswer() == .allowed,
                  agentScreenEntry(roomID: roomID)?.identity == identity else { return nil }
            let engine = await agentScreen(roomID: roomID)
            return agentScreenEntry(roomID: roomID)?.identity == identity ? engine : nil
        }
    }
}
