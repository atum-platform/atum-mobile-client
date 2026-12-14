import AtumChat
import AtumNativeAPI
import SwiftUI

// One Team Space › Work thread on iPhone (Mobile `M1b`, plan §13/§14): read, Reply and Deny.
//
// Deliberately absent (M1 scope): diff text (counts only, "Full code diffs are available on
// Desktop…"), Stop, host/spend management, and Allow once / Answer — a pending approval
// offers Deny (when entitled) beside "Review on host"; a question is answered on the host.
// Everything rendered is the store's memory-only view: it clears on background, on the
// 90-second per-view age, and on any access change.

struct CompanyWorkThreadDetailView: View {
    let design: LiveDesign
    @ObservedObject var store: CompanyWorkStore
    let companyID: NativeID
    let threadID: String
    let roster: CompanyWorkRosterLookup

    /// A Deny the person has opened but not yet confirmed, bound to the request, the thread,
    /// the store generation and the rendered view it was asked from.
    private struct DenyConfirmation: Identifiable, Equatable {
        let threadID: String
        let requestID: String
        let generation: UInt64
        let view: String
        var id: String { requestID }
    }

    @State private var pendingDeny: DenyConfirmation?
    @State private var denying: Set<String> = []
    @State private var staleDeny = false
    @State private var viewExpired = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    private var copy: CompanyWorkCopyResolver { CompanyWorkCopyResolver(design: design) }
    private var kit: AtumKit { design.kit }

    /// The rendered detail, only when it is this thread's.
    private var detail: CompanyWorkThreadDetailResponse? {
        guard store.activeCompanyID == companyID, store.activeThreadID == threadID,
              let detail = store.threadDetail, detail.row.id == threadID else {
            return nil
        }
        return detail
    }

    private var viewerMemberRef: String? { store.activeAssertion?.claims.sub }

