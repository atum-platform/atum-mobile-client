import AtumChat
import XCTest

/// FlowPhone3's interactive panels on the real chat screen, kept as
/// screenshots for the board comparison (the evidence folder's capture step
/// runs this once per appearance): the message-actions overlay, opened by a
/// long press, and the attach menu, opened by the composer's +.
final class KitBoardCaptureUITests: WS3UITestCase {
    /// A long press opens the actions sheet (TOUCH1): the message, the
    /// reaction row and the items with the exported words; a tap outside
    /// closes it.
    @MainActor
    func testMessageActionsOverlay() {
        let app = launchChat(.chatPeople)
        openMenu(app, text: "Nhớ mang cuốn sách")
        let reply = menuButton(app, "Trả lời")
        XCTAssertTrue(reply.waitForExistence(timeout: 5), "the sheet did not open")
        XCTAssertTrue(paletteButton(app, "👍").exists, "the reaction row")
        XCTAssertTrue(menuButton(app, "Sao chép").exists)
        Thread.sleep(forTimeInterval: 1)
        keepScreenshot("kit-message-actions", of: app)
        // TOUCH1: on the dimmed chat above the half-height sheet.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        waitForAbsence(reply)
    }

    /// The composer's + opens the native attach menu (REQ-2026-12-06-02):
    /// Photos above Files, and no app actions in a chat without an app.
    @MainActor
    func testAttachMenu() {
        let app = launchChat(.chatEmpty)
        let add = element(app, AccessibilityID.mediaAdd)
        XCTAssertTrue(add.waitForExistence(timeout: Self.waitSeconds))
        add.tap()
        let photos = element(app, "chat.attach.photos")
        let files = element(app, "chat.attach.files")
        XCTAssertTrue(photos.waitForExistence(timeout: 5), "the attach menu did not open")
        XCTAssertTrue(files.exists)
        XCTAssertLessThan(photos.frame.minY, files.frame.minY, "Photos is above Files")
        XCTAssertFalse(app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "chat.attach.app.")).firstMatch.exists,
                       "a chat without an app lists app actions")
        Thread.sleep(forTimeInterval: 1)
        keepScreenshot("kit-attach-menu", of: app)
    }

    /// The assistant's card from the chat header, as on the desktop.
    @MainActor
    func testAssistantCard() {
        let app = launchChat(.chatEmpty)
        let title = app.descendants(matching: .any).matching(identifier: "chat.title").firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 15))
        title.tap()
        XCTAssertTrue(element(app, "assistant.card.message").waitForExistence(timeout: 5)
                      || app.descendants(matching: .any).matching(identifier: "assistant.card.routines")
                        .firstMatch.waitForExistence(timeout: 3))
        Thread.sleep(forTimeInterval: 1.5)
        keepScreenshot("kit-assistant-card", of: app)
    }
}

/// The Settings and Team space captures (owner notes, 2026-11-04): they use the
/// Settings helpers of `TranscriptUITestCase`.
final class KitBoardSettingsCaptureUITests: TranscriptUITestCase {
    static let vietnamese = ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
                             "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]

