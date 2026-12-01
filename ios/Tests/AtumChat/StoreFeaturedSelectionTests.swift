import XCTest
@testable import AtumChat

final class StoreFeaturedSelectionTests: XCTestCase {
    private struct App {
        let slug: String
        var inChats = false
        var available = true
    }

    private func featured(_ apps: [App]) -> [String] {
        StoreFeaturedSelection.apps(apps, slug: \.slug, isInChats: \.inChats, isAvailable: \.available)
            .map(\.slug)
    }

    func testMoonLeadsAndDesktopGroupsKeepCatalogOrderWithinThePreview() {
        let apps = [App(slug: "add-first"), App(slug: "chat-first", inChats: true),
                    App(slug: "moon"), App(slug: "chat-second", inChats: true),
                    App(slug: "chat-third", inChats: true)]

        XCTAssertEqual(featured(apps), ["moon", "chat-first", "chat-second"])
    }

    func testUnavailableMoonUsesDesktopGroupOrderAndAvailableFallback() {
        let apps = [App(slug: "add-first"), App(slug: "moon", inChats: true, available: false),
                    App(slug: "add-second"), App(slug: "chat", inChats: true)]

        XCTAssertEqual(featured(apps), ["chat", "add-first", "add-second"])
    }

    func testPreviewIsEmptyWithoutAvailableApps() {
        XCTAssertEqual(featured([App(slug: "moon", available: false)]), [])
        XCTAssertEqual(featured([]), [])
    }

    func testItemsKeepProviderOrderWithinFeaturedAndAvailableGroups() {
        struct Item {
            let id: String
            var featured = false
            var available = true
        }
        let items = [Item(id: "plain-first"), Item(id: "soon", featured: true, available: false),
                     Item(id: "plain-second"), Item(id: "pick-first", featured: true),
                     Item(id: "pick-second", featured: true)]
        let picks = StoreFeaturedSelection.items(items, isFeatured: \.featured, isAvailable: \.available)
        XCTAssertEqual(picks.map(\.id), ["pick-first", "pick-second", "plain-first"])
        XCTAssertTrue(StoreFeaturedSelection.items([items[1]], isFeatured: \.featured,
                                                   isAvailable: \.available).isEmpty)
    }
}
