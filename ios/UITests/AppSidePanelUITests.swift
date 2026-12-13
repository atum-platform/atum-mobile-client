import AtumChat
import XCTest

/// AS-11: an app chat's side panel shows the app's pages (desktop
/// `matrix/app-bots/panel.tsx`), and an app row's "Info" opens the official app
/// card (`assistant-card/app-card.tsx`). Scripted chats and Home only:
/// `-AtumScriptedAppPanel <mode>` supplies a synthetic Moon manifest.
final class AppSidePanelUITests: TranscriptUITestCase {
    @MainActor private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    @MainActor
    private func launchMoonPanel(_ mode: String, manage: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.botMoonNotice.rawValue)
            + (manage.map { [AtumLaunchArguments.scriptedAppManageFlag, $0] } ?? [])
            + [AtumLaunchArguments.scriptedAppPanelFlag, mode,
               "-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
            + probeArguments
        app.launch()
        let title = element(app, "chat.title")
        XCTAssertTrue(title.waitForExistence(timeout: 15), "no chat title: \(boundedHierarchy(app))")
        title.tap()
        XCTAssertTrue(element(app, "info.sheet").waitForExistence(timeout: 3), boundedHierarchy(app))
        return app
    }

    @MainActor
    private func reveal(_ target: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<3 where !target.isHittable {
            element(app, "info.sheet").swipeUp()
        }
    }

    /// The declared pages, in their declared order, after the header; the chat
    /// itself is not repeated. Every declared page opens (commerce pages excepted).
    @MainActor
    func testAppPanelListsDeclaredPagesAndOpensAnAdmittedOne() throws {
        try XCTSkipIf(isPad, "iPhone sheet")
        let app = launchMoonPanel("pages")
        let readings = element(app, "info.app.page.readings")
        XCTAssertTrue(readings.waitForExistence(timeout: 3), boundedHierarchy(app))
        for id in ["library", "match", "tarot"] {
            XCTAssertTrue(element(app, "info.app.page." + id).exists, id)
            XCTAssertTrue(element(app, "info.app.page." + id).isEnabled, "\(id) does not open on the phone")
        }
        XCTAssertFalse(element(app, "info.app.page.chat").exists, "the chat is offered as a page")
        // The declared order must form one full-width group with inset dividers.
        let rows = ["readings", "library", "match", "tarot"].map { element(app, "info.app.page." + $0).frame }
        let sheet = element(app, "info.sheet").frame
        for row in rows {
            XCTAssertEqual(row.minX, rows[0].minX, accuracy: 0.5)
            XCTAssertEqual(row.width, rows[0].width, accuracy: 0.5)
            XCTAssertGreaterThanOrEqual(row.height, 44)
            XCTAssertGreaterThanOrEqual(row.width, sheet.width - 48)
            XCTAssertEqual(row.midX, sheet.midX, accuracy: 1)
        }
        for (upper, lower) in zip(rows, rows.dropFirst()) {
            XCTAssertEqual(lower.minY, upper.maxY, accuracy: 1, "rows must meet at a hairline")
        }
        XCTAssertTrue(app.buttons["Luận Giải"].exists, boundedHierarchy(app))
        // The phone's chat controls stay below the pages. The panel is a list,
        // which builds the controls' row once it is on screen: raise the panel.
        let pin = element(app, "info.pin")
        for _ in 0..<3 where !(pin.exists && pin.isHittable) { element(app, "info.sheet").swipeUp() }
        XCTAssertGreaterThan(pin.frame.minY, element(app, "info.app.page.tarot").frame.minY)
        keepScreenshot("as11-app-panel-pages-vi", of: app)

        reveal(readings, in: app)
        XCTAssertTrue(readings.isEnabled)
        readings.tap()
        XCTAssertTrue(element(app, "info.app.page.failed").waitForExistence(timeout: 3), boundedHierarchy(app))
        // A failed page's bar draws no title (the sheet shows the page's
        // title only while it loads or once the page names itself).
        XCTAssertFalse(app.navigationBars.staticTexts["Luận Giải"].exists, boundedHierarchy(app))
        XCTAssertTrue(app.staticTexts["Không mở được trang này."].exists)
        XCTAssertEqual(probeLines("app-panel.txt").map(\.text).filter { $0.hasPrefix("launch") }, ["launch readings"])
        keepScreenshot("as11-app-panel-page-failed-vi", of: app)

        element(app, "info.app.page.retry").tap()
        XCTAssertTrue(waitFor(3) {
            self.probeLines("app-panel.txt").map(\.text).filter { $0.hasPrefix("launch") }.count == 2
        }, "Retry did not open the page again")
        XCTAssertTrue(element(app, "info.app.page.failed").waitForExistence(timeout: 3))

        // A4-S1I: the page opens in the in-app browser sheet; its visible
        // Close returns to the app's pages.
        element(app, "app-content.close").tap()
        XCTAssertTrue(element(app, "info.app.page.readings").waitForExistence(timeout: 3),
                      "Close did not return to the app's pages: \(boundedHierarchy(app))")
    }

