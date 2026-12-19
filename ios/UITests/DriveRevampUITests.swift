import AtumChat
import XCTest

/// Drive's Finder revamp in iPhone form (docs/ports/drive-revamp.md), drawn
/// in Google Drive's iPhone layout (REQ-MOBILE-DRIVE-GDRIVE-01), on the real
/// `DriveScreen` over the Debug scripted reader (`ScriptedDriveHost`,
/// `-AtumScriptedDrive`): the underline scope tabs, the "Name ↑ … grid" bar
/// (sort menu, direction, one-tap view switch), Group By and their memory,
/// folder search with its scope line, the swipeable preview and Share.
final class DriveRevampUITests: AtumUITestCase {
    private struct Words {
        let list, icons, group, none, kind, size, name, modified, recents, driveName, search: String
    }

    private static let words: [String: Words] = [
        "en": Words(list: "List", icons: "Icons", group: "Group", none: "None", kind: "Kind", size: "Size",
                    name: "Name", modified: "Modified", recents: "Recents",
                    driveName: "Atum Drive", search: "Search Drive"),
        "vi": Words(list: "Danh sách", icons: "Biểu tượng", group: "Nhóm", none: "Không nhóm",
                    kind: "Loại", size: "Kích thước", name: "Tên", modified: "Đã sửa", recents: "Gần đây",
                    driveName: "Atum Drive", search: "Tìm trong Drive"),
    ]

    @MainActor
    private func launchDrive(language: String = "en", dark: Bool = false,
                             keep: Bool = false, empty: Bool = false,
                             extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = AtumLaunchArguments.arguments(scenario: .homeRoster)
            + ["-AtumDebugDrive", "-AtumScriptedDrive",
               "-AppleLanguages", "(\(language))",
               "-AppleLocale", language == "vi" ? "vi_VN" : "en_US",
               "-atum.appearance", dark ? "dark" : "light"]
            + (keep ? ["-AtumScriptedDriveKeep"] : [])
            + (empty ? ["-AtumScriptedDriveEmpty"] : [])
            + extra
        app.launch()
        XCTAssertTrue(element(app, "drive.viewOptions").waitForExistence(timeout: 15), "Drive has no \u{2026}")
        // The "…" is mounted from the start (review r1), so a listing test
        // waits for the listing itself, whatever view was remembered.
        if !empty {
            let listed = app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier IN %@", ["drive.grid", "drive.list"])).firstMatch
            XCTAssertTrue(listed.waitForExistence(timeout: 15), "Drive did not list")
        }
        return app
    }

