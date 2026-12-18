import AtumNativeAPI
import SwiftUI

// Team Space › Board 1.1 (`atum.company-board/1.1`), live. The Board page's
// toolbar (Board · List, Mine and New card) sits over the open company's
// cards: horizontal columns (Suggested only while it holds a card, then To do,
// In progress, Blocked, Done) or a grouped list. A card opens its detail
// sheet, where a member who may edit changes title, notes, status and
// priority, ticks checklist items, accepts a Suggested card into To do or
// archives it. Attachments are listed and never opened from here. When the
// Board cannot be read the page keeps its honest unavailable state
// (`company.board.unavailable`).

/// Bridge handed from `TeamSpaceTabHost` into `TeamSpaceScreen`; nil keeps the
/// Board page on its unavailable state (scripted hosts, no client).
struct CompanyBoardActions {
    let store: CompanyBoardStore
    let generation: UInt64
}

/// The open card, as the detail sheet's item.
private struct CompanyBoardCardSelection: Identifiable, Equatable {
    let id: String
}

/// The Board page with a live store: the toolbar over loading, the board, or unavailable.
struct CompanyBoardLiveView: View {
    let design: LiveDesign
    @ObservedObject var store: CompanyBoardStore
    let generation: UInt64
    let companyID: String
    @Binding var selectedCardID: String?
    @Binding var preference: CompanyBoardPreference
    let viewerMemberRef: String?
    let members: [CompanyMemberRow]
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?

    @State private var showsCreate = false
    @State private var createdID: String?
    @Environment(\.colorScheme) private var scheme

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { atum.kit }
    private var state: CompanyBoardState { store.state(for: companyID) }
    private var owner: String? { preference.mineOn(viewer: viewerMemberRef) ? viewerMemberRef : nil }
    private func text(_ key: CompanyBoardCopy.Key) -> String { CompanyBoardCopy.text(key, locale: design.locale) }

    /// The open card while the board is read or being read; an unavailable board opens none.
    private var selection: Binding<CompanyBoardCardSelection?> {
        Binding(get: { state == .unavailable ? nil : selectedCardID.map(CompanyBoardCardSelection.init(id:)) },
                set: { selectedCardID = $0?.id })
    }

    var body: some View {
        VStack(spacing: 0) {
            CompanyBoardToolbar(design: design, preference: $preference, viewerMemberRef: viewerMemberRef,
                                onCreate: isLoaded ? { showsCreate = true } : nil)
            switch state {
            case .loading:
                ProgressView(text(.loadingBoard))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("company.board.loading")
            case .unavailable:
                CompanyBoardUnavailableState(design: design)
            case let .loaded(snapshot):
                loaded(snapshot)
            }
        }
        // Each Board page read starts fresh; a read already in flight is left alone.
        .task(id: companyID) {
            guard !Task.isCancelled, store.isCurrent(companyID: companyID, generation: generation) else { return }
            if state != .loading, let read = store.scheduleRefresh() {
                await read.value
                if !Task.isCancelled, !read.isCancelled, state == .unavailable,
                   store.isCurrent(companyID: companyID, generation: generation) { selectedCardID = nil }
            }
        }
        // A board link names a card this board has not read: read it alone, or let go.
        .task(id: LinkRead(cardID: selectedCardID, loaded: isLoaded)) {
            guard store.isCurrent(companyID: companyID, generation: generation),
                  let cardID = selectedCardID, case let .loaded(snapshot) = state,
                  snapshot.card(id: cardID) == nil else { return }
            guard let company = try? NativeID(companyID), let card = try? NativeID(cardID),
                  await store.loadCard(companyID: company, cardID: card) != nil else {
                if !Task.isCancelled, store.isCurrent(companyID: companyID, generation: generation),
                   selectedCardID == cardID { selectedCardID = nil }
                return
            }
        }
        .onChange(of: state == .unavailable) { _, unavailable in
            if unavailable {
                selectedCardID = nil
                showsCreate = false
            }
        }
        .atumSheet(item: selection) { selected in
            CompanyBoardCardDetailSheet(design: design, store: store, generation: generation,
                                        companyID: companyID, cardID: selected.id,
                                        members: members, loadMatrixThumbnail: loadMatrixThumbnail)
                .atumDesign(visual: atum)
        }
        .atumSheet(isPresented: $showsCreate, onDismiss: {
            defer { createdID = nil }
            if let createdID, isLoaded, store.isCurrent(companyID: companyID, generation: generation) {
                selectedCardID = createdID
            }
        }) {
            CompanyBoardCreateSheet(design: design, store: store, generation: generation, companyID: companyID) { card in
                createdID = card.id
            }
            .atumDesign(visual: atum)
        }
    }

