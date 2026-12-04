import AtumChat
import AtumDesign
import Observation
import SwiftUI

/// The session adapter's invite operations for the preview. Accept is the
/// only path to a join, and it runs only from the sheet's Accept button.
struct HomeInvitePreviewActions {
    var load: (String) async -> InvitePreview.LoadResult
    /// Join and open the chat (the roster's existing open-and-route path).
    var accept: (String) async -> Bool
    /// Matrix leave.
    var decline: (String) async -> Bool
    /// Add the inviter to `m.ignored_user_list`, then leave.
    var declineAndBlock: (_ roomID: String, _ inviterID: String) async -> Bool
}

/// What the tapped row already showed, painted while the preview loads.
struct HomeInvitePreviewSeed {
    let roomID: String
    let name: String
    let avatarSource: AtumAvatarSource
    let hasAvatarSource: Bool

    @MainActor init(row: HomeRow) {
        roomID = row.roomID
        name = row.name
        avatarSource = row.avatarSource
        hasAvatarSource = row.hasAvatarSource
    }

    @MainActor init(roomID: String, name: String) {
        self.roomID = roomID
        self.name = name
        avatarSource = AtumAvatarSource(matrixURI: nil, avatar: nil, sha256: nil, declared: [])
        hasAvatarSource = false
    }
}

/// Runs `InvitePreview`'s effects. The pure reducer decides; this only
/// performs the effect it returns and reports the outcome back.
@MainActor
@Observable
final class HomeInvitePreviewModel: Identifiable {
    let seed: HomeInvitePreviewSeed
    private(set) var flow: InvitePreview
    @ObservationIgnored private let actions: HomeInvitePreviewActions
    /// Called once, when Accept, Decline or Decline and block succeeds.
    @ObservationIgnored var onFinished: (InvitePreview.Outcome, InvitePreview.Details?) -> Void = { _, _ in }
    @ObservationIgnored private var started = false

    /// The room ID: one preview per invitation.
    let id: String

    init(seed: HomeInvitePreviewSeed, actions: HomeInvitePreviewActions) {
        self.seed = seed
        self.actions = actions
        id = seed.roomID
        flow = InvitePreview(roomID: seed.roomID)
    }

    /// Reads the invitation. Opening the preview never joins.
    func start() {
        guard !started else { return }
        started = true
        run(flow.initialEffect)
    }

    func retry() { send(.retry) }
    func request(_ action: InvitePreview.Action) { send(.request(action)) }

    func send(_ event: InvitePreview.Event) {
        let wasFinished = flow.isFinished
        let effect = flow.send(event)
        if !wasFinished, case let .finished(outcome) = flow.phase {
            onFinished(outcome, flow.details)
        }
        if let effect { run(effect) }
    }

    private func run(_ effect: InvitePreview.Effect) {
        let actions = actions
        Task { [weak self] in
            let event: InvitePreview.Event
            switch effect {
            case let .load(roomID):
                event = .loaded(await actions.load(roomID))
            case let .accept(roomID):
                event = await actions.accept(roomID) ? .succeeded(.accept) : .failed(.accept)
            case let .decline(roomID):
                event = await actions.decline(roomID) ? .succeeded(.decline) : .failed(.decline)
            case let .declineAndBlock(roomID, inviterID):
                event = await actions.declineAndBlock(roomID, inviterID)
                    ? .succeeded(.declineAndBlock) : .failed(.declineAndBlock)
            }
            self?.send(event)
        }
    }
}

