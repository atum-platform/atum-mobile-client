import AtumNativeAPI
import SwiftUI

// Team Space revamp pass 1 on the phone (W4-E7, atum-desktop #114 at `fef8286c`):
// header search's "Search “…”" row and its results, a failed channel open with
// Try again, and the Board page's Board · List and Mine controls. Desktop's one
// right pane is a sheet or a pushed screen here, as every other detail already is.
// docs/ports/w4-e7-team-space.md has the inventory and the reasons.

/// Company message search for the open company, asked from the header box.
struct TeamSpaceMessageSearchActions {
    var search: @MainActor (_ companyID: String, _ query: String, _ continuation: CompanySearchCursor?) async -> CompanySearchPage?
    var eligibility: @MainActor (_ companyID: String) -> CompanySearchEligibility
    /// The message is checked again and its room opened (desktop `onOpenSearchResult`).
    var open: @MainActor (CompanySearchResult) async -> RoomOpenResult
    var observeMembership: HomeSearchSources.ObserveCompanyMembership? = nil
}

// MARK: Header search

/// The row under the box (desktop `TeamSpaceSidebarRow` with `SearchIcon`):
/// "Search “launch”", spoken as "Search messages for “launch”".
struct TeamSpaceSearchMessagesRow: View {
    let design: LiveDesign
    let query: String
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme
    /// The glyph column grows with the glyph's text style.
    @ScaledMetric(relativeTo: .body) private var glyphColumn: CGFloat = 28
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var copy: TeamSpaceCopy { TeamSpaceCopy(design: design) }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                // The text style of the text beside it, so it scales with it.
                Image(atum.symbol(.search))
                    .font(.body)
                    .foregroundStyle(atum.color(.muted, scheme: scheme))
                    .frame(width: glyphColumn)
                    .accessibilityHidden(true)
                Text(verbatim: copy.searchFor(query))
                    .font(.body)
                    .foregroundStyle(atum.color(.ink, scheme: scheme))
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: copy.searchMessagesFor(query)))
        .accessibilityIdentifier("company.search.messages")
    }
}

/// The search results (desktop `data-matrix-company-search-pane`): titled Search, the
/// query searched straight away, its own field to refine it, and each result opening
/// its message. Messages only: the Files tab's words are not in the pin yet.
struct TeamSpaceMessageSearchSheet: View {
    let design: LiveDesign
    let companyID: String
    let actions: TeamSpaceMessageSearchActions
    let opened: () -> Void

    @State private var query: String
    @State private var searchState: TeamSpaceMessageSearchState
    /// Tied to the sheet so dismissing it also cancels the open.
    @State private var opening: CompanySearchResult?
    @State private var openFailed = 0
    @State private var membershipRevision = 0
    @State private var membershipObservation: CompanySearchMembershipObservation?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var copy: TeamSpaceCopy { TeamSpaceCopy(design: design) }

    init(design: LiveDesign, companyID: String, initialQuery: String,
         actions: TeamSpaceMessageSearchActions, opened: @escaping () -> Void) {
        self.design = design
        self.companyID = companyID
        self.actions = actions
        self.opened = opened
        _query = State(initialValue: initialQuery)
        var state = TeamSpaceMessageSearchState()
        state.submit(initialQuery)
        _searchState = State(initialValue: state)
    }

    var body: some View {
        let _ = membershipRevision
        let request = searchState.request
        let openingResult = opening
        let results = searchState.visibleResults(eligibility: actions.eligibility(companyID))
        NavigationStack {
            List {
                if let page = searchState.page {
                    ForEach(results) { result in
                        Button { if opening == nil { opening = result } } label: {
                            HomeSearchEventRow(design: design, result: result, section: .messages)
                        }
                        .buttonStyle(.plain)
                        .disabled(opening != nil)
                        .listRowBackground(Color.clear)
                        .accessibilityIdentifier("company.search.result." + result.eventID)
                    }
                    if results.isEmpty, page.continuation == nil, !searchState.failed {
                        note(design.text("shared.matrix-company-copy.copy.searchNoResults"))
                            .accessibilityIdentifier("company.search.empty")
                    }
                }
                if searchState.failed {
                    note(design.text("shared.matrix-company-copy.copy.unavailable"))
                        .accessibilityIdentifier("company.search.failed")
                }
                if request != nil {
                    HStack {
                        Spacer()
                        ProgressView()
                            .accessibilityLabel(Text(verbatim: design.text("shared.matrix-company-copy.copy.searchMessages")))
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("company.search.loading")
                } else if searchState.page?.continuation != nil {
                    Button {
                        searchState.loadMore()
                    } label: {
                        Text(verbatim: searchState.failed ? copy.tryAgain : loadMore)
                            .frame(minHeight: 44)
                    }
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier("company.search.more")
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(atum.color(.ground, scheme: scheme).ignoresSafeArea())
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: Text(verbatim: design.text("shared.matrix-company-copy.copy.searchPlaceholder")))
            .onSubmit(of: .search) { searchState.submit(query) }
            .navigationTitle(copy.search)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { atum.barIcon(.close) }
                        .accessibilityLabel(design.text("desktop.common.close"))
                        .accessibilityIdentifier("company.search.close")
                }
            }
        }
        .task(id: request) { await search(request) }
        .task(id: openingResult) { await open(openingResult) }
        .onChange(of: Set(results.map(\.roomID)), initial: true) { _, rooms in
            membershipObservation = actions.observeMembership?(rooms) { membershipRevision &+= 1 }
        }
        .onDisappear { membershipObservation = nil }
        .sensoryFeedback(.error, trigger: openFailed)
        .accessibilityIdentifier("company.search.sheet")
    }

