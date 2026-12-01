import AtumChat
import SwiftUI

// SRCH1: Chats search as a full-screen experience (owner, 1 Dec 2026, on
// TestFlight r17a). Tapping Search on Chats covers the roster with its own
// field and close button, a faces row and recent chats while the field is
// empty, sectioned results with "See all" while typing, and a floating glass
// tab bar that switches the result type. The behaviour follows the layout
// the owner pointed to in Telegram iOS; no Telegram code was read, copied or
// translated (GPL-2.0). Everything here is our own SwiftUI. The plan and
// inventory are in `docs/plans/srch1-chats-search.md`.
//
// This file holds the value policy and the self-contained pieces. The
// screen itself is in `HomeScreen.swift`, because it reuses the roster's
// row, result and opening code, which is private there.

/// The result types the floating tab bar switches between. Atum's types,
/// not Telegram's: Chats is every roster chat plus People and Team Space
/// channels, Assistants and Apps are the roster's own kinds (desktop's
/// roster labels), and Messages is message and file search.
enum HomeChatsSearchTab: String, CaseIterable, Identifiable, Hashable {
    case chats, assistants, apps, messages

    var id: String { rawValue }
}

/// One section inside a tab. The key of "See all" expansion is the tab and
/// the section together, so expanding Chats' People leaves Messages' Files
/// collapsed.
enum HomeChatsSearchSection: String, Hashable {
    case recent, chats, people, channels, assistants, apps, messages, files

    func key(in tab: HomeChatsSearchTab) -> String { "\(tab.rawValue).\(rawValue)" }
}

enum HomeChatsSearchPolicy {
    /// Faces in the empty state's horizontal row.
    static let faceLimit = 8
    /// Rows under "Recent chats" in the empty state.
    static let recentLimit = 8
    /// How many rows a section shows before "See all", when it shares its
    /// tab with another section.
    static let collapsedCount = 3
    /// Chats opened from search, kept in memory for this Home only.
    static let openedLimit = 12

    /// A real joined room that opens now: no invitation, catalog placeholder,
    /// Founder draft or waiting agent (the S16 `filterRow` gate).
    static func isOpenableRoom(_ row: HomeRow) -> Bool {
        row.filterRow.hasRoom
    }

    /// The empty state's faces: the person's favourites (`m.favourite`, the
    /// roster's pins and desktop's favourite flag) in roster order first,
    /// then the most recently active chats, so the row is never empty for a
    /// person who pinned nothing.
    static func faces(_ rows: [HomeRow], limit: Int = faceLimit) -> [HomeRow] {
        let openable = rows.filter(isOpenableRoom)
        let pinned = openable.filter(\.isPinned)
        let pinnedIDs = Set(pinned.map(\.id))
        let active = byRecentActivity(openable.filter { !pinnedIDs.contains($0.id) })
        return Array((pinned + active).prefix(limit))
    }