    private var canReplyOrDeny: Bool {
        store.summary?.callerAuthority?.canReplyOrDeny == true &&
        store.activeAssertion?.claims.authority.canReplyOrDeny == true
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: kit.space(.s3)) {
                stateContent
            }
            .padding(.horizontal, kit.space(.s4))
            .padding(.vertical, kit.space(.s3))
        }
        .refreshable { await load() }
        .safeAreaInset(edge: .bottom) { composer }
        .atumDesign(design)
        .navigationTitle(Text(verbatim: detail.map { $0.row.title.isEmpty ? $0.row.project : $0.row.title }
                              ?? (store.entryState == .hidden ? "" : copy.text(.navTitle))))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: threadID) { await load() }
        .onChange(of: scenePhase) { _, phase in
            // The pushed destination may be the only visible scene observer.
            if phase == .background, store.activeCompanyID == companyID, store.entryState != .hidden {
                store.handleDidEnterBackground()
            }
        }
        .onChange(of: store.generation) { _, _ in
            viewExpired = store.lastWipeReason == .viewExpired
            pendingDeny = nil
            denying.removeAll()
            if store.activeCompanyID != companyID || store.entryState != .hostListed || store.summary == nil {
                dismiss()
            }
        }
        .confirmationDialog(copy.text(.requestDenyConfirmTitle),
                            isPresented: Binding(get: { pendingDeny != nil }, set: { if !$0 { pendingDeny = nil } }),
                            titleVisibility: .visible,
                            presenting: pendingDeny) { confirmation in
            Button(role: .destructive) {
                confirmDeny(confirmation)
            } label: {
                Text(verbatim: copy.text(.requestDenyConfirmAction))
            }
            .accessibilityIdentifier("company.work.request.deny.confirm")
            Button(role: .cancel) {
                pendingDeny = nil
            } label: {
                Text(verbatim: copy.text(.cancelAction))
            }
        } message: { _ in
            Text(verbatim: copy.text(.requestDenyConfirmBody))
        }
        .accessibilityIdentifier("company.work.detail")
    }

    // MARK: §14 Thread detail states

    @ViewBuilder private var stateContent: some View {
        if store.entryState == .hidden || store.activeCompanyID != companyID {
            EmptyView()
        } else if viewExpired, detail == nil {
            CompanyWorkExpiredRow(copy: copy) { await load() }
        } else {
            switch store.threadDetailState {
            case .withdrawn:
                AtumNotice(glyph: .eyeOff, title: copy.text(.threadDetailWithdrawnTitle),
                           message: copy.text(.threadDetailWithdrawnBody))
                    .accessibilityIdentifier("company.work.detail.withdrawn")
            case .offline:
                AtumNotice(glyph: .cloudOff, title: copy.text(.threadDetailOfflineTitle),
                           message: copy.text(.threadDetailOfflineBody), tone: .warning)
                    .accessibilityIdentifier("company.work.detail.offline")
            case .unavailable:
                AtumNotice(glyph: .alertCircle, title: copy.text(.threadDetailUnavailableTitle),
                           message: copy.text(.threadDetailUnavailableBody), tone: .danger) {
                    Button {
                        Task { await load() }
                    } label: {
                        Text(verbatim: copy.text(.retryAction))
                    }
                    .buttonStyle(.atumSecondary)
                    .accessibilityIdentifier("company.work.detail.unavailable.retry")
                }
                .accessibilityIdentifier("company.work.detail.unavailable")
            case .loading, .live, .refreshing, .replaced, .partial:
                if let detail, store.threadDetailState != .loading {
                    banners
                    CompanyWorkThreadHeader(copy: copy, row: detail.row)
                    if roster == .unavailable, Self.hasTeammateActor(detail.items) {
                        AtumNotice(glyph: .info, title: copy.text(.actorRosterUnavailableHint))
                            .accessibilityIdentifier("company.work.detail.rosterUnavailable")
                    }
                    items(detail)
                } else {
                    CompanyWorkProgressRow(text: copy.text(.threadDetailLoading))
                        .accessibilityIdentifier("company.work.detail.loading")
                }
            }
        }
    }

    @ViewBuilder private var banners: some View {
        switch store.threadDetailState {
        case .refreshing:
            CompanyWorkProgressRow(text: copy.text(.threadDetailRefreshing))
                .accessibilityIdentifier("company.work.detail.refreshing")
        case .replaced:
            AtumNotice(glyph: .history, title: copy.text(.threadDetailReplacedTitle),
                       message: copy.text(.threadDetailReplacedBody))
                .accessibilityIdentifier("company.work.detail.replaced")
        case .partial:
            AtumNotice(glyph: .info, title: copy.text(.threadDetailPartialBanner))
                .accessibilityIdentifier("company.work.detail.partial")
        case .live:
            CompanyWorkFreshnessBadge(design: design, store: store, label: copy.text(.threadDetailLiveBadge))
                .font(kit.font(.caption))
                .accessibilityIdentifier("company.work.detail.live")
        default:
            EmptyView()
        }
        if staleDeny {
            AtumNotice(glyph: .alertCircle, title: copy.text(.errorActionUnavailable), tone: .warning)
                .accessibilityIdentifier("company.work.request.stale")
        }
    }

    @ViewBuilder private func items(_ detail: CompanyWorkThreadDetailResponse) -> some View {
        let generation = store.generation
        let view = detail.view
        let queuedIDs = detail.items.compactMap { item -> String? in
            if case let .queuedReply(id, _, .queued, _, _) = item { return id }
            return nil
        }
        ForEach(detail.items) { item in
            switch item {
            case let .message(id, _, role, actor, text):
                CompanyWorkMessageItem(copy: copy, role: role, attribution: attribution(actor), text: text)
                    .accessibilityIdentifier("company.work.item.message." + id)
            case let .queuedReply(id, _, state, actor, text):
                CompanyWorkQueuedReplyItem(copy: copy, state: state,
                                           position: queuedIDs.firstIndex(of: id).map { $0 + 1 },
                                           attribution: attribution(actor), text: text)
                    .accessibilityIdentifier("company.work.item.queued." + id)
            case let .work(id, _, kind, status):
                CompanyWorkWorkItem(copy: copy, kind: kind, status: status)
                    .accessibilityIdentifier("company.work.item.work." + id)
            case let .request(request):
                CompanyWorkRequestCard(
                    copy: copy, item: request,
                    state: store.requestState(for: request, viewerMemberRef: viewerMemberRef, roster: roster),
                    canDeny: canReplyOrDeny, isDenying: denying.contains(request.id)
                ) {
                    staleDeny = false
                    pendingDeny = DenyConfirmation(threadID: threadID, requestID: request.id,
                                                   generation: generation, view: view)
                }
                .accessibilityIdentifier("company.work.request." + request.id)
            }
        }
    }

    // MARK: Reply composer (§14 Reply)

    @ViewBuilder private var composer: some View {
        if let detail, store.threadDetailState != .loading {
            let generation = store.generation
            CompanyWorkComposer(copy: copy, store: store, threadID: threadID, generation: generation,
                                canReply: canReplyOrDeny, runActive: detail.activeRunId != nil) {
                await send(generation: generation)
            }
            .id(generation)
        }
    }

    // MARK: Actions

    private func load() async {
        guard !Task.isCancelled, scenePhase != .background, store.activeCompanyID == companyID,
              store.entryState == .hostListed else { return }
        viewExpired = false
        staleDeny = false
        pendingDeny = nil
        await store.loadThreadDetail(threadID: threadID)
    }

    private func send(generation: UInt64) async {
        guard store.generation == generation, detail != nil, canReplyOrDeny, scenePhase != .background else { return }
        await store.sendReply(threadID: threadID)
        guard store.generation == generation, store.replyThreadID == threadID, detail != nil else { return }
        switch store.replyState {
        case .started, .queued, .committedUnknown:
            // Show the recorded reply (or settle an unknown outcome) from the host's view.
            await store.loadThreadDetail(threadID: threadID)
        default:
            break
        }
    }

    /// Deny runs only for the request, thread, generation and rendered view it was asked
    /// from, and only while the request still offers Deny; otherwise it is dropped and the
    /// person is told to refresh.
    private func confirmDeny(_ confirmation: DenyConfirmation) {
        pendingDeny = nil
        guard scenePhase != .background, canReplyOrDeny, confirmation.generation == store.generation,
              confirmation.threadID == threadID, detail?.view == confirmation.view else {
            staleDeny = true
            return
        }
        denying.insert(confirmation.requestID)
        Task {
            await store.denyRequest(threadID: confirmation.threadID, requestID: confirmation.requestID,
                                    generation: confirmation.generation, view: confirmation.view, roster: roster)
            guard store.generation == confirmation.generation else { return }
            denying.remove(confirmation.requestID)
            if store.requestOverridesByID[confirmation.requestID] == nil {
                staleDeny = true
            }
        }
    }

    private func attribution(_ actor: CompanyWorkActorStamp?) -> CompanyWorkAttribution? {
        guard let actor else { return nil }
        if let ref = actor.ref, let viewerMemberRef, ref == viewerMemberRef {
            return CompanyWorkAttribution(name: copy.text(.actorYou), role: copy.role(actor.role), isYou: true)
        }
        let name = copy.actorName(store.resolveActor(memberRef: actor.ref, roster: roster))
        return CompanyWorkAttribution(name: copy.text(.actorSentBy, .text(name)), role: copy.role(actor.role),
                                      isYou: false)
    }

    private static func hasTeammateActor(_ items: [CompanyWorkThreadItem]) -> Bool {
        items.contains { item in
            switch item {
            case .message(_, _, .member, _, _), .queuedReply: true
            case let .request(request):
                if case .member = request.resolver { true } else { false }
            default: false
            }
        }
    }
}