    @MainActor private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// A grid cell or list row by the file's name (rows add size and date).
    @MainActor private func item(_ app: XCUIApplication, _ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@",
                                         name, name + ",")).firstMatch
    }

    @MainActor private func menuItem(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@",
                                         label, label + ",")).firstMatch
    }

    @MainActor private func openViewOptions(_ app: XCUIApplication) {
        let options = app.buttons["drive.viewOptions"].firstMatch
        XCTAssertTrue(options.wait(for: \.isHittable, toEqual: true, timeout: 15), "no tappable view options")
        options.tap()
    }

    /// The sort bar's name ("Name", "Modified", "Size"): opens the sort and
    /// Group By menu, as Google Drive's sort label does.
    @MainActor private func openSortMenu(_ app: XCUIApplication) {
        let sort = app.buttons["drive.sortMenu"].firstMatch
        XCTAssertTrue(sort.wait(for: \.isHittable, toEqual: true, timeout: 15), "no tappable sort menu")
        sort.tap()
    }

    @MainActor private func chooseSort(_ app: XCUIApplication, _ label: String) {
        openSortMenu(app)
        let button = menuItem(app, label)
        XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 15), "no tappable sort \(label)")
        button.tap()
    }

    /// The sort bar's one-tap List/Icons switch, until `identifier` lists.
    @MainActor private func switchLayout(_ app: XCUIApplication, to identifier: String) {
        let toggle = app.buttons["drive.layoutToggle"].firstMatch
        XCTAssertTrue(toggle.wait(for: \.isHittable, toEqual: true, timeout: 15), "no view switch")
        toggle.tap()
        XCTAssertTrue(element(app, identifier).waitForExistence(timeout: 5), "the switch did not show \(identifier)")
    }

    @MainActor private func chooseGroup(_ app: XCUIApplication, _ label: String, words: Words) {
        // iOS 27 exposes the submenu as a button with its localized title.
        // None is unique to the submenu. Size also exists in the parent menu.
        let submenuItem = menuItem(app, words.none)
        let button = menuItem(app, label)
        var opened = false
        var chosen = false
        // Hosted runners sometimes drop the submenu tap or close the parent
        // menu (#116 and #118 shard 2, 29 Nov). The menu can also close by
        // itself after it opened: on #118 `ab4fbbc` "Không nhóm" was hittable
        // and the whole menu was gone a second later. Retapping can't recover
        // a closed menu, so each attempt runs the full path (open, Group,
        // choice) and a miss anywhere dismisses and starts again, up to three
        // times.
        var sawGroup = false
        for attempt in 1...3 where !chosen {
            openSortMenu(app)
            let group = menuItem(app, words.group)
            if group.wait(for: \.isHittable, toEqual: true, timeout: 15) {
                sawGroup = true
                group.tap()
                var open = submenuItem.wait(for: \.isHittable, toEqual: true, timeout: 8)
                if !open, group.exists, group.isHittable {
                    group.tap()
                    open = submenuItem.wait(for: \.isHittable, toEqual: true, timeout: 8)
                }
                opened = opened || open
                if open, button.wait(for: \.isHittable, toEqual: true, timeout: 5) {
                    button.tap()
                    chosen = true
                    continue
                }
            }
            if attempt < 3 {
                // Close whatever menu is left before reopening.
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
                _ = app.buttons["drive.sortMenu"].firstMatch
                    .wait(for: \.isHittable, toEqual: true, timeout: 5)
            }
        }
        XCTAssertTrue(sawGroup, "no tappable Group menu")
        XCTAssertTrue(opened, "Group menu did not open")
        XCTAssertTrue(chosen, "no tappable group choice \(label)")
    }

    @MainActor private func above(_ first: XCUIElement, _ second: XCUIElement,
                                  file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(first.waitForExistence(timeout: 3), "missing \(first)", file: file, line: line)
        XCTAssertTrue(second.waitForExistence(timeout: 3), "missing \(second)", file: file, line: line)
        XCTAssertLessThan(first.frame.minY, second.frame.minY, file: file, line: line)
    }

    // MARK: Behaviour

    /// Desktop's Drive gear: "…" › Settings opens Settings › Drive, whose
    /// View is the sort bar's own choice (same key), so Icons chosen there is
    /// the grid Drive draws.
    @MainActor
    func testDriveSettingsEntranceSharesTheToolbarView() {
        let app = launchDrive()
        let words = Self.words["en"]!
        XCTAssertTrue(element(app, "drive.list").exists, "List is the default view, as in Google Drive")
        openViewOptions(app)
        let settings = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
                                                        "drive.settings", "Settings"))
            .allElementsBoundByIndex.first { $0.isHittable }
        XCTAssertNotNil(settings, "the view menu has no Settings item")
        settings?.tap()
        XCTAssertTrue(element(app, "account.settings.drive").waitForExistence(timeout: 5),
                      "Settings did not open on Drive")

        let view = app.buttons["account.settings.drive.view"].firstMatch
        XCTAssertTrue(view.waitForExistence(timeout: 3), "Settings › Drive has no View")
        XCTAssertTrue(element(app, "account.settings.drive.group").exists, "Settings › Drive has no Group by")
        view.tap()
        let icons = menuItem(app, words.icons)
        XCTAssertTrue(icons.wait(for: \.isHittable, toEqual: true, timeout: 5), "no Icons choice")
        icons.tap()
        let back = app.navigationBars.buttons.matching(identifier: "BackButton").firstMatch
        XCTAssertTrue(back.wait(for: \.isHittable, toEqual: true, timeout: 5), "no Back from Settings › Drive")
        back.tap()
        let done = app.buttons.matching(identifier: "account.close").firstMatch
        XCTAssertTrue(done.wait(for: \.isHittable, toEqual: true, timeout: 5), "no Done on the Settings index")
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5), "Settings stayed open")
        XCTAssertTrue(element(app, "drive.grid").waitForExistence(timeout: 5),
                      "Icons chosen in Settings is not Drive's view")
    }

    /// Review r1: an empty Drive keeps its Settings entrance. The "…" holds
    /// only Settings there (nothing to arrange), and it opens Settings › Drive.
    @MainActor
    func testEmptyDriveKeepsItsSettingsEntrance() {
        let app = launchDrive(empty: true)
        let words = Self.words["en"]!
        XCTAssertFalse(element(app, "drive.grid").exists, "the fixture Drive is empty")
        XCTAssertFalse(element(app, "drive.list").exists, "the fixture Drive is empty")
        openViewOptions(app)
        let settings = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@",
                                                        "drive.settings", "Settings"))
            .allElementsBoundByIndex.first { $0.isHittable }
        XCTAssertNotNil(settings, "the empty Drive's \u{2026} has no Settings item")
        XCTAssertFalse(menuItem(app, words.list).exists, "an empty Drive offers nothing to arrange")
        XCTAssertFalse(element(app, "drive.sortMenu").exists, "an empty Drive draws no sort bar")
        settings?.tap()
        XCTAssertTrue(element(app, "account.settings.drive").waitForExistence(timeout: 5),
                      "Settings did not open on Drive")
    }

    /// List by default; Size and Kind from the sort bar's menu, Icons from
    /// its one-tap switch; the view and Group By (and the folder sort) are
    /// still there after a relaunch, and the round arrow flips the order.
    @MainActor
    func testViewSortAndGroupAreChosenAndRemembered() {
        var app = launchDrive()
        XCTAssertTrue(element(app, "drive.list").exists, "List is the default view, as in Google Drive")
        let words = Self.words["en"]!
        above(item(app, "Archive 2024.zip"), item(app, "Budget 2026.xlsx"))
        chooseSort(app, words.size)
        XCTAssertEqual(app.buttons["drive.sortMenu"].firstMatch.label, words.size)
        above(item(app, "Team offsite.mov"), item(app, "Archive 2024.zip"))
        chooseGroup(app, words.kind, words: words)
        let folderGroup = element(app, "drive.group.kind:folder")
        XCTAssertTrue(folderGroup.waitForExistence(timeout: 15))
        XCTAssertTrue(element(app, "drive.group.kind:archive").exists)
        keepScreenshot("drive-behaviour-list-kind", of: app)
        switchLayout(app, to: "drive.grid")

        app.terminate()
        app = launchDrive(keep: true)
        let restoredFolderGroup = element(app, "drive.group.kind:folder")
        XCTAssertTrue(element(app, "drive.grid").waitForExistence(timeout: 15), "Icons was remembered")
        XCTAssertTrue(restoredFolderGroup.waitForExistence(timeout: 15), "Group By was remembered")
        chooseGroup(app, words.none, words: words)
        XCTAssertTrue(restoredFolderGroup.waitForNonExistence(timeout: 15), "None did not remove the Kind group")
        switchLayout(app, to: "drive.list")
        above(item(app, "Team offsite.mov"), item(app, "Archive 2024.zip"))
        // Google Drive's round arrow: the same column, the other way round.
        // Size descending starts with the largest files (`Team offsite.mov`,
        // `Archive 2024.zip`); flipping to ascending moves folders (-1) and
        // 0-byte files (`README`) to the top of the lazy `List`, while the
        // largest files move below the fold.
        let direction = app.buttons["drive.sortDirection"].firstMatch
        XCTAssertTrue(direction.wait(for: \.isHittable, toEqual: true, timeout: 5), "no sort direction")
        direction.tap()
        let ascending = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", "↑"),
            object: direction
        )
        XCTAssertEqual(XCTWaiter().wait(for: [ascending], timeout: 5), .completed,
                       "sort direction did not flip ascending")
        above(item(app, "Contracts"), item(app, "README"))
    }

    /// Google Drive's tab strip in Drive's places: Atum Drive (All files)
    /// first and chosen, by name; Recents newest first, with its own sort.
    @MainActor
    func testScopeTabsOpenOnAllFilesAndSwitchToRecents() {
        let app = launchDrive()
        let words = Self.words["en"]!
        let tabs = element(app, "drive.destination")
        XCTAssertTrue(tabs.waitForExistence(timeout: 5), "no scope tabs")
        let drive = tabs.buttons[words.driveName]
        let recents = tabs.buttons[words.recents]
        XCTAssertTrue(drive.isSelected, "Drive opens on All files, as Google Drive opens on My Drive")
        XCTAssertFalse(recents.isSelected)
        XCTAssertEqual(app.buttons["drive.sortMenu"].firstMatch.label, words.name)
        // Both files stay inside the initial lazy `List` viewport in both
        // orders: Name ascending (#2 vs #9) and Modified descending (#1 vs #3).
        above(item(app, "Beach — Nha Trang.jpg"), item(app, "Q3 board report.pdf"))
        recents.tap()
        XCTAssertTrue(recents.wait(for: \.isSelected, toEqual: true, timeout: 5), "Recents was not chosen")
        XCTAssertEqual(app.buttons["drive.sortMenu"].firstMatch.label, words.modified)
        above(item(app, "Q3 board report.pdf"), item(app, "Beach — Nha Trang.jpg"))
        keepScreenshot("drive-behaviour-recents", of: app)
    }

    /// Search filters the folder's listing and says what it searched.
    @MainActor
    func testSearchFiltersTheFolderAndShowsItsScope() {
        let app = launchDrive()
        // HDR1: the Kit field in Drive's root header row, as on Home.
        let field = app.textFields.matching(identifier: "drive.search").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        field.typeText("report")
        let scope = element(app, "drive.search.scope")
        XCTAssertTrue(scope.waitForExistence(timeout: 3))
        XCTAssertTrue(scope.label.contains("Atum Drive"), scope.label)
        XCTAssertTrue(item(app, "Report 2.pdf").exists)
        XCTAssertTrue(item(app, "Report 10.pdf").exists)
        XCTAssertTrue(item(app, "Q3 board report.pdf").exists)
        XCTAssertFalse(item(app, "Budget 2026.xlsx").exists)
        field.typeText("zzz")
        XCTAssertTrue(element(app, "drive.search.empty").waitForExistence(timeout: 3))
    }

    /// HDR2: Drive's root, a pushed folder and the gallery sheet (a picture,
    /// then a PDF in PDFKit's own scroll view) keep the soft top edge.
    @MainActor
    func testFolderAndGalleryKeepTheSoftTopEdge() {
        let probe = TranscriptUITestCase.liveEvidence
            .appendingPathComponent("probe/\(UUID().uuidString)", isDirectory: true)
        let app = launchDrive(extra: Self.scrollEdgeProbeArguments(probe))
        assertSoftTopEdges("drive-root", in: app, probe: probe)
        item(app, "Photos").tap()
        let sunrise = item(app, "Sunrise.jpg")
        XCTAssertTrue(sunrise.waitForExistence(timeout: 5))
        assertSoftTopEdges("drive-folder", in: app, probe: probe)
        sunrise.tap()
        XCTAssertTrue(element(app, "drive.gallery.image").waitForExistence(timeout: 10), "the preview did not open")
        assertSoftTopEdges("drive-gallery-image", in: app, probe: probe)
        turnPage(app, until: element(app, "drive.gallery.pdf"))
        XCTAssertTrue(element(app, "drive.gallery.pdf").waitForExistence(timeout: 10))
        assertSoftTopEdges("drive-gallery-pdf", in: app, probe: probe)
    }

    /// A picture opens the preview over the folder's pictures and PDFs; a
    /// swipe moves to the next, the strip jumps, and Share offers the sheet.
    @MainActor
    func testGallerySwipesThroughTheFolderAndShares() {
        let app = launchDrive()
        item(app, "Photos").tap()
        let sunrise = item(app, "Sunrise.jpg")
        XCTAssertTrue(sunrise.waitForExistence(timeout: 5))
        sunrise.tap()
        let caption = element(app, "drive.gallery.caption")
        XCTAssertTrue(caption.waitForExistence(timeout: 5), "the preview did not open")
        XCTAssertTrue(caption.label.contains("Sunrise.jpg"), caption.label)
        XCTAssertTrue(element(app, "drive.gallery.image").waitForExistence(timeout: 10))
        turnPage(app, until: element(app, "drive.gallery.pdf"))
        XCTAssertTrue(waitFor(caption, toContain: "Ticket.pdf"), caption.label)
        XCTAssertTrue(element(app, "drive.gallery.pdf").waitForExistence(timeout: 10))
        // The strip: back to the first picture.
        let strip = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "drive.gallery.strip."))
        XCTAssertEqual(strip.count, 5)
        strip.element(boundBy: 0).tap()
        XCTAssertTrue(waitFor(caption, toContain: "Hội An lanterns.png"), caption.label)

        let share = element(app, "drive.gallery.share")
        XCTAssertTrue(waitForEnabled(share))
        share.tap()
        XCTAssertTrue(shareSheetAppears(app), "no share sheet")
        Thread.sleep(forTimeInterval: 1.5)
        keepScreenshot("drive-behaviour-gallery-share", of: app)
    }

    /// Share from a row's menu downloads the file and offers the share sheet.
    /// Every row carries Google Drive's "•••" too.
    @MainActor
    func testRowMenuShares() {
        let app = launchDrive()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "drive.more."))
            .firstMatch.waitForExistence(timeout: 8), "the rows have no \u{2022}\u{2022}\u{2022}")
        let row = item(app, "Budget 2026.xlsx")
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.press(forDuration: 1.2)
        let share = menuItem(app, "Share")
        XCTAssertTrue(share.waitForExistence(timeout: 8), "the row menu did not open")
        share.tap()
        XCTAssertTrue(shareSheetAppears(app), "no share sheet")
        Thread.sleep(forTimeInterval: 1.5)
        keepScreenshot("drive-behaviour-row-share", of: app)
    }

    /// The system share sheet, however this iOS names its parts.
    @MainActor private func shareSheetAppears(_ app: XCUIApplication) -> Bool {
        let candidates = [
            app.otherElements["ActivityListView"],
            app.otherElements["UIActivityContentView"],
            app.navigationBars["UIActivityContentView"],
            app.cells["Copy"], app.buttons["Copy"],
            app.cells["Save to Files"], app.buttons["Save to Files"],
        ]
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            if candidates.contains(where: { $0.exists }) { return true }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return false
    }

    /// Drag most of the page's width to the left. XCUITest's `swipeLeft` is
    /// short, and on a loaded host it moves slowly, so the pager can settle
    /// back on the same page; past halfway it settles on the next one at any
    /// speed, as a person's drag does.
    @MainActor private func dragToNextPage(_ app: XCUIApplication) {
        let pages = element(app, "drive.gallery.pages")
        pages.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5))
            .press(forDuration: 0.05,
                   thenDragTo: pages.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.5)))
    }

    /// Turn to the next page, allowing one retry (see DRIVE-SWIPE-MISS).
    @MainActor private func turnPage(_ app: XCUIApplication, until target: XCUIElement,
                                     file: StaticString = #filePath, line: UInt = #line) {
        dragToNextPage(app)
        if !target.waitForExistence(timeout: 5) {
            print("DRIVE-SWIPE-MISS gallery-test")
            dragToNextPage(app)
        }
        XCTAssertTrue(target.waitForExistence(timeout: 10), "the page did not turn", file: file, line: line)
    }

    @MainActor private func waitFor(_ element: XCUIElement, toContain text: String) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@", text), object: element)
        return XCTWaiter().wait(for: [expectation], timeout: 5) == .completed
    }

    @MainActor private func waitForEnabled(_ element: XCUIElement) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "isEnabled == true"), object: element)
        return XCTWaiter().wait(for: [expectation], timeout: 10) == .completed
    }

    // MARK: Screenshots

    /// en/vi × light/dark: the Google Drive list (All files), the sort menu,
    /// List grouped by Kind, Icons grouped by Size, search, a folder and the
    /// preview. Extracted to /Volumes/AtumTestFlight/drive-revamp-shots by
    /// the capture script.
    @MainActor
    func testCaptureDriveSurfaces() {
        for language in ["en", "vi"] {
            for dark in [false, true] {
                capture(language: language, dark: dark)
            }
        }
    }

    @MainActor private func capture(language: String, dark: Bool) {
        let words = Self.words[language]!
        let prefix = "drive-\(language)-\(dark ? "dark" : "light")"
        let app = launchDrive(language: language, dark: dark)
        Thread.sleep(forTimeInterval: 1)
        keepScreenshot(prefix + "-1-list-all-files", of: app)

        let size = menuItem(app, words.size)
        openSortMenu(app)
        // A hosted simulator can drop the first tap after a relaunch.
        if !size.wait(for: \.isHittable, toEqual: true, timeout: 5), !size.exists {
            openSortMenu(app)
        }
        guard size.wait(for: \.isHittable, toEqual: true, timeout: 10) else {
            return XCTFail("\(prefix): the sort menu did not open")
        }
        Thread.sleep(forTimeInterval: 0.6)
        keepScreenshot(prefix + "-2-sort-menu", of: app)
        // Close the menu without choosing.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
        XCTAssertTrue(size.waitForNonExistence(timeout: 5), "\(prefix): the sort menu stayed open")

        chooseGroup(app, words.kind, words: words)
        // Kind groups sort by their names, so which comes first depends on the language.
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", "drive.group.kind:"))
            .firstMatch.waitForExistence(timeout: 3))
        Thread.sleep(forTimeInterval: 0.6)
        keepScreenshot(prefix + "-3-list-group-kind", of: app)

        switchLayout(app, to: "drive.grid")
        chooseGroup(app, words.size, words: words)
        Thread.sleep(forTimeInterval: 0.6)
        keepScreenshot(prefix + "-4-icons-group-size", of: app)

        let field = app.textFields.matching(identifier: "drive.search").firstMatch
        let focusPredicate = NSPredicate(format: "hasKeyboardFocus == true")
        var focused = false
        // A loaded simulator can drop the tap before the field takes focus.
        for _ in 0..<3 where !focused {
            field.tap()
            let expectation = XCTNSPredicateExpectation(predicate: focusPredicate, object: field)
            focused = XCTWaiter().wait(for: [expectation], timeout: 8) == .completed
        }
        XCTAssertTrue(focused, "Drive search did not take keyboard focus")
        field.typeText("report")
        XCTAssertTrue(element(app, "drive.search.scope").waitForExistence(timeout: 3))
        Thread.sleep(forTimeInterval: 0.6)
        keepScreenshot(prefix + "-5-search", of: app)
        // SMALL1: Return ends editing as Cancel does; the query and its
        // results stay, so Cancel is still there to end the search.
        field.typeText("\n")
        let returned = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasKeyboardFocus == false"),
                                                 object: field)
        XCTAssertEqual(XCTWaiter().wait(for: [returned], timeout: 5), .completed, "Return left the keyboard up")
        XCTAssertEqual(field.value as? String, "report", "Return kept the query")
        // HDR1: the root header row ends search with Cancel, as Home does.
        let close = app.buttons.matching(identifier: "drive.search.cancel").firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 2), "no search Cancel")
        close.tap()
        // Let search end (the listing comes back) before the menu opens over it.
        XCTAssertTrue(element(app, "drive.search.scope").waitForNonExistence(timeout: 5), "search did not end")
        // Cancel ends editing too. r18 shard 3: the field kept the keyboard,
        // and a menu tap handed focus back, replacing the menu with Cancel.
        let unfocused = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasKeyboardFocus == false"),
                                                  object: field)
        XCTAssertEqual(XCTWaiter().wait(for: [unfocused], timeout: 5), .completed, "Cancel left the keyboard up")

        chooseGroup(app, words.none, words: words)
        item(app, "Photos").tap()
        let photo = item(app, "Sunrise.jpg")
        XCTAssertTrue(photo.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.6)
        keepScreenshot(prefix + "-6-folder-icons", of: app)
        photo.tap()
        XCTAssertTrue(element(app, "drive.gallery.image").waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1)
        keepScreenshot(prefix + "-7-gallery-image", of: app)
        // Swipe once; a miss is logged (DRIVE-SWIPE-MISS, an open item in
        // docs/ports/drive-revamp.md) and the strip moves instead, so the capture
        // completes. The swipe itself is asserted in the gallery test.
        dragToNextPage(app)
        if !element(app, "drive.gallery.pdf").waitForExistence(timeout: 5) {
            print("DRIVE-SWIPE-MISS \(prefix)")
            app.buttons.matching(NSPredicate(format: "identifier ENDSWITH %@", "Ticket-pdf")).firstMatch.tap()
        }
        XCTAssertTrue(element(app, "drive.gallery.pdf").waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1)
        keepScreenshot(prefix + "-8-gallery-pdf", of: app)
        app.terminate()
    }
}
