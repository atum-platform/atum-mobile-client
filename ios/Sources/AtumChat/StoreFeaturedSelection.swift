/// Selects Featured previews from catalog-ordered, search-matched rows.
public enum StoreFeaturedSelection {
    // The Apps catalog has no Discover rank. Keep the owner's one editorial
    // pick here until both clients can read a shared rank from the platform.
    private static let pinnedSlugs = ["moon"]
    private static let previewCount = 3

    public static func apps<App>(
        _ apps: [App], slug: (App) -> String, isInChats: (App) -> Bool, isAvailable: (App) -> Bool
    ) -> [App] {
        func rank(_ app: App) -> Int {
            pinnedSlugs.firstIndex(of: slug(app)) ?? (pinnedSlugs.count + (isInChats(app) ? 0 : 1))
        }

        // Swift's stable sort keeps catalog order within each rank.
        return Array(apps.filter(isAvailable).sorted { rank($0) < rank($1) }.prefix(previewCount))
    }

    public static func items<Item>(
        _ items: [Item], isFeatured: (Item) -> Bool, isAvailable: (Item) -> Bool
    ) -> [Item] {
        let available = items.filter(isAvailable)
        let ranked = available.filter(isFeatured) + available.filter { !isFeatured($0) }
        return Array(ranked.prefix(previewCount))
    }
}