// MARK: - Header

private struct CompanyWorkThreadHeader: View {
    let copy: CompanyWorkCopyResolver
    let row: CompanyWorkThreadRow
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let kit = copy.design.kit
        VStack(alignment: .leading, spacing: kit.space(.s2)) {
            Text(verbatim: row.title.isEmpty ? row.project : row.title)
                .font(kit.font(.headline))
                .foregroundStyle(kit.color(.ink, scheme: scheme))
                .accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: kit.space(.s2)) { meta }
                VStack(alignment: .leading, spacing: kit.space(.s1)) { meta }
            }
            if let diff = row.diff, diff.files > 0 {
                // Counts only on iPhone (OD-6); the diff itself is on Desktop and the host.
                Text(verbatim: copy.filesChanged(diff.files) + " · " + copy.text(.diffDesktopOnlyNotice))
                    .font(kit.font(.caption))
                    .foregroundStyle(kit.color(.ink3, scheme: scheme))
                    .accessibilityIdentifier("company.work.detail.diffSummary")
            }
            Text(verbatim: copy.text(.threadHeaderHostOriginHint))
                .font(kit.font(.caption))
                .foregroundStyle(kit.color(.ink3, scheme: scheme))
        }
        .padding(kit.space(.s4))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(kit.color(.surface, scheme: scheme),
                    in: RoundedRectangle(cornerRadius: kit.radius(.xl), style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("company.work.detail.header")
    }

    @ViewBuilder private var meta: some View {
        let kit = copy.design.kit
        CompanyWorkChip(text: copy.threadStatus(row.state), glyph: .clock, tone: .neutral)
        if row.elapsedMs > 0 {
            Text(verbatim: copy.text(.threadWorkedFor, .text(copy.duration(milliseconds: row.elapsedMs))))
                .font(kit.font(.caption))
                .foregroundStyle(kit.color(.ink2, scheme: scheme))
        }
        if let branch = row.branch {
            Text(verbatim: branch)
                .font(kit.font(.caption).monospaced())
                .foregroundStyle(kit.color(.ink3, scheme: scheme))
                .lineLimit(1)
        }
    }
}