    @MainActor
    func testAppPanelWithoutPagesSaysSo() throws {
        try XCTSkipIf(isPad, "iPhone sheet")
        let app = launchMoonPanel("empty")
        XCTAssertTrue(element(app, "info.app.empty").waitForExistence(timeout: 3), boundedHierarchy(app))
        XCTAssertTrue(app.staticTexts["Ứng dụng này chưa có màn hình nào."].exists)
    }

    @MainActor
    func testAppPanelReadFailureOffersRetry() throws {
        try XCTSkipIf(isPad, "iPhone sheet")
        let app = launchMoonPanel("failed")
        // The notice's own id doesn't reach XCUITest inside the `info.app.pages` section
        // (hosted runs 43049204470, and d6cf2e0's): its text and Retry do.
        XCTAssertTrue(app.staticTexts["Ứng dụng này hiện không khả dụng."].waitForExistence(timeout: 3),
                      boundedHierarchy(app))
        XCTAssertTrue(element(app, "info.app.retry").exists)
        XCTAssertTrue(waitFor(3) { self.probeLines("app-panel.txt").map(\.text) == ["refresh"] })
        element(app, "info.app.retry").tap()
        XCTAssertTrue(waitFor(3) { self.probeLines("app-panel.txt").map(\.text) == ["refresh", "refresh"] },
                      "Retry did not read the pages again")
        XCTAssertTrue(element(app, "info.app.retry").waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Ứng dụng này hiện không khả dụng."].exists)
    }

    /// An app whose account is not linked offers one action: back to the chat,
    /// where its connect card lives.
    @MainActor
    func testUnlinkedAppPanelConnectReturnsToTheChat() throws {
        try XCTSkipIf(isPad, "iPhone sheet")
        let app = launchMoonPanel("connect")
        let connect = element(app, "info.app.connect")
        XCTAssertTrue(connect.waitForExistence(timeout: 3), boundedHierarchy(app))
        XCTAssertFalse(element(app, "info.app.page.readings").exists)
        connect.tap()
        XCTAssertTrue(waitFor(3) { !self.element(app, "info.sheet").exists }, "Connect did not close the panel")
    }

    /// Home: an app row's long-press menu leads with "Info", which opens the
    /// official app card: name, "An Atum app", "Open Moon", and Done.
    @MainActor
    func testAppRowInfoOpensTheOfficialAppCard() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
            + probeArguments
        app.launch()

        let list = element(app, "home.list")
        XCTAssertTrue(list.waitForExistence(timeout: 15))
        let moonQuery = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Moon'"))
        var attempts = 0
        while !moonQuery.firstMatch.exists, attempts < 5 {
            list.swipeUp()
            attempts += 1
        }
        let moon = moonQuery.firstMatch
        XCTAssertTrue(moon.exists)
        moon.press(forDuration: 1)
        let info = app.buttons["Thông tin"]
        for _ in 0..<2 where !info.waitForExistence(timeout: 5) {
            moon.press(forDuration: 1.2)
        }
        XCTAssertTrue(info.waitForExistence(timeout: 5), boundedHierarchy(app))
        info.tap()

        XCTAssertTrue(element(app, "app.card").waitForExistence(timeout: 3), boundedHierarchy(app))
        XCTAssertTrue(app.staticTexts["Ứng dụng của Atum"].exists)
        XCTAssertTrue(element(app, "app.card.open").exists)
        XCTAssertTrue(app.buttons["Mở Moon"].exists)
        XCTAssertTrue(probeLines("home-actions.txt").map(\.text).contains { $0.hasPrefix("appInfo ") })
        keepScreenshot("as11-app-card-vi", of: app)

        element(app, "app.card.done").tap()
        XCTAssertTrue(waitFor(3) { !self.element(app, "app.card").exists }, "Done did not close the card")
    }

    // MARK: Account and Settings (account-settings plan slice 1)

