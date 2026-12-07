import AtumChat
import XCTest

/// W4-E7: the Team Space revamp (desktop #114) on the real `TeamSpaceScreen` with
/// scripted data, in English and Vietnamese, light and dark: a failed channel open
/// says so under its row and Try again opens it; Chat · Board is a tab strip under
/// the root row and the Board page's toolbar has Board · List and Mine
/// (UI-TEAMSPACE-REVAMP); the header box offers "Search “…”", which shows the company's messages and
/// opens one, and says "No matches" when it filters everything out.
final class TeamSpaceRevampUITests: TranscriptUITestCase {
    private struct Words {
        let channelFailed: String
        let tryAgain: String
        let chat: String
        let board: String
        let list: String
        let mine: String
        let boardUnavailable: String
        let searchMessagesFor: String
        let noMatches: String
        let search: String
    }

    private let words: [String: Words] = [
        "en": Words(channelFailed: "Couldn’t open this channel.", tryAgain: "Try again", chat: "Chat",
                    board: "Board", list: "List", mine: "Mine", boardUnavailable: "Board is unavailable.",
                    searchMessagesFor: "Search messages for “launch”", noMatches: "No matches", search: "Search"),
        "vi": Words(channelFailed: "Không mở được kênh này.", tryAgain: "Thử lại", chat: "Trò chuyện",
                    board: "Bảng", list: "Danh sách", mine: "Của tôi",
                    boardUnavailable: "Không tải được bảng.",
                    searchMessagesFor: "Tìm tin nhắn có “launch”", noMatches: "Không có kết quả phù hợp",
                    search: "Tìm kiếm"),
    ]