// MARK: - Items

/// Who sent a teammate message: "You", or "Sent by %1$@" with a resolved name,
/// "Former member" or "Unknown member" (§6.6), and their company role.
struct CompanyWorkAttribution: Equatable {
    let name: String
    let role: String
    let isYou: Bool
}

private struct CompanyWorkAttributionLine: View {
    let attribution: CompanyWorkAttribution
    @Environment(\.atumKit) private var kit
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let kit {
            HStack(spacing: kit.space(.s1)) {
                Text(verbatim: attribution.name)
                Text(verbatim: "·")
                    .accessibilityHidden(true)
                Text(verbatim: attribution.role)
            }
            .font(kit.font(.caption))
            .foregroundStyle(kit.color(.ink3, scheme: scheme))
            .accessibilityElement(children: .combine)
        }
    }
}

private struct CompanyWorkMessageItem: View {
    let copy: CompanyWorkCopyResolver
    let role: CompanyWorkMessageRole
    let attribution: CompanyWorkAttribution?
    let text: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let kit = copy.design.kit
        switch role {
        case .assistant:
            Text(verbatim: text)
                .font(kit.font(.chat))
                .foregroundStyle(kit.color(.ink, scheme: scheme))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .owner, .member:
            VStack(alignment: .trailing, spacing: kit.space(.s1)) {
                if let attribution {
                    CompanyWorkAttributionLine(attribution: attribution)
                }
                Text(verbatim: text)
                    .font(kit.font(.chat))
                    .foregroundStyle(kit.color(attribution?.isYou == true ? .onBubbleOwn : .ink, scheme: scheme))
                    .textSelection(.enabled)
                    .padding(.horizontal, kit.space(.s3))
                    .padding(.vertical, kit.space(.s2))
                    .background(kit.color(attribution?.isYou == true ? .bubbleOwn : .fillQuiet, scheme: scheme),
                                in: RoundedRectangle(cornerRadius: kit.radius(.xl), style: .continuous))
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityElement(children: .combine)
        }
    }
}

