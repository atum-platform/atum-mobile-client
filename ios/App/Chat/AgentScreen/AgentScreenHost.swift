import AtumChat
import AtumDesign
import AtumNativeAPI
import SwiftUI

/// The chat's side of the Screen (desktop `app.tsx:8273-8319`): one status
/// probe on entry and, while the agent works, a follow probe; Watch on the
/// working line once the controller returns a valid status for this owner and
/// agent; and the Screen itself, which on the compact phone opens only from
/// Watch (wave 4m "Opening").
struct AgentScreenHost: ViewModifier {
    let entry: AgentScreenEntry?
    let design: LiveDesign
    /// The agent's name as the chat shows it.
    let name: String
    /// The agent is typing or has a live working line.
    let working: Bool
    @Binding var presented: Bool

    @Environment(\.scenePhase) private var scenePhase
    @State private var screen: (any AgentScreenDriving)?

    private var available: Bool {
        guard let snapshot = screen?.snapshot, screen?.isStopped == false else { return false }
        return snapshot.statusKnown && snapshot.problem != .ownerOnly
    }

    /// Watch opens the Screen; nil while it is unavailable. A `return` gives
    /// the closure its `@MainActor` type; a closure inside a ternary is typed
    /// as a plain `() -> ()` and does not convert to the environment value.
    private var watch: (@MainActor () -> Void)? {
        guard available else { return nil }
        let opener = $presented
        return { opener.wrappedValue = true }
    }

    func body(content: Content) -> some View {
        content
            .environment(\.agentScreenWatch, watch)
            .task(id: Probe(roomID: entry?.roomID, working: working)) {
                guard let entry else {
                    screen = nil
                    return
                }
                if screen == nil || screen?.isStopped == true {
                    screen = await entry.load()
                }
                guard !Task.isCancelled else { return }
                await screen?.discover(follow: working)
            }
            .onChange(of: scenePhase) { _, phase in
                // Backgrounding drops the engine's status. While the agent
                // still works, look again on return, as desktop polls during a run.
                guard phase == .active, working, let screen else { return }
                Task { await screen.discover(follow: true) }
            }
            .onChange(of: entry?.roomID) { _, _ in
                presented = false
                screen = nil
            }
            .fullScreenCover(isPresented: $presented) {
                if let screen {
                    AgentScreenPage(screen: screen, design: design, name: name) { presented = false }
                }
            }
    }

    private struct Probe: Hashable {
        let roomID: String?
        let working: Bool
    }
}

/// Desktop's Watch (`typing-indicator.tsx:73-77`): a small plain button at the
/// end of the agent's working line, there only while the Screen is available.
struct AgentScreenWatchButton: View {
    @Environment(\.agentScreenWatch) private var watch
    @Environment(\.chatTheme) private var theme

    var body: some View {
        if let watch, let design = theme?.design {
            Button(design.text(AgentScreenCopyKey.watch)) { watch() }
                .buttonStyle(AtumKitButtonStyle(kind: .plain, height: .regular))
                .fixedSize()
                .accessibilityIdentifier("chat.agentScreen.watch")
        }
    }
}
