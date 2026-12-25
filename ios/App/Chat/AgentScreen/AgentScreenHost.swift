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
    @State private var loaded: Loaded?

    private var screen: (any AgentScreenDriving)? {
        guard let loaded, loaded.identity == entry?.identity else { return nil }
        return loaded.screen
    }

    private var available: Bool {
        guard let snapshot = screen?.snapshot, screen?.isStopped == false else { return false }
        return snapshot.statusKnown && snapshot.problem != .ownerOnly
    }

    /// Watch opens the Screen; nil while it is unavailable. A `return` gives
    /// the closure its `@MainActor` type; a closure inside a ternary is typed
    /// as a plain `() -> ()` and does not convert to the environment value.
    private var watch: (@MainActor () -> Void)? {
        guard available, let screen else { return nil }
        let opener = $presented
        return { if !screen.isStopped { opener.wrappedValue = true } }
    }

    func body(content: Content) -> some View {
        content
            .environment(\.agentScreenWatch, watch)
            .task(id: Probe(identity: entry?.identity, working: working)) {
                guard !Task.isCancelled else { return }
                guard let entry else {
                    loaded = nil
                    return
                }
                if let screen, !screen.isStopped {
                    await screen.discover(follow: working)
                } else {
                    guard let screen = await entry.load(), !Task.isCancelled, !screen.isStopped else { return }
                    loaded = Loaded(identity: entry.identity, screen: screen)
                    await screen.discover(follow: working)
                }
            }
            .onChange(of: scenePhase) { _, phase in
                // Backgrounding drops the engine's status. While the agent
                // still works, look again on return, as desktop polls during a run.
                guard phase == .active, working, let screen, !screen.isStopped else { return }
                Task { await screen.discover(follow: true) }
            }
            .onChange(of: entry?.identity) { _, _ in
                presented = false
            }
            .onChange(of: screen?.isStopped) { _, stopped in
                if stopped == true { presented = false }
            }
            .atumFullScreenCover(isPresented: $presented) {
                if let screen, !screen.isStopped {
                    AgentScreenPage(screen: screen, design: design, name: name) { presented = false }
                }
            }
    }

    private struct Loaded {
        let identity: AgentScreenEntry.Identity
        let screen: any AgentScreenDriving
    }

    private struct Probe: Hashable {
        let identity: AgentScreenEntry.Identity?
        let working: Bool
    }
}

/// Desktop's Watch (`typing-indicator.tsx:73-77`): a small plain button at the
/// end of the agent's working line, there only while the Screen is available.
struct AgentScreenWatchButton: View {
    @Environment(\.agentScreenWatch) private var watch
    @Environment(\.chatRowEnvironment.theme) private var theme

    var body: some View {
        if let watch, let design = theme?.design {
            Button(design.text(AgentScreenCopyKey.watch)) { watch() }
                .buttonStyle(AtumKitButtonStyle(kind: .plain, height: .regular))
                .fixedSize()
                .accessibilityIdentifier("chat.agentScreen.watch")
        }
    }
}
