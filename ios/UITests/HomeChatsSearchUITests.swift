import AtumChat
import XCTest

/// SRCH1 (owner, 1 Dec 2026): Chats has no Filter button, and Search is a
/// full-screen experience. It has a close button, faces and recent chats
/// while empty, sectioned results, and a floating tab bar of result types.
final class HomeChatsSearchUITests: TranscriptUITestCase {
    @MainActor
    private func launchHome(extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
            + extra
            + probeArguments
        app.launch()
        return app
    }

    /// The UI test the lane asked for: open search, switch tab, close.
    @MainActor
    func testOpenSearchSwitchTabAndClose() {
        let app = launchHome(extra: ["-AtumScriptedMessageSearch"])
        let open = element(app, "home.search.open")
        XCTAssertTrue(open.waitForExistence(timeout: 15), boundedHierarchy(app))
        XCTAssertFalse(element(app, "home.filter").exists, "Chats keeps no Filter button")
        XCTAssertEqual(open.label, "Search everything")
        let chatsRootTab = app.buttons.matching(identifier: "phone.tab.chats").firstMatch
        // The tab identifiers are pinned on the UIKit bar after launch; wait for them.
        XCTAssertTrue(chatsRootTab.waitForExistence(timeout: 5), "the root tab bar shows on Chats")

        // Open: the field takes focus, the X and the result tabs appear, and
        // the root tab bar steps aside.
        open.tap()
        let field = element(app, "home.search")
        XCTAssertTrue(field.waitForExistence(timeout: 5), boundedHierarchy(app))
        let focused = NSPredicate(format: "hasKeyboardFocus == true")
        XCTAssertTrue(waitFor(5) { focused.evaluate(with: field) }, "the search field did not take focus")
        XCTAssertEqual(element(app, "home.search.close").label, "Close search")
        let chatsTab = element(app, "home.search.tab.chats")
        let assistantsTab = element(app, "home.search.tab.assistants")
        let appsTab = element(app, "home.search.tab.apps")
        let messagesTab = element(app, "home.search.tab.messages")
        for tab in [chatsTab, assistantsTab, appsTab, messagesTab] {
            XCTAssertTrue(tab.exists, boundedHierarchy(app))
        }
        XCTAssertTrue(chatsTab.isSelected, "search opens on Chats")
        XCTAssertTrue(waitFor(5) { !chatsRootTab.exists || !chatsRootTab.isHittable },
                      "the root tab bar stayed over the search")
        // Empty field: the faces row and Recent chats.
        XCTAssertTrue(element(app, "home.search.faces").waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertTrue(element(app, "home.section.recent").exists, boundedHierarchy(app))
        keepScreenshot("srch1-empty", of: app)

        // Switch tab: Assistants lists the assistants, and Chats lets go.
        field.typeText("\n")
        assistantsTab.tap()
        XCTAssertTrue(waitFor(5) { assistantsTab.isSelected && !chatsTab.isSelected })
        XCTAssertTrue(element(app, "home.section.assistants").waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertFalse(element(app, "home.search.faces").exists, "the faces belong to Chats")
        keepScreenshot("srch1-assistants", of: app)

        // Typing keeps the tab; Messages carries the private scope picker.
        field.tap()
        field.typeText("launch\n")
        messagesTab.tap()
        XCTAssertTrue(waitFor(5) { messagesTab.isSelected })
        XCTAssertTrue(element(app, "home.search.scope").waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertTrue(element(app, "home.messages.$luna-budget").waitForExistence(timeout: 15),
                      boundedHierarchy(app))
        XCTAssertEqual(field.value as? String, "launch", "the query survives a tab switch")
        keepScreenshot("srch1-messages", of: app)

        // Close: back to the roster, field gone, root tab bar back.
        element(app, "home.search.close").tap()
        XCTAssertTrue(waitFor(5) { !self.element(app, "home.search.screen").exists }, boundedHierarchy(app))
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        XCTAssertTrue(waitFor(5) { chatsRootTab.exists && chatsRootTab.isHittable }, "the root tab bar did not come back")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Luna'")).firstMatch.exists,
                      "the roster did not come back")

        // Reopening starts empty, on Chats.
        open.tap()
        XCTAssertTrue(waitFor(5) { chatsTab.isSelected })
        XCTAssertNotEqual(field.value as? String, "launch", "an old query came back")
    }

    /// A private search stays on Messages: leaving the tab goes back to
    /// plain search with the field cleared, so the private term never
    /// matches the roster on another tab.
    @MainActor
    func testLeavingMessagesEndsThePrivateScope() {
        let app = launchHome(extra: ["-AtumScriptedMessageSearch"])
        let open = element(app, "home.search.open")
        XCTAssertTrue(open.waitForExistence(timeout: 15), boundedHierarchy(app))
        open.tap()
        let field = element(app, "home.search")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        element(app, "home.search.tab.messages").tap()
        let scope = element(app, "home.search.scope")
        XCTAssertTrue(scope.waitForExistence(timeout: 5), boundedHierarchy(app))
        scope.buttons["Private · This device"].tap()
        XCTAssertTrue(waitFor(5) { field.placeholderValue == "Search private messages on this device" })
        field.typeText("launch\n")
        XCTAssertTrue(element(app, "home.messages.$lan-photos").waitForExistence(timeout: 15), boundedHierarchy(app))
        element(app, "home.search.tab.chats").tap()
        XCTAssertTrue(waitFor(5) { field.placeholderValue == "Search" }, "the private scope outlived its tab")
        XCTAssertNotEqual(field.value as? String, "launch", "the private term reached Chats")
    }

    /// SMALL1 (coordinator decision, 1 Dec 2026): Unread and Favourites,
    /// the filters the removed funnel held, are quick chips at the top of the
    /// empty Chats tab. A chip lists only its chats; a second tap clears it.
    @MainActor
    func testUnreadAndFavouritesChipsFilterTheChatsAndClearOnASecondTap() {
        let app = launchHome()
        let open = element(app, "home.search.open")
        XCTAssertTrue(open.waitForExistence(timeout: 15), boundedHierarchy(app))
        open.tap()
        let unread = element(app, "home.search.filter.unread")
        let favourites = element(app, "home.search.filter.favourites")
        XCTAssertTrue(unread.waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertTrue(favourites.exists, boundedHierarchy(app))
        XCTAssertEqual(unread.label, "Unread")
        XCTAssertEqual(favourites.label, "Favourites")
        XCTAssertFalse(unread.isSelected)
        XCTAssertTrue(element(app, "home.search.faces").exists, "nothing chosen: the faces row")
        XCTAssertFalse(element(app, "home.filter").exists, "no header filter button came back")

        // The search layer's rows only: the covered roster's rows stay in the
        // tree under the search with the same labels (r18 shard 3), so a
        // label query alone found the roster's read "Chị Mai" (r19 shard 2).
        func chat(_ name: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'home.search.row.' AND label BEGINSWITH %@",
                                             name)).firstMatch
        }

        // Unread: the chats with unread activity, nothing read.
        unread.tap()
        XCTAssertTrue(waitFor(5) { unread.isSelected }, boundedHierarchy(app))
        XCTAssertTrue(waitFor(5) { !self.element(app, "home.search.faces").exists }, "a chip replaces the faces")
        XCTAssertTrue(chat("Luna").waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertTrue(chat("Gia đình").exists, boundedHierarchy(app))
        XCTAssertFalse(chat("Chị Mai").exists, "a read chat is not under Unread")
        XCTAssertFalse(chat("Nhà phân tích").exists, "a read chat is not under Unread")
        keepScreenshot("small1-unread", of: app)

        // Favourites replaces Unread: only the favourite.
        favourites.tap()
        XCTAssertTrue(waitFor(5) { favourites.isSelected && !unread.isSelected }, boundedHierarchy(app))
        XCTAssertTrue(chat("Lan").waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertFalse(chat("Luna").exists, "Luna is not a favourite")

        // A second tap clears it: the faces and recents come back.
        favourites.tap()
        XCTAssertTrue(waitFor(5) { !favourites.isSelected }, boundedHierarchy(app))
        XCTAssertTrue(element(app, "home.search.faces").waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertTrue(element(app, "home.section.recent").exists, boundedHierarchy(app))
    }
}