    private var loadMore: String {
        let key = "shared.matrix-company-copy.copy.searchLoadMore"
        return design.copy.contains(key) ? design.text(key)
            : design.text("src.matrix.mobile-copy.mobileScreensCopy.teamSpace.activity.loadMore")
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.subheadline)
            .foregroundStyle(atum.color(.soft, scheme: scheme))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }

    private func search(_ request: TeamSpaceMessageSearchState.Request?) async {
        guard let request, !Task.isCancelled else { return }
        let answer = await actions.search(companyID, request.term, request.continuation)
        guard !Task.isCancelled else { return }
        searchState.finish(request, answer: answer)
    }

    private func open(_ result: CompanySearchResult?) async {
        guard let result, !Task.isCancelled else { return }
        let outcome = await actions.open(result)
        guard !Task.isCancelled else { return }
        opening = nil
        switch outcome {
        case .opened: opened()
        case .failed: openFailed += 1
        case .superseded: break
        }
    }
}

// MARK: Channel opening

/// "Couldn’t open this channel." with Try again, under the channel that failed: one
/// line and one action (desktop `data-matrix-company-channel-pane="failed"`). The
/// phone's channel list is where the open was asked for, so the line sits there.
struct CompanyChannelFailedRow: View {
    let design: LiveDesign
    let retry: () -> Void

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var copy: TeamSpaceCopy { TeamSpaceCopy(design: design) }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { line; Spacer(minLength: 0); button }
            VStack(alignment: .leading, spacing: 8) { line; button }
        }
        .padding(.leading, 36)
        .frame(minHeight: 44)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("company.channel.failed")
    }

    private var line: some View {
        Text(verbatim: copy.channelFailed)
            .font(.subheadline)
            .foregroundStyle(atum.color(.ink, scheme: scheme))
            .accessibilityAddTraits(.isStaticText)
    }

    private var button: some View {
        Button(action: retry) {
            Text(verbatim: copy.tryAgain)
                .font(.subheadline.weight(.medium))
                .frame(minHeight: 32)
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("company.channel.retry")
    }
}

// MARK: Board views

/// A segmented choice drawn with buttons (desktop `ak-seg`). Its labels follow
/// Dynamic Type, which the system segmented control does not, and each segment
/// keeps a 44 pt target. The board's Board · List uses it, and so do the Team
/// Space pages at accessibility text sizes (`CompanyPagesBar`).
struct TeamSpaceSegments<Item: Hashable>: View {
    let design: LiveDesign
    let items: [Item]
    @Binding var selection: Item
    let title: (Item) -> String
    let identifier: (Item) -> String
    /// The group's spoken name.
    let label: String

    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }
    private var kit: AtumKit { design.kit }
    /// The selected segment's inset inside the track; its corner follows the track's.
    private static var inset: CGFloat { 2 }

    var body: some View {
        HStack(spacing: Self.inset) {
            ForEach(items, id: \.self) { item in
                let selected = selection == item
                Button {
                    selection = item
                } label: {
                    Text(verbatim: title(item))
                        .font(.subheadline.weight(selected ? .semibold : .regular))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, kit.space(.s3))
                        .padding(.vertical, kit.space(.s1))
                        .frame(minWidth: 44, minHeight: 44)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: kit.phoneRadius(.sm) - Self.inset, style: .continuous)
                                    .fill(atum.color(.ground, scheme: scheme))
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier(identifier(item))
            }
        }
        .padding(Self.inset)
        .background(atum.color(.cell, scheme: scheme),
                    in: RoundedRectangle(cornerRadius: kit.phoneRadius(.sm), style: .continuous))
        .motion(.quick, value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: label))
    }
}

/// Board · List and Mine over the Board page (desktop `company-board.tsx` header:
/// `ak-seg` with Board and List, then the Mine toggle once the viewer's member is
/// known). Drawn whether or not the board could be read, as the desktop draws it.
struct CompanyBoardControls: View {
    let design: LiveDesign
    /// The viewer's own member (desktop `viewerMemberRef`); nil leaves Mine off the bar.
    let viewer: String?
    @Binding var preference: CompanyBoardPreference

    @Environment(\.colorScheme) private var scheme
    private var copy: TeamSpaceCopy { TeamSpaceCopy(design: design) }
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    private var kit: AtumKit { design.kit }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: kit.space(.s3)) { views; mine }
                .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: kit.space(.s2)) {
                views
                mine
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, kit.space(.s4))
        .padding(.vertical, 6)
        .sensoryFeedback(.selection, trigger: preference.view)
    }

    private var views: some View {
        TeamSpaceSegments(design: design, items: Array(CompanyBoardView.allCases),
                          selection: Binding(get: { preference.view },
                                             set: { preference = preference.selecting($0) }),
                          title: { copy.boardView($0) },
                          identifier: { "company.board.view." + $0.rawValue },
                          label: copy.boardViews)
    }

    @ViewBuilder private var mine: some View {
        if viewer != nil {
            Toggle(isOn: Binding(get: { preference.mineOn(viewer: viewer) },
                                 set: { _ in preference = preference.togglingMine(viewer: viewer) })) {
                Text(verbatim: copy.mine)
                    .font(.subheadline)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("company.board.mine")
            .toggleStyle(.button)
            .buttonStyle(.bordered)
        }
    }
}
