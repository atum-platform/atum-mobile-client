/// Applies one filter to each existing room-list section. The caller keeps
/// its row IDs, section order and unfiltered scroll anchor.
public enum ChatRoomListFilter: String, CaseIterable, Sendable {
    case all, unread, favourites

    public struct Row: Sendable {
        public let hasRoom: Bool
        public let badge: Badge.Input
        public let isFavourite: Bool

        public init(hasRoom: Bool, badge: Badge.Input, isFavourite: Bool) {
            self.hasRoom = hasRoom
            self.badge = badge
            self.isFavourite = isFavourite
        }
    }

    public func includes(_ row: Row) -> Bool {
        switch self {
        case .all: true
        case .unread: row.hasRoom && Badge.mark(for: row.badge) != .none
        case .favourites: row.hasRoom && row.isFavourite
        }
    }

    public static func available(in rows: [Row]) -> [Self] {
        allCases.filter { filter in filter == .all || rows.contains(where: filter.includes) }
    }

    public func effective(in available: [Self]) -> Self {
        available.contains(self) ? self : .all
    }
}

/// The roster's one filter menu (desktop #190 `roster-filter-button.tsx`): one
/// list filter at a time, then, wherever private search is offered, "Search
/// in" with Plain chats and Private · This device. The search scope lives in
/// this menu, never as a raw row on the roster. Plain values; Home draws them.
public struct ChatRoomListFilterMenu: Equatable, Sendable {
    /// The list filter in force, already `effective`; All while the list
    /// filter is not offered.
    public let selection: ChatRoomListFilter
    /// The filters past All that have something to show (desktop offers only
    /// those). Empty while the list filter is not offered.
    public let choices: [ChatRoomListFilter]
    /// The list filter group is offered: not while search is open (search
    /// looks through every chat) and not before the roster has rows.
    public let offersListFilter: Bool
    /// What the search looks through; nil when there is no private search.
    public let searchScope: GlobalChatSearchScope?

    public init(selection: ChatRoomListFilter, available: [ChatRoomListFilter], offersListFilter: Bool,
                searchScope: GlobalChatSearchScope?) {
        self.offersListFilter = offersListFilter
        self.selection = offersListFilter ? selection.effective(in: available) : .all
        choices = offersListFilter ? available.filter { $0 != .all } : []
        self.searchScope = searchScope
    }

    /// Desktop disables the funnel only when it has neither a filter to pick
    /// nor a search scope; "Search in" alone keeps it available.
    public var isEnabled: Bool { !choices.isEmpty || searchScope != nil }

    public var isPrivateSearch: Bool { searchScope == .deviceOnly }

    /// Desktop `data-active`: a filter past All, or the private scope.
    public var isActive: Bool { selection != .all || isPrivateSearch }

    /// What is chosen, in desktop's label order (the filter, then the private
    /// scope), for the funnel's spoken value; empty when nothing is.
    public func chosen(filter: (ChatRoomListFilter) -> String, device: String) -> [String] {
        var names = [String]()
        if selection != .all { names.append(filter(selection)) }
        if isPrivateSearch { names.append(device) }
        return names
    }
}
