import XCTest
@testable import AtumChat

final class StoreFeaturedSelectionTests: XCTestCase {
    private struct App {
        let slug: String
        var inChats = false
        var available = true
        var rosterDefault = false
    }

    private func featured(_ apps: [App]) -> [String] {
        StoreFeaturedSelection.apps(apps, isInChats: \.inChats, isRosterDefault: \.rosterDefault,
                                    isAvailable: \.available)
            .map(\.slug)
    }

    func testRankIsExact() {
        XCTAssertEqual(StoreFeaturedSelection.rank(isInChats: true, isRosterDefault: false), 0)
        XCTAssertEqual(StoreFeaturedSelection.rank(isInChats: true, isRosterDefault: true), 0)
        XCTAssertEqual(StoreFeaturedSelection.rank(isInChats: false, isRosterDefault: true), 1)
        XCTAssertEqual(StoreFeaturedSelection.rank(isInChats: false, isRosterDefault: false), 2)
    }

    func testNoAppIsPinnedAndTiesKeepCatalogOrder() {
        let apps = [App(slug: "add-first"), App(slug: "chat-first", inChats: true),
                    App(slug: "moon"), App(slug: "chat-second", inChats: true),
                    App(slug: "chat-third", inChats: true)]
        XCTAssertEqual(featured(apps), ["chat-first", "chat-second", "chat-third"])
    }

    func testRosterDefaultRanksAfterChatsAndBeforeOtherApps() {
        let apps = [App(slug: "plain-first"), App(slug: "default-first", rosterDefault: true),
                    App(slug: "chat", inChats: true), App(slug: "plain-second"),
                    App(slug: "default-second", rosterDefault: true)]
        XCTAssertEqual(featured(apps), ["chat", "default-first", "default-second"])
    }

    func testWithoutDefaultsTheRankCollapsesToChatsThenCatalogOrderAndFillsToThree() {
        let apps = [App(slug: "a"), App(slug: "b", inChats: true), App(slug: "c"), App(slug: "d")]
        XCTAssertEqual(featured(apps), ["b", "a", "c"])
    }

    func testUnavailableAppsAreNeverFeatured() {
        let apps = [App(slug: "add-first"), App(slug: "moon", inChats: true, available: false),
                    App(slug: "default", available: false, rosterDefault: true),
                    App(slug: "add-second"), App(slug: "chat", inChats: true)]
        XCTAssertEqual(featured(apps), ["chat", "add-first", "add-second"])
    }

    /// The production catalog in platform order (`roster_order` then
    /// `app_id`): troly 0, moon 1, andy 2, skinexa 5, with the bundled
    /// `roster_default` (Skinexa only). Recorded in
    /// `docs/plug-and-play-a5-ios-1214.md`.
    func testProductionCatalogSelection() {
        let catalog = [App(slug: "troly"), App(slug: "moon"), App(slug: "andy"),
                       App(slug: "skinexa", rosterDefault: true)]
        XCTAssertEqual(featured(catalog), ["skinexa", "troly", "moon"], "nothing in chats yet")
        var moonChat = catalog
        moonChat[1].inChats = true
        XCTAssertEqual(featured(moonChat), ["moon", "skinexa", "troly"])
        var noTroly = catalog
        noTroly[0].available = false
        XCTAssertEqual(featured(noTroly), ["skinexa", "moon", "andy"], "troly not startable on the phone")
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