    /// Team space: the company's app tile with its logo in the header capsule,
    /// and the switcher (Studio has a logo, Anka shows the Kit monogram).
    @MainActor
    func testTeamSpaceHeaderAndSwitcher() {
        let app = XCUIApplication()
        app.launchArguments = AtumLaunchArguments.arguments(scenario: .homeRoster) + Self.vietnamese
        app.launch()
        let tab = app.buttons.matching(identifier: "phone.tab.team_space").firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 15))
        tab.tap()
        // The open company's logo leads the bar; its menu switches.
        XCTAssertTrue(openCompanyTitleMenu(app, "Anka") || companyTitle(app, "Studio").exists,
                      "no company title")
        if !companyTitle(app, "Studio").exists {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Studio")).firstMatch.tap()
            XCTAssertTrue(companyTitle(app, "Studio").waitForExistence(timeout: 3))
        }
        Thread.sleep(forTimeInterval: 1.5)
        keepScreenshot("kit-team-header", of: app)
        XCTAssertTrue(openCompanyTitleMenu(app, "Studio"))
        companiesMenuItem(app).tap()
        XCTAssertTrue(element(app, "company.switcher.sheet").waitForExistence(timeout: 3))
        Thread.sleep(forTimeInterval: 1.5)
        keepScreenshot("kit-team-switcher", of: app)
    }

    /// Settings: the profile card index, the folded Account and Connections
    /// pages, and Appearance's control forcing Dark, then Light,
    /// then back to the system.
    @MainActor
    func testSettingsPagesAndAppearanceSwitch() {
        let app = XCUIApplication()
        app.launchArguments = [AtumLaunchArguments.noAnimationsFlag, AtumLaunchArguments.scriptedFlag,
                               "account.default"] + Self.vietnamese
        app.launch()
        XCTAssertTrue(element(app, "account.screen").waitForExistence(timeout: 15))
        XCTAssertTrue(element(app, "account.settings.index.account").waitForExistence(timeout: 3))
        Thread.sleep(forTimeInterval: 1)
        keepScreenshot("kit-settings-index", of: app)

        openSettingsPage("account", in: app)
        Thread.sleep(forTimeInterval: 1)
        keepScreenshot("kit-settings-account", of: app)
        closeSettingsPage(in: app)
        openSettingsPage("connections", in: app)
        Thread.sleep(forTimeInterval: 1)
        keepScreenshot("kit-settings-connections", of: app)
        closeSettingsPage(in: app)

        // Appearance has its own section (desktop #190).
        openSettingsPage("appearance", in: app)
        let control = app.segmentedControls.firstMatch
        XCTAssertTrue(control.waitForExistence(timeout: 3), "no appearance control")
        for (word, name) in [("Tối", "dark"), ("Sáng", "light"), ("Theo hệ thống", "system")] {
            let segment = control.buttons[word]
            XCTAssertTrue(segment.exists, "no \(word) segment")
            segment.tap()
            Thread.sleep(forTimeInterval: 1)
            XCTAssertTrue(segment.isSelected)
            keepScreenshot("kit-appearance-" + name, of: app)
        }
    }

    /// The owner's ask (2026-11-04): a person's chat offers Delete chat and a
    /// group Leave group from the row's long press; an assistant's offers
    /// neither. Delete is confirmed first.
    @MainActor
    func testRowExitsPerChatKind() {
        let app = XCUIApplication()
        app.launchArguments = AtumLaunchArguments.arguments(scenario: .homeRoster) + Self.vietnamese
        app.launch()
        let list = app.descendants(matching: .any).matching(identifier: "home.list").firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 15))

        func press(_ name: String) -> XCUIElement {
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
            XCTAssertTrue(scrollSettingsList(to: row, in: app), "no \(name) row")
            row.press(forDuration: 1.2)
            return row
        }

        _ = press("Lan")
        let delete = app.buttons["Xóa cuộc trò chuyện"]
        XCTAssertTrue(delete.waitForExistence(timeout: 3), "a person's chat offers Delete chat")
        Thread.sleep(forTimeInterval: 1)
        keepScreenshot("kit-row-person-menu", of: app)
        delete.tap()
        let confirm = app.buttons.matching(NSPredicate(format: "label == %@", "Xóa cuộc trò chuyện")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 3), "Delete chat is confirmed first")
        keepScreenshot("kit-row-person-confirm", of: app)
        // iOS 26 draws the dialog's Cancel as a tap outside, not a button.
        let cancel = app.buttons["Hủy"].firstMatch
        if cancel.exists { cancel.tap() } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        }
        XCTAssertTrue(waitFor(3) { !confirm.exists }, "Cancel keeps the chat")

        _ = press("Gia đình")
        XCTAssertTrue(app.buttons["Rời nhóm"].waitForExistence(timeout: 3), "a group offers Leave group")
        keepScreenshot("kit-row-group-menu", of: app)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)).tap()

        _ = press("Luna")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(app.buttons["Xóa cuộc trò chuyện"].exists, "no Delete chat for an assistant")
        XCTAssertFalse(app.buttons["Rời nhóm"].exists, "no Leave group for an assistant")
    }
}
