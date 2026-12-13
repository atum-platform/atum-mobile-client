import AtumChat
import AtumNativeAPI
import SwiftUI

/// A pushed Work thread. It names its Mac and thread only; every message, work-log
/// item and request is read live from `MobileWorkStore.detail` and never copied.
struct WorkThreadRoute: Hashable {
    let hostID: NativeID
    let threadID: String
    /// The Mac's display name, for notices (host metadata, not thread content).
    let hostName: String
}

/// One Work thread: status banners, earlier history, messages, kind-only work-log cards,
/// inline approvals and questions, and the non-steering reply composer.
///
/// D-3: the reply draft and question answer drafts are the only local state. They are
/// wiped the moment the phone goes offline or to the background, the thread or Mac
/// changes, or the detail drops its content (offline, denied, withdrawn, replaced,
/// unavailable), and when a D-3 wipe resets a failed reply.
struct WorkThreadDetailView: View {
    typealias P = MobileWorkPresentation

    let design: LiveDesign
    let store: MobileWorkStore
    let route: WorkThreadRoute

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var scheme
    @State private var replyText = ""
    /// Request ID → question ID → draft.
    @State private var answerDrafts: [String: [String: P.AnswerDraft]] = [:]
    @State private var allowTarget: WorkApprovalConfirmation?
    @State private var denyTarget: WorkApprovalConfirmation?
    @FocusState private var composerFocused: Bool

    private var kit: AtumKit { design.kit }
    private var copy: WorkCopyResolver { WorkCopyResolver(design: design) }

    /// The store's detail, only while it belongs to this route.
    private var detail: MobileWorkDetailSnapshot? {
        let snapshot = store.detail
        guard snapshot.hostID == route.hostID, snapshot.threadID == route.threadID else { return nil }
        return snapshot
    }

    private var phase: P.DetailPhase {
        if store.isOffline { return .offline }
        return detail.map { WorkProjection.detail($0.state) } ?? WorkProjection.detail(store.detail.state)
    }

    private var draftContext: P.DraftContext {
        P.DraftContext(isOffline: store.isOffline, inBackground: scenePhase == .background,
                       hostID: store.detail.hostID?.rawValue, threadID: store.detail.threadID,
                       detail: WorkProjection.detail(store.detail.state))
    }

    private var routeTarget: MobileWorkThreadTarget {
        MobileWorkThreadTarget(hostID: route.hostID, threadID: route.threadID)
    }