    /// `-AtumScriptedAppManage <mode>`: the standard sections over scripted
    /// reads and answers, logged to `app-manage.txt`. Words are the PENDING-COPY
    /// values (desktop's provisional VI strings) until the copy lock lands.
    @MainActor
    private func openManageScreen(_ row: String, in app: XCUIApplication) -> XCUIElement {
        let link = element(app, row)
        for _ in 0..<4 where !(link.exists && link.isHittable) { element(app, "info.sheet").swipeUp() }
        XCTAssertTrue(link.waitForExistence(timeout: 3), boundedHierarchy(app))
        link.tap()
        let screen = element(app, row + ".screen")
        XCTAssertTrue(screen.waitForExistence(timeout: 3), boundedHierarchy(app))
        return screen
    }

    @MainActor
    private func manageLines() -> [String] { probeLines("app-manage.txt").map(\.text) }

    /// Account below the pages shows the Atum connection's state; its screen
    /// offers Disconnect while linked, asks first, closes the app's pages once
    /// the request leaves, and shows the result of a fresh read.
    @MainActor
    func testAppManageAccountShowsTheConnectionAndDisconnectsAfterConfirming() throws {
        try XCTSkipIf(isPad, "iPhone sheet")
        let app = launchMoonPanel("pages", manage: "linked")
        let row = element(app, "info.app.account")
        for _ in 0..<4 where !(row.exists && row.isHittable) { element(app, "info.sheet").swipeUp() }
        XCTAssertTrue(waitFor(5) { row.label.contains("Kết nối Atum") && row.label.contains("Đã kết nối") },
                      "row: \(row.label) \(boundedHierarchy(app))")
        XCTAssertGreaterThan(row.frame.minY, element(app, "info.app.page.tarot").frame.minY,
                             "Account comes after the pages")
        XCTAssertTrue(element(app, "info.app.permissions").exists, "Settings › Permissions for an app with a bot")
        keepScreenshot("app-manage-home-vi", of: app)

        _ = openManageScreen("info.app.account", in: app)
        let disconnect = element(app, "info.app.account.disconnect")
        XCTAssertTrue(disconnect.waitForExistence(timeout: 3), boundedHierarchy(app))
        disconnect.tap()
        let confirm = app.sheets.buttons["Ngắt kết nối"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 3), boundedHierarchy(app))
        XCTAssertFalse(manageLines().contains("disconnect"), "nothing is sent before the confirmation")
        confirm.tap()
        XCTAssertTrue(element(app, "info.app.account.done").waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertTrue(element(app, "info.app.account.cleanup-confirmed").exists)
        XCTAssertFalse(element(app, "info.app.account.disconnect").exists, "no Disconnect once disconnected")
        let lines = manageLines()
        let close = try XCTUnwrap(lines.firstIndex(of: "close pages"))
        let sent = try XCTUnwrap(lines.firstIndex(of: "disconnect"))
        XCTAssertLessThan(close, sent, "pages close once the request passed its dispatch check")
        XCTAssertTrue(lines[sent...].contains("read connection") && lines[sent...].contains("read status")
                      && lines[sent...].contains("catalog"), "both projections and the catalog are read again")
        keepScreenshot("app-manage-account-disconnected-vi", of: app)
    }