/// Element X's invite screen on Atum's Kit: who is asking, the room, a warm
/// note when the inviter is someone else's assistant, and three explicit
/// choices. Loading and failure each have their own state.
struct HomeInvitePreviewSheet: View {
    let design: LiveDesign
    let model: HomeInvitePreviewModel
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?
    let close: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }
    private var flow: InvitePreview { model.flow }
    private var details: InvitePreview.Details? { flow.details }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: kit.space(.s4)) {
                    header
                    stateContent
                }
                .padding(.horizontal, kit.space(.s6))
                .padding(.top, kit.space(.s6))
                .padding(.bottom, kit.space(.s8))
                .frame(maxWidth: .infinity)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { actionBar }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(design.text(AppCardCopy.done), action: close)
                        .disabled(flowIsActing)
                        .accessibilityIdentifier("home.invite.close")
                }
            }
        }
        .atumDesign(visual: atum)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(flowIsActing)
        .task { model.start() }
        .accessibilityIdentifier("home.invite.sheet")
    }

    private var flowIsActing: Bool {
        if case .acting = flow.phase { return true }
        return false
    }

    // MARK: Header

    private var title: String {
        details?.roomName ?? seed.name
    }

    private var seed: HomeInvitePreviewSeed { model.seed }

    private var header: some View {
        VStack(spacing: kit.space(.s2)) {
            avatar
                .accessibilityHidden(true)
            Text(verbatim: title)
                .font(.title2.weight(.semibold))
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .multilineTextAlignment(.center)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 4 : 2)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("home.invite.title")
            if let details {
                inviterLine(details)
            }
        }
    }

    @ViewBuilder private var avatar: some View {
        let isAssistant = details?.attribution == .assistant
        if let details, let uri = details.inviterAvatarURL ?? details.roomAvatarURL {
            AtumSourcedAvatar(kind: isAssistant ? .assistant : .person,
                              name: details.inviterName ?? title,
                              placeholder: .neutral, size: 88,
                              source: AtumAvatarSource(matrixURI: uri, avatar: nil, sha256: nil, declared: []),
                              identity: details.inviterID ?? details.roomID,
                              pixelSide: AtumAvatar.thumbnailPixelSide(for: 88),
                              loadMatrixThumbnail: loadMatrixThumbnail)
        } else {
            AtumSourcedAvatar(kind: isAssistant ? .assistant : .person, name: seed.name,
                              placeholder: seed.hasAvatarSource ? .neutral : .monogram, size: 88,
                              source: seed.avatarSource, identity: seed.roomID,
                              pixelSide: AtumAvatar.thumbnailPixelSide(for: 88),
                              loadMatrixThumbnail: loadMatrixThumbnail)
        }
    }

    @ViewBuilder private func inviterLine(_ details: InvitePreview.Details) -> some View {
        VStack(spacing: kit.space(.s1)) {
            Text(verbatim: invitedText(details))
                .font(.body)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("home.invite.inviter")
            if let inviterID = details.inviterID, !inviterID.isEmpty {
                Text(verbatim: inviterID)
                    .font(.footnote.monospaced())
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("home.invite.handle")
            }
            if details.attribution == .assistant {
                assistantBadge
                    .padding(.top, kit.space(.s2))
            }
        }
    }

    private func invitedText(_ details: InvitePreview.Details) -> String {
        guard let name = details.inviterName, !name.isEmpty else { return text(.invitedUnknown) }
        return text(details.isDirect ? .invitedDirect : .invitedGroup, argument: name)
    }

    /// A warm, quiet note, not a warning: someone's assistant reaching out.
    private var assistantBadge: some View {
        VStack(spacing: kit.space(.s2)) {
            Label(design.text("shared.matrix-alias-copy.copy.assistant"), image: atum.symbol(.sparkles))
                .font(.footnote.weight(.semibold))
                .foregroundStyle(atum.color(.actionStrong, scheme: scheme))
                .padding(.horizontal, kit.space(.s3))
                .padding(.vertical, kit.space(.s1))
                .background(atum.kitColor(.fillQuiet, scheme: scheme), in: Capsule())
                .accessibilityIdentifier("home.invite.assistantBadge")
            Text(verbatim: text(.assistantAttribution))
                .font(.subheadline)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                .multilineTextAlignment(.center)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Loading, failure

    @ViewBuilder private var stateContent: some View {
        switch flow.phase {
        case .loading:
            AtomWait()
                .frame(width: 24, height: 24)
                .foregroundStyle(atum.color(.muted, scheme: scheme))
                .padding(.top, kit.space(.s4))
                .accessibilityLabel(design.text("desktop.common.loading"))
                .accessibilityIdentifier("home.invite.loading")
        case let .failedToLoad(failure):
            failureCard(failure)
        case let .actionFailed(action):
            Text(verbatim: text(.actionFailed))
                .font(.subheadline)
                .foregroundStyle(atum.color(.danger, scheme: scheme))
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("home.invite.actionFailed.\(Self.identifier(action))")
        case .ready, .acting, .finished:
            EmptyView()
        }
    }

    private func failureCard(_ failure: InvitePreview.LoadFailure) -> some View {
        VStack(spacing: kit.space(.s3)) {
            Image(atum.symbol(.alertCircle))
                .font(.title2.weight(.light))
                .foregroundStyle(atum.color(.muted, scheme: scheme))
                .accessibilityHidden(true)
            Text(verbatim: text(failure == .noLongerInvited ? .noLongerInvited : .loadFailed))
                .font(.subheadline)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                .multilineTextAlignment(.center)
            if failure == .unavailable {
                Button(design.text("desktop.common.retry"), action: model.retry)
                    .buttonStyle(.atumSecondary)
                    .accessibilityIdentifier("home.invite.retry")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(kit.space(.s4))
        .background(atum.color(.cell, scheme: scheme),
                    in: RoundedRectangle(cornerRadius: kit.phoneRadius(.lg), style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.invite.failed")
    }

    // MARK: Actions

    private var actionBar: some View {
        VStack(spacing: kit.space(.s2)) {
            actionButton(.accept, label: design.text("desktop.atum.discover.accept"), style: .atumPrimary,
                         enabled: flow.canAccept)
            actionButton(.decline, label: design.text("desktop.atum.discover.decline"), style: .atumSecondary,
                         enabled: flow.canDecline)
            if details?.canBlockInviter == true {
                actionButton(.declineAndBlock, label: text(.declineAndBlock), style: .atumDanger,
                             enabled: flow.canDeclineAndBlock)
                Text(design.text(ChatCopyKey.blockPersonBody.rawValue))
                    .font(.footnote)
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, kit.space(.s6))
        .padding(.top, kit.space(.s3))
        .padding(.bottom, kit.space(.s4))
        .background(atum.color(.ground, scheme: scheme))
    }

    private func actionButton(_ action: InvitePreview.Action, label: String,
                              style: AtumKitButtonStyle, enabled: Bool) -> some View {
        Button { model.request(action) } label: {
            ZStack {
                Text(verbatim: label)
                    .opacity(flow.phase == .acting(action) ? 0 : 1)
                if flow.phase == .acting(action) {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(style)
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityIdentifier("home.invite.\(Self.identifier(action))")
    }

    private static func identifier(_ action: InvitePreview.Action) -> String {
        switch action {
        case .accept: "accept"
        case .decline: "decline"
        case .declineAndBlock: "declineAndBlock"
        }
    }

    private func text(_ key: RequestsInboxPendingCopy.Key, argument: String? = nil) -> String {
        RequestsInboxCopy.text(key, design: design, argument: argument)
    }
}

/// Export first, then the phone's five-locale PENDING-COPY.
@MainActor
enum RequestsInboxCopy {
    static func text(_ key: RequestsInboxPendingCopy.Key, design: LiveDesign, argument: String? = nil) -> String {
        if design.copy.contains(key.exportKey) {
            return design.text(key.exportKey, arguments: argument.map { [.text($0)] } ?? [])
        }
        return RequestsInboxPendingCopy.text(key, locale: design.locale, argument: argument)
    }
}
