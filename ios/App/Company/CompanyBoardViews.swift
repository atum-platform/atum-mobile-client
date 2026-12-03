import AtumChat
import AtumNativeAPI
import SwiftUI

// The company Board page on the phone (first slice, owner 2026-12-01): view the
// board and its cards, change a card's status, comment in its thread, and
// assign it to yourself. Creating and editing cards, dragging and assigning
// others are the next slice.
//
// Layout: Board is one column per status, paged sideways (a phone-width
// kanban, as Trello and Jira draw it on iOS); List is the same cards grouped
// by status (Linear's iOS list). Both open the card's details in a sheet.
// Faces inside Team Space are the app squircle (owner, Slack's look).

struct CompanyBoardPage: View {
    let design: LiveDesign
    let companyID: String
    /// The card a board link names, or the one tapped (desktop `selectedCardId`).
    @Binding var selectedCardID: String?
    let preference: CompanyBoardPreference
    let viewer: CompanyBoardViewer
    let members: [CompanyMemberRow]
    let channels: [CompanyChannelRow]
    /// The board's client; nil while the account has none (the board says unavailable).
    let client: CompanyBoardAPI?
    /// Opens a channel room with a thread on top (the card's discussion).
    let openThread: ((_ roomID: String, _ rootEventID: String) -> Void)?
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?
    /// What the platform has said the board may show; attachments stay hidden until it says so.
    var features = CompanyBoardFeatures.current

    @State private var store: CompanyBoardStore?
    @State private var storeKey: StoreKey?
    @Environment(\.scenePhase) private var scenePhase

    private struct StoreKey: Hashable {
        let companyID: String
        let client: ObjectIdentifier
    }

    /// A new filter or a change in who the viewer is in the company (member,
    /// role) reads the board again, and with it the open card.
    private struct LoadKey: Hashable {
        let store: StoreKey?
        let owner: String?
        let viewer: String?
        let manages: Bool?
    }

    private var key: StoreKey? {
        client.map { StoreKey(companyID: companyID, client: ObjectIdentifier($0)) }
    }

    private var copy: CompanyBoardCopy { CompanyBoardCopy(design: design) }