private struct CompanyWorkQueuedReplyItem: View {
    let copy: CompanyWorkCopyResolver
    let state: CompanyWorkQueuedReplyState
    let position: Int?
    let attribution: CompanyWorkAttribution?
    let text: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let kit = copy.design.kit
        VStack(alignment: .trailing, spacing: kit.space(.s1)) {
            if let attribution {
                CompanyWorkAttributionLine(attribution: attribution)
            }
            Text(verbatim: text)
                .font(kit.font(.chat))
                .foregroundStyle(kit.color(state == .withdrawn ? .ink3 : .ink, scheme: scheme))
                .strikethrough(state == .withdrawn)
                .padding(.horizontal, kit.space(.s3))
                .padding(.vertical, kit.space(.s2))
                .overlay(RoundedRectangle(cornerRadius: kit.radius(.xl), style: .continuous)
                    .strokeBorder(kit.color(.line2, scheme: scheme), style: StrokeStyle(dash: [kit.space(.s1)])))
            switch state {
            case .queued:
                HStack(spacing: kit.space(.s2)) {
                    CompanyWorkChip(text: copy.text(.replyQueuedBadge), glyph: .clock, tone: .neutral)
                    if let position {
                        Text(verbatim: copy.text(.replyQueuedItemSubtitle, .number(Int64(position))))
                            .font(kit.font(.caption))
                            .foregroundStyle(kit.color(.ink2, scheme: scheme))
                    }
                }
            case .withdrawn:
                VStack(alignment: .trailing, spacing: kit.space(.s1)) {
                    CompanyWorkChip(text: copy.text(.replyStatusWithdrawnTitle), glyph: .arrowBackUp,
                                    tone: .warn)
                    Text(verbatim: copy.text(.replyStatusWithdrawnBody))
                        .font(kit.font(.caption))
                        .foregroundStyle(kit.color(.ink2, scheme: scheme))
                        .multilineTextAlignment(.trailing)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .combine)
    }
}

/// A tool step: its kind as a glyph and its status in words. No command, path or diff.
private struct CompanyWorkWorkItem: View {
    let copy: CompanyWorkCopyResolver
    let kind: CompanyWorkWorkItemKind
    let status: CompanyWorkWorkItemStatus

