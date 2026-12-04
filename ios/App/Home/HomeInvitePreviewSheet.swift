import AtumChat
import AtumDesign
import Observation
import SwiftUI

/// The session adapter's invite operations for the preview. Accept is the
/// only path to a join, and it runs only from the sheet's Accept button.
struct HomeInvitePreviewActions {
    var load: (String) async -> InvitePreview.LoadResult
    /// Join, wait for the joined room, and route to the chat.
    var accept: (String) async -> Bool
    /// Matrix leave.
    var decline: (String) async -> Bool
    /// Verify and add the inviter to `m.ignored_user_list`, notify `onBlocked`,
    /// then leave.
    var declineAndBlock: (_ roomID: String, _ inviterID: String,
                          _ onBlocked: @escaping @MainActor (String) -> Void) async -> Bool
}

/// Lean view model driving `HomeInvitePreviewSheet` with direct async methods.
/// Loading and failure are distinct phases: opening the preview only loads,
/// never joins, and a failed action keeps the sheet open with Retry.
@MainActor
@Observable
final class HomeInvitePreviewModel: Identifiable {
    let row: HomeRow
    private(set) var phase: InvitePreview.Phase = .loading
    private(set) var details: InvitePreview.Details?
    @ObservationIgnored private let actions: HomeInvitePreviewActions
    @ObservationIgnored var onDismiss: () -> Void = {}
    @ObservationIgnored var onBlocked: @MainActor (String) -> Void = { _ in }
    @ObservationIgnored var onActionFailed: () -> Void = {}
    @ObservationIgnored private var loadedOnce = false

    nonisolated let id = UUID()
    nonisolated let roomID: String

    init(row: HomeRow, actions: HomeInvitePreviewActions) {
        self.row = row
        self.actions = actions
        roomID = row.roomID
    }

    var isActing: Bool {
        if case .acting = phase { return true }
        return false
    }

    /// Accept needs a loaded preview so the person sees who invited them first.
    var canAccept: Bool { isActionable && details != nil }
    /// Decline stays safe even after a failed read.
    var canDecline: Bool {
        if case .failedToLoad(.unavailable) = phase { return true }
        return isActionable
    }
    var canDeclineAndBlock: Bool {
        isActionable && details?.canBlockInviter == true && !(details?.inviterID ?? "").isEmpty
    }

    private var isActionable: Bool {
        switch phase {
        case .ready, .actionFailed: true
        case .loading, .failedToLoad, .acting, .finished: false
        }
    }

    /// Reads the invitation once on sheet appear. Opening never joins.
    func loadIfNeeded() async {
        guard !loadedOnce else { return }
        loadedOnce = true
        await load()
    }

    /// Retries a failed load.
    func retryLoad() async {
        guard case .failedToLoad(.unavailable) = phase else { return }
        phase = .loading
        await load()
    }

    private func load() async {
        let result = await actions.load(roomID)
        guard phase == .loading else { return }
        switch result {
        case let .success(value) where value.roomID == roomID:
            details = value
            phase = .ready
        case .success:
            phase = .failedToLoad(.unavailable)
        case let .failure(failure):
            phase = .failedToLoad(failure)
        }
    }

    func accept() async {
        guard canAccept else { return }
        await perform(.accept) { await actions.accept(roomID) }
    }

    func decline() async {
        guard canDecline else { return }
        await perform(.decline) { await actions.decline(roomID) }
    }

    func declineAndBlock() async {
        guard canDeclineAndBlock, let inviterID = details?.inviterID else { return }
        await perform(.declineAndBlock) { [onBlocked] in
            await actions.declineAndBlock(roomID, inviterID, onBlocked)
        }
    }

    private func perform(_ action: InvitePreview.Action, work: () async -> Bool) async {
        phase = .acting(action)
        if await work() {
            phase = .finished
            onDismiss()
        } else {
            phase = .actionFailed(action)
            onActionFailed()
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
    private var details: InvitePreview.Details? { model.details }
    private var row: HomeRow { model.row }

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
            // On the scroll view itself: an identifier after `safeAreaInset`
            // would overwrite the action bar buttons' identifiers on hosted CI.
            .accessibilityIdentifier("home.invite.sheet")
            .safeAreaInset(edge: .bottom, spacing: 0) { actionBar }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(design.text(AppCardCopy.done), action: close)
                        .disabled(model.isActing)
                        .accessibilityIdentifier("home.invite.close")
                }
            }
        }
        .atumDesign(visual: atum)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(model.isActing)
        .task { await model.loadIfNeeded() }
    }

    // MARK: Header

    private var title: String {
        details?.roomName ?? row.name
    }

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
            AtumSourcedAvatar(kind: isAssistant ? .assistant : .person, name: row.name,
                              placeholder: row.hasAvatarSource ? .neutral : .monogram, size: 88,
                              source: row.avatarSource, identity: row.roomID,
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
            Text(verbatim: text(.assistantAttribution))
                .font(.subheadline)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
                .multilineTextAlignment(.center)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("home.invite.assistantBadge")
    }

    // MARK: Loading, failure

    @ViewBuilder private var stateContent: some View {
        switch model.phase {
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
                Button(design.text("desktop.common.retry")) {
                    Task { await model.retryLoad() }
                }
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
                         enabled: model.canAccept) { await model.accept() }
            actionButton(.decline, label: design.text("desktop.atum.discover.decline"), style: .atumSecondary,
                         enabled: model.canDecline) { await model.decline() }
            if details?.canBlockInviter == true && !(details?.inviterID ?? "").isEmpty {
                actionButton(.declineAndBlock, label: text(.declineAndBlock), style: .atumDanger,
                             enabled: model.canDeclineAndBlock) { await model.declineAndBlock() }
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
                              style: AtumKitButtonStyle, enabled: Bool,
                              perform: @escaping () async -> Void) -> some View {
        Button { Task { await perform() } } label: {
            ZStack {
                Text(verbatim: label)
                    .opacity(model.phase == .acting(action) ? 0 : 1)
                if model.phase == .acting(action) {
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
