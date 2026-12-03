import AtumChat
import XCTest

/// The phone's company board (first slice) on the real `TeamSpaceScreen` with the
/// scripted board (`-AtumScriptedBoard`): columns and list, a card's details, Assign
/// to me, a status change, accepting a Suggested card, and a stale edit showing the
/// card as it now stands. Screenshots in English, light and dark.
final class TeamSpaceBoardUITests: TranscriptUITestCase {
    @MainActor
    private func launch(dark: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AtumDebugTeamSpace", "-AtumScriptedBoard", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
               "-atum.appearance", dark ? "dark" : "light"]
            + probeArguments
        app.launch()
        XCTAssertTrue(element(app, "teamSpace.screen").waitForExistence(timeout: 15), "no Workplace")
        return app
    }

    @MainActor
    private func openBoard(_ app: XCUIApplication) {
        let board = companyViewMenuItem(app, id: "company.page.board", name: "Board")
        XCTAssertTrue(board.waitForExistence(timeout: 5), boundedHierarchy(app))
        board.tap()
        // The columns' own identifier is not exposed on the horizontal ScrollView
        // (the hosted hierarchy shows `teamSpace.screen` on it and no
        // `company.board.columns`), so the board is "up" when its first column is.
        XCTAssertTrue(element(app, "company.board.column.suggested").waitForExistence(timeout: 5), boundedHierarchy(app))
    }

    /// The horizontal ScrollView the columns live in: it carries `teamSpace.screen`.
    @MainActor
    private func columnsScroller(_ app: XCUIApplication) -> XCUIElement { element(app, "teamSpace.screen") }

    @MainActor
    private func openCard(_ app: XCUIApplication, _ suffix: String) {
        let card = element(app, "company.board.card.00000000-0000-4000-8000-00000000" + suffix)
        for _ in 0..<4 where !card.isHittable { columnsScroller(app).swipeLeft() }
        XCTAssertTrue(card.waitForExistence(timeout: 5), boundedHierarchy(app))
        card.tap()
        XCTAssertTrue(element(app, "company.board.card.sheet").waitForExistence(timeout: 5), boundedHierarchy(app))
    }

    @MainActor
    private func closeCard(_ app: XCUIApplication) {
        element(app, "company.board.card.close").tap()
        XCTAssertTrue(waitFor(3) { !self.element(app, "company.board.card.sheet").exists })
    }

    @MainActor
    func testTheBoardShowsCardsAndTakesTheSlicesEdits() throws {
        for dark in [false, true] {
            let app = launch(dark: dark)
            let tag = dark ? "dark" : "light"
            openBoard(app)
            XCTAssertTrue(element(app, "company.board.column.suggested").exists)
            keepScreenshot("board-columns-\(tag)", of: app)

            // A card's details: checklist, description and activity.
            openCard(app, "c002")
            XCTAssertTrue(element(app, "company.board.card.checklist").waitForExistence(timeout: 3))
            keepScreenshot("board-card-details-\(tag)", of: app)
            closeCard(app)
            guard !dark else { app.terminate(); continue }

            // Assign to me on an unowned card.
            openCard(app, "c003")
            let assign = element(app, "company.board.card.assignToMe")
            XCTAssertTrue(assign.waitForExistence(timeout: 3), boundedHierarchy(app))
            assign.tap()
            XCTAssertTrue(waitFor(3) { !assign.exists }, "Assign to me stays once you own the card")
            keepScreenshot("board-assigned-to-me-\(tag)", of: app)

            // Status change through the permission-aware menu.
            element(app, "company.board.card.status").tap()
            let move = element(app, "company.board.card.move.in_progress")
            XCTAssertTrue(move.waitForExistence(timeout: 3), boundedHierarchy(app))
            move.tap()
            XCTAssertTrue(waitFor(3) { (self.element(app, "company.board.card.status").value as? String) == "In progress" },
                          boundedHierarchy(app))
            closeCard(app)

            // A stale edit shows the card as it now stands.
            openCard(app, "c004")
            element(app, "company.board.card.status").tap()
            element(app, "company.board.card.move.blocked").tap()
            XCTAssertTrue(element(app, "company.board.card.notice").waitForExistence(timeout: 3), boundedHierarchy(app))
            keepScreenshot("board-changed-elsewhere-\(tag)", of: app)
            closeCard(app)

            // Accept the Chief of Staff's suggestion.
            openCard(app, "c001")
            element(app, "company.board.card.accept").tap()
            XCTAssertTrue(waitFor(3) { !self.element(app, "company.board.card.accept").exists }, boundedHierarchy(app))
            closeCard(app)

            // List and Mine.
            companyViewMenuItem(app, id: "company.board.view.list", name: "List").tap()
            // Any row proves the list is up; its own identifier is not relied on.
            let anyRow = app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier BEGINSWITH 'company.board.row.'")).firstMatch
            XCTAssertTrue(anyRow.waitForExistence(timeout: 3), boundedHierarchy(app))
            companyViewMenuItem(app, id: "company.board.mine", name: "Mine").tap()
            XCTAssertTrue(element(app, "company.board.row.00000000-0000-4000-8000-00000000c005")
                .waitForExistence(timeout: 3), boundedHierarchy(app))
            XCTAssertFalse(element(app, "company.board.row.00000000-0000-4000-8000-00000000c006").exists,
                           "Mine shows only your cards")
            keepScreenshot("board-list-mine-\(tag)", of: app)

            let edits = probeLines("team-actions.txt").map(\.text).filter { $0.hasPrefix("board ") }
            XCTAssertEqual(edits.count, 4, "\(edits)")
            app.terminate()
        }
    }
}