    /// "Recent chats": chats opened from search (most recent first), then
    /// the most recently active chats, leaving out the faces already shown.
    static func recents(_ rows: [HomeRow], opened: [String], excluding: Set<String>,
                        limit: Int = recentLimit) -> [HomeRow] {
        let openable = rows.filter(isOpenableRoom)
        let byRoom = Dictionary(openable.map { ($0.roomID, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = excluding
        var result = [HomeRow]()
        for roomID in opened {
            guard let row = byRoom[roomID], seen.insert(row.id).inserted else { continue }
            result.append(row)
        }
        for row in byRecentActivity(openable) where seen.insert(row.id).inserted {
            result.append(row)
        }
        return Array(result.prefix(limit))
    }

    /// Newest activity first; a chat with no activity keeps its roster
    /// place after every dated one.
    static func byRecentActivity(_ rows: [HomeRow]) -> [HomeRow] {
        rows.enumerated().sorted { lhs, rhs in
            switch (lhs.element.latestEventAt, rhs.element.latestEventAt) {
            case let (left?, right?) where left != right: left > right
            case (.some, nil): true
            case (nil, .some): false
            default: lhs.offset < rhs.offset
            }
        }.map(\.element)
    }

    /// A chat opened from search moves to the front of the recents.
    static func recordOpened(_ roomID: String, in opened: [String], limit: Int = openedLimit) -> [String] {
        Array(([roomID] + opened.filter { $0 != roomID }).prefix(limit))
    }

    /// The roster's own name and handle matches, in roster order (assistants
    /// first, as the roster draws them). An empty query matches nothing.
    static func matches(_ rows: [HomeRow], query: String, locale: Locale) -> [HomeRow] {
        let needle = HomeSearch.normalize(query, locale: locale)
        guard !needle.isEmpty else { return [] }
        let found = rows.filter {
            HomeSearch.normalize($0.name, locale: locale).contains(needle)
                || PersonHandleText.matches($0.handle, needle: needle)
        }
        return found.filter(\.kind.isAssistant) + found.filter { !$0.kind.isAssistant }
    }

    /// The rows a roster tab lists: every chat for Chats, only assistants or
    /// only apps for those tabs (an app not started yet included, so it can
    /// be started from here).
    static func rows(_ rows: [HomeRow], in tab: HomeChatsSearchTab) -> [HomeRow] {
        switch tab {
        case .chats: rows
        case .assistants: rows.filter(\.kind.isAssistant)
        case .apps: rows.filter { $0.kind == .app }
        case .messages: []
        }
    }

    /// Sections collapse to `collapsedCount` only when the tab shows more
    /// than one, so a tab with one list never hides it behind a tap.
    static func collapses(sectionCount: Int) -> Bool { sectionCount > 1 }

    /// The rows a section draws and whether "See all" is offered.
    static func visible<Item>(_ items: [Item], collapses: Bool, expanded: Bool,
                              limit: Int = collapsedCount) -> (shown: [Item], seeAll: Bool) {
        guard collapses, !expanded, items.count > limit else { return (items, false) }
        return (Array(items.prefix(limit)), true)
    }

    /// SMALL1 (coordinator decision, 1 Dec 2026): the S16 list filters that
    /// lost their home with the funnel, as quick chips on the Chats tab's
    /// empty state. All is the chips being off, so it has no chip.
    static let quickFilters: [ChatRoomListFilter] = [.unread, .favourites]

    /// The chips drawn: a filter with something to show (desktop offers only
    /// those, `ChatRoomListFilter.available`), and the chosen one even once
    /// it empties, so a tap can always turn it off.
    static func quickFilterChips(_ rows: [HomeRow], selected: ChatRoomListFilter?) -> [ChatRoomListFilter] {
        let available = ChatRoomListFilter.available(in: rows.map(\.filterRow))
        return quickFilters.filter { available.contains($0) || $0 == selected }
    }

    /// A tap on a chip chooses it; a tap on the chosen chip clears it.
    static func toggled(_ selected: ChatRoomListFilter?, tapping filter: ChatRoomListFilter) -> ChatRoomListFilter? {
        selected == filter ? nil : filter
    }

    /// The chats a chip shows, in roster order (assistants first, as the
    /// roster draws them), through the same S16 rule the funnel used.
    static func quickFiltered(_ rows: [HomeRow], by filter: ChatRoomListFilter) -> [HomeRow] {
        let found = rows.filter { filter.includes($0.filterRow) }
        return found.filter(\.kind.isAssistant) + found.filter { !$0.kind.isAssistant }
    }

    /// Leaving Messages while it searches this device goes back to plain
    /// search (which clears the field): a private term never stays where the
    /// other tabs would match it against the roster and remote sources.
    static func scopeAfterLeaving(_ tab: HomeChatsSearchTab, to next: HomeChatsSearchTab,
                                  scope: GlobalChatSearchScope) -> GlobalChatSearchScope? {
        tab == .messages && next != .messages && scope == .deviceOnly ? .plain : nil
    }
}

/// The floating glass tab bar at the foot of the search: one capsule of
/// segments over the results, which scroll under it. The selected segment
/// sits on the Kit selection fill and reads as selected. At sizes where the
/// four names do not fit across, the bar scrolls sideways instead.
struct HomeChatsSearchTabBar: View {
    let design: LiveDesign
    let tabs: [HomeChatsSearchTab]
    @Binding var selection: HomeChatsSearchTab
    let title: (HomeChatsSearchTab) -> String
    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            segments
            ScrollView(.horizontal, showsIndicators: false) {
                segments
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(.horizontal, atum.kit.space(.s4))
        .padding(.bottom, atum.kit.space(.s2))
    }

    private var segments: some View {
        HStack(spacing: 0) {
            ForEach(tabs) { tab in
                segment(tab)
            }
        }
        .padding(atum.kit.space(.s1))
        .modifier(LiveGlass(design: design, radius: 26))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.search.tabs")
    }

    private func segment(_ tab: HomeChatsSearchTab) -> some View {
        let selected = tab == selection
        return Button {
            guard !selected else { return }
            selection = tab
        } label: {
            Text(verbatim: title(tab))
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, atum.kit.space(.s4))
                .frame(minHeight: 44)
                .background {
                    if selected {
                        Capsule().fill(atum.kitColor(.fillSelected, scheme: scheme))
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(atum.color(selected ? .ink : .muted, scheme: scheme))
        .motion(.quick, value: selected)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("home.search.tab.\(tab.rawValue)")
    }
}

/// SMALL1: the Unread and Favourites quick chips at the top of the Chats
/// tab's empty state. Each is a capsule like the tab bar's segments: the
/// Kit's quiet fill at rest, its selection fill while chosen, read as a
/// selected button. A tap chooses one; a tap on the chosen chip clears it.
struct HomeChatsSearchQuickFilters: View {
    let design: LiveDesign
    let filters: [ChatRoomListFilter]
    let selected: ChatRoomListFilter?
    let title: (ChatRoomListFilter) -> String
    let tap: (ChatRoomListFilter) -> Void
    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: atum.kit.space(.s2)) {
                ForEach(filters, id: \.self) { chip($0) }
            }
            .padding(.horizontal, atum.kit.space(.s4))
        }
        .scrollBounceBehavior(.basedOnSize)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.search.filters")
    }

    private func chip(_ filter: ChatRoomListFilter) -> some View {
        let isOn = filter == selected
        return Button { tap(filter) } label: {
            Text(verbatim: title(filter))
                .font(.subheadline.weight(isOn ? .semibold : .regular))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, atum.kit.space(.s4))
                .frame(minHeight: 44)
                .background(atum.kitColor(isOn ? .fillSelected : .fillQuiet, scheme: scheme), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(atum.color(isOn ? .ink : .muted, scheme: scheme))
        .motion(.quick, value: isOn)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier("home.search.filter.\(filter.rawValue)")
    }
}

/// The empty state's faces: a horizontal row of chats, each its face and a
/// short name, opening the chat.
struct HomeChatsSearchFaces: View {
    let design: LiveDesign
    let rows: [HomeRow]
    let loadMatrixThumbnail: ((String, Int) async -> Data?)?
    let open: (HomeRow) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .caption) private var column: CGFloat = 68
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: atum.kit.space(.s2)) {
                ForEach(rows) { row in
                    Button { open(row) } label: {
                        VStack(spacing: atum.kit.space(.s1)) {
                            HomeAvatar(row: row, size: 52, loadMatrixThumbnail: loadMatrixThumbnail)
                                .accessibilityHidden(true)
                            Text(verbatim: row.name)
                                .font(.caption)
                                .foregroundStyle(atum.color(.ink, scheme: scheme))
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 2)
                                .multilineTextAlignment(.center)
                        }
                        .frame(width: column)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: row.name))
                    .accessibilityIdentifier("home.search.face.\(row.roomID)")
                }
            }
            .padding(.horizontal, atum.kit.space(.s4))
        }
        .scrollBounceBehavior(.basedOnSize)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.search.faces")
    }
}

/// A section title in the search, with "See all" trailing when the section
/// holds more than it shows.
struct HomeChatsSearchSectionHeader: View {
    let design: LiveDesign
    let title: String
    let id: String
    var seeAllTitle: String?
    var seeAll: (() -> Void)?
    @Environment(\.colorScheme) private var scheme
    private var atum: AtumVisualSystem { AtumVisualSystem(design: design) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: atum.kit.space(.s2)) {
            Text(verbatim: title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(atum.color(.muted, scheme: scheme))
                .textCase(nil)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("home.section.\(id)")
            if let seeAll, let seeAllTitle {
                Button(action: seeAll) {
                    Text(verbatim: seeAllTitle)
                        .font(.footnote)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(atum.color(.ink, scheme: scheme))
                .accessibilityIdentifier("home.section.\(id).seeAll")
            }
        }
        .padding(.top, atum.kit.space(.s3))
    }
}
