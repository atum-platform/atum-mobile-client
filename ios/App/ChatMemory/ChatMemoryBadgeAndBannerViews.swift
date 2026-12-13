import AtumChat
import AtumNativeAPI
import SwiftUI

// REQ-AGENT-INCOGNITO-01 C2b: the chat header pill and the line above the
// composer. Both are driven by `ChatMemoryPresentation` (AtumChat) through
// `ChatMemoryStore`'s bridge (`presentsProtectedBadge`, `presentationInput`).
// Wiring into `ChatScreen` is the coordinator's assembly step.

/// The compact Liquid Glass "Memory paused" pill in the chat header.
///
/// Pass `store.presentsProtectedBadge(for: roomID)`: true only when the room
/// is eligible, excluded, confirmed and enforced with no toggle in flight
/// (§9.2). It is gone at phase 1 of turning off. Tapping opens the status sheet.
struct ChatMemoryHeaderBadge: View {
    let design: LiveDesign
    let isShown: Bool
    let open: @MainActor () -> Void

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        if isShown {
            Button(action: open) {
                Label {
                    Text(ChatMemoryText.text(design, .badgeActive))
                        .lineLimit(1)
                } icon: {
                    Image(design.symbol("Pause"))
                        .accessibilityHidden(true)
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .padding(.horizontal, kit.space(.s3))
                .padding(.vertical, kit.space(.s1))
                .modifier(LiveGlass(design: design, radius: kit.phoneRadius(.full)))
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(ChatMemoryText.text(design, .badgeAccessibilityLabel))
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("chat.memory.badge")
        }
    }
}

/// Above the composer: either sending waits (a toggle is in flight, or the
/// fresh pre-send check runs), or a protected send was held and the owner
/// decides with the §9.2 actions.
struct ChatMemoryComposerStatusBanner: View {
    let design: LiveDesign
    private let heldSend: ChatMemoryHeldSend?
    private let notice: ChatMemoryPresentation.ComposerNotice?
    private let act: ChatMemoryHoldHandler

    init(design: LiveDesign, heldSend: ChatMemoryHeldSend, act: @escaping ChatMemoryHoldHandler) {
        self.design = design
        self.heldSend = heldSend
        self.notice = nil
        self.act = act
    }

    /// A waiting line with no decision to make.
    init(design: LiveDesign, notice: ChatMemoryPresentation.ComposerNotice) {
        self.design = design
        self.heldSend = nil
        self.notice = notice
        self.act = { _, _ in }
    }

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        Group {
            if let notice {
                noticeLine(notice)
            } else if let heldSend {
                switch heldSend.presentation {
                case let .composer(notice):
                    noticeLine(notice)
                case let .dialog(dialog):
                    ChatMemorySendHoldCard(design: design, dialog: dialog, heldSend: heldSend, act: act)
                }
            }
        }
        .padding(.horizontal, kit.space(.s3))
        .padding(.vertical, kit.space(.s2))
        .transition(.opacity)
    }

    private func noticeLine(_ notice: ChatMemoryPresentation.ComposerNotice) -> some View {
        HStack(alignment: .center, spacing: kit.space(.s2)) {
            if notice != .staleResend {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityHidden(true)
            }
            Text(ChatMemoryText.text(design, notice.key))
                .font(.footnote)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, kit.space(.s3))
        .padding(.vertical, kit.space(.s2))
        .modifier(LiveGlass(design: design, radius: kit.phoneRadius(.lg)))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityIdentifier("chat.memory.composer-notice")
    }
}

/// The overflow-menu entries for a personal assistant chat: pause or resume
/// (each opens its confirmation) and the status sheet. Absent for a room
/// that is not eligible, so nothing is offered where it cannot apply.
struct ChatMemoryMenuActions: View {
    let design: LiveDesign
    let status: ChatMemoryPresentation.Status
    let pause: @MainActor () -> Void
    let resume: @MainActor () -> Void
    let openStatus: @MainActor () -> Void

    var body: some View {
        if case .ineligible = status.displayState {
            EmptyView()
        } else {
            if status.toggle.isEnabled {
                if status.toggle.isOn {
                    Button(action: resume) {
                        Label(ChatMemoryText.text(design, .menuResumeAction), image: design.symbol("Play"))
                    }
                    .accessibilityIdentifier("chat.memory.menu.resume")
                } else {
                    Button(action: pause) {
                        Label(ChatMemoryText.text(design, .menuPauseAction), image: design.symbol("Pause"))
                    }
                    .accessibilityIdentifier("chat.memory.menu.pause")
                }
            }
            Button(action: openStatus) {
                Label(ChatMemoryText.text(design, .menuViewStatusAction), image: design.symbol("Info"))
            }
            .accessibilityIdentifier("chat.memory.menu.status")
        }
    }
}