    var body: some View {
        let kit = copy.design.kit
        HStack(spacing: kit.space(.s2)) {
            CompanyWorkGlyph(design: copy.design, glyph: glyph, tone: tone)
            CompanyWorkChip(text: copy.workStatus(status), glyph: statusGlyph, tone: tone)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var glyph: AtumGlyph {
        switch kind {
        case .fileChange: .pencil
        case .fileRead: .fileText
        case .search: .search
        case .plan: .slidersHorizontal
        case .subagent: .users
        case .command, .tool, .other: .sparkles
        }
    }

    private var statusGlyph: AtumGlyph {
        switch status {
        case .running: .clock
        case .done: .check
        case .failed: .alertCircle
        }
    }

    private var tone: CompanyWorkTone {
        switch status {
        case .running: .neutral
        case .done: .ok
        case .failed: .danger
        }
    }
}

// MARK: - §14 Request card

/// A pending or settled request. v1 (Gate G-ACP): Deny when entitled, otherwise "Review
/// on host"; never an Allow once or an answer form.
private struct CompanyWorkRequestCard: View {
    let copy: CompanyWorkCopyResolver
    let item: CompanyWorkRequestItem
    let state: CompanyWorkRequestState
    let canDeny: Bool
    let isDenying: Bool
    let deny: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let kit = copy.design.kit
        let shape = RoundedRectangle(cornerRadius: kit.radius(.xl), style: .continuous)
        VStack(alignment: .leading, spacing: kit.space(.s3)) {
            HStack(alignment: .top, spacing: kit.space(.s3)) {
                CompanyWorkGlyph(design: copy.design, glyph: item.kind == .question ? .helpCircle : .shield,
                                 tone: isPending ? .warn : .neutral)
                VStack(alignment: .leading, spacing: kit.space(.s2)) {
                    Text(verbatim: copy.text(item.kind == .question ? .requestQuestionCardTitle : .requestCardTitle))
                        .font(kit.font(.bodyStrong))
                        .foregroundStyle(kit.color(.ink, scheme: scheme))
                        .accessibilityAddTraits(.isHeader)
                    stateBody
                }
            }
            if state == .denyAvailable, canDeny {
                Button(action: deny) {
                    Text(verbatim: copy.text(isDenying ? .requestDenyingAction : .requestDenyAction))
                }
                .buttonStyle(.atumDanger)
                .disabled(isDenying)
                .padding(.leading, AtumAskCard.textInset)
                .accessibilityIdentifier("company.work.request.deny")
            }
        }
        .padding(kit.space(.s4))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(kit.color(.surface, scheme: scheme), in: shape)
        .atumKitElevation(.one, in: shape)
        .accessibilityElement(children: .contain)
    }

    private var isPending: Bool {
        switch state {
        case .denyAvailable, .reviewOnHost, .readOnly: true
        default: false
        }
    }

    @ViewBuilder private var stateBody: some View {
        switch state {
        case .denyAvailable:
            CompanyWorkChip(text: copy.text(.requestReviewOnHostBadge), glyph: .laptop, tone: .neutral)
            note(canDeny ? .requestReviewOnHostNote : .requestReadOnlyNote)
        case .reviewOnHost:
            CompanyWorkChip(text: copy.text(.requestReviewOnHostBadge), glyph: .laptop, tone: .neutral)
            note(item.kind == .question ? .requestQuestionHostOnlyNote : .requestReviewOnHostNote)
        case .readOnly:
            CompanyWorkChip(text: copy.text(.requestReadOnlyBadge), glyph: .eye, tone: .neutral)
            note(.requestReadOnlyNote)
        case .committedUnknown:
            note(.requestOutcomeUnknownNotice)
        case .recordedDeliveryPending:
            status(copy.text(.requestStatusRecordedPending), glyph: .clock, tone: .neutral)
        case .delivered:
            status(copy.text(.requestStatusDelivered), glyph: .check, tone: .ok)
        case .deliveryFailed:
            status(copy.text(.requestStatusDeliveryFailed), glyph: .alertCircle, tone: .danger)
        case .deniedByYou:
            status(copy.text(.requestStatusDeniedByYou), glyph: .close, tone: .neutral)
        case let .resolvedByTeammate(actor):
            let name = copy.actorName(actor)
            status(copy.text(item.decision == .deny ? .requestStatusDeniedByTeammate
                                                     : .requestStatusResolvedByTeammate, .text(name)),
                   glyph: .checkCircle, tone: .neutral)
        case .resolvedAtHost:
            status(copy.text(.requestStatusResolvedAtHost), glyph: .laptop, tone: .neutral)
        case .resolverUnknown:
            status(copy.text(.requestStatusResolverUnknown), glyph: .checkCircle, tone: .neutral)
        case .expired:
            status(copy.text(.requestStatusExpired), glyph: .clock, tone: .neutral)
        case .cancelled:
            status(copy.text(.requestStatusCancelled), glyph: .close, tone: .neutral)
        }
    }

    private func note(_ key: CompanyWorkPendingCopy.Key) -> some View {
        Text(verbatim: copy.text(key))
            .font(copy.design.kit.font(.callout))
            .foregroundStyle(copy.design.kit.color(.ink2, scheme: scheme))
    }

    private func status(_ text: String, glyph: AtumGlyph, tone: CompanyWorkTone) -> some View {
        CompanyWorkChip(text: text, glyph: glyph, tone: tone)
            .accessibilityIdentifier("company.work.request.status")
    }
}

// MARK: - §14 Reply composer

/// Idle, sending, started, queued (position), withdrawn before start, queue full,
/// refused (funding, authority) and failed with the text kept. Read-only callers see the
/// read-only line and no send control.
private struct CompanyWorkComposer: View {
    let copy: CompanyWorkCopyResolver
    @ObservedObject var store: CompanyWorkStore
    let threadID: String
    let generation: UInt64
    let canReply: Bool
    let runActive: Bool
    let send: () async -> Void
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    private var draft: Binding<String> {
        Binding(get: { store.generation == generation ? store.replyDraftsByThread[threadID] ?? "" : "" },
                set: { text in
                    guard store.generation == generation, store.activeThreadID == threadID else { return }
                    store.updateReplyDraft(text, for: threadID)
                })
    }

    private var isSending: Bool { store.replyState == .sending }