    private struct LinkRead: Equatable {
        let cardID: String?
        let loaded: Bool
    }

    private var isLoaded: Bool {
        if case .loaded = state { return true }
        return false
    }

    @ViewBuilder private func loaded(_ snapshot: CompanyBoardSnapshot) -> some View {
        if snapshot.cards(owner: owner).isEmpty {
            ScrollView {
                ContentUnavailableView {
                    Label { Text(verbatim: text(owner == nil ? .emptyBoard : .emptyMine)) } icon: {
                        Image(atum.symbol(.checkCircle))
                    }
                }
                .padding(.top, kit.space(.s12))
            }
            .refreshable { await refresh() }
            .accessibilityIdentifier("company.board.empty")
        } else {
            switch preference.view {
            case .board: board(snapshot)
            case .list: list(snapshot)
            }
        }
    }

    private func refresh() async {
        await store.refreshNow(for: companyID, generation: generation)
    }

    private func open(_ card: CompanyBoardCard) { selectedCardID = card.id }

    // MARK: Board view

    private func board(_ snapshot: CompanyBoardSnapshot) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: kit.space(.s3)) {
                ForEach(snapshot.columns(owner: owner), id: \.self) { column in
                    CompanyBoardColumnView(design: design, column: column,
                                           cards: snapshot.cards(in: column, owner: owner),
                                           members: members, loadMatrixThumbnail: loadMatrixThumbnail,
                                           open: open, refresh: refresh)
                        .containerRelativeFrame(.horizontal) { length, _ in min(length * 0.86, 360) }
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, kit.space(.s4))
            .padding(.bottom, kit.space(.s2))
        }
        .scrollTargetBehavior(.viewAligned)
        .scrollIndicators(.hidden)
        .frame(maxHeight: .infinity)
        .accessibilityIdentifier("company.board.columns")
    }

    // MARK: List view

    private func list(_ snapshot: CompanyBoardSnapshot) -> some View {
        List {
            ForEach(snapshot.columns(owner: owner).filter { !snapshot.cards(in: $0, owner: owner).isEmpty },
                    id: \.self) { column in
                let cards = snapshot.cards(in: column, owner: owner)
                Section {
                    ForEach(cards) { card in
                        Button { open(card) } label: {
                            CompanyBoardCardSummary(design: design, card: card, members: members,
                                                    loadMatrixThumbnail: loadMatrixThumbnail)
                                .padding(.vertical, kit.space(.s1))
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(atum.color(.cell, scheme: scheme))
                        .accessibilityIdentifier("company.board.card.\(card.id)")
                    }
                } header: {
                    CompanyBoardColumnHeader(design: design, column: column, count: cards.count)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .refreshable { await refresh() }
        .accessibilityIdentifier("company.board.list")
    }
}

// MARK: - Toolbar and unavailable state

/// Desktop's board header: Board · List, Mine and, once the board is read,
/// New card. Stacks cleanly when accessibility text sizes exceed one row.
struct CompanyBoardToolbar: View {
    let design: LiveDesign
    @Binding var preference: CompanyBoardPreference
    let viewerMemberRef: String?
    /// Nil until the board is read: there is nowhere to put a card yet.
    let onCreate: (() -> Void)?

    @Environment(\.colorScheme) private var scheme
    @Environment(\.companyWorkspaceTheme) private var workspaceTheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var team: TeamSpaceCopy { TeamSpaceCopy(design: design) }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: atum.kit.space(.s2)) {
                boardViewTabs
                mineToggle
                Spacer(minLength: 0)
                createButton
            }
            VStack(alignment: .leading, spacing: atum.kit.space(.s2)) {
                boardViewTabs
                HStack(spacing: atum.kit.space(.s2)) {
                    mineToggle
                    Spacer(minLength: 0)
                    createButton
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, atum.kit.space(.s4))
        .padding(.vertical, atum.kit.space(.s2))
        .sensoryFeedback(.selection, trigger: preference)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("company.board.toolbar")
    }

    private var boardViewTabs: some View {
        TeamSpaceSegmentedTabs(design: design, items: CompanyBoardView.allCases,
                               selection: viewSelection, label: team.boardViews,
                               containerIdentifier: "company.board.views", fills: false,
                               title: { team.boardView($0) },
                               identifier: { "company.board.view." + $0.rawValue })
            .fixedSize()
    }

    @ViewBuilder private var mineToggle: some View {
        if viewerMemberRef != nil {
            Toggle(isOn: mineSelection) {
                Label { Text(verbatim: team.mine) } icon: { Image(atum.symbol(.user)) }
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .frame(minHeight: 36)
            }
            .toggleStyle(.button)
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .tint(atum.color(.actionStrong, scheme: scheme))
            .fixedSize()
            .frame(minHeight: 44)
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .accessibilityShowsLargeContentViewer()
            .accessibilityIdentifier("company.board.mine")
        }
    }

    /// A round "+" (Slice T: the themed company's accent), named "New card".
    @ViewBuilder private var createButton: some View {
        if let onCreate {
            let name = CompanyBoardCopy.text(.newCard, locale: design.locale)
            Button(action: onCreate) {
                Image(atum.symbol(.plus))
                    .font(.body.weight(.semibold))
                    .frame(minWidth: 36, minHeight: 36)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.circle)
            .tint(workspaceTheme?.palette(scheme).accent.color ?? atum.color(.actionStrong, scheme: scheme))
            .frame(minWidth: 44, minHeight: 44)
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .accessibilityLabel(Text(verbatim: name))
            .accessibilityShowsLargeContentViewer { Label { Text(verbatim: name) } icon: { Image(atum.symbol(.plus)) } }
            .accessibilityIdentifier("company.board.create")
        }
    }

    private var viewSelection: Binding<CompanyBoardView> {
        Binding(get: { preference.view }, set: { preference = preference.selecting($0) })
    }

    private var mineSelection: Binding<Bool> {
        Binding(get: { preference.mineOn(viewer: viewerMemberRef) },
                set: { _ in preference = preference.togglingMine(viewer: viewerMemberRef) })
    }
}

/// The desktop board's own unavailable state, never an empty board that would look real.
struct CompanyBoardUnavailableState: View {
    let design: LiveDesign
    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        ContentUnavailableView {
            Text(verbatim: TeamSpaceCopy(design: design).boardUnavailable)
                .font(.body)
                .foregroundStyle(atum.color(.soft, scheme: scheme))
        }
        .frame(maxHeight: .infinity)
        .accessibilityIdentifier("company.board.unavailable")
    }
}

// MARK: - Columns and cards

private struct CompanyBoardColumnHeader: View {
    let design: LiveDesign
    let column: CompanyBoardColumn
    let count: Int

    @Environment(\.colorScheme) private var scheme
    private var kit: AtumKit { design.kit }

    var body: some View {
        HStack(spacing: kit.space(.s2)) {
            Text(verbatim: CompanyBoardCopy.column(column, locale: design.locale))
                .font(kit.font(.callout).weight(.semibold))
                .foregroundStyle(kit.color(.ink, scheme: scheme))
                .textCase(nil)
            Text(count, format: .number)
                .font(kit.font(.caption).weight(.semibold).monospacedDigit())
                .foregroundStyle(kit.color(.ink2, scheme: scheme))
                .padding(.horizontal, kit.space(.s2))
                .padding(.vertical, kit.space(.s1))
                .background(kit.color(.fillQuiet, scheme: scheme), in: Capsule())
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("company.board.column.\(column.rawValue)")
    }
}

/// One column of the Board view: its header and its stacked cards.
private struct CompanyBoardColumnView: View {
    let design: LiveDesign
    let column: CompanyBoardColumn
    let cards: [CompanyBoardCard]
    let members: [CompanyMemberRow]
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?
    let open: (CompanyBoardCard) -> Void
    let refresh: () async -> Void

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { atum.kit }

    var body: some View {
        VStack(alignment: .leading, spacing: kit.space(.s2)) {
            CompanyBoardColumnHeader(design: design, column: column, count: cards.count)
                .padding(.horizontal, kit.space(.s3))
                .padding(.top, kit.space(.s3))
            ScrollView {
                LazyVStack(spacing: kit.space(.s2)) {
                    if cards.isEmpty {
                        Text(verbatim: CompanyBoardCopy.text(.emptyColumn, locale: design.locale))
                            .font(kit.font(.callout))
                            .foregroundStyle(kit.color(.ink3, scheme: scheme))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    ForEach(cards) { card in
                        Button { open(card) } label: {
                            CompanyBoardCardSummary(design: design, card: card, members: members,
                                                    loadMatrixThumbnail: loadMatrixThumbnail)
                                .padding(kit.space(.s3))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(kit.color(.raised, scheme: scheme),
                                            in: RoundedRectangle(cornerRadius: kit.phoneRadius(.sm), style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: kit.phoneRadius(.sm), style: .continuous)
                                    .strokeBorder(kit.color(.line, scheme: scheme), lineWidth: 0.5))
                                .contentShape(RoundedRectangle(cornerRadius: kit.phoneRadius(.sm), style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("company.board.card.\(card.id)")
                    }
                }
                .padding(.horizontal, kit.space(.s2))
                .padding(.bottom, kit.space(.s3))
            }
            .refreshable { await refresh() }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(kit.color(.sunk, scheme: scheme),
                    in: RoundedRectangle(cornerRadius: kit.phoneRadius(.lg), style: .continuous))
    }
}

/// A card at a glance: title, then priority, due, checklist and owners.
private struct CompanyBoardCardSummary: View {
    let design: LiveDesign
    let card: CompanyBoardCard
    let members: [CompanyMemberRow]
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { atum.kit }

    var body: some View {
        let stacked = dynamicTypeSize.isAccessibilitySize
        let meta = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: kit.space(.s1)))
            : AnyLayout(HStackLayout(alignment: .center, spacing: kit.space(.s2)))
        VStack(alignment: .leading, spacing: kit.space(.s2)) {
            Text(verbatim: card.title)
                .font(kit.font(.bodyStrong))
                .foregroundStyle(kit.color(.ink, scheme: scheme))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            if hasMeta {
                meta {
                    if card.priority != .normal {
                        CompanyBoardPriorityPill(design: design, priority: card.priority)
                    }
                    if let due = card.due {
                        Label { Text(verbatim: due.originalText).lineLimit(stacked ? nil : 1) } icon: {
                            Image(atum.symbol(.clock))
                        }
                        .accessibilityLabel(Text(verbatim: CompanyBoardCopy.text(.dueLabel, locale: design.locale)))
                        .accessibilityValue(Text(verbatim: due.originalText))
                    }
                    if !card.checklist.isEmpty {
                        let progress = card.checklistProgress
                        Label { Text(verbatim: "\(progress.done)/\(progress.total)").monospacedDigit() } icon: {
                            Image(atum.symbol(.checkCircle))
                        }
                        .accessibilityLabel(Text(verbatim: CompanyBoardCopy.text(.checklistLabel, locale: design.locale)))
                        .accessibilityValue(Text(verbatim: "\(progress.done)/\(progress.total)"))
                    }
                    if !stacked { Spacer(minLength: 0) }
                    CompanyBoardOwnerFaces(card: card, members: members, loadMatrixThumbnail: loadMatrixThumbnail)
                }
                .font(kit.font(.caption))
                .foregroundStyle(kit.color(.ink2, scheme: scheme))
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private var hasMeta: Bool {
        card.priority != .normal || card.due != nil || !card.checklist.isEmpty
            || CompanyBoardMembers.owners(card, in: members).isEmpty == false
    }
}

/// Urgent and High stand out, Low is quiet; Normal is not drawn on a card.
private struct CompanyBoardPriorityPill: View {
    let design: LiveDesign
    let priority: CompanyBoardPriority

    @Environment(\.colorScheme) private var scheme
    private var kit: AtumKit { design.kit }

    var body: some View {
        Text(verbatim: CompanyBoardCopy.priority(priority, locale: design.locale))
            .font(kit.font(.caption).weight(.semibold))
            .foregroundStyle(kit.color(ink, scheme: scheme))
            .lineLimit(1)
            .padding(.horizontal, kit.space(.s2))
            .padding(.vertical, kit.space(.s1))
            .background(kit.color(fill, scheme: scheme), in: Capsule())
    }

    private var ink: AtumKit.ColorRole {
        switch priority {
        case .urgent: .danger
        case .high: .warn
        case .normal, .low: .ink2
        }
    }

    private var fill: AtumKit.ColorRole {
        switch priority {
        case .urgent: .dangerFill
        case .high: .warnFill
        case .normal, .low: .fillQuiet
        }
    }
}

/// The card's owners known to the company's member snapshot.
private enum CompanyBoardMembers {
    static func owners(_ card: CompanyBoardCard, in members: [CompanyMemberRow]) -> [CompanyMemberRow] {
        card.owners.compactMap { owner in members.first { $0.id == owner } }
    }
}

/// Up to three overlapping owner faces, then "+n".
private struct CompanyBoardOwnerFaces: View {
    let card: CompanyBoardCard
    let members: [CompanyMemberRow]
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?

    @ScaledMetric(relativeTo: .caption) private var size: CGFloat = 22

    var body: some View {
        let owners = CompanyBoardMembers.owners(card, in: members)
        if !owners.isEmpty {
            HStack(spacing: -size / 3) {
                ForEach(owners.prefix(3)) { member in
                    MatrixFace(kind: .person, name: member.name, matrixURI: member.avatarURI,
                               size: min(size, 32), loadMatrixThumbnail: loadMatrixThumbnail)
                }
                if owners.count > 3 {
                    Text(verbatim: "+\(owners.count - 3)")
                        .monospacedDigit()
                        .padding(.leading, size / 2)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: owners.map(\.name).formatted(.list(type: .and))))
        }
    }
}

// MARK: - Card detail

/// One card: title, status, priority, notes, due, owners, checklist,
/// attachments and Archive, each editable only as the card's `can*` flags say.
struct CompanyBoardCardDetailSheet: View {
    let design: LiveDesign
    @ObservedObject var store: CompanyBoardStore
    let generation: UInt64
    let companyID: String
    let cardID: String
    let members: [CompanyMemberRow]
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?

    private enum Notice { case conflict, failed }

    @State private var titleDraft = ""
    @State private var notesDraft = ""
    @State private var draftBase: CompanyBoardCard?
    @State private var itemDraft = ""
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var notice: Notice?
    @State private var busy = false
    @State private var confirmsArchive = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { atum.kit }
    private var card: CompanyBoardCard? { store.snapshot(for: companyID)?.card(id: cardID) }
    private func text(_ key: CompanyBoardCopy.Key) -> String { CompanyBoardCopy.text(key, locale: design.locale) }

    var body: some View {
        NavigationStack {
            Group {
                if let card {
                    form(card)
                } else {
                    ProgressView(text(.loadingBoard))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    if let card, card.canEdit, let draftBase, isDirty(draftBase) {
                        Button(text(.saveAction)) { save(draftBase) }
                            .disabled(busy || !canSave)
                            .accessibilityIdentifier("company.board.detail.save")
                    } else {
                        Button(design.text("desktop.common.done")) { dismiss() }
                    }
                }
            }
        }
        .background(atum.color(.ground, scheme: scheme).ignoresSafeArea())
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("company.board.detail")
        .onAppear { if let card { take(card) } }
        .onChange(of: card?.revision) { _, _ in
            guard let card else { return }
            // Compare against the original text. A refresh must not turn untouched text into an edit.
            if let draftBase, isDirty(draftBase) { return }
            take(card)
        }
        .onChange(of: card == nil) { _, gone in
            if gone, draftBase != nil { dismiss() }
        }
        .confirmationDialog(text(.archiveAction), isPresented: $confirmsArchive, titleVisibility: .hidden) {
            Button(text(.archiveAction), role: .destructive) {
                guard let card else { return }
                run { await store.archiveCard(card) }
            }
            Button(design.text("src.matrix.chat-copy.copies.cancel"), role: .cancel) {}
        }
    }

    private func form(_ card: CompanyBoardCard) -> some View {
        Form {
            if let notice {
                Section {
                    Label {
                        Text(verbatim: text(notice == .conflict ? .conflictRefreshed : .actionFailed))
                    } icon: {
                        Image(atum.symbol(notice == .conflict ? .info : .alertCircle))
                    }
                    .font(kit.font(.callout))
                    .foregroundStyle(kit.color(notice == .conflict ? .ink2 : .danger, scheme: scheme))
                    .accessibilityIdentifier("company.board.detail.notice")
                }
            }
            Section {
                Text(verbatim: card.displayKey)
                    .font(kit.font(.caption).monospaced())
                    .foregroundStyle(kit.color(.ink3, scheme: scheme))
                if card.canEdit {
                    TextField(text(.cardTitlePlaceholder), text: $titleDraft, axis: .vertical)
                        .font(kit.font(.title))
                        .lineLimit(1...4)
                        .onChange(of: titleDraft) { _, value in
                            let kept = Self.bounded(value, CompanyBoardContract.titleLimit)
                            if kept != value { titleDraft = kept }
                        }
                        .accessibilityIdentifier("company.board.detail.title")
                } else {
                    Text(verbatim: card.title)
                        .font(kit.font(.title))
                        .foregroundStyle(kit.color(.ink, scheme: scheme))
                        .accessibilityAddTraits(.isHeader)
                }
                status(card)
                Picker(selection: priorityBinding(card)) {
                    ForEach(CompanyBoardPriority.allCases, id: \.self) { priority in
                        Text(verbatim: CompanyBoardCopy.priority(priority, locale: design.locale)).tag(priority)
                    }
                } label: {
                    Text(verbatim: text(.priorityLabel))
                }
                .disabled(!card.canEdit || busy)
                .accessibilityIdentifier("company.board.detail.priority")
            }
            if card.canEdit {
                Section {
                    TextField(text(.descriptionPlaceholder), text: $notesDraft, axis: .vertical)
                        .lineLimit(3...12)
                        .onChange(of: notesDraft) { _, value in
                            let kept = Self.bounded(value, CompanyBoardContract.descriptionLimit)
                            if kept != value { notesDraft = kept }
                        }
                        .accessibilityIdentifier("company.board.detail.description")
                }
            } else if let description = card.description {
                Section {
                    Text(verbatim: description)
                        .foregroundStyle(kit.color(.ink, scheme: scheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if card.due != nil || !CompanyBoardMembers.owners(card, in: members).isEmpty {
                Section { facts(card) }
            }
            if card.canEdit || !card.checklist.isEmpty { checklist(card) }
            if !card.attachments.isEmpty { attachments(card) }
            if card.canArchive {
                Section {
                    Button(role: .destructive) { confirmsArchive = true } label: {
                        Text(verbatim: text(.archiveAction))
                    }
                    .disabled(busy)
                    .accessibilityIdentifier("company.board.detail.archive")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .disabled(busy)
    }

    @ViewBuilder private func status(_ card: CompanyBoardCard) -> some View {
        if card.status == .suggested {
            LabeledContent {
                Text(verbatim: CompanyBoardCopy.column(.suggested, locale: design.locale))
            } label: {
                Text(verbatim: text(.statusLabel))
            }
            if card.canAccept {
                Button { run { await store.acceptCard(card, status: .toDo) } } label: {
                    Label { Text(verbatim: text(.acceptToDo)) } icon: { Image(atum.symbol(.checkCircle)) }
                }
                .disabled(busy)
                .accessibilityIdentifier("company.board.detail.accept")
            }
        } else if card.canEdit {
            Picker(selection: statusBinding(card)) {
                ForEach(CompanyBoardColumn.accepted, id: \.self) { column in
                    Text(verbatim: CompanyBoardCopy.column(column, locale: design.locale)).tag(column)
                }
            } label: {
                Text(verbatim: text(.statusLabel))
            }
            .disabled(busy)
            .accessibilityIdentifier("company.board.detail.status")
        } else {
            LabeledContent {
                Text(verbatim: CompanyBoardCopy.column(card.status, locale: design.locale))
            } label: {
                Text(verbatim: text(.statusLabel))
            }
        }
    }

    @ViewBuilder private func facts(_ card: CompanyBoardCard) -> some View {
        if let due = card.due {
            LabeledContent {
                Text(verbatim: due.originalText)
            } label: {
                Label { Text(verbatim: text(.dueLabel)) } icon: { Image(atum.symbol(.clock)) }
            }
        }
        let owners = CompanyBoardMembers.owners(card, in: members)
        if !owners.isEmpty {
            VStack(alignment: .leading, spacing: kit.space(.s2)) {
                Label { Text(verbatim: text(.ownersLabel)) } icon: { Image(atum.symbol(.users)) }
                ForEach(owners) { member in
                    HStack(spacing: kit.space(.s2)) {
                        MatrixFace(kind: .person, name: member.name, matrixURI: member.avatarURI, size: 28,
                                   loadMatrixThumbnail: loadMatrixThumbnail)
                        Text(verbatim: member.name)
                            .foregroundStyle(kit.color(.ink, scheme: scheme))
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.vertical, kit.space(.s1))
        }
    }

    private func checklist(_ card: CompanyBoardCard) -> some View {
        Section {
            ForEach(card.checklist) { item in
                Button {
                    run { await store.toggleChecklistItem(card, item: item) }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: kit.space(.s3)) {
                        Image(atum.symbol(item.done ? .checkCircle : .circle))
                            .foregroundStyle(kit.color(item.done ? .ok : .ink3, scheme: scheme))
                        Text(verbatim: item.text)
                            .strikethrough(item.done)
                            .foregroundStyle(kit.color(item.done ? .ink2 : .ink, scheme: scheme))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!card.canEdit || busy)
                .accessibilityLabel(Text(verbatim: item.text))
                .accessibilityAddTraits(item.done ? .isSelected : [])
                .accessibilityIdentifier("company.board.detail.checklist.\(item.id)")
            }
            if card.canEdit, card.checklist.count < CompanyBoardContract.checklistLimit {
                HStack {
                    TextField(text(.cardTitlePlaceholder), text: $itemDraft, axis: .vertical)
                        .onChange(of: itemDraft) { _, value in
                            itemDraft = Self.bounded(value, CompanyBoardContract.checklistTextLimit)
                        }
                        .accessibilityIdentifier("company.board.detail.checklist.text")
                    Button {
                        let value = itemDraft
                        run(addingItem: true) { await store.addChecklistItem(card, text: value) }
                    } label: {
                        Image(atum.symbol(.plus)).frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.borderless)
                    .disabled(itemDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel(Text(verbatim: text(.createAction)))
                    .accessibilityIdentifier("company.board.detail.checklist.add")
                }
            }
        } header: {
            let progress = card.checklistProgress
            HStack {
                Text(verbatim: text(.checklistLabel))
                Spacer(minLength: kit.space(.s2))
                Text(verbatim: "\(progress.done)/\(progress.total)").monospacedDigit()
            }
            .textCase(nil)
        }
    }

    private func attachments(_ card: CompanyBoardCard) -> some View {
        Section {
            ForEach(card.attachments) { attachment in
                let layout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: kit.space(.s1)))
                    : AnyLayout(HStackLayout(spacing: kit.space(.s3)))
                layout {
                    Image(atum.symbol(.file))
                        .foregroundStyle(kit.color(.ink2, scheme: scheme))
                        .accessibilityHidden(true)
                    Text(verbatim: attachment.file.name)
                        .foregroundStyle(kit.color(.ink, scheme: scheme))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(attachment.file.size, format: .byteCount(style: .file))
                        .font(kit.font(.caption).weight(.semibold))
                        .foregroundStyle(kit.color(.ink2, scheme: scheme))
                        .padding(.horizontal, kit.space(.s2))
                        .padding(.vertical, kit.space(.s1))
                        .background(kit.color(.fillQuiet, scheme: scheme), in: Capsule())
                }
                .accessibilityElement(children: .combine)
            }
        } header: {
            Text(verbatim: text(.attachmentsLabel)).textCase(nil)
        }
    }

    // MARK: Edits

    private var trimmedTitle: String { titleDraft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedNotes: String { notesDraft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool { !trimmedTitle.isEmpty }

    private func isDirty(_ card: CompanyBoardCard) -> Bool {
        titleDraft != card.title || notesDraft != (card.description ?? "")
    }

    private func take(_ card: CompanyBoardCard) {
        titleDraft = card.title
        notesDraft = card.description ?? ""
        draftBase = card
    }

    private func save(_ card: CompanyBoardCard) {
        var patch = CompanyBoardPatch()
        if titleDraft != card.title { patch.title = trimmedTitle }
        if notesDraft != (card.description ?? "") { patch.description = .some(trimmedNotes.isEmpty ? nil : trimmedNotes) }
        guard !patch.isEmpty else { return }
        run(resetsDrafts: true) { await store.patchCard(card, patch) }
    }

    private func statusBinding(_ card: CompanyBoardCard) -> Binding<CompanyBoardColumn> {
        Binding(get: { card.status }, set: { status in
            guard status != card.status else { return }
            run { await store.patchCard(card, CompanyBoardPatch(status: status)) }
        })
    }

    private func priorityBinding(_ card: CompanyBoardCard) -> Binding<CompanyBoardPriority> {
        Binding(get: { card.priority }, set: { priority in
            guard priority != card.priority else { return }
            run { await store.patchCard(card, CompanyBoardPatch(priority: priority)) }
        })
    }

    /// Runs one command at a time and says what happened. A conflict shows the
    /// latest card (the store already holds it) and resets the drafts to it.
    private func run(resetsDrafts: Bool = false, addingItem: Bool = false,
                     _ command: @escaping @MainActor () async -> CompanyBoardMutationOutcome) {
        guard !busy else { return }
        busy = true
        notice = nil
        Task { @MainActor in
            guard store.isCurrent(companyID: companyID, generation: generation) else { return }
            let outcome = await command()
            guard store.isCurrent(companyID: companyID, generation: generation) else { return }
            busy = false
            switch outcome {
            case let .applied(updated):
                if addingItem { itemDraft = "" }
                if updated.archived { dismiss() } else if resetsDrafts { take(card ?? updated) }
            case let .conflict(current):
                notice = .conflict
                take(card ?? current)
            case .failed:
                notice = .failed
            case .dropped:
                dismiss()
            }
        }
    }

    /// Keeps a draft within the server's UTF-16 bound.
    static func bounded(_ value: String, _ limit: Int) -> String {
        guard value.utf16.count > limit else { return value }
        var result = value
        while result.utf16.count > limit { result.removeLast() }
        return result
    }
}

// MARK: - New card

/// A focused title and Create; the new card opens once the board has it.
struct CompanyBoardCreateSheet: View {
    let design: LiveDesign
    @ObservedObject var store: CompanyBoardStore
    let generation: UInt64
    let companyID: String
    let created: (CompanyBoardCard) -> Void

    @State private var title = ""
    @State private var busy = false
    @State private var failed = false
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { atum.kit }
    private var trimmed: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func text(_ key: CompanyBoardCopy.Key) -> String { CompanyBoardCopy.text(key, locale: design.locale) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(text(.cardTitlePlaceholder), text: $title)
                        .font(kit.font(.bodyStrong))
                        .disabled(busy)
                        .focused($focused)
                        .submitLabel(.done)
                        .onSubmit { create() }
                        .onChange(of: title) { _, value in
                            let kept = CompanyBoardCardDetailSheet.bounded(value, CompanyBoardContract.titleLimit)
                            if kept != value { title = kept }
                        }
                        .accessibilityIdentifier("company.board.create.title")
                } header: {
                    Text(verbatim: text(.newCard)).textCase(nil)
                }
                if failed {
                    Section {
                        Label { Text(verbatim: text(.actionFailed)) } icon: { Image(atum.symbol(.alertCircle)) }
                            .font(kit.font(.callout))
                            .foregroundStyle(kit.color(.danger, scheme: scheme))
                            .accessibilityIdentifier("company.board.create.failed")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(design.text("src.matrix.chat-copy.copies.cancel")) { dismiss() }.disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ProgressView()
                    } else {
                        Button(text(.createAction)) { create() }
                            .disabled(trimmed.isEmpty)
                            .accessibilityIdentifier("company.board.create.confirm")
                    }
                }
            }
        }
        .background(atum.color(.ground, scheme: scheme).ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("company.board.create.sheet")
        .interactiveDismissDisabled(busy)
        .onAppear { focused = true }
    }

    private func create() {
        guard !busy, !trimmed.isEmpty else { return }
        busy = true
        failed = false
        let value = trimmed
        Task { @MainActor in
            guard store.isCurrent(companyID: companyID, generation: generation) else { return }
            let outcome = await store.createCard(title: value)
            guard store.isCurrent(companyID: companyID, generation: generation) else { return }
            busy = false
            switch outcome {
            case let .applied(card):
                created(card)
                dismiss()
            case .dropped:
                dismiss()
            case .conflict, .failed:
                failed = true
            }
        }
    }
}