    @MainActor
    private func launch(language: String, dark: Bool,
                        contentSize: String = "UICTContentSizeCategoryL") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AtumDebugTeamSpace", "-AppleLanguages", "(\(language))",
               "-AppleLocale", language == "vi" ? "vi_VN" : "en_US",
               "-UIPreferredContentSizeCategoryName", contentSize,
               // The app's own appearance setting: the simulator's appearance alone left the
               // first dark captures light.
               "-atum.appearance", dark ? "dark" : "light"]
            + probeArguments
        app.launch()
        XCTAssertTrue(element(app, "teamSpace.screen").waitForExistence(timeout: 15), "no Workplace")
        return app
    }

    /// A page tab under the root row, by identifier, else by its name in the strip.
    @MainActor
    private func pageTab(_ app: XCUIApplication, _ tab: String, name: String) -> XCUIElement {
        let byID = app.buttons.matching(identifier: "company.page." + tab).firstMatch
        if byID.waitForExistence(timeout: 3) { return byID }
        return element(app, "company.pages").buttons[name]
    }

    /// A Board toolbar control (Board · List, or Mine, a button-style toggle that
    /// XCUITest may report as a switch), by identifier, else by name.
    @MainActor
    private func boardControl(_ app: XCUIApplication, id: String, name: String) -> XCUIElement {
        let byID = app.buttons.matching(identifier: id).firstMatch
        if byID.waitForExistence(timeout: 3) { return byID }
        let switchByID = app.switches.matching(identifier: id).firstMatch
        if switchByID.exists { return switchByID }
        return app.switches[name].exists ? app.switches[name] : app.buttons[name]
    }

    /// A tab, a segment or a button-style toggle is chosen or on.
    @MainActor
    private func isOn(_ control: XCUIElement) -> Bool {
        control.isSelected || (control.value as? String) == "1"
    }

    /// UI-TEAMSPACE-REVAMP: the page tabs and the Board toolbar keep 44 pt
    /// targets at AX sizes (their text stops growing at AX2; the Large Content
    /// Viewer shows a tab beyond it).
    @MainActor
    func testBoardControlsHave44PointTargetsAtAccessibilityTextSize() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "iPhone list")
        let app = launch(language: "vi", dark: false, contentSize: "UICTContentSizeCategoryAccessibilityXXXL")
        let expected = try XCTUnwrap(words["vi"])
        let chat = pageTab(app, "chat", name: expected.chat)
        let board = pageTab(app, "board", name: expected.board)
        XCTAssertTrue(board.waitForExistence(timeout: 5), boundedHierarchy(app))
        checkTarget(chat, app)
        checkTarget(board, app)
        board.tap()
        XCTAssertTrue(waitFor(3) { self.isOn(board) }, boundedHierarchy(app))
        let list = boardControl(app, id: "company.board.view.list", name: expected.list)
        XCTAssertTrue(list.waitForExistence(timeout: 5), boundedHierarchy(app))
        let mine = boardControl(app, id: "company.board.mine", name: expected.mine)
        XCTAssertTrue(mine.waitForExistence(timeout: 5), boundedHierarchy(app))
        checkTarget(list, app)
        checkTarget(mine, app)
        XCTAssertTrue(mine.label.contains(expected.mine), "Mine title truncated or missing: \(mine.label)")
        XCTAssertGreaterThanOrEqual(mine.frame.width, 44, mine.label)
        XCTAssertFalse(list.frame.intersects(mine.frame), "Board/List and Mine overlapped at AX XXXL")
        keepScreenshot("ui-teamspace-revamp-board-toolbar-ax", of: app)
        mine.tap()
        XCTAssertTrue(waitFor(3) { self.isOn(mine) }, "Mine did not turn on: \(boundedHierarchy(app))")
    }

    /// A tab or toolbar control at AX XXXL: on screen, hittable, at least 44 pt tall.
    @MainActor
    private func checkTarget(_ control: XCUIElement, _ app: XCUIApplication) {
        XCTAssertTrue(control.isHittable, "\(control.label): \(boundedHierarchy(app))")
        XCTAssertGreaterThanOrEqual(control.frame.height, 44, control.label)
        XCTAssertTrue(app.frame.contains(control.frame), control.label)
    }

    @MainActor
    func testRevampWalkInEnglishAndVietnameseLightAndDark() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "iPhone list")
        addTeardownBlock { XCUIDevice.shared.appearance = .light }
        for language in ["en", "vi"] {
            for appearance in [XCUIDevice.Appearance.light, .dark] {
                XCUIDevice.shared.appearance = appearance
                let tag = "\(language)-\(appearance == .dark ? "dark" : "light")"
                let expected = try XCTUnwrap(words[language])
                let app = launch(language: language, dark: appearance == .dark)
                checkChannelRetry(app, expected: expected, tag: tag)
                checkBoardViews(app, expected: expected, tag: tag)
                checkHeaderSearch(app, expected: expected, tag: tag)
                app.terminate()
                XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
            }
        }
    }

    /// #design fails once: the line and Try again sit under it; Try again opens it.
    @MainActor
    private func checkChannelRetry(_ app: XCUIApplication, expected: Words, tag: String) {
        // The probe folder is this test's, shared by its four launches: count what this one adds.
        let designOpens = { self.probeLines("team-actions.txt").filter { $0.text == "open-channel !design:atum.test" }.count }
        let before = designOpens()
        let channel = app.buttons.matching(identifier: "company.channel.design").firstMatch
        // On a short screen (the hosted iPhone 16e) #design is below the fold, and the
        // List makes its row only once it scrolls near: scroll until it exists.
        XCTAssertTrue(app.buttons.matching(identifier: "company.channel.general").firstMatch
            .waitForExistence(timeout: 5), boundedHierarchy(app))
        for _ in 0..<6 where !clearOfTabBar(app, channel) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(channel.waitForExistence(timeout: 2), boundedHierarchy(app))
        channel.tap()
        XCTAssertTrue(waitFor(3) { designOpens() - before == 1 }, "the tap did not ask to open #design")
        XCTAssertFalse(element(app, "teamSpace.scripted.destination").exists, "a failed open pushed")
        // #design is the last row on a 6.1" screen; the line under it is made once the List
        // scrolls it on screen.
        let retry = app.buttons.matching(identifier: "company.channel.retry").firstMatch
        for _ in 0..<4 where !clearOfTabBar(app, retry) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(retry.waitForExistence(timeout: 3), "no failed line: \(boundedHierarchy(app))")
        XCTAssertTrue(element(app, "company.channel.failed").exists, boundedHierarchy(app))
        XCTAssertTrue(app.staticTexts[expected.channelFailed].exists, boundedHierarchy(app))
        keepScreenshot("w4-e7-channel-failed-\(tag)", of: app)

        XCTAssertEqual(retry.label, expected.tryAgain)
        retry.tap()
        XCTAssertTrue(element(app, "teamSpace.scripted.destination").waitForExistence(timeout: 3),
                      "Try again did not open the channel")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(waitFor(3) { self.element(app, "company.channel.design").exists }, "Back did not return")
        XCTAssertFalse(element(app, "company.channel.failed").exists, "the opened channel kept its failure")
        XCTAssertEqual(designOpens() - before, 2, "one failed open and one retry")
        app.swipeDown(velocity: .fast)
    }

    /// Chat · Board as tabs under the root row; Board · List and Mine on the
    /// Board page's toolbar, over the board's unavailable state (desktop
    /// `company-space-tabs.tsx` and the `company-board.tsx` header).
    @MainActor
    private func checkBoardViews(_ app: XCUIApplication, expected: Words, tag: String) {
        let tabs = element(app, "company.pages")
        XCTAssertTrue(tabs.waitForExistence(timeout: 3), boundedHierarchy(app))
        let header = element(app, "phone.rootHeader")
        XCTAssertGreaterThanOrEqual(tabs.frame.minY, header.frame.maxY - 1, "the tabs sit under the root row")
        let chat = pageTab(app, "chat", name: expected.chat)
        let boardPage = pageTab(app, "board", name: expected.board)
        XCTAssertTrue(isOn(chat), "Chat is the first page")
        XCTAssertFalse(isOn(boardPage))
        XCTAssertFalse(app.buttons.matching(identifier: "company.board.view.list").firstMatch.exists,
                       "Board views stay on the Board page")
        keepScreenshot("ui-teamspace-revamp-chat-\(tag)", of: app)
        boardPage.tap()
        XCTAssertTrue(waitFor(3) { self.isOn(boardPage) && !self.isOn(chat) }, "Board not chosen")
        // The board's own unavailable state (the phone has no board read).
        XCTAssertTrue(app.staticTexts[expected.boardUnavailable].waitForExistence(timeout: 3), boundedHierarchy(app))

        let toolbar = element(app, "company.board.toolbar")
        XCTAssertTrue(toolbar.waitForExistence(timeout: 3), boundedHierarchy(app))
        XCTAssertGreaterThanOrEqual(toolbar.frame.minY, tabs.frame.maxY - 1, "the toolbar is under the tabs")
        let boardView = boardControl(app, id: "company.board.view.board", name: expected.board)
        let list = boardControl(app, id: "company.board.view.list", name: expected.list)
        XCTAssertTrue(list.waitForExistence(timeout: 3), boundedHierarchy(app))
        XCTAssertTrue(isOn(boardView), "Board is the first board view")
        keepScreenshot("ui-teamspace-revamp-board-\(tag)", of: app)
        list.tap()
        XCTAssertTrue(waitFor(3) { self.isOn(list) && !self.isOn(boardView) }, "List not chosen")
        let mine = boardControl(app, id: "company.board.mine", name: expected.mine)
        XCTAssertTrue(mine.waitForExistence(timeout: 3), boundedHierarchy(app))
        XCTAssertFalse(isOn(mine))
        mine.tap()
        XCTAssertTrue(waitFor(3) { self.isOn(mine) }, "Mine did not turn on")
        keepScreenshot("w4-e7-board-list-mine-\(tag)", of: app)

        chat.tap()
        XCTAssertTrue(element(app, "company.channel.general").waitForExistence(timeout: 3))
        // The page keeps its choices for the session.
        boardPage.tap()
        XCTAssertTrue(waitFor(3) {
            self.isOn(self.boardControl(app, id: "company.board.view.list", name: expected.list))
                && self.isOn(self.boardControl(app, id: "company.board.mine", name: expected.mine))
        }, "Board · List and Mine were not kept")
        chat.tap()
        XCTAssertTrue(element(app, "company.channel.general").waitForExistence(timeout: 3))
    }

    /// The header box: nothing matched says so; "Search “launch”" opens the results
    /// sheet, which searched the open company, and a result opens its channel.
    @MainActor
    private func checkHeaderSearch(_ app: XCUIApplication, expected: Words, tag: String) {
        XCTAssertTrue(element(app, "company.channel.general").waitForExistence(timeout: 3))
        // SMALL1: the field is in the root header row, not a drawer.
        let field = element(app, "company.search")
        XCTAssertTrue(field.waitForExistence(timeout: 3), boundedHierarchy(app))
        field.tap()
        field.typeText("zzqx")
        XCTAssertTrue(app.staticTexts[expected.noMatches].waitForExistence(timeout: 3), boundedHierarchy(app))
        element(app, "company.search.clear").tap()

        field.typeText("launch")
        let row = app.buttons.matching(identifier: "company.search.messages").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 3), boundedHierarchy(app))
        XCTAssertEqual(row.label, expected.searchMessagesFor)
        keepScreenshot("w4-e7-search-row-\(tag)", of: app)
        row.tap()

        // The results sheet draws no "Search" title (owner, 29 Nov 2026): it
        // is found by its close button.
        XCTAssertTrue(app.buttons.matching(identifier: "company.search.close").firstMatch
            .waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertFalse(app.navigationBars.staticTexts[expected.search].exists, boundedHierarchy(app))
        let result = app.buttons.matching(identifier: "company.search.result.$scripted-launch-date").firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 3), boundedHierarchy(app))
        XCTAssertTrue(probeLines("team-actions.txt").contains { $0.text == "search anka launch" })
        keepScreenshot("w4-e7-search-results-\(tag)", of: app)
        result.tap()
        XCTAssertTrue(element(app, "teamSpace.scripted.destination").waitForExistence(timeout: 5),
                      "the result did not open its channel")
        XCTAssertTrue(probeLines("team-actions.txt").contains { $0.text == "search-open $scripted-launch-date" })
    }
}
