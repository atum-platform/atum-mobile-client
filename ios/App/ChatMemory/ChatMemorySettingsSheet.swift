import AtumChat
import AtumNativeAPI
import Observation
import SwiftUI

// REQ-AGENT-INCOGNITO-01 C2b: the chat details "Memory" section, the status
// and control sheet, the turn-on and turn-off confirmations, and the
// always-reachable "How pausing memory works" sheet.
//
// Bound strictly to `(accountID, roomID)` (§9.2 "Room identity"): every read
// and change names the canonical room id and checks the store still serves
// that account; nothing moves by display name, alias or successor. Every
// presentation goes through `.atumSheet` (HDR2 seam).

/// The owner's controls for one chat's memory, shared by the status sheet
/// and (once wired) the chat details screen.
@MainActor
@Observable
final class ChatMemoryRoomController {
    let store: ChatMemoryStore
    private let epoch: UInt64
    let accountID: String
    let roomID: String
    var key: ChatMemoryRoomKey { ChatMemoryRoomKey(accountID: accountID, roomID: roomID) }
    private(set) var feedback: ChatMemoryPresentation.Feedback?
    private(set) var isWorking = false

    init(store: ChatMemoryStore, accountID: String, roomID: String) {
        self.store = store
        self.epoch = store.accountEpoch
        self.accountID = accountID
        self.roomID = roomID
    }

    /// The store still serves this account and the id is a canonical room id.
    var isBound: Bool {
        store.accountEpoch == epoch && store.activeAccountID == accountID
            && ChatMemoryContract.isCanonicalRoomID(roomID)
    }

    var input: ChatMemoryPresentation.Input {
        guard isBound else { return ChatMemoryPresentation.Input(displayState: .unknown, snapshot: nil) }
        return store.presentationInput(for: roomID)
    }

    var status: ChatMemoryPresentation.Status { ChatMemoryPresentation.status(input) }

    var showsBadge: Bool { isBound && store.presentsProtectedBadge(for: roomID) }

    /// Re-reads the room; a toggle whose reply was lost is replayed with its
    /// own request id instead (`T6.2`), so the outcome is never guessed.
    func refresh() async {
        guard isBound, !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        if store.pendingReplay(for: roomID) != nil {
            let outcome = await store.replayPendingToggle(roomID: roomID)
            report(outcome)
            return
        }
        let result = await store.refreshRoom(roomID: roomID)
        guard isBound else { return }
        switch result {
        case .success:
            feedback = nil
        case let .failure(failure):
            feedback = ChatMemoryPresentation.ErrorCode(failure).map(ChatMemoryPresentation.error)
        }
    }

    /// Runs a confirmed change. The composer for this room is held by the
    /// store while it is in flight.
    func confirm(_ confirmation: ChatMemoryConfirmation) async {
        guard isBound, !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        clearFeedback()
        let outcome = await store.confirm(confirmation, for: key)
        report(outcome)
    }

    func clearFeedback() { feedback = nil }

    private func report(_ outcome: ChatMemoryToggleOutcome) {
        guard isBound else { return }
        let result = ChatMemoryPresentation.ToggleResult(outcome, displayState: store.displayState(for: roomID))
        feedback = ChatMemoryPresentation.feedback(result)
    }
}

/// The status and control sheet, opened from the header pill or the menu.
struct ChatMemorySettingsSheet: View {
    let design: LiveDesign
    let controller: ChatMemoryRoomController
    let signInAgain: @MainActor () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        NavigationStack {
            ScrollView {
                ChatMemoryDetailsSection(design: design, controller: controller, signInAgain: signInAgain)
                    .padding(kit.space(.s4))
            }
            .scrollBounceBehavior(.basedOnSize)
            .navigationTitle(ChatMemoryText.text(design, .menuViewStatusAction))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(ChatMemoryText.text(design, .infoCloseAction)) { dismiss() }
                        .accessibilityIdentifier("chat.memory.sheet.done")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(atum.color(.ground, scheme: scheme))
        .accessibilityIdentifier("chat.memory.sheet")
    }
}