    private var replyPhase: P.ReplyPhase {
        guard store.replyOutcomeTarget == routeTarget else { return .idle }
        return WorkProjection.reply(store.replyOutcome)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: kit.space(.s3)) {
                    header
                    banners
                    if let detail {
                        if detail.historyCursor != nil, phase == .live {
                            Button(copy.pending(.detailOlderHistoryButton)) {
                                Task { await store.loadOlderHistory() }
                            }
                            .buttonStyle(AtumKitButtonStyle(kind: .secondary, height: .regular))
                            .frame(maxWidth: .infinity)
                            .accessibilityIdentifier(P.AccessibilityID.detailOlder)
                        }
                        ForEach(detail.items) { item in
                            itemView(item)
                                .id(item.id)
                                .accessibilityIdentifier(P.AccessibilityID.item(item.id))
                        }
                    }
                    if phase == .loading || (detail == nil && phase == .idle) {
                        HStack(spacing: kit.space(.s2)) {
                            ProgressView()
                            Text(copy.pinned(.loading))
                                .font(kit.font(.callout))
                                .foregroundStyle(kit.color(.ink2, scheme: scheme))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, kit.space(.s8))
                    }
                }
                .padding(.horizontal, kit.space(.s4))
                .padding(.vertical, kit.space(.s3))
            }
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom)
            .onChange(of: detail?.items.last?.id) { _, last in
                guard let last, !composerFocused else { return }
                withMotion(.standard) { proxy.scrollTo(last, anchor: .bottom) }
            }
        }
        .background(kit.color(.ground, scheme: scheme))
        .safeAreaInset(edge: .bottom, spacing: 0) { composer }
        .phoneScreenName(detail?.thread.map { title($0) } ?? copy.pinned(.work))
        .refreshable { await reopen() }
        .accessibilityIdentifier(P.AccessibilityID.detail)
        .task(id: route) { await reopen() }
        .onDisappear {
            if store.detail.hostID == route.hostID, store.detail.threadID == route.threadID {
                store.closeThread()
            }
            clearDrafts()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active, store.detail.threadID == nil || P.detailReloads(phase) {
                Task { await reopen() }
            }
        }
        .onChange(of: store.detail.state) { _, newState in
            if P.detailReloads(WorkProjection.detail(newState)), scenePhase == .active, !store.isOffline {
                Task { await reopen() }
            }
        }
        .onChange(of: draftContext) { old, new in
            if P.mustClearDrafts(from: old, to: new) { clearDrafts() }
        }
        .onChange(of: store.replyOutcome) { old, new in
            guard store.replyOutcomeTarget == routeTarget || new == .idle else { return }
            switch new {
            case let .failed(_, preservedText):
                if store.replyOutcomeTarget == routeTarget,
                   detail != nil, phase == .live, !store.isOffline, scenePhase == .active {
                    replyText = preservedText
                }
            case .started, .queued:
                if store.replyOutcomeTarget == routeTarget {
                    replyText = ""
                }
            case .idle:
                if P.replyWipeClearsDraft(previous: WorkProjection.reply(old), current: .idle) { replyText = "" }
            default:
                break
            }
        }
        .atumSheet(item: $allowTarget) { target in
            if let item = request(target.requestID) {
                let approvalPhase = WorkProjection.approval(for: item, outcome: store.approvalOutcomes[item.id])
                let canConfirm = store.doorGranted.decide && !store.isOffline && approvalPhase.allowsRetry
                    && item.status == .pending
                WorkApprovalConfirmSheet(design: design, item: item, canConfirm: canConfirm, onConfirm: {
                    allowTarget = nil
                    decide(item, .allowOnce)
                }, onCancel: { allowTarget = nil })
                .atumDesign(design)
            }
        }
        .confirmationDialog(copy.pending(.approvalDenyConfirmTitle),
                            isPresented: Binding(get: { denyTarget != nil }, set: { if !$0 { denyTarget = nil } }),
                            titleVisibility: .visible, presenting: denyTarget) { target in
            Button(copy.pending(.approvalDenyAction), role: .destructive) {
                denyTarget = nil
                if let item = request(target.requestID) { decide(item, .deny) }
            }
            Button(copy.pinned(.cancel), role: .cancel) { denyTarget = nil }
        } message: { _ in
            Text(copy.pending(.approvalDenyConfirmBody))
        }
        .onChange(of: detail == nil) { _, gone in
            if gone { allowTarget = nil; denyTarget = nil }
        }
    }

    // MARK: Header & banners

    @ViewBuilder private var header: some View {
        if let thread = detail?.thread {
            let status = P.status(WorkProjection.rowState(thread.state),
                                  pendingKind: thread.pending.map { WorkProjection.requestKind($0.kind) })
            VStack(alignment: .leading, spacing: kit.space(.s2)) {
                Text(verbatim: title(thread))
                    .font(kit.font(.title))
                    .foregroundStyle(kit.color(.ink, scheme: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: [copy(P.project(thread.project)) ?? thread.project, thread.branch]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(kit.font(.callout))
                    .foregroundStyle(kit.color(.ink2, scheme: scheme))
                FlowChips(spacing: kit.space(.s2)) {
                    WorkStatusChip(design: design, text: copy(status.text), tone: status.tone)
                    WorkStatusChip(design: design, text: copy.pending(.executionBadgeOnMac, .text(route.hostName)),
                                   tone: .neutral)
                    if phase == .live {
                        WorkStatusChip(design: design, text: copy.pending(.detailLiveStatus), tone: .success)
                    }
                }
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    let parts = [
                        copy(P.lastUpdated(thread.updatedAt, now: context.date, language: copy.language)),
                        copy(P.steps(thread.steps)),
                        copy(P.workedFor(milliseconds: thread.elapsedMs, language: copy.language)),
                        copy(thread.diff.flatMap { P.diff(files: $0.files, additions: $0.additions,
                                                          deletions: $0.deletions) }),
                    ].compactMap { $0 }
                    Text(verbatim: parts.joined(separator: " · "))
                        .font(kit.font(.caption))
                        .foregroundStyle(kit.color(.ink3, scheme: scheme))
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder private var banners: some View {
        if let banner = P.detailBanner(phase, phoneOffline: store.isOffline, host: route.hostName) {
            WorkNoticeView(design: design, notice: banner, identifier: P.AccessibilityID.detailBanner)
        }
        if phase == .live {
            if let readOnly = P.readOnlyBanner(replyGranted: store.doorGranted.reply,
                                               decideGranted: store.doorGranted.decide) {
                WorkNoticeView(design: design, notice: readOnly, identifier: P.AccessibilityID.detailBanner + ".readOnly")
            }
            if detail?.partial == true {
                WorkNoticeView(design: design, notice: P.Notice(.pending(.detailPartialHistoryNotice)),
                               identifier: P.AccessibilityID.detailBanner + ".partial")
            }
        }
    }

    // MARK: Items

    @ViewBuilder private func itemView(_ item: MobileWorkItem) -> some View {
        switch item {
        case let .message(message):
            WorkMessageBubble(design: design, message: message)
        case let .work(activity):
            WorkLogCard(design: design, activity: activity)
        case let .request(request):
            switch request.kind {
            case .approval:
                WorkApprovalCard(design: design, item: request,
                                 phase: WorkProjection.approval(for: request,
                                                                outcome: store.approvalOutcomes[request.id]),
                                 decideGranted: store.doorGranted.decide, online: !store.isOffline,
                                 onAllow: {
                                     allowTarget = WorkApprovalConfirmation(requestID: request.id,
                                                                            decision: .allowOnce)
                                 },
                                 onDeny: {
                                     denyTarget = WorkApprovalConfirmation(requestID: request.id, decision: .deny)
                                 })
            case .question:
                WorkQuestionCard(design: design, item: request,
                                 phase: WorkProjection.question(for: request,
                                                                outcome: store.questionOutcomes[request.id]),
                                 online: !store.isOffline,
                                 drafts: Binding(get: { answerDrafts[request.id] ?? [:] },
                                                 set: { answerDrafts[request.id] = $0 }),
                                 onSubmit: { answers in submit(request, answers) })
            }
        }
    }

    // MARK: Composer

    @ViewBuilder private var composer: some View {
        if detail != nil, phase == .live || phase == .refreshing, store.doorGranted.reply {
            let canSend = P.canSendReply(text: replyText, phase: replyPhase, replyGranted: store.doorGranted.reply,
                                         online: !store.isOffline, detailLive: phase == .live,
                                         maxUTF8Bytes: MobileWorkContract.replyTextMaxUTF8Bytes)
            VStack(alignment: .leading, spacing: kit.space(.s2)) {
                if let notice = P.replyNotice(replyPhase) {
                    WorkNoticeView(design: design, notice: notice, identifier: P.AccessibilityID.composerStatus)
                }
                HStack(alignment: .bottom, spacing: kit.space(.s2)) {
                    TextField(copy.pending(.replyPlaceholder), text: $replyText, axis: .vertical)
                        .lineLimit(1...6)
                        .font(kit.font(.chat))
                        .focused($composerFocused)
                        .disabled(replyPhase == .sending)
                        .padding(.horizontal, kit.space(.s3))
                        .padding(.vertical, kit.space(.s2))
                        .background(kit.color(.fillQuiet, scheme: scheme),
                                    in: RoundedRectangle(cornerRadius: kit.radius(.xl), style: .continuous))
                        .accessibilityIdentifier(P.AccessibilityID.composerField)
                    Button(copy.pinned(.send)) { send() }
                        .buttonStyle(AtumKitButtonStyle(kind: .primary, height: .regular))
                        .disabled(!canSend)
                        .accessibilityLabel(copy.pending(.replySendAccessibilityLabel))
                        .accessibilityIdentifier(P.AccessibilityID.composerSend)
                }
            }
            .padding(.horizontal, kit.space(.s4))
            .padding(.vertical, kit.space(.s2))
            .background(.bar)
        }
    }

    // MARK: Actions

    private func title(_ thread: MobileWorkThreadRow) -> String {
        copy(P.title(thread.title)) ?? thread.title
    }

    private func request(_ id: String) -> MobileWorkRequestItem? {
        for item in detail?.items ?? [] {
            if case let .request(request) = item, request.id == id { return request }
        }
        return nil
    }

    private func reopen() async {
        guard !store.isOffline else { return }
        await store.openThread(hostID: route.hostID, threadID: route.threadID)
        if store.detail.hostID == route.hostID, store.detail.threadID == route.threadID,
           store.detail.state == .live {
            store.startEventPolling()
        }
    }

    private func decide(_ item: MobileWorkRequestItem, _ decision: MobileWorkDecision) {
        let reason = copy.pending(.approvalPresencePromptReason)
        Task {
            await store.decideApproval(hostID: route.hostID, threadID: route.threadID, requestItem: item,
                                       decision: decision, userPresenceReason: reason)
        }
    }

    private func submit(_ item: MobileWorkRequestItem, _ answers: [String: P.ValidAnswer]) {
        let values = answers.mapValues(WorkProjection.answerValue)
        let order = item.questions?.map(\.id).filter { values[$0] != nil }
        Task {
            await store.submitAnswer(hostID: route.hostID, threadID: route.threadID, requestItem: item,
                                     answers: values, keyOrder: order)
        }
    }

    private func send() {
        let text = replyText
        Task { await store.sendReply(hostID: route.hostID, threadID: route.threadID, text: text) }
    }

    private func clearDrafts() {
        replyText = ""
        answerDrafts = [:]
        allowTarget = nil
        denyTarget = nil
    }
}

// MARK: - Items

/// A message: the owner's on the right in the own-bubble colour, the assistant's on
/// the left on the surface. The role is spoken, not shown.
struct WorkMessageBubble: View {
    typealias P = MobileWorkPresentation

    let design: LiveDesign
    let message: MobileWorkMessageItem

    @Environment(\.colorScheme) private var scheme
    private var kit: AtumKit { design.kit }

    var body: some View {
        let own = message.role == .owner
        let copy = WorkCopyResolver(design: design)
        HStack(spacing: 0) {
            if own { Spacer(minLength: kit.space(.s12)) }
            Text(verbatim: message.text)
                .font(kit.font(.chat))
                .foregroundStyle(kit.color(own ? .onBubbleOwn : .ink, scheme: scheme))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, kit.space(.s3))
                .padding(.vertical, kit.space(.s2))
                .background(kit.color(own ? .bubbleOwn : .surface, scheme: scheme),
                            in: RoundedRectangle(cornerRadius: kit.radius(.xl), style: .continuous))
            if !own { Spacer(minLength: kit.space(.s12)) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(copy(P.role(owner: own)) + ", " + message.text)
    }
}

/// A kind-only work-log card: the kind's line (running or done), a spinner while
/// running, Done or Failed after. It shows nothing the model does not carry.
struct WorkLogCard: View {
    typealias P = MobileWorkPresentation

    let design: LiveDesign
    let activity: MobileWorkActivityItem

    @Environment(\.colorScheme) private var scheme
    private var kit: AtumKit { design.kit }

    private var glyph: AtumGlyph {
        switch activity.kind {
        case .command: return .monitor
        case .fileChange: return .pencil
        case .fileRead: return .fileText
        case .search: return .search
        case .tool: return .settings
        case .plan: return .history
        case .subagent: return .users
        case .other: return .sparkles
        }
    }

    var body: some View {
        let copy = WorkCopyResolver(design: design)
        let status = WorkProjection.workStatus(activity.status)
        HStack(spacing: kit.space(.s3)) {
            Image(design.symbol(glyph.rawValue))
                .font(kit.font(.callout))
                .foregroundStyle(kit.color(.ink2, scheme: scheme))
                .accessibilityHidden(true)
            Text(copy(P.workItem(WorkProjection.workKind(activity.kind), status: status)))
                .font(kit.font(.callout))
                .foregroundStyle(kit.color(.ink, scheme: scheme))
                .frame(maxWidth: .infinity, alignment: .leading)
            if status == .running {
                ProgressView().controlSize(.small)
            } else if let badge = P.workItemBadge(status) {
                WorkStatusChip(design: design, text: copy(badge.text), tone: badge.tone)
            }
        }
        .padding(.horizontal, kit.space(.s3))
        .padding(.vertical, kit.space(.s2))
        .background(kit.color(.fillQuiet, scheme: scheme),
                    in: RoundedRectangle(cornerRadius: kit.radius(.lg), style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// Chips that wrap onto new lines at large Dynamic Type sizes.
struct FlowChips: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0, x + size.width > width {
                y += line + spacing
                x = 0
                line = 0
            }
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, width), height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += line + spacing
                x = bounds.minX
                line = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}
