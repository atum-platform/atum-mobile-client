/// Selects Featured previews from catalog-ordered, search-matched rows.
public enum StoreFeaturedSelection {
    // Plug-and-Play A5 `I-a6`: no app is named here. The rank is
    // 0: already in the person's chats, 1: an available app the platform
    // marks `roster_default`, 2: any other available app. Ties keep catalog
    // order, which the platform sorts by `roster_order` then `app_id`.
    private static let previewCount = 3

    /// The rank of one available app (lower first).
    public static func rank(isInChats: Bool, isRosterDefault: Bool) -> Int {
        if isInChats { return 0 }
        return isRosterDefault ? 1 : 2
    }

    public static func apps<App>(
        _ apps: [App], isInChats: (App) -> Bool, isRosterDefault: (App) -> Bool, isAvailable: (App) -> Bool
    ) -> [App] {
        // Explicitly stable: the catalog index breaks every tie.
        let ranked = apps.filter(isAvailable).enumerated().map { index, app in
            (rank: rank(isInChats: isInChats(app), isRosterDefault: isRosterDefault(app)), index: index, app: app)
        }.sorted { $0.rank != $1.rank ? $0.rank < $1.rank : $0.index < $1.index }
        return Array(ranked.prefix(previewCount).map(\.app))
    }

    public static func items<Item>(
        _ items: [Item], isFeatured: (Item) -> Bool, isAvailable: (Item) -> Bool
    ) -> [Item] {
        let available = items.filter(isAvailable)
        let ranked = available.filter(isFeatured) + available.filter { !isFeatured($0) }
        return Array(ranked.prefix(previewCount))
    }
}