/// "Memory" in chat details: status, the switch, the knowledge-base line,
/// what went wrong, and "How this works". The switch never flips by itself:
/// it opens the matching confirmation, and shows the server's state after.
struct ChatMemoryDetailsSection: View {
    let design: LiveDesign
    let controller: ChatMemoryRoomController
    let signInAgain: @MainActor () -> Void

    @State private var confirming: ChatMemoryConfirmation?
    @State private var showsInfo = false
    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        let status = controller.status
        VStack(alignment: .leading, spacing: kit.space(.s3)) {
            Text(ChatMemoryText.text(design, .detailsSectionTitle))
                .font(.footnote.weight(.semibold))
                .foregroundStyle(atum.color(.muted, scheme: scheme))
                .accessibilityAddTraits(.isHeader)
            statusCard(status)
            toggleRow(status)
            if let line = status.knowledgeBase {
                knowledgeBaseRow(line)
            }
            if let feedback = controller.feedback, controller.isBound,
               !feedback.isConfirmation || feedback == ChatMemoryPresentation.feedback(.applied(status.displayState)) {
                feedbackRow(feedback)
            }
            actionRow(status)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: controller.key) { await controller.refresh() }
        .onChange(of: controller.key) { confirming = nil }
        .atumSheet(item: $confirming) { confirmation in
            ChatMemoryConfirmSheet(design: design, confirmation: confirmation, controller: controller)
        }
        .atumSheet(isPresented: $showsInfo) {
            ChatMemoryInfoSheet(design: design)
        }
        .accessibilityIdentifier("chat.memory.details")
    }

    private func statusCard(_ status: ChatMemoryPresentation.Status) -> some View {
        VStack(alignment: .leading, spacing: kit.space(.s2)) {
            Text(ChatMemoryText.text(design, status.chip))
                .font(.caption.weight(.semibold))
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .padding(.horizontal, kit.space(.s2))
                .padding(.vertical, kit.space(.s1))
                .modifier(LiveGlass(design: design, radius: kit.phoneRadius(.full)))
                .accessibilityHidden(true)
            Text(ChatMemoryText.text(design, status.title))
                .font(.headline)
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .fixedSize(horizontal: false, vertical: true)
            Text(ChatMemoryText.subtitle(design, status))
                .font(.subheadline)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                .fixedSize(horizontal: false, vertical: true)
            if let reason = status.reason {
                Text(ChatMemoryText.text(design, reason))
                    .font(.footnote)
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(kit.space(.s4))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: kit.phoneRadius(.lg), style: .continuous)
                .fill(atum.color(.cell, scheme: scheme))
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("chat.memory.status.\(status.displayState.wireToken)")
    }

    private func toggleRow(_ status: ChatMemoryPresentation.Status) -> some View {
        Toggle(isOn: Binding(get: { status.toggle.isOn }, set: { wantsPaused in
            guard status.toggle.isEnabled, wantsPaused != status.toggle.isOn else { return }
            controller.clearFeedback()
            confirming = controller.store.confirmation(for: controller.key, excluded: wantsPaused)
        })) {
            VStack(alignment: .leading, spacing: kit.space(.s1)) {
                Text(ChatMemoryText.text(design, status.toggle.title))
                    .font(.body)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle = status.toggle.subtitle {
                    Text(ChatMemoryText.text(design, subtitle))
                        .font(.footnote)
                        .foregroundStyle(atum.color(.soft, scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .tint(atum.color(.ink, scheme: scheme))
        .disabled(!status.toggle.isEnabled || controller.isWorking)
        .accessibilityLabel(ChatMemoryText.text(design, status.toggle.accessibilityLabel))
        .accessibilityHint(ChatMemoryText.text(design, status.toggle.accessibilityHint))
        .accessibilityIdentifier("chat.memory.toggle")
    }

    private func knowledgeBaseRow(_ line: ChatMemoryPresentation.KnowledgeBaseLine) -> some View {
        VStack(alignment: .leading, spacing: kit.space(.s1)) {
            Text(ChatMemoryText.text(design, line.line))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(atum.color(.ink, scheme: scheme))
            Text(ChatMemoryText.text(design, line.detail))
                .font(.footnote)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ChatMemoryText.text(design, line.accessibility))
        .accessibilityIdentifier("chat.memory.knowledge-base")
    }

    private func feedbackRow(_ feedback: ChatMemoryPresentation.Feedback) -> some View {
        VStack(alignment: .leading, spacing: kit.space(.s2)) {
            Text(ChatMemoryText.text(design, feedback.message))
                .font(.footnote)
                .foregroundStyle(atum.color(feedback.isConfirmation ? .soft : .ink, scheme: scheme))
                .fixedSize(horizontal: false, vertical: true)
            if let action = feedback.action {
                Button(ChatMemoryText.text(design, ChatMemoryPresentation.actionLabel(action))) {
                    switch action {
                    case .refreshStatus: Task { await controller.refresh() }
                    case .signInAgain: signInAgain()
                    }
                }
                .buttonStyle(AtumCompactButtonStyle(atum: atum, scheme: scheme))
                .accessibilityIdentifier("chat.memory.feedback.action")
            }
        }
        .onChange(of: feedback, initial: true) { _, current in
            AccessibilityNotification.Announcement(ChatMemoryText.text(design, current.message)).post()
        }
        .accessibilityIdentifier("chat.memory.feedback")
    }

    private func actionRow(_ status: ChatMemoryPresentation.Status) -> some View {
        HStack(spacing: kit.space(.s3)) {
            if status.actions.contains(.refreshStatus) {
                Button {
                    Task { await controller.refresh() }
                } label: {
                    Label(ChatMemoryText.text(design, .errorRefreshStatusAction), image: design.symbol("Refresh"))
                }
                .buttonStyle(AtumCompactButtonStyle(atum: atum, scheme: scheme))
                .disabled(controller.isWorking)
                .accessibilityIdentifier("chat.memory.refresh")
            }
            if status.actions.contains(.learnMore) {
                Button {
                    showsInfo = true
                } label: {
                    Label(ChatMemoryText.text(design, .detailsLearnMoreAction), image: atum.symbol(.info))
                }
                .buttonStyle(AtumQuietButtonStyle(atum: atum, scheme: scheme))
                .accessibilityIdentifier("chat.memory.learn-more")
            }
        }
    }
}

/// The turn-on or turn-off confirmation. Turning off leads with the warning
/// that protection ends as soon as turning off begins (D6).
struct ChatMemoryConfirmSheet: View {
    let design: LiveDesign
    let confirmation: ChatMemoryConfirmation
    let controller: ChatMemoryRoomController

    @State private var showsInfo = false
    @State private var submitted = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        let sheet = confirmation.sheet
        let direction = confirmation.excluded ? "turnOn" : "turnOff"
        let current = controller.store.confirmation(for: controller.key, excluded: confirmation.excluded)
        ScrollView {
            VStack(alignment: .leading, spacing: kit.space(.s4)) {
                ChatMemorySheetText(design: design, sheet: sheet)
                if let confirm = sheet.confirm {
                    Button {
                        guard !submitted else { return }
                        submitted = true
                        Task {
                            await controller.confirm(confirmation)
                            dismiss()
                        }
                    } label: {
                        Text(ChatMemoryText.text(design, controller.isWorking ? (sheet.confirming ?? confirm) : confirm))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(AtumPrimaryButtonStyle(atum: atum, scheme: scheme))
                    .disabled(submitted || controller.isWorking || current != confirmation)
                    .accessibilityIdentifier("chat.memory.confirm.\(direction)")
                }
                Button(ChatMemoryText.text(design, sheet.cancel)) { dismiss() }
                    .buttonStyle(AtumQuietButtonStyle(atum: atum, scheme: scheme))
                    .frame(maxWidth: .infinity)
                    .disabled(submitted || controller.isWorking)
                    .accessibilityIdentifier("chat.memory.confirm.cancel")
                if let learn = sheet.learnMore {
                    Button {
                        showsInfo = true
                    } label: {
                        Label(ChatMemoryText.text(design, learn), image: atum.symbol(.info))
                    }
                    .buttonStyle(AtumQuietButtonStyle(atum: atum, scheme: scheme))
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("chat.memory.confirm.learn-more")
                }
            }
            .padding(kit.space(.s6))
        }
        .scrollBounceBehavior(.basedOnSize)
        .interactiveDismissDisabled(submitted || controller.isWorking)
        .onChange(of: current, initial: true) { _, value in
            if !submitted && value != confirmation { dismiss() }
        }
        .atumSheet(isPresented: $showsInfo) {
            ChatMemoryInfoSheet(design: design)
        }
        .presentationDetents([.large])
        .presentationBackground(atum.color(.ground, scheme: scheme))
        .accessibilityIdentifier("chat.memory.confirm-sheet.\(direction)")
    }
}

/// "How pausing memory works": all seven §12 disclosures, always reachable.
struct ChatMemoryInfoSheet: View {
    let design: LiveDesign

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        let sheet = ChatMemoryPresentation.infoSheet
        ScrollView {
            VStack(alignment: .leading, spacing: kit.space(.s4)) {
                ChatMemorySheetText(design: design, sheet: sheet)
                Button {
                    dismiss()
                } label: {
                    Text(ChatMemoryText.text(design, sheet.cancel))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(AtumPrimaryButtonStyle(atum: atum, scheme: scheme))
                .accessibilityIdentifier("chat.memory.info.done")
            }
            .padding(kit.space(.s6))
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.large])
        .presentationBackground(atum.color(.ground, scheme: scheme))
        .accessibilityIdentifier("chat.memory.info-sheet")
    }
}

/// A sheet's title, lead line, and headed bullet sections.
struct ChatMemorySheetText: View {
    let design: LiveDesign
    let sheet: ChatMemoryPresentation.Sheet

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }

    var body: some View {
        VStack(alignment: .leading, spacing: kit.space(.s4)) {
            Text(ChatMemoryText.text(design, sheet.title))
                .font(.title3.weight(.semibold))
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let lead = sheet.lead {
                Text(ChatMemoryText.text(design, lead))
                    .font(.body.weight(sheet.lead == .turnOffWarning ? .semibold : .regular))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(sheet.sections.enumerated()), id: \.offset) { _, section in
                VStack(alignment: .leading, spacing: kit.space(.s2)) {
                    if let heading = section.heading {
                        Text(ChatMemoryText.text(design, heading))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(atum.color(.ink, scheme: scheme))
                            .accessibilityAddTraits(.isHeader)
                    }
                    ForEach(section.bullets, id: \.self) { bullet in
                        HStack(alignment: .firstTextBaseline, spacing: kit.space(.s2)) {
                            Image(atum.symbol(.circle))
                                .imageScale(.small)
                                .foregroundStyle(atum.color(.muted, scheme: scheme))
                                .accessibilityHidden(true)
                            Text(ChatMemoryText.text(design, bullet))
                                .font(.subheadline)
                                .foregroundStyle(atum.color(.soft, scheme: scheme))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("chat.memory.bullet.\(bullet.rawValue)")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    /// Presents the status and control sheet for one chat.
    func chatMemorySettingsSheet(isPresented: Binding<Bool>, design: LiveDesign,
                                 controller: ChatMemoryRoomController,
                                 signInAgain: @escaping @MainActor () -> Void) -> some View {
        atumSheet(isPresented: isPresented) {
            ChatMemorySettingsSheet(design: design, controller: controller, signInAgain: signInAgain)
        }
    }
}