    var body: some View {
        Group {
            if let store, storeKey == key {
                CompanyBoardContent(design: design, store: store, preference: preference, viewer: viewer,
                                    members: members, selectedCardID: $selectedCardID,
                                    loadMatrixThumbnail: loadMatrixThumbnail)
            } else if client == nil {
                CompanyBoardState(design: design, title: copy.unavailable, detail: nil, retry: nil)
            } else {
                ProgressView(copy.checking)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // One store per company and client; a new account or company starts afresh.
        .task(id: LoadKey(store: key, owner: preference.ownerMemberRef, viewer: viewer.memberRef,
                          manages: viewer.manages)) {
            guard let client, let key else {
                store = nil
                storeKey = nil
                return
            }
            if storeKey != key {
                store = CompanyBoardStore(companyID: companyID, api: client)
                storeKey = key
            }
            store?.focusedCardID = selectedCardID
            await store?.load(ownerMemberRef: preference.ownerMemberRef)
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, let store else { return }
            Task { await store.load(ownerMemberRef: preference.ownerMemberRef) }
        }
        // The open card is the one linked card the store keeps and re-reads with each board read.
        .onChange(of: selectedCardID) { _, id in store?.focusedCardID = id }
        // A card the platform refused closes; its details are gone from the store.
        .onChange(of: store?.refused) { _, refused in
            if let id = selectedCardID, refused?.contains(id) == true { selectedCardID = nil }
        }
        // A linked card the list does not show is read on its own. A refusal closes the
        // link; a read that did not finish keeps it for the next board read.
        .task(id: "\(selectedCardID ?? "")|\(store?.snapshot ?? 0)") {
            guard let id = selectedCardID, let store, store.phase == .loaded, store.card(id) == nil else { return }
            if await store.refreshCard(id) == .refused, selectedCardID == id { selectedCardID = nil }
        }
        .atumSheet(item: sheetSelection) { selection in
            if let store {
                CompanyBoardCardSheet(design: design, store: store, cardID: selection.id, viewer: viewer,
                                      members: members, channels: channels, features: features,
                                      openThread: openThread,
                                      loadMatrixThumbnail: loadMatrixThumbnail,
                                      close: { selectedCardID = nil })
                    .environment(\.atumAvatarSurface, .teamSpace)
                    .atumDesign(visual: AtumVisualSystem(design: design))
            }
        }
        .environment(\.atumAvatarSurface, .teamSpace)
        .accessibilityIdentifier("company.board")
    }

    private struct Selection: Identifiable { let id: String }

    /// The details sheet shows once the card is known to this board.
    private var sheetSelection: Binding<Selection?> {
        Binding(
            get: {
                guard let id = selectedCardID, store?.card(id) != nil else { return nil }
                return Selection(id: id)
            },
            set: { selection in if selection == nil { selectedCardID = nil } })
    }
}

/// The board's states and its two views.
private struct CompanyBoardContent: View {
    let design: LiveDesign
    let store: CompanyBoardStore
    let preference: CompanyBoardPreference
    let viewer: CompanyBoardViewer
    let members: [CompanyMemberRow]
    @Binding var selectedCardID: String?
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var copy: CompanyBoardCopy { CompanyBoardCopy(design: design) }

    private var reload: () async -> Void {
        { [store, preference] in await store.load(ownerMemberRef: preference.ownerMemberRef) }
    }

    var body: some View {
        Group {
            switch store.phase {
            case .loading where store.cards.isEmpty:
                ProgressView(copy.checking)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("company.board.loading")
            case let .failed(failure) where store.cards.isEmpty:
                CompanyBoardState(design: design, title: copy.unavailable,
                                  detail: failure == .offline ? copy.checkConnection : nil,
                                  retry: { Task { await reload() } })
                    .accessibilityIdentifier("company.board.unavailable")
            default:
                if store.cards.isEmpty {
                    CompanyBoardState(design: design,
                                      title: preference.mineOn(viewer: viewer.memberRef) ? copy.emptyMine : copy.emptyBoard,
                                      detail: nil, retry: nil)
                        .refreshable { await reload() }
                        .accessibilityIdentifier("company.board.empty")
                } else if preference.view == .board {
                    CompanyBoardColumns(design: design, store: store, members: members,
                                        open: { selectedCardID = $0 }, loadMatrixThumbnail: loadMatrixThumbnail,
                                        reload: reload)
                } else {
                    CompanyBoardList(design: design, store: store, members: members,
                                     open: { selectedCardID = $0 }, loadMatrixThumbnail: loadMatrixThumbnail,
                                     reload: reload)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .top, spacing: 0) {
            if store.isStale {
                CompanyBoardNotice(design: design, text: copy.stale, action: copy.retry) { Task { await reload() } }
                    .accessibilityIdentifier("company.board.stale")
            } else if let notice = store.notice, selectedCardID.flatMap(store.card) == nil {
                // On the board while no card's details are up (a card that left the board closes them).
                CompanyBoardNotice(design: design, text: copy.notice(notice),
                                   action: copy.noticeRetries(notice) ? copy.retry : nil) {
                    Task { await store.retryPending() }
                }
                .accessibilityIdentifier("company.board.notice")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // A board past one read's page cap says so and continues on request.
            if store.hasMore && !store.cards.isEmpty {
                Button(copy.showMore) { Task { await store.loadMore() } }
                    .font(atum.kit.font(.callout).weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: atum.kit.phoneControlHeight(.regular))
                    .background(atum.kitColor(.fillQuiet, scheme: scheme))
                    .accessibilityIdentifier("company.board.more")
            }
        }
    }
}

// MARK: Board (columns)

private struct CompanyBoardColumns: View {
    let design: LiveDesign
    let store: CompanyBoardStore
    let members: [CompanyMemberRow]
    let open: (String) -> Void
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?
    let reload: () async -> Void

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var copy: CompanyBoardCopy { CompanyBoardCopy(design: design) }

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: atum.kit.space(.s3)) {
                ForEach(CompanyBoardPolicy.columns(store.cards), id: \.status) { column in
                    VStack(alignment: .leading, spacing: atum.kit.space(.s2)) {
                        CompanyBoardColumnHeader(design: design, status: column.status, count: column.cards.count)
                            .padding(.horizontal, atum.kit.space(.s1))
                        ScrollView(.vertical) {
                            LazyVStack(spacing: atum.kit.space(.s2)) {
                                ForEach(column.cards) { card in
                                    CompanyBoardTile(design: design, card: card, members: members,
                                                     busy: store.busyCardID == card.id,
                                                     loadMatrixThumbnail: loadMatrixThumbnail) { open(card.id) }
                                }
                                if column.cards.isEmpty {
                                    // An empty column still reads as a place (desktop's lane slot).
                                    RoundedRectangle(cornerRadius: atum.kit.radius(.lg), style: .continuous)
                                        .strokeBorder(atum.kitColor(.line, scheme: scheme), lineWidth: 1) // design-lint: allow hairline
                                        .frame(height: atum.kit.space(.s12) + atum.kit.space(.s4))
                                        .accessibilityHidden(true)
                                }
                            }
                            .padding(.bottom, atum.kit.space(.s6))
                        }
                        .refreshable { await reload() }
                        .scrollIndicators(.hidden)
                    }
                    .containerRelativeFrame(.horizontal) { width, _ in width * 0.86 }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("company.board.column." + column.status.rawValue)
                }
            }
            .scrollTargetLayout()
            .padding(.top, atum.kit.space(.s2))
        }
        .scrollTargetBehavior(.viewAligned)
        .contentMargins(.horizontal, atum.kit.space(.s4), for: .scrollContent)
        .scrollIndicators(.hidden)
        .accessibilityIdentifier("company.board.columns")
    }
}

private struct CompanyBoardColumnHeader: View {
    let design: LiveDesign
    let status: CompanyBoardStatus
    let count: Int

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        HStack(spacing: atum.kit.space(.s2)) {
            Text(verbatim: CompanyBoardCopy(design: design).status(status))
                .font(atum.kit.font(.headline))
                .foregroundStyle(atum.color(.ink, scheme: scheme))
            Text(verbatim: count.formatted())
                .font(atum.kit.font(.callout))
                .foregroundStyle(atum.color(.soft, scheme: scheme))
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// One card on the board: its title, then when it is due, its checklist,
/// its priority when not normal, and who owns it (desktop `BoardCard`).
private struct CompanyBoardTile: View {
    let design: LiveDesign
    let card: CompanyBoardCard
    let members: [CompanyMemberRow]
    let busy: Bool
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?
    let open: () -> Void

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: atum.kit.space(.s2)) {
                Text(verbatim: card.title)
                    .font(atum.kit.font(.body))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .multilineTextAlignment(.leading)
                    .lineLimit(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                CompanyBoardMeta(design: design, card: card, members: members,
                                 loadMatrixThumbnail: loadMatrixThumbnail)
            }
            .padding(atum.kit.space(.s3))
            .background(atum.color(.cell, scheme: scheme),
                        in: RoundedRectangle(cornerRadius: atum.kit.radius(.lg), style: .continuous))
            .overlay {
                if busy { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(atum.kit.space(.s2)) }
            }
            .contentShape(RoundedRectangle(cornerRadius: atum.kit.radius(.lg), style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: CompanyBoardSpeech.card(card, members: members, design: design)))
        .accessibilityIdentifier("company.board.card." + card.id)
    }
}

/// Due · checklist · priority, then the owners' faces.
private struct CompanyBoardMeta: View {
    let design: LiveDesign
    let card: CompanyBoardCard
    let members: [CompanyMemberRow]
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var copy: CompanyBoardCopy { CompanyBoardCopy(design: design) }

    var body: some View {
        HStack(spacing: atum.kit.space(.s3)) {
            if let due = card.due {
                let overdue = CompanyBoardPolicy.isOverdue(card, now: Date())
                Label {
                    Text(verbatim: copy.due(due))
                } icon: {
                    Image(atum.symbol(.clock))
                }
                .foregroundStyle(atum.color(overdue ? .danger : .soft, scheme: scheme))
            }
            if let checklist = card.checklist, !checklist.isEmpty {
                Label {
                    Text(verbatim: "\(checklist.filter(\.done).count)/\(checklist.count)")
                } icon: {
                    Image(atum.symbol(.checkCircle))
                }
                .foregroundStyle(atum.color(.soft, scheme: scheme))
            }
            if let priority = card.priority, priority != .normal {
                Text(verbatim: copy.priority(priority))
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
            }
            Spacer(minLength: 0)
            CompanyBoardFaces(design: design, owners: card.owners, members: members, size: 22,
                              loadMatrixThumbnail: loadMatrixThumbnail)
        }
        .font(atum.kit.font(.callout))
        .labelStyle(CompanyBoardCompactLabel(spacing: atum.kit.space(.s1)))
    }
}

private struct CompanyBoardCompactLabel: LabelStyle {
    let spacing: CGFloat
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: spacing) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}

/// Up to three owners' faces, overlapping a little; the rest as "+N".
struct CompanyBoardFaces: View {
    let design: LiveDesign
    let owners: [String]
    let members: [CompanyMemberRow]
    let size: CGFloat
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        HStack(spacing: -size / 4) {
            ForEach(owners.prefix(3), id: \.self) { ref in
                let member = members.first(where: { $0.id == ref })
                MatrixFace(kind: .person, name: member?.name ?? CompanyBoardCopy(design: design).teamMember,
                           matrixURI: member?.avatarURI, size: size, loadMatrixThumbnail: loadMatrixThumbnail)
            }
            if owners.count > 3 {
                Text(verbatim: "+\(owners.count - 3)")
                    .font(atum.kit.font(.caption))
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                    .padding(.leading, atum.kit.space(.s2))
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: List

private struct CompanyBoardList: View {
    let design: LiveDesign
    let store: CompanyBoardStore
    let members: [CompanyMemberRow]
    let open: (String) -> Void
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?
    let reload: () async -> Void

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        List {
            ForEach(CompanyBoardPolicy.columns(store.cards), id: \.status) { column in
                Section {
                    ForEach(column.cards) { card in
                        Button { open(card.id) } label: {
                            VStack(alignment: .leading, spacing: atum.kit.space(.s1)) {
                                Text(verbatim: card.title)
                                    .font(atum.kit.font(.body))
                                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                                    .lineLimit(2)
                                CompanyBoardMeta(design: design, card: card, members: members,
                                                 loadMatrixThumbnail: loadMatrixThumbnail)
                            }
                            .padding(.vertical, atum.kit.space(.s2))
                            .overlay(alignment: .topTrailing) { if store.busyCardID == card.id { ProgressView() } }
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(Text(verbatim: CompanyBoardSpeech.card(card, members: members, design: design)))
                        .accessibilityIdentifier("company.board.row." + card.id)
                    }
                } header: {
                    CompanyBoardColumnHeader(design: design, status: column.status, count: column.cards.count)
                        .textCase(nil)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .refreshable { await reload() }
        .accessibilityIdentifier("company.board.list")
    }
}

// MARK: Card details

struct CompanyBoardCardSheet: View {
    let design: LiveDesign
    let store: CompanyBoardStore
    let cardID: String
    let viewer: CompanyBoardViewer
    let members: [CompanyMemberRow]
    let channels: [CompanyChannelRow]
    let features: CompanyBoardFeatures
    let openThread: ((_ roomID: String, _ rootEventID: String) -> Void)?
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?
    let close: () -> Void

    @State private var activityExpanded = false
    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var copy: CompanyBoardCopy { CompanyBoardCopy(design: design) }

    private var card: CompanyBoardCard? { store.card(cardID) }
    private var busy: Bool { store.busyCardID == cardID }

    var body: some View {
        NavigationStack {
            Group {
                if let card {
                    details(card)
                } else {
                    // The card left the board (removed, or no longer visible to this viewer).
                    CompanyBoardState(design: design, title: copy.actionFailed, detail: nil, retry: nil)
                }
            }
            .phoneScreenName(copy.taskDetails)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(copy.close, action: close)
                        .accessibilityIdentifier("company.board.card.close")
                }
            }
        }
        // History is read on open and again after each edit (a new revision).
        .task(id: "\(cardID)|\(card?.revision ?? 0)") { await store.loadActivity(cardID) }
        .presentationDetents([.large])
        .accessibilityIdentifier("company.board.card.sheet")
    }

    private func details(_ card: CompanyBoardCard) -> some View {
        List {
            Section {
                Text(verbatim: card.title)
                    .font(atum.kit.font(.title))
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .listRowSeparator(.hidden)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("company.board.card.title")
                statusRow(card)
                ownerRow(card)
                if let due = card.due {
                    LabeledContent {
                        HStack(spacing: atum.kit.space(.s2)) {
                            Text(verbatim: copy.due(due))
                            if CompanyBoardPolicy.isOverdue(card, now: Date()) {
                                Text(verbatim: copy.overdue).foregroundStyle(atum.color(.danger, scheme: scheme))
                            }
                        }
                    } label: { Text(verbatim: copy.dueDate) }
                }
                if let priority = card.priority {
                    LabeledContent { Text(verbatim: copy.priority(priority)) } label: { Text(verbatim: copy.priorityLabel) }
                }
            }
            if let notice = store.notice, store.noticeCardID == card.id {
                Section {
                    CompanyBoardNotice(design: design, text: copy.notice(notice),
                                       action: copy.noticeRetries(notice) ? copy.retry : nil) {
                        Task { await store.retryPending() }
                    }
                    .listRowInsets(EdgeInsets())
                    .accessibilityIdentifier("company.board.card.notice")
                }
            }
            if let description = card.description {
                Section {
                    Text(verbatim: description)
                        .font(atum.kit.font(.body))
                        .foregroundStyle(atum.color(.ink, scheme: scheme))
                        .textSelection(.enabled)
                } header: { sectionLabel(copy.description) }
            }
            if let checklist = card.checklist, !checklist.isEmpty {
                Section {
                    ForEach(checklist) { item in
                        Label {
                            Text(verbatim: item.text)
                                .foregroundStyle(atum.color(item.done ? .soft : .ink, scheme: scheme))
                                .strikethrough(item.done)
                        } icon: {
                            Image(atum.symbol(item.done ? .checkCircle : .circle))
                                .foregroundStyle(atum.color(.soft, scheme: scheme))
                        }
                        .accessibilityAddTraits(item.done ? .isSelected : [])
                    }
                } header: {
                    sectionLabel(copy.checklist + "  " + "\(checklist.filter(\.done).count)/\(checklist.count)")
                }
                .accessibilityIdentifier("company.board.card.checklist")
            }
            // Hidden until the platform advertises an audience-safe attachment projection.
            if case let attachments = CompanyBoardPolicy.visibleAttachments(card, features: features),
               !attachments.isEmpty {
                Section {
                    ForEach(attachments) { file in
                        Label {
                            HStack {
                                Text(verbatim: file.name).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(verbatim: copy.size(file.size))
                                    .font(atum.kit.font(.callout))
                                    .foregroundStyle(atum.color(.soft, scheme: scheme))
                            }
                        } icon: { Image(atum.symbol(.file)) }
                    }
                } header: { sectionLabel(copy.attachments) }
                .accessibilityIdentifier("company.board.card.attachments")
            }
            if let conversation = card.conversation, let openThread,
               let roomID = channels.first(where: { $0.id == conversation.channelID })?.roomID {
                // Comments live in the card's channel thread, as on the desktop ("Open thread").
                Section {
                    Button {
                        close()
                        openThread(roomID, conversation.threadRootEventID)
                    } label: {
                        Label { Text(verbatim: copy.openDiscussion) } icon: { Image(atum.symbol(.messageCircle)) }
                    }
                    .accessibilityIdentifier("company.board.card.discussion")
                } header: { sectionLabel(copy.discussion) }
            }
            activitySection(card)
        }
        .listStyle(.insetGrouped)
        .refreshable {
            await store.refreshCard(cardID)
            await store.loadActivity(cardID)
        }
    }

    // MARK: Rows

    @ViewBuilder
    private func statusRow(_ card: CompanyBoardCard) -> some View {
        let choices = CompanyBoardPolicy.statusChoices(for: card, viewer: viewer)
        LabeledContent {
            if choices.isEmpty {
                Text(verbatim: copy.status(card.status))
                    .accessibilityIdentifier("company.board.card.status")
            } else {
                Menu {
                    Section {
                        ForEach(choices, id: \.self) { status in
                            Button(copy.status(status)) { Task { await store.move(cardID, to: status, viewer: viewer) } }
                                .accessibilityIdentifier("company.board.card.move." + status.rawValue)
                        }
                    } header: { Text(verbatim: copy.moveTask) }
                } label: {
                    HStack(spacing: atum.kit.space(.s1)) {
                        Text(verbatim: copy.status(card.status))
                        Image(atum.symbol(.chevronUpDown)).imageScale(.small)
                    }
                    .frame(minHeight: atum.kit.phoneControlHeight(.regular))
                }
                .disabled(busy)
                .accessibilityLabel(Text(verbatim: copy.status))
                .accessibilityValue(Text(verbatim: copy.status(card.status)))
                .accessibilityIdentifier("company.board.card.status")
            }
        } label: { Text(verbatim: copy.status) }
        if card.status == .suggested && card.canAccept {
            Button {
                Task { await store.move(cardID, to: .toDo, viewer: viewer) }
            } label: {
                Text(verbatim: copy.accept)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.atumPrimary)
            .listRowSeparator(.hidden)
            .disabled(busy)
            .accessibilityIdentifier("company.board.card.accept")
        }
    }

    @ViewBuilder
    private func ownerRow(_ card: CompanyBoardCard) -> some View {
        LabeledContent {
            if card.owners.isEmpty {
                Text(verbatim: copy.unassigned)
            } else {
                HStack(spacing: atum.kit.space(.s2)) {
                    CompanyBoardFaces(design: design, owners: card.owners, members: members, size: 24,
                                      loadMatrixThumbnail: loadMatrixThumbnail)
                    Text(verbatim: CompanyBoardSpeech.owners(card.owners, members: members, viewer: viewer,
                                                             design: design))
                        .lineLimit(1)
                }
            }
        } label: { Text(verbatim: copy.owner) }
        .accessibilityIdentifier("company.board.card.owner")
        if CompanyBoardPolicy.canAssignSelf(card, viewer: viewer) {
            Button {
                Task { await store.assignToMe(cardID, viewer: viewer) }
            } label: {
                Label { Text(verbatim: copy.assignToMe) } icon: { Image(atum.symbol(.user)) }
            }
            .disabled(busy)
            .accessibilityIdentifier("company.board.card.assignToMe")
        }
    }

    @ViewBuilder
    private func activitySection(_ card: CompanyBoardCard) -> some View {
        switch store.activity[cardID] {
        case .unsupported:
            EmptyView()
        case let .loaded(events, more):
            Section {
                if events.isEmpty {
                    Text(verbatim: copy.activityEmpty).foregroundStyle(atum.color(.soft, scheme: scheme))
                } else {
                    ForEach(activityExpanded ? events : Array(events.prefix(1))) { event in
                        activityRow(event)
                    }
                    if !activityExpanded {
                        // "Show all N" only when N is all of it; with older events still on the server, "Show more".
                        if events.count > 1 || more {
                            Button(more ? copy.showMore : copy.showAllActivity(events.count)) {
                                activityExpanded = true
                            }
                            .accessibilityIdentifier("company.board.card.activity.toggle")
                        }
                    } else {
                        if more {
                            Button(copy.showMore) { Task { await store.loadMoreActivity(cardID) } }
                                .accessibilityIdentifier("company.board.card.activity.more")
                        }
                        Button(copy.showLessActivity) { activityExpanded = false }
                            .accessibilityIdentifier("company.board.card.activity.toggle")
                    }
                }
            } header: { sectionLabel(copy.activity) }
            .accessibilityIdentifier("company.board.card.activity")
        case .failed:
            Section {
                Text(verbatim: copy.unavailable).foregroundStyle(atum.color(.soft, scheme: scheme))
            } header: { sectionLabel(copy.activity) }
        case .loading, nil:
            Section {
                Text(verbatim: copy.activityLoading).foregroundStyle(atum.color(.soft, scheme: scheme))
            } header: { sectionLabel(copy.activity) }
        }
    }

    private func activityRow(_ event: CompanyBoardActivityEvent) -> some View {
        let actor: String
        switch event.actor {
        case .chiefOfStaff: actor = copy.chiefOfStaff
        case let .human(ref):
            actor = ref == viewer.memberRef ? copy.you
                : (members.first(where: { $0.id == ref })?.name ?? copy.teamMember)
        }
        // Desktop: the actor in ink, then "updated this · <when>" muted.
        var line = AttributedString(actor)
        line.foregroundColor = atum.color(.ink, scheme: scheme)
        line.font = atum.kit.font(.callout).weight(.medium)
        var rest = AttributedString(" " + (event.operation == .create ? copy.activityAdded : copy.activityUpdated)
                                    + " · " + copy.when(event.at))
        rest.foregroundColor = atum.color(.soft, scheme: scheme)
        rest.font = atum.kit.font(.callout)
        return Text(line + rest)
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(verbatim: text)
            .font(atum.kit.font(.callout).weight(.semibold))
            .foregroundStyle(atum.color(.soft, scheme: scheme))
            .textCase(nil)
    }
}

// MARK: Shared pieces

/// One quiet line with an optional action (Kit notice: quiet fill, ink words).
private struct CompanyBoardNotice: View {
    let design: LiveDesign
    let text: String
    let action: String?
    let perform: () -> Void

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        HStack(spacing: atum.kit.space(.s3)) {
            Text(verbatim: text)
                .font(atum.kit.font(.callout))
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .frame(maxWidth: .infinity, alignment: .leading)
            if let action {
                Button(action, action: perform)
                    .font(atum.kit.font(.callout).weight(.semibold))
                    .accessibilityIdentifier("company.board.notice.retry")
            }
        }
        .padding(.horizontal, atum.kit.space(.s4))
        .padding(.vertical, atum.kit.space(.s3))
        .background(atum.kitColor(.fillQuiet, scheme: scheme))
        .accessibilityElement(children: .combine)
    }
}

/// Loading, empty, unavailable: what this is, and Retry when it can help.
private struct CompanyBoardState: View {
    let design: LiveDesign
    let title: String
    let detail: String?
    let retry: (() -> Void)?

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        ScrollView {
            ContentUnavailableView {
                Text(verbatim: title)
                    .font(atum.kit.font(.body))
                    .foregroundStyle(atum.color(.soft, scheme: scheme))
            } description: {
                if let detail { Text(verbatim: detail) }
            } actions: {
                if let retry {
                    Button(CompanyBoardCopy(design: design).retry, action: retry)
                        .accessibilityIdentifier("company.board.retry")
                }
            }
            .containerRelativeFrame(.vertical)
        }
    }
}

/// What VoiceOver reads for a card and its owners.
@MainActor
enum CompanyBoardSpeech {
    static func owners(_ owners: [String], members: [CompanyMemberRow], viewer: CompanyBoardViewer,
                       design: LiveDesign) -> String {
        let copy = CompanyBoardCopy(design: design)
        let names = owners.map { ref in
            ref == viewer.memberRef ? copy.you : (members.first(where: { $0.id == ref })?.name ?? copy.teamMember)
        }
        return ListFormatter.localizedString(byJoining: names)
    }

    static func card(_ card: CompanyBoardCard, members: [CompanyMemberRow], design: LiveDesign) -> String {
        let copy = CompanyBoardCopy(design: design)
        var parts = [card.title, copy.status(card.status)]
        let names = card.owners.compactMap { ref in members.first(where: { $0.id == ref })?.name }
        parts.append(names.isEmpty ? copy.unassigned : ListFormatter.localizedString(byJoining: names))
        if let due = card.due {
            parts.append(copy.dueDate + " " + copy.due(due))
            if CompanyBoardPolicy.isOverdue(card, now: Date()) { parts.append(copy.overdue) }
        }
        return parts.joined(separator: ", ")
    }
}