    var body: some View {
        let kit = copy.design.kit
        VStack(alignment: .leading, spacing: kit.space(.s2)) {
            if canReply {
                statusLine
                HStack(alignment: .bottom, spacing: kit.space(.s2)) {
                    TextField(text: draft, prompt: Text(verbatim: copy.text(.composerPlaceholder)), axis: .vertical) {
                        Text(verbatim: copy.text(.composerPlaceholder))
                    }
                    .lineLimit(1...6)
                    .font(kit.font(.chat))
                    .focused($focused)
                    .disabled(isSending)
                    .accessibilityIdentifier("company.work.composer.field")
                    Button {
                        Task { await send() }
                    } label: {
                        Text(verbatim: copy.text(isSending ? .composerSending : .composerSendAction))
                    }
                    .buttonStyle(AtumKitButtonStyle(kind: .primary, height: .regular))
                    .disabled(isSending || draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("company.work.composer.send")
                }
                if runActive {
                    Text(verbatim: copy.text(.composerQueueHint))
                        .font(kit.font(.caption))
                        .foregroundStyle(kit.color(.ink3, scheme: scheme))
                        .accessibilityIdentifier("company.work.composer.queueHint")
                }
            } else {
                HStack(spacing: kit.space(.s2)) {
                    Image(copy.design.symbol(AtumGlyph.eye.rawValue))
                        .accessibilityHidden(true)
                    Text(verbatim: copy.text(.composerReadOnlyPlaceholder))
                }
                .font(kit.font(.callout))
                .foregroundStyle(kit.color(.ink2, scheme: scheme))
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("company.work.composer.readOnly")
            }
        }
        .padding(kit.space(.s3))
        .modifier(LiveGlass(design: copy.design, radius: kit.radius(.xl)))
        .padding(.horizontal, kit.space(.s3))
        .padding(.bottom, kit.space(.s2))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("company.work.composer")
    }

    @ViewBuilder private var statusLine: some View {
        if let line = statusText {
            Text(verbatim: line.text)
                .font(kit.font(.caption))
                .foregroundStyle(kit.color(line.tone.role, scheme: scheme))
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("company.work.composer.status." + line.id)
        }
    }

    private var kit: AtumKit { copy.design.kit }

    private var statusText: (id: String, text: String, tone: CompanyWorkTone)? {
        guard store.replyThreadID == threadID else { return nil }
        switch store.replyState {
        case .idle, .committedUnknown:
            // Unknown outcome: the send path reloads the thread, which shows the reply if it landed.
            return nil
        case .sending:
            return ("sending", copy.text(.composerSending), .neutral)
        case .started:
            return ("started", copy.text(.replyStatusStarted), .ok)
        case let .queued(position):
            return ("queued", position.map { copy.text(.replyStatusQueuedPosition, .number(Int64($0))) }
                        ?? copy.text(.replyQueuedBadge), .neutral)
        case .withdrawnBeforeStart:
            return ("withdrawn", copy.text(.replyStatusWithdrawnTitle) + " · " + copy.text(.replyStatusWithdrawnBody),
                    .warn)
        case .queueFull:
            return ("queueFull", copy.text(.replyErrorQueueFull), .warn)
        case let .refusedFunding(code):
            let key: CompanyWorkPendingCopy.Key = switch code {
            case .dailyLimit: .replyErrorDailyLimit
            case .payerStopped: .replyErrorPayerStopped
            default: .replyErrorFundingUnavailable
            }
            return ("refusedFunding", copy.text(key), .danger)
        case .refusedAuthority:
            return ("refusedAuthority", copy.text(.replyErrorAuthorityDenied), .danger)
        case let .failed(_, reason):
            let detail: String? = switch reason {
            case .offline: copy.text(.errorNetworkOffline)
            case .rateLimited: copy.text(.errorRateLimited)
            case .conflict: copy.text(.errorActionUnavailable)
            case .unavailable, .invalidReply, .signerUnavailable, .cancelled: nil
            }
            return ("failed", [copy.text(.replyErrorFailedTextKept), detail].compactMap { $0 }.joined(separator: " "),
                    .danger)
        }
    }
}
