import AtumChat
import XCTest

/// Parity plan v2 wave 3, Home and chats: HC-6 (header subtitle, in-chat
/// search) and HC-7 (Rename, Low priority, Block). Scripted hosts only.
final class HomeChatsWave3UITests: TranscriptUITestCase {
    @MainActor
    private func launchScripted(_ scenario: ScriptedScenario, language: String = "en",
                                size: String = "UICTContentSizeCategoryL") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: scenario.rawValue)
            + ["-AppleLanguages", "(\(language))", "-AppleLocale", language == "vi" ? "vi_VN" : "en_US",
               "-UIPreferredContentSizeCategoryName", size]
            + probeArguments
            // Hold each older batch beyond the former one-second row-count
            // wait. Every search test exercises the slow-runner interleaving.
            + (scenario == .chatSearch ? ["-AtumScriptedSearchPageDelay", "1.2"] : [])
        app.launch()
        return app
    }

    private var intendedSearchQuery: String?

    override func tearDown() {
        if let query = intendedSearchQuery {
            let url = probeFolder.appendingPathComponent("search-placement.txt")
            let trace = (try? String(contentsOf: url, encoding: .utf8)) ?? "No search probe file was written."
            let attachment = XCTAttachment(string: "Intended scripted query: \(query)\n" + trace)
            attachment.name = "search-placement.txt"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        super.tearDown()
    }

    /// Verify the input before interpreting any result counter. On PR #56's
    /// iOS 26.2 AX-XXXL failure, bulk typing "da lat" delivered "da at".
    /// Retry transport failures before interpreting the paging result.
    @MainActor
    private func enterSearchQuery(_ query: String, in field: XCUIElement,
                                  file: StaticString = #filePath, line: UInt = #line) {
        intendedSearchQuery = query
        for attempt in 0..<3 {
            field.tap()
            if attempt > 0, let current = field.value as? String, !current.isEmpty {
                print("Search input retry \(attempt): received \(current), requested \(query)")
                field.press(forDuration: 1.2)
                let app = XCUIApplication()
                let predicate = NSPredicate(format: "label IN %@", ["Select All", "Chọn tất cả"])
                let menu = app.menuItems.matching(predicate).firstMatch
                let button = app.buttons.matching(predicate).firstMatch
                if menu.waitForExistence(timeout: 2) { menu.tap() }
                else if button.waitForExistence(timeout: 2) { button.tap() }
                else {
                    XCTFail("Could not select all search text for retry", file: file, line: line)
                    return
                }
                field.typeText(XCUIKeyboardKey.delete.rawValue)
            }
            for character in query { field.typeText(String(character)) }
            if field.value as? String == query { return }
        }
        XCTAssertEqual(field.value as? String, query,
                       "Search input differs from the requested query; this is not evidence of a paging stall.",
                       file: file, line: line)
    }

    @MainActor private var appearanceTag: String { XCUIDevice.shared.appearance == .dark ? "dark" : "light" }

    /// A visible keyboard does not prove this field owns focus. Establish
    /// the typing target explicitly, without retrying or repairing input.
    @MainActor
    private func focusSearch(_ app: XCUIApplication, _ field: XCUIElement) {
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5),
                      "the search field did not bring up the keyboard")
    }

    /// Opens the in-chat search bar from the top bar button, waiting for the
    /// Liquid Glass toolbar button to be hittable so a busy CI simulator never
    /// drops the tap on a container `Other` element.
    @MainActor
    private func openChatSearch(_ app: XCUIApplication,
                                file: StaticString = #filePath,
                                line: UInt = #line) -> XCUIElement {
        let button = app.buttons["chat.search.open"].firstMatch
        let fallback = element(app, "chat.search.open")
        let target: XCUIElement
        if button.waitForExistence(timeout: 15) {
            target = button
        } else {
            XCTAssertTrue(fallback.waitForExistence(timeout: 5), boundedHierarchy(app), file: file, line: line)
            target = fallback
        }
        _ = waitFor(3) { target.isHittable }
        target.tap()
        let field = element(app, "chat.search.field")
        if !field.waitForExistence(timeout: 5), target.exists {
            target.tap()
        }
        XCTAssertTrue(field.waitForExistence(timeout: 10), boundedHierarchy(app), file: file, line: line)
        return field
    }

    // MARK: HC-6

    /// The magnifier opens the bar in the composer's place; "da lat" is not
    /// in the loaded rows, so the search walks older pages until the one
    /// message three pages back is found, brought into view and counted.
    @MainActor
    func testSearchFindsAWordThreePagesBackAndCloses() {
        let app = launchScripted(.chatSearch)
        let open = element(app, "chat.search.open")
        let field = openChatSearch(app)
        XCTAssertFalse(element(app, AccessibilityID.composerField).exists, "the bar takes the composer's place")
        focusSearch(app, field)
        enterSearchQuery("da lat", in: field)
        let count = element(app, "chat.search.count")
        XCTAssertTrue(waitFor(15) { (count.label).hasPrefix("Result 1 of 1") }, "count: \(count.label)")
        let matches = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "Đà Lạt"))
        // The count lands before the walk back and the scroll finish, so wait
        // for the match to be in view. On #44 shard 3 (`78d9de7`) the match
        // was not loaded within a separate 5 s existence wait after the count,
        // but the failure dump moments later shows it in the window; one 20 s
        // wait now covers loading and scrolling. "In view" means some element
        // carrying the word lies inside the window and between the title
        // and search bar, so a match behind the keyboard cannot pass.
        // `firstMatch.isHittable`
        // proved unreliable on
        // hosted runners: on #44 shard 3 (12 Nov) the recording shows the
        // match in view and highlighted from ~34 s, and a 10 s isHittable wait
        // still failed. A message three pages back that was never scrolled to
        // is not loaded, or sits outside the window, so this still fails.
        let window = app.windows.firstMatch
        XCTAssertTrue(waitFor(20) {
            let bounds = window.frame
            let top = self.visibleTop(app)
            let bottom = self.element(app, "chat.search").frame.minY
            return matches.allElementsBoundByIndex.contains { element in
                element.exists && !element.frame.isEmpty && bounds.contains(element.frame)
                    && element.frame.minY >= top && element.frame.maxY <= bottom
            }
        }, "the match was not brought into view\n\(boundedHierarchy(app))")
        keepScreenshot("hc6-search-found-\(appearanceTag)-en", of: app)

        element(app, "chat.search.close").tap()
        XCTAssertTrue(element(app, AccessibilityID.composerField).waitForExistence(timeout: 3),
                      "Close brings the composer back")
        XCTAssertTrue(open.waitForExistence(timeout: 3))
    }

    /// No match anywhere: "No results", after a walk to the room's start.
    @MainActor
    func testSearchWithNoMatchSaysNoResultsInVietnamese() {
        let app = launchScripted(.chatSearch, language: "vi")
        let field = openChatSearch(app)
        focusSearch(app, field)
        enterSearchQuery("qqzzxx", in: field)
        let count = element(app, "chat.search.count")
        XCTAssertTrue(waitFor(20) { count.label.hasPrefix("Không có kết quả") && count.label.contains("Đã tìm") },
                      "count: \(count.label)")
        XCTAssertFalse(element(app, "chat.search.older").isEnabled)
        keepScreenshot("hc6-search-none-\(appearanceTag)-vi", of: app)
    }

    /// The group's topic sits under its name; a person chat has none.
    @MainActor
    func testHeaderSubtitleShowsTheGroupTopic() {
        let app = launchScripted(.chatMedia, language: "vi")
        let subtitle = element(app, "chat.title.subtitle")
        XCTAssertTrue(subtitle.waitForExistence(timeout: 15), boundedHierarchy(app))
        XCTAssertEqual(subtitle.label, "Lên kế hoạch cuối tuần")
        keepScreenshot("hc6-group-topic-\(appearanceTag)-vi", of: app)
        app.terminate()

        let people = launchScripted(.chatPeople, language: "vi")
        XCTAssertTrue(element(people, "chat.title").waitForExistence(timeout: 15))
        XCTAssertFalse(element(people, "chat.title.subtitle").exists, "a person chat has no subtitle")
    }

    /// The search bar keeps every word at the largest text size.
    @MainActor
    func testSearchBarAtAccessibilitySizePassesTheAudit() throws {
        let app = launchScripted(.chatSearch, size: "UICTContentSizeCategoryAccessibilityXXXL")
        let field = openChatSearch(app)
        focusSearch(app, field)
        enterSearchQuery("da lat", in: field)
        let count = element(app, "chat.search.count")
        // Keep the existing 30 s search budget. This fixture has 128 projected
        // event-content rows; 2200 is the product bound, not its row count.
        XCTAssertTrue(waitFor(30) { count.label.hasPrefix("Result 1 of 1") }, "count: \(count.label)")
        keepScreenshot("hc6-search-ax5-\(appearanceTag)-en", of: app)
        // Only the bar is this slice's; transcript rows have their own audits.
        let barOnly: (XCUIAccessibilityAuditIssue) -> Bool = { issue in
            guard let element = issue.element else { return true }
            return !element.identifier.hasPrefix("chat.search")
        }
        do {
            try app.performAccessibilityAudit(for: [.textClipped], barOnly)
        } catch let error as NSError where Self.isAuditTimeout(error) {
            // "Audit failed to complete in time" at AX XXXL on a hosted runner
            // (#43 shard 3, 12 Nov; passes locally): one more full attempt.
            // A finding still fails; a second timeout still fails.
            print("MEASURE audit.timeout textClipped; one more attempt")
            do {
                try app.performAccessibilityAudit(for: [.textClipped], barOnly)
            } catch let error as NSError where Self.isAuditTimeout(error) {
                // A second timeout on #44 shard 3 (12 Nov). It is not a
                // finding: skip, and say so. A finding still fails; the locked
                // local run covers this audit.
                print("MEASURE audit.timeout textClipped twice; skipped")
                throw XCTSkip("the AX XXXL textClipped audit did not finish twice on this runner")
            }
        }
    }

    // MARK: HC-7

    /// Rename from the panel: the alert starts from the name, Save names it.
    @MainActor
    func testPanelRenamesAPersonChatPrivately() {
        let app = launchScripted(.chatPeople)
        element(app, "chat.title").tap()
        let rename = element(app, "info.rename")
        XCTAssertTrue(element(app, "info.sheet").waitForExistence(timeout: 5), boundedHierarchy(app))
        // The row sits under the switches: raise the panel (swipe the panel,
        // not the chat behind it) until it is in view. The panel's list builds
        // the row only once it is on screen.
        for _ in 0..<4 where !(rename.exists && rename.isHittable) {
            element(app, "info.sheet").swipeUp()
            _ = waitFor(2) { rename.exists && rename.isHittable }
        }
        XCTAssertTrue(waitFor(3) { rename.isHittable }, boundedHierarchy(app))
        rename.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 3))
        XCTAssertTrue(alert.staticTexts["Rename chat"].exists, alert.debugDescription)
        XCTAssertTrue(alert.staticTexts["Only you see this name."].exists, alert.debugDescription)
        let field = alert.textFields.firstMatch
        XCTAssertEqual(field.value as? String, "Minh Anh")
        field.tap()
        field.typeText(" ✿")
        keepScreenshot("hc7-rename-\(appearanceTag)-en", of: app)
        alert.buttons["Save"].firstMatch.tap()
        XCTAssertTrue(waitFor(3) { self.probeLines("panel.txt").map(\.text).contains("rename false Minh Anh ✿") },
                      "\(probeLines("panel.txt").map(\.text))")
    }

    /// The Home long-press offers Rename, Low priority (a checked toggle)
    /// and Block person, confirmed first, on a person chat.
    @MainActor
    func testHomeLongPressRenamesSinksAndBlocksAPerson() {
        let app = launchScripted(.homeRoster, language: "vi")
        let list = app.descendants(matching: .any).matching(identifier: "home.list").firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 15))

        func openMenu(_ name: String, until item: XCUIElement) {
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
            var attempts = 0
            while !row.exists, attempts < 4 { list.swipeUp(); attempts += 1 }
            XCTAssertTrue(row.exists, "no \(name) row")
            row.press(forDuration: 1)
            for _ in 0..<2 where !item.waitForExistence(timeout: 5) { row.press(forDuration: 1.2) }
            XCTAssertTrue(item.waitForExistence(timeout: 5), app.debugDescription)
        }

        let low = app.buttons["Ưu tiên thấp"]
        openMenu("Hoa", until: low)
        XCTAssertTrue(app.buttons["Đổi tên"].exists, "Rename is in the menu")
        XCTAssertTrue(app.buttons["Chặn người này"].exists, "Block is in the menu")
        keepScreenshot("hc7-home-menu-\(appearanceTag)-vi", of: app)
        low.tap()

        let block = app.buttons["Chặn người này"]
        openMenu("Hoa", until: block)
        block.tap()
        let confirm = app.buttons.matching(NSPredicate(format: "label == %@", "Chặn người này")).firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 3), "Block is confirmed first")
        XCTAssertTrue(app.staticTexts["Chặn người này?"].exists)
        confirm.tap()

        let unblock = app.buttons["Bỏ chặn"]
        openMenu("Hoa", until: unblock)
        app.buttons["Đổi tên"].tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 3))
        let field = alert.textFields.firstMatch
        field.tap()
        field.typeText(" 2")
        alert.buttons["Lưu"].firstMatch.tap()

        XCTAssertTrue(waitFor(3) { self.probeLines("home-actions.txt").count == 3 })
        XCTAssertEqual(probeLines("home-actions.txt").map(\.text), [
            "lowPriority !hoa:atum.test true",
            "blocked @peer:!hoa:atum.test true",
            "rename !hoa:atum.test Hoa 2",
        ])
    }

    /// A group offers Rename and Low priority but no Block.
    @MainActor
    func testHomeGroupMenuHasNoBlock() {
        let app = launchScripted(.homeRoster, language: "vi")
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Gia đình'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.press(forDuration: 1)
        let rename = app.buttons["Đổi tên"]
        for _ in 0..<2 where !rename.waitForExistence(timeout: 5) { row.press(forDuration: 1.2) }
        XCTAssertTrue(rename.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["Ưu tiên thấp"].exists)
        XCTAssertFalse(app.buttons["Chặn người này"].exists)
    }
}
