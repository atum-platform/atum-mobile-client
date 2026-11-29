import XCTest

/// Settings is one index (desktop #190): App, then Screens, one page per
/// section. A setting lives on its section: General holds the version and App
/// language, Notifications the permission, Help Legal, Privacy the recovery
/// key, signed-in devices and Reporting, Account Sign out, Billing & Protons
/// the wallet and the Store row. These helpers walk the index the way a
/// person does.
extension TranscriptUITestCase {
    /// Scrolls the current list until `target` can be tapped.
    @MainActor
    @discardableResult
    func scrollSettingsList(to target: XCUIElement, in app: XCUIApplication) -> Bool {
        let list = app.collectionViews.firstMatch.exists ? app.collectionViews.firstMatch : app.tables.firstMatch
        // Account holds Protons and Privacy too (the desktop's pages), so at
        // AX5 its last row, Sign out, is more than eight swipes down.
        for _ in 0..<16 {
            if target.exists && target.isHittable { return true }
            list.swipeUp()
        }
        for _ in 0..<16 {
            if target.exists && target.isHittable { return true }
            list.swipeDown()
        }
        return target.exists && target.isHittable
    }

    /// Old destination ids and the section that now draws them (desktop
    /// `SETTINGS_LEGACY_ROUTES`).
    static let movedPages: [String: String] = [
        "protons": "billing",
        "assistants": "chat",
        "store": "discover",
    ]

    /// Every index row, App then Screens.
    static let indexSections = [
        "general", "appearance", "notifications", "connections", "devices", "privacy",
        "billing", "help", "advanced", "chat", "teamSpace", "drive", "discover",
    ]

    /// Taps a section's row on the Settings index and waits for its page.
    /// `page` is a section id, or an old destination id that now opens a
    /// section (protons, assistants, store).
    @MainActor
    func openSettingsPage(_ page: String, in app: XCUIApplication,
                          file: StaticString = #filePath, line: UInt = #line) {
        let host = Self.movedPages[page] ?? page
        let row = element(app, "account.settings.index." + host)
        XCTAssertTrue(scrollSettingsList(to: row, in: app),
                      "the Settings index has no \(host) row", file: file, line: line)
        row.tap()
        XCTAssertTrue(element(app, "account.settings." + host).waitForExistence(timeout: 3),
                      "the \(host) page did not open", file: file, line: line)
    }

    /// Back to the Settings index from a page.
    @MainActor
    func closeSettingsPage(in app: XCUIApplication,
                           file: StaticString = #filePath, line: UInt = #line) {
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(element(app, "account.screen").waitForExistence(timeout: 3),
                      "Back did not return to the Settings index", file: file, line: line)
    }
}