    /// A failed read is "can't check" with Retry and no action, never "not connected".
    @MainActor
    func testAppManageFailedReadOffersOnlyRetry() throws {
        try XCTSkipIf(isPad, "iPhone sheet")
        let app = launchMoonPanel("pages", manage: "cantCheck")
        _ = openManageScreen("info.app.account", in: app)
        let retry = element(app, "info.app.account.cant-check.action")
        XCTAssertTrue(retry.waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertFalse(element(app, "info.app.account.disconnect").exists)
        XCTAssertFalse(app.staticTexts["Chưa kết nối"].exists)
        let before = manageLines().filter { $0 == "read connection" }.count
        retry.tap()
        XCTAssertTrue(waitFor(3) { self.manageLines().filter { $0 == "read connection" }.count > before },
                      "Retry did not read again")
        XCTAssertFalse(manageLines().contains("disconnect"))
    }

    /// A lost answer whose fresh read still shows the link: "couldn't confirm,
    /// still connected", and Disconnect is offered again.
    @MainActor
    func testAppManageLostDisconnectAnswerSaysItDidNotGoThrough() throws {
        try XCTSkipIf(isPad, "iPhone sheet")
        let app = launchMoonPanel("pages", manage: "unknown")
        _ = openManageScreen("info.app.account", in: app)
        let disconnect = element(app, "info.app.account.disconnect")
        XCTAssertTrue(disconnect.waitForExistence(timeout: 3), boundedHierarchy(app))
        disconnect.tap()
        let confirm = app.sheets.buttons["Ngắt kết nối"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 3), boundedHierarchy(app))
        confirm.tap()
        XCTAssertTrue(element(app, "info.app.account.not-done").waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertTrue(element(app, "info.app.account.disconnect").waitForExistence(timeout: 3))
        XCTAssertFalse(element(app, "info.app.account.done").exists)
    }

    /// Permissions shows the chat permission with Withdraw for a chat
    /// (legacy) app; a confirmed Withdraw reads back as withdrawn.
    @MainActor
    func testAppManagePermissionsWithdrawAfterConfirming() throws {
        try XCTSkipIf(isPad, "iPhone sheet")
        let app = launchMoonPanel("pages", manage: "linked")
        _ = openManageScreen("info.app.permissions", in: app)
        XCTAssertTrue(element(app, "info.app.permissions.version").waitForExistence(timeout: 5), boundedHierarchy(app))
        let withdraw = element(app, "info.app.permissions.withdraw")
        XCTAssertTrue(withdraw.waitForExistence(timeout: 3), boundedHierarchy(app))
        withdraw.tap()
        let confirm = app.sheets.buttons["Rút lại"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 3), boundedHierarchy(app))
        confirm.tap()
        XCTAssertTrue(element(app, "info.app.permissions.done").waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertFalse(element(app, "info.app.permissions.withdraw").exists)
        XCTAssertTrue(manageLines().contains("withdraw"))
        keepScreenshot("app-manage-permissions-withdrawn-vi", of: app)
    }

    /// A Bot API app: "not connected through Atum" with the own-sign-in line,
    /// and no Withdraw until the platform enforces it (plan §4.3).
    @MainActor
    func testAppManageBotAPIAppShowsNoWithdraw() throws {
        try XCTSkipIf(isPad, "iPhone sheet")
        let app = launchMoonPanel("pages", manage: "botapi")
        _ = openManageScreen("info.app.account", in: app)
        XCTAssertTrue(app.staticTexts["Chưa kết nối qua Atum"].waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertFalse(element(app, "info.app.account.disconnect").exists)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        _ = openManageScreen("info.app.permissions", in: app)
        XCTAssertTrue(element(app, "info.app.permissions.version").waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertFalse(element(app, "info.app.permissions.withdraw").exists)
    }

    /// Review R1 P1-5: a page opened while a confirmed Withdraw waited at its
    /// dispatch check. When the request leaves, the pages close and so does the
    /// page sheet: no content loads, and no Retry that can only fail stays in
    /// front of the chat.
    @MainActor
    func testAppManageWithdrawClosesAPageSheetOpenedBeforeItLeft() throws {
        try XCTSkipIf(isPad, "iPhone sheet")
        let app = launchMoonPanel("pages", manage: "heldGate")
        _ = openManageScreen("info.app.permissions", in: app)
        let withdraw = element(app, "info.app.permissions.withdraw")
        XCTAssertTrue(withdraw.waitForExistence(timeout: 5), boundedHierarchy(app))
        withdraw.tap()
        let confirm = app.sheets.buttons["Rút lại"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 3), boundedHierarchy(app))
        confirm.tap()
        // The request waits for authorization: back to the pages, open one.
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let page = element(app, "info.app.page.readings")
        XCTAssertTrue(page.waitForExistence(timeout: 3), boundedHierarchy(app))
        reveal(page, in: app)
        page.tap()
        let browser = element(app, "app-content.close")
        XCTAssertTrue(browser.waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertFalse(manageLines().contains("withdraw"), "the request left before the page sheet was seen")
        // The request leaves: the sheet closes by itself.
        try FileManager.default.createDirectory(at: probeFolder, withIntermediateDirectories: true)
        try Data().write(to: probeFolder.appendingPathComponent("release-withdraw"), options: .atomic)
        XCTAssertTrue(waitFor(12) { !browser.exists }, "the page sheet stayed open: \(boundedHierarchy(app))")
        XCTAssertFalse(element(app, "info.app.page.retry").exists, "no Retry is left in front of the chat")
        XCTAssertFalse(element(app, "info.app.page.failed").exists)
        let lines = manageLines()
        let began = try XCTUnwrap(lines.firstIndex(of: "launch began"))
        let closed = try XCTUnwrap(lines.firstIndex(of: "close pages"))
        XCTAssertLessThan(began, closed, "the page opened before the request left")
        XCTAssertTrue(lines.contains("withdraw"))
    }
}
