import AtumChat
import AtumNativeAPI
import SwiftUI

// REQ-AGENT-INCOGNITO-01 C2b, plan §9.2: a protected send is released only
// by a fresh single-room read (`ChatMemoryStore.authorizeProtectedSend`).
// When that read holds the message, these views say why and let the owner
// decide deliberately. The draft stays in the composer; nothing is sent
// unless the owner picks an action that says so:
//
// - `confirmSendPaused(generation:)` re-runs the fresh check against the
//   newer paused generation; it never sends on its own.
// - `sendWithMemoryOn` is offered only where the lock's copy says the owner
//   may send with memory on (no longer paused, capability
//   lost, not available here). Never for an unknown status.
// - `retryCheck` runs the fresh read again; `pauseAgain` opens the turn-on
//   confirmation; `cancel` leaves the draft where it is.

typealias ChatMemoryHoldHandler = @MainActor (ChatMemoryRoomKey, ChatMemoryHeldSend.Resolution) -> Void

private extension ChatMemoryHeldSend {
    func choose(_ action: ChatMemoryPresentation.HoldAction, act: @escaping ChatMemoryHoldHandler) {
        Task {
            guard let result = await resolve(action) else { return }
            act(key, result)
        }
    }
}

/// The inline card above the composer for a held protected send.
struct ChatMemorySendHoldCard: View {
    let design: LiveDesign
    let dialog: ChatMemoryPresentation.HoldDialog
    let heldSend: ChatMemoryHeldSend
    let act: ChatMemoryHoldHandler

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        VStack(alignment: .leading, spacing: kit.space(.s2)) {
            HStack(alignment: .firstTextBaseline, spacing: kit.space(.s2)) {
                Image(atum.symbol(.alertCircle))
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .accessibilityHidden(true)
                Text(ChatMemoryText.text(design, dialog.title))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            Text(ChatMemoryText.text(design, dialog.body))
                .font(.footnote)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                .fixedSize(horizontal: false, vertical: true)
            if let reason = dialog.reason {
                Text(ChatMemoryText.text(design, reason))
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(ChatMemoryText.text(design, dialog.draftNote))
                .font(.footnote)
                .foregroundStyle(atum.color(.muted, scheme: scheme))
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: kit.space(.s2)) { actionButtons }
                VStack(alignment: .leading, spacing: kit.space(.s2)) { actionButtons }
            }
        }
        .padding(kit.space(.s4))
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(LiveGlass(design: design, radius: kit.phoneRadius(.lg)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.memory.send-hold")
    }

    @ViewBuilder private var actionButtons: some View {
        ForEach(dialog.actions, id: \.self) { action in
            Button(ChatMemoryText.text(design, action.label)) { heldSend.choose(action, act: act) }
                .buttonStyle(AtumCompactButtonStyle(atum: atum, scheme: scheme))
                .accessibilityIdentifier(ChatMemorySendHoldDialog.identifier(action))
        }
    }
}

/// The same decision as a system alert, for a held send the owner should
/// not miss (for example one that was queued behind "Pause memory").
struct ChatMemorySendHoldDialog: ViewModifier {
    let design: LiveDesign
    @Binding var heldSend: ChatMemoryHeldSend?
    let act: ChatMemoryHoldHandler

    private var dialog: ChatMemoryPresentation.HoldDialog? {
        guard case let .dialog(value) = heldSend?.presentation else { return nil }
        return value
    }

    func body(content: Content) -> some View {
        let original = heldSend
        content.alert(dialog.map { ChatMemoryText.text(design, $0.title) } ?? "",
                      isPresented: Binding(get: { dialog != nil }, set: { if !$0 { heldSend = nil } }),
                      presenting: dialog) { held in
            ForEach(held.actions, id: \.self) { action in
                Button(ChatMemoryText.text(design, action.label), role: action == .cancel ? .cancel : nil) {
                    original?.choose(action, act: act)
                }
                .accessibilityIdentifier(Self.identifier(action))
            }
        } message: { held in
            Text(message(held))
        }
    }

    private func message(_ held: ChatMemoryPresentation.HoldDialog) -> String {
        let lines = [held.body, held.reason, held.draftNote].compactMap { $0 }
        return lines.map { ChatMemoryText.text(design, $0) }.joined(separator: "\n\n")
    }

    static func identifier(_ action: ChatMemoryPresentation.HoldAction) -> String {
        switch action {
        case .confirmSendPaused: "chat.memory.send-hold.confirm-paused"
        case .sendWithMemoryOn: "chat.memory.send-hold.send-memory-on"
        case .pauseAgain: "chat.memory.send-hold.pause-again"
        case .retryCheck: "chat.memory.send-hold.retry"
        case .signInAgain: "chat.memory.send-hold.sign-in"
        case .cancel: "chat.memory.send-hold.cancel"
        }
    }
}

extension View {
    /// Presents a held protected send's decision as an alert.
    func chatMemorySendHold(design: LiveDesign, heldSend: Binding<ChatMemoryHeldSend?>,
                            act: @escaping ChatMemoryHoldHandler) -> some View {
        modifier(ChatMemorySendHoldDialog(design: design, heldSend: heldSend, act: act))
    }
}
