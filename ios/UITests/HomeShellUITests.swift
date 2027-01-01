import AtumChat
import XCTest

/// The first S2 shell/Home acceptance slice: the system tabs and the frozen
/// `home.roster` projection use the real app root and real Home row renderer.
final class HomeShellUITests: TranscriptUITestCase {
    @MainActor
    func testSyntheticRosterLastRowScrollsAboveTheInsetTabBarAtCompactAndLargeText() {
        for contentSize in ["UICTContentSizeCategoryL",
                            "UICTContentSizeCategoryAccessibilityXXXL"] {
            let app = XCUIApplication()
            app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
                + ["-AtumDebugLongRoster", "-UIPreferredContentSizeCategoryName", contentSize]
            app.launch()

            let list = app.descendants(matching: .any).matching(identifier: "home.list").firstMatch
            let homeTab = app.buttons.matching(identifier: "phone.tab.chats").firstMatch
            let lastRow = app.buttons.matching(
                NSPredicate(format: "label BEGINSWITH 'Roster final row'")
            ).firstMatch
            XCTAssertTrue(list.waitForExistence(timeout: 15), "Home list did not appear")
            XCTAssertTrue(homeTab.waitForExistence(timeout: 3), "Home tab button did not appear")
            let listTop = list.frame.minY

            for _ in 0..<24 {
                if lastRow.exists && lastRow.isHittable
                    && lastRow.frame.maxY <= homeTab.frame.minY + 1
                    && lastRow.frame.minY >= listTop - 1 { break }
                let window = app.windows.firstMatch
                let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
                let end = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.28))
                start.press(forDuration: 0.05, thenDragTo: end,
                            withVelocity: XCUIGestureVelocity(rawValue: 3500),
                            thenHoldForDuration: 0.1)
            }

            XCTAssertTrue(lastRow.exists, "Synthetic roster tail did not appear")
            XCTAssertTrue(lastRow.isHittable,
                          "Roster tail did not scroll into view at \(contentSize)")
            XCTAssertLessThanOrEqual(lastRow.frame.maxY, homeTab.frame.minY + 1,
                                     "Last row extends under the bottom tab bar at \(contentSize)")
            XCTAssertGreaterThanOrEqual(lastRow.frame.minY, listTop - 1,
                                        "Last row extends above the Home list at \(contentSize)")
            keepScreenshot("home-roster-tail-\(contentSize)", of: app)
            app.terminate()
            XCTAssertTrue(app.wait(for: .notRunning, timeout: 5),
                          "the previous roster process did not terminate")
        }
    }

    @MainActor
    func testPersonalRosterHeaderAndFourDistinctDestinations() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()

        let list = app.descendants(matching: .any).matching(identifier: "home.list").firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 15), "Home list did not appear")
        XCTAssertEqual(list.value as? String, "badge:9")
        XCTAssertTrue(app.staticTexts["Trợ lý"].exists)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Atum'")).firstMatch.exists)
        // Apps and people sit under their own label, as on desktop, not under Assistants.
        let assistantsLabel = element(app, "home.section.assistants")
        let chatsLabel = element(app, "home.section.chats")
        XCTAssertTrue(assistantsLabel.exists, boundedHierarchy(app))
        XCTAssertTrue(chatsLabel.exists, boundedHierarchy(app))
        XCTAssertEqual(chatsLabel.label, "Trò chuyện")
        XCTAssertLessThan(assistantsLabel.frame.minY, chatsLabel.frame.minY)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Luna'")).firstMatch.exists)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Lan'")).firstMatch.exists)

        let homeTab = app.buttons.matching(identifier: "phone.tab.chats").firstMatch
        let driveTab = app.buttons.matching(identifier: "phone.tab.drive").firstMatch
        let storeTab = app.buttons.matching(identifier: "phone.tab.store").firstMatch
        let teamSpaceTab = app.buttons.matching(identifier: "phone.tab.team_space").firstMatch
        XCTAssertTrue(homeTab.waitForExistence(timeout: 3))
        XCTAssertTrue(driveTab.exists)
        XCTAssertTrue(storeTab.exists)
        XCTAssertTrue(teamSpaceTab.exists)
        XCTAssertEqual(storeTab.label, "Khám phá")
        XCTAssertEqual(teamSpaceTab.label, "Không gian nhóm")
        XCTAssertTrue(homeTab.isSelected)
        XCTAssertEqual(driveTab.value as? String, "Sắp có")
        XCTAssertEqual(storeTab.value as? String ?? "", "")
        // The scripted roster has unread company mentions, so the Workplace tab speaks its mark
        // (count first), matching the badge drawn on its icon. Anka, the active company, folds as
        // desktop's company rail does: general 4 + random 3 notifications, the muted ops channel adds
        // only its mentions (none) = 7; Studio is a dot. The tab counts every company, the active one too.
        XCTAssertTrue((teamSpaceTab.value as? String ?? "").contains("7"),
                      "Workplace tab should announce its unread/mention mark")
        XCTAssertEqual(homeTab.value as? String ?? "", "")
        XCTAssertFalse(app.buttons["phone.tab.account"].exists)
/** Preserve user-visible identity, state and recovery behavior across connection changes. */
        // centre and the glass plus share one row. The tab bar has no search.
        let account = app.buttons.matching(identifier: "home.account").firstMatch
        // SRCH1: the capsule opens the full-screen search; no Filter button.
        let search = app.buttons.matching(identifier: "home.search.open").firstMatch
        let plus = app.buttons.matching(identifier: "home.create").firstMatch
        // RD-1: Preferences sits where the filter was, beside the plus.
        let preferences = app.buttons.matching(identifier: "home.preferences").firstMatch
        XCTAssertTrue(account.exists && search.exists && plus.exists && preferences.exists, boundedHierarchy(app))
        XCTAssertFalse(element(app, "home.filter").exists, "Chats keeps no Filter button")
        XCTAssertLessThan(account.frame.midX, search.frame.midX)
        XCTAssertLessThan(search.frame.midX, preferences.frame.midX)
        XCTAssertLessThan(preferences.frame.midX, plus.frame.midX)
        XCTAssertEqual(search.frame.midY, account.frame.midY, accuracy: 4, "one top row")
        XCTAssertFalse(element(app, "home.title").exists, "Chats has no title")
        XCTAssertFalse(app.buttons.matching(identifier: "phone.tab.search").firstMatch.exists)
        XCTAssertFalse(element(app, "company.section").exists,
                       "Personal Home must not contain company rows or invitations\n\(boundedHierarchy(app))")

        keepScreenshot("s2-home-roster-light-vi", of: app)

        driveTab.tap()
        XCTAssertTrue(waitFor(2) { driveTab.isSelected })
        XCTAssertTrue(element(app, "phone.comingSoon.drive").waitForExistence(timeout: 3))
        storeTab.tap()
        XCTAssertTrue(waitFor(2) { storeTab.isSelected })
        XCTAssertTrue(element(app, "store.catalog").waitForExistence(timeout: 3))
        teamSpaceTab.tap()
        XCTAssertTrue(waitFor(2) { teamSpaceTab.isSelected })
        XCTAssertTrue(element(app, "teamSpace.screen").waitForExistence(timeout: 3))
        XCTAssertTrue(element(app, "company.section").exists)
        // The open company's logo leads the bar and switches company (no
        // drawn title, owner 29 Nov 2026).
        XCTAssertTrue(companyTitle(app, "Anka").exists, boundedHierarchy(app))
        XCTAssertTrue(app.buttons.matching(identifier: "company.channel.general").firstMatch.exists,
                      boundedHierarchy(app))
        homeTab.tap()
        XCTAssertTrue(waitFor(2) { homeTab.isSelected })
        XCTAssertFalse(element(app, "company.section").exists, boundedHierarchy(app))

        XCTAssertTrue(account.waitForExistence(timeout: 3))
        account.tap()
        XCTAssertTrue(element(app, "account.screen").waitForExistence(timeout: 3))
        app.buttons.matching(identifier: "account.close").firstMatch.tap()
        XCTAssertTrue(waitFor(2) { !element(app, "account.screen").exists })
    }

    @MainActor
    func testAccountStoreRowOpensStore() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()

        let account = element(app, "home.account")
        XCTAssertTrue(account.waitForExistence(timeout: 15))
        account.tap()
        XCTAssertTrue(element(app, "account.screen").waitForExistence(timeout: 3))

        // Billing & Protons links to the Discover catalog from its wallet section.
        openSettingsPage("protons", in: app)
        let store = element(app, "account.settings.protons.store")
        XCTAssertTrue(store.waitForExistence(timeout: 3), "Protons has no Store row")
        XCTAssertEqual(store.label, "Khám phá")
        store.tap()
        XCTAssertTrue(element(app, "store.catalog").waitForExistence(timeout: 3),
                      "Discover did not open from Settings. \(boundedHierarchy(app))")
    }

    /// Desktop #190's one index: the account face opens App then Screens;
    /// Settings › Chat lists the chat muted on Home, and its row closes
    /// Settings and opens that chat through normal room routing.
    @MainActor
    func testSettingsIndexChatSectionOpensAMutedChat() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()

        let luna = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Luna'")).firstMatch
        XCTAssertTrue(luna.waitForExistence(timeout: 15))
        luna.swipeLeft()
        app.buttons["Tắt thông báo"].tap()
        XCTAssertTrue(waitFor(2) {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Luna' AND label CONTAINS 'Đã tắt thông báo'"))
                .firstMatch.exists
        })

        element(app, "home.account").tap()
        XCTAssertTrue(element(app, "account.screen").waitForExistence(timeout: 3))
        XCTAssertTrue(element(app, "account.settings.group.app").exists, "no App group name")
        for page in Self.indexSections {
            XCTAssertTrue(scrollSettingsList(to: element(app, "account.settings.index." + page), in: app),
                          "the Settings index has no \(page) row")
        }
        XCTAssertTrue(element(app, "account.settings.group.screens").exists, "no Screens group name")

        openSettingsPage("chat", in: app)
        let muted = element(app, "account.settings.chat.muted.!luna-plain:atum.test")
        XCTAssertTrue(muted.waitForExistence(timeout: 3), "the muted chat is not listed")
        XCTAssertFalse(element(app, "account.settings.chat.muted.empty").exists)
        XCTAssertTrue(element(app, "account.settings.chat.notifications").exists,
                      "Chat has no link to the notification preferences")
        muted.tap()
        XCTAssertTrue(waitFor(3) { !element(app, "account.screen").exists }, "Settings stayed open")
        XCTAssertTrue(element(app, "home.scripted.destination").waitForExistence(timeout: 3),
                      "the muted chat did not open")
    }

    /// HDR2 (owner, 1 Dec 2026): no page has the header ledge. Each tab
    /// root, Settings (a sheet) with a page pushed inside it, and a chat
    /// pushed from the roster keep the system soft top scroll edge.
    @MainActor
    func testEveryTabSettingsAndAPushedChatKeepTheSoftTopEdge() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
            + Self.scrollEdgeProbeArguments(probeFolder)
        app.launch()

        XCTAssertTrue(element(app, "home.list").waitForExistence(timeout: 15), "Home list did not appear")
        assertSoftTopEdges("chats", in: app, probe: probeFolder, requiresScrollView: true)

        let homeTab = app.buttons.matching(identifier: "phone.tab.chats").firstMatch
        let storeTab = app.buttons.matching(identifier: "phone.tab.store").firstMatch
        let driveTab = app.buttons.matching(identifier: "phone.tab.drive").firstMatch
        let teamSpaceTab = app.buttons.matching(identifier: "phone.tab.team_space").firstMatch
        storeTab.tap()
        XCTAssertTrue(element(app, "store.catalog").waitForExistence(timeout: 5))
        assertSoftTopEdges("discover", in: app, probe: probeFolder, requiresScrollView: true)
        driveTab.tap()
        XCTAssertTrue(waitFor(3) { driveTab.isSelected })
        assertSoftTopEdges("drive", in: app, probe: probeFolder)
        teamSpaceTab.tap()
        XCTAssertTrue(element(app, "teamSpace.screen").waitForExistence(timeout: 5))
        assertSoftTopEdges("team-space", in: app, probe: probeFolder)

        homeTab.tap()
        XCTAssertTrue(waitFor(3) { homeTab.isSelected })
        element(app, "home.account").tap()
        XCTAssertTrue(element(app, "account.screen").waitForExistence(timeout: 5))
        assertSoftTopEdges("settings-sheet", in: app, probe: probeFolder, requiresScrollView: true)
        openSettingsPage("chat", in: app)
        XCTAssertTrue(element(app, "account.settings.chat.notifications").waitForExistence(timeout: 5))
        assertSoftTopEdges("settings-pushed-chat", in: app, probe: probeFolder)
        app.terminate()

        // A chat pushed from the roster.
        app.launch()
        let luna = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Luna'")).firstMatch
        XCTAssertTrue(luna.waitForExistence(timeout: 15), boundedHierarchy(app))
        luna.tap()
        XCTAssertTrue(element(app, "home.scripted.destination").waitForExistence(timeout: 15))
        assertSoftTopEdges("pushed-chat", in: app, probe: probeFolder)
    }

    /// A screen's entrance opens its own section directly, with Back to the
    /// index; Team Space's tab link closes Settings and opens the company
    /// sheet on that tab.
    @MainActor
    func testScreenEntranceOpensItsSectionAndTeamSpaceTabOpensTheCompanySheet() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
               "-AtumDebugSettings", "teamSpace", "-AtumScriptedRetainedChannel"]
        app.launch()

        XCTAssertTrue(element(app, "account.settings.teamSpace").waitForExistence(timeout: 15),
                      "the Team Space entrance did not open its section")
        XCTAssertTrue(element(app, "account.settings.teamSpace.company").exists)
        XCTAssertFalse(element(app, "account.settings.teamSpace.tab.workspace").exists,
                       "the phone draws no Workspace tab yet")
        closeSettingsPage(in: app)
        XCTAssertTrue(element(app, "account.settings.index.general").exists, "Back did not land on the index")

        openSettingsPage("teamSpace", in: app)
        XCTAssertTrue(element(app, "account.settings.teamSpace.tab.people").waitForExistence(timeout: 3),
                      "the fixture offers People too")
        let ai = element(app, "account.settings.teamSpace.tab.ai")
        XCTAssertTrue(ai.waitForExistence(timeout: 3), "no AI tab link")
        ai.tap()
        XCTAssertTrue(waitFor(3) { !element(app, "account.screen").exists }, "Settings stayed open")
        assertCompanySheetOpened(on: "ai", in: app)
    }

    /// REL-B1 (App Store 1.0): without beta features Settings has no Team
    /// Space section. Its entrance opens the index, which does not list it.
    @MainActor
    func testWithoutBetaFeaturesSettingsHasNoTeamSpace() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-AtumDebugSettings", "teamSpace", "-AtumScriptedBetaFeatures", "NO"]
        app.launch()

        XCTAssertTrue(element(app, "account.settings.index.general").waitForExistence(timeout: 15),
                      "the hidden Team Space entrance did not fall back to the index")
        // The index builds only the rows on screen, and Screens comes after
        // App's nine rows (r18 shard 3: Billing was the last one drawn), so
        // scroll to Chat before judging that group.
        let chat = element(app, "account.settings.index.chat")
        XCTAssertTrue(revealByScrolling(chat, in: element(app, "account.screen")),
                      "the index has no Screens group: \(boundedHierarchy(app))")
        XCTAssertTrue(element(app, "account.settings.index.discover").exists)
        XCTAssertFalse(element(app, "account.settings.index.teamSpace").exists)
        XCTAssertFalse(element(app, "account.settings.teamSpace").exists)
        XCTAssertFalse(element(app, "account.settings.teamSpace.comingSoon").exists)
        XCTAssertFalse(app.staticTexts["Chỗ này chưa sẵn sàng."].exists)
    }

    /// Review r1: from Home, with a Team Space channel retained behind it (a
    /// notification moved the person to Home) and the live-style tab callback,
    /// Settings › Team Space › a tab lands on Team Space's root with the
    /// company sheet on that tab, never on the retained channel. People, then
    /// AI, each opens its own tab once Settings has dismissed.
    @MainActor
    func testTeamSpaceSettingsFromHomeLeavesTheRetainedChannelForTheCompanySheet() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
               "-AtumScriptedRetainedChannel"]
        app.launch()

        for tab in ["people", "ai"] {
            let account = element(app, "home.account")
            XCTAssertTrue(account.waitForExistence(timeout: 15), "Home is not showing")
            account.tap()
            XCTAssertTrue(element(app, "account.screen").waitForExistence(timeout: 3))
            openSettingsPage("teamSpace", in: app)
            let link = element(app, "account.settings.teamSpace.tab." + tab)
            XCTAssertTrue(link.waitForExistence(timeout: 3), "no \(tab) tab link")
            link.tap()
            XCTAssertTrue(waitFor(3) { !element(app, "account.screen").exists }, "Settings stayed open")
            assertCompanySheetOpened(on: tab, in: app)
            XCTAssertFalse(element(app, "teamSpace.scripted.destination").exists,
                           "the retained channel opened under the company sheet")
            element(app, "company.overview.close").tap()
            XCTAssertTrue(waitFor(3) { !element(app, "company.overview").exists }, "the company sheet stayed")
            // A late reopen of the retained channel would land within a turn or two.
            XCTAssertFalse(element(app, "teamSpace.scripted.destination").waitForExistence(timeout: 1.5),
                           "Settings › Team Space landed on the retained channel")
            XCTAssertTrue(element(app, "teamSpace.screen").exists, "Team Space's root is not showing")
            app.buttons.matching(identifier: "phone.tab.chats").firstMatch.tap()
        }
    }

    /// Review r1: a row route lands on a row in its fallback state too. The
    /// scripted Home host wires neither the account's Connections read nor
    /// the device reader, so `aiPlans` must land on the subscription row and
    /// `signedInDevices` on the unavailable devices row, both on screen.
    @MainActor
    func testRowRoutesLandOnARowWithoutTheirReaders() {
        let routes = [("aiPlans", "account.settings.connections", "account.settings.connections.subscription"),
                      ("signedInDevices", "account.settings.privacy", "account.settings.privacy.devices.others")]
        for (route, page, row) in routes {
            let app = XCUIApplication()
            app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
                + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
                   "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL",
                   "-AtumDebugSettings", route]
            app.launch()
            XCTAssertTrue(element(app, page).waitForExistence(timeout: 15), "\(route) did not open \(page)")
            let target = element(app, row)
            XCTAssertTrue(target.waitForExistence(timeout: 3), "\(route) has no \(row)")
            XCTAssertTrue(waitFor(3) { target.isHittable }, "\(route) did not bring \(row) on screen")
            let window = app.windows.firstMatch.frame
            XCTAssertTrue(window.contains(CGPoint(x: target.frame.midX, y: target.frame.midY)),
                          "\(row) is outside the window")
            app.terminate()
        }
    }

    /// The company sheet is up, on `tab`: People draws the members row, AI
    /// the hiring line, and neither draws the other's.
    @MainActor
    private func assertCompanySheetOpened(on tab: String, in app: XCUIApplication,
                                          file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element(app, "company.overview").waitForExistence(timeout: 5),
                      "the company sheet did not open", file: file, line: line)
        let people = element(app, "company.overview.members")
        let ai = element(app, "company.settings.hiringPreparing")
        let (shown, hidden) = tab == "people" ? (people, ai) : (ai, people)
        // 8 s: hosted runners took over 3 s to settle the sheet on its tab
        // (run 46769849777); the tab is asserted, not its speed.
        XCTAssertTrue(shown.waitForExistence(timeout: 8), "the sheet did not open on \(tab): \(boundedHierarchy(app))",
                      file: file, line: line)
        XCTAssertFalse(hidden.exists, "the sheet opened on another tab than \(tab)", file: file, line: line)
    }

    /// Old destination ids still open their new home: Protons is Billing &
    /// Protons, which shows the wallet.
    @MainActor
    func testOldDestinationOpensItsNewSection() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
               "-AtumDebugSettings", "protons"]
        app.launch()

        XCTAssertTrue(element(app, "account.settings.billing").waitForExistence(timeout: 15),
                      "protons did not open Billing & Protons")
        XCTAssertTrue(element(app, "account.settings.protons.balance").exists, "Billing has no wallet")
    }

    @MainActor
    func testSearchFiltersNamesAndCancelRestoresRows() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()

        let open = app.buttons.matching(identifier: "home.search.open").firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 15), "Top search did not appear")
        open.tap()
        let field = app.descendants(matching: .any).matching(identifier: "home.search").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the full-screen search did not open")
        XCTAssertTrue(waitFor(5) { (field.value(forKey: "hasKeyboardFocus") as? Bool) == true },
                      "the search field did not take focus")
        field.typeText("lan")

        // SRCH1: the search layer's own rows. The roster's rows under it
        // carry the same labels, so a label query can land on the roster
        // (r18 shard 3, run 46586548709).
        let lan = element(app, "home.search.row.!lan:atum.test")
        XCTAssertTrue(lan.waitForExistence(timeout: 15), "Search did not show Lan: \(boundedHierarchy(app))")
        XCTAssertFalse(element(app, "home.search.row.!atum-plain:atum.test").exists,
                       "the search for lan listed Atum")
        // The roster's Atum row sits under the full-screen search: covered,
        // so it cannot be reached by touch there.
        let rosterAtum = element(app, "home.roster.row.!atum-plain:atum.test")
        XCTAssertFalse(rosterAtum.exists && rosterAtum.isHittable,
                       "Atum is reachable under the search: \(boundedHierarchy(app))")

        let clear = app.buttons.matching(identifier: "home.search.clear").firstMatch
        XCTAssertTrue(clear.waitForExistence(timeout: 15), "Search clear did not appear")
        clear.tap()
        // SRCH1: an empty field shows the faces and Recent chats, not the roster.
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "home.search.faces").firstMatch
            .waitForExistence(timeout: 15), "Clear did not bring back the empty search")

        field.tap()
        field.typeText("zzz")
        // The hosted 9d63d30 failure expected the old conversation-only
        // empty copy. Main already checks the current global-search copy.
        XCTAssertTrue(app.staticTexts["Không tìm thấy kết quả nào"].waitForExistence(timeout: 15),
                      "Search did not show the no-results state for zzz")
        app.buttons.matching(identifier: "home.search.clear").firstMatch.tap()

        app.buttons.matching(identifier: "home.search.close").firstMatch.tap()
        XCTAssertTrue(app.buttons.matching(identifier: "home.create").firstMatch.waitForExistence(timeout: 15),
                      "Close did not restore the header controls")
        XCTAssertTrue(open.exists, "the search capsule stays at the top")
        XCTAssertTrue(rosterAtum.waitForExistence(timeout: 15), "Close did not restore the roster")
        XCTAssertTrue(waitFor(5) { rosterAtum.isHittable }, "the roster's Atum row is not reachable after Close")
        XCTAssertFalse(element(app, "home.search.screen").exists, "Close left the search layer up")
    }

    /// atum-desktop#48 on the phone: the search reads just "Search" /
    /// "Tìm kiếm" (spoken "Search everything" / "Tìm mọi thứ", desktop's
    /// aria-label), and New chat is the plus to the right of the field, on the
    /// same row, with its old name. en/vi, light and dark, at L.
    @MainActor
    func testHeaderShortSearchAndPlusAppearances() {
        addTeardownBlock { XCUIDevice.shared.appearance = .light }
        let words: [String: (placeholder: String, label: String, create: String)] = [
            "en": ("Search", "Search everything", "Start a chat"),
            "vi": ("Tìm kiếm", "Tìm mọi thứ", "Bắt đầu trò chuyện"),
        ]
        for language in ["en", "vi"] {
            for appearance in [XCUIDevice.Appearance.light, .dark] {
                XCUIDevice.shared.appearance = appearance
                let app = XCUIApplication()
                app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
                    + ["-AppleLanguages", "(\(language))", "-AppleLocale", language == "vi" ? "vi_VN" : "en_US",
                       "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
                app.launch()
                let search = app.buttons.matching(identifier: "home.search.open").firstMatch
                let plus = app.buttons.matching(identifier: "home.create").firstMatch
                XCTAssertTrue(search.waitForExistence(timeout: 15), boundedHierarchy(app))
                XCTAssertTrue(plus.waitForExistence(timeout: 3), boundedHierarchy(app))
                let expected = words[language]!
                XCTAssertEqual(search.label, expected.label)
                XCTAssertEqual(plus.label, expected.create)
                XCTAssertLessThan(search.frame.maxX, plus.frame.minX + Self.framePoints, "plus right of search")
                XCTAssertEqual(plus.frame.midY, search.frame.midY, accuracy: Self.framePoints, "one row")
                keepScreenshot("roster-plus-\(language)-\(appearance == .dark ? "dark" : "light")", of: app)
                // SRCH1: the full-screen field carries the same words.
                search.tap()
                let field = app.textFields.matching(identifier: "home.search").firstMatch
                XCTAssertTrue(field.waitForExistence(timeout: 5), boundedHierarchy(app))
                XCTAssertEqual(field.placeholderValue, expected.placeholder)
                XCTAssertEqual(field.label, expected.label)
                app.terminate()
                XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
            }
        }
    }

    /// RD-1 (owner, 12 Dec 2026): Preferences, on the sliders glyph beside
    /// the plus, opens Chats' own settings (Settings › Chat, Back to the
    /// index); the account face still opens the whole index; Unread and
    /// Favourites stay in Search. vi at L, light.
    @MainActor
    func testHeaderPreferencesOpenChatSettingsAndTheFaceStillOpensSettings() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()

        let search = app.buttons.matching(identifier: "home.search.open").firstMatch
        let preferences = app.buttons.matching(identifier: "home.preferences").firstMatch
        let plus = app.buttons.matching(identifier: "home.create").firstMatch
        XCTAssertTrue(preferences.waitForExistence(timeout: 15), boundedHierarchy(app))
        let avatar = app.buttons.matching(identifier: "home.account").firstMatch
        XCTAssertTrue(search.exists && plus.exists && avatar.exists, boundedHierarchy(app))
        // Owner placement (12 Dec 2026): avatar → Search → sliders → +, the
        // plus rightmost and the sliders immediately left of it.
        XCTAssertLessThan(avatar.frame.minX, search.frame.minX, "avatar leads")
        XCTAssertLessThan(search.frame.minX, preferences.frame.minX, "sliders after Search")
        XCTAssertLessThan(preferences.frame.minX, plus.frame.minX, "plus rightmost, after the sliders")
        XCTAssertEqual(preferences.label, "Tùy chọn", "the locked Preferences words (RD-1b copy)")
        XCTAssertEqual(preferences.value as? String, "Trò chuyện", "spoken with the section it opens")
        XCTAssertGreaterThanOrEqual(preferences.frame.width, 44, "a 44 pt target")
        XCTAssertGreaterThanOrEqual(preferences.frame.height, 44, "a 44 pt target")
        XCTAssertLessThan(search.frame.maxX, preferences.frame.minX + Self.framePoints, "right of search")
        XCTAssertLessThan(preferences.frame.maxX, plus.frame.minX + Self.framePoints, "left of the plus")
        XCTAssertEqual(preferences.frame.midY, plus.frame.midY, accuracy: Self.framePoints, "one row")

        // Preferences opens Settings › Chat directly, its existing rows.
        preferences.tap()
        XCTAssertTrue(element(app, "account.settings.chat").waitForExistence(timeout: 5),
                      "Preferences did not open Settings › Chat: \(boundedHierarchy(app))")
        XCTAssertTrue(element(app, "account.settings.chat.muted.empty").exists
                          || app.descendants(matching: .any)
                              .matching(NSPredicate(format: "identifier BEGINSWITH 'account.settings.chat.muted.'"))
                              .firstMatch.exists,
                      "Settings › Chat lost its muted chats")
        XCTAssertTrue(element(app, "account.settings.chat.notifications").exists,
                      "Settings › Chat lost its notification preferences link")
        closeSettingsPage(in: app)
        XCTAssertTrue(element(app, "account.settings.index.general").exists, "Back did not land on the index")
        let done = app.buttons.matching(identifier: "account.close").firstMatch
        XCTAssertTrue(done.wait(for: \.isHittable, toEqual: true, timeout: 5), "no Done on the Settings index")
        done.tap()
        XCTAssertTrue(waitFor(3) { !element(app, "account.screen").exists }, "Settings stayed open")

        // The account face is unchanged: global Settings, the index.
        let account = app.buttons.matching(identifier: "home.account").firstMatch
        XCTAssertTrue(account.waitForExistence(timeout: 5))
        account.tap()
        let settingsRow = element(app, "home.account.settings")
        if settingsRow.waitForExistence(timeout: 2) { settingsRow.tap() }
        XCTAssertTrue(element(app, "account.settings.index.general").waitForExistence(timeout: 5),
                      "the account face no longer opens the Settings index")
        XCTAssertFalse(element(app, "account.settings.chat").exists, "the face opened a screen's section")
        done.tap()
        XCTAssertTrue(waitFor(3) { !element(app, "account.screen").exists }, "Settings stayed open")

        // Unread and Favourites are still reachable from Search.
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        XCTAssertTrue(element(app, "home.search.filter.unread").waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertTrue(element(app, "home.search.filter.favourites").exists, boundedHierarchy(app))
        XCTAssertFalse(app.buttons.matching(identifier: "home.preferences").firstMatch.isHittable,
                       "the search layer covers the header")
    }

    /// RD-1 at AX5 and in dark: Preferences and the plus share the row above
    /// the search, both 44 pt and reachable, en.
    @MainActor
    func testHeaderPreferencesAtAccessibilitySizeInDark() {
        addTeardownBlock { XCUIDevice.shared.appearance = .light }
        XCUIDevice.shared.appearance = .dark
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()

        let search = app.buttons.matching(identifier: "home.search.open").firstMatch
        let preferences = app.buttons.matching(identifier: "home.preferences").firstMatch
        let plus = app.buttons.matching(identifier: "home.create").firstMatch
        XCTAssertTrue(preferences.waitForExistence(timeout: 15), boundedHierarchy(app))
        XCTAssertTrue(preferences.isHittable, "Preferences is not reachable at AX5")
        XCTAssertEqual(preferences.label, "Preferences")
        XCTAssertEqual(preferences.value as? String, "Chat")
        XCTAssertGreaterThanOrEqual(preferences.frame.width, 44, "a 44 pt target")
        XCTAssertEqual(preferences.frame.midY, plus.frame.midY, accuracy: Self.framePoints,
                       "Preferences and plus share a row")
        XCTAssertLessThan(preferences.frame.maxY, search.frame.minY + Self.framePoints,
                          "the controls sit above the search at AX sizes")
        keepScreenshot("roster-preferences-en-dark-ax5", of: app)
        preferences.tap()
        XCTAssertTrue(element(app, "account.settings.chat").waitForExistence(timeout: 5),
                      "Preferences did not open Settings › Chat at AX5")
    }

    @MainActor
    func testPlusOpensStartChatWithRealRowsAndAvailableCreationActions() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()

        let create = app.buttons.matching(identifier: "home.create").firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 15), "Plus button did not appear beside search")
        create.tap()
        XCTAssertTrue(app.buttons.matching(identifier: "home.startChat.addFriend").firstMatch
            .waitForExistence(timeout: 3))
        XCTAssertFalse(app.navigationBars.staticTexts["Bắt đầu trò chuyện"].exists,
                       "Start chat draws no title (owner, 29 Nov 2026)")
        XCTAssertTrue(app.buttons.matching(identifier: "home.startChat.newAssistant").firstMatch.exists)
        // HC-5: New group is the People section's last row, as on desktop.
        XCTAssertTrue(revealStartChatNewGroup(app).exists, "no inline New group row")

        // Any row still in view after the scroll opens its conversation: one
        // wholly under the sheet's bar and search drawer, not a row the bar
        // half covers (a tap there lands on the bar and scrolls to the top).
        // The sheet's bar draws no title (owner, 29 Nov 2026), so it is found
        // by its frame: the lowest navigation bar on screen is the sheet's.
        let sheetBar = app.navigationBars.allElementsBoundByIndex.max { $0.frame.minY < $1.frame.minY }
        let barBottom = sheetBar?.frame.maxY ?? 0
        let existing = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'home.startChat.row.'")
        ).allElementsBoundByIndex.first { $0.isHittable && $0.isEnabled && $0.frame.minY >= barBottom }
        XCTAssertNotNil(existing, "Start chat has no existing conversation")
        existing?.tap()
        XCTAssertTrue(app.descendants(matching: .any)["home.scripted.destination"]
            .waitForExistence(timeout: 3))
    }

    /// HC-5: Start chat's "New group" is an inline row at the end of People
    /// (desktop `start-chat.tsx`), so a long list scrolls it into view.
    @MainActor
    private func revealStartChatNewGroup(_ app: XCUIApplication) -> XCUIElement {
        let newGroup = app.buttons.matching(identifier: "home.startChat.newGroup").firstMatch
        let sheet = app.descendants(matching: .any).matching(identifier: "home.startChat").firstMatch
        _ = sheet.waitForExistence(timeout: 3)
        for _ in 0..<6 where !(newGroup.exists && newGroup.isHittable) {
            app.swipeUp(velocity: .slow)
        }
        return newGroup
    }

    /// HC-5: a typed @name offers "Find @x on Atum", which opens Add friend
    /// already searching; a name with no match says so.
    @MainActor
    func testStartChatFindsATypedHandleOnAtum() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()

        let create = app.buttons.matching(identifier: "home.create").firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 15), boundedHierarchy(app))
        create.tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 3))
        search.tap()
        search.typeText("Zzz Không ai")
        XCTAssertTrue(app.descendants(matching: .any)["home.startChat.noMatches"].waitForExistence(timeout: 3),
                      "no no-match state")
        search.buttons.firstMatch.tap()
        search.typeText("@LAN_ANH")
        let find = app.buttons.matching(identifier: "home.startChat.find").firstMatch
        XCTAssertTrue(find.waitForExistence(timeout: 3), "no Find on Atum row")
        XCTAssertTrue(find.label.contains("@lan_anh"), find.label)
        find.tap()
        XCTAssertTrue(app.staticTexts["Không có ai trên Atum tên là @lan_anh."]
            .waitForExistence(timeout: 5))
    }

    @MainActor
    func testAddFriendFormNormalizesHandleAndShowsDirectoryResult() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()

        let create = app.buttons.matching(identifier: "home.create").firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 15), boundedHierarchy(app))
        create.tap()
        let addFriend = app.buttons.matching(identifier: "home.startChat.addFriend").firstMatch
        XCTAssertTrue(addFriend.waitForExistence(timeout: 3))
        addFriend.tap()

        let field = app.textFields.matching(identifier: "home.addFriend.handle").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        field.typeText("@LAN_ANH")
        let find = app.buttons.matching(identifier: "home.addFriend.find").firstMatch
        XCTAssertTrue(waitFor(3) { find.isEnabled }, "the normalized handle did not enable Find")
        find.tap()
        XCTAssertTrue(app.staticTexts["Không có ai trên Atum tên là @lan_anh."]
            .waitForExistence(timeout: 3))
    }

    @MainActor
    func testNewGroupSelectsKnownPersonAndOpensPublishedRoom() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()

        let create = app.buttons.matching(identifier: "home.create").firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 15), boundedHierarchy(app))
        create.tap()
        let newGroup = revealStartChatNewGroup(app)
        XCTAssertTrue(newGroup.exists, "no inline New group row")
        newGroup.tap()

        let name = app.textFields.matching(identifier: "home.newGroup.name").firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 3))
        name.tap()
        name.typeText("Nhóm thử")
        let lookup = app.textFields.matching(identifier: "home.newGroup.handle").firstMatch
        XCTAssertTrue(lookup.exists)
        let member = app.buttons.matching(identifier: "home.newGroup.member.@lan:atum.test").firstMatch
        XCTAssertTrue(member.waitForExistence(timeout: 3))
        XCTAssertLessThan(name.frame.minY, lookup.frame.minY)
        XCTAssertLessThan(lookup.frame.minY, member.frame.minY)
        XCTAssertFalse(app.buttons.matching(identifier: "home.newGroup.member.@alfred:atum.test").firstMatch.exists,
                       "phone has no shared-agent group consent/capability contract")
        XCTAssertTrue(app.staticTexts["Người được thêm sau cũng xem được tin nhắn trước đó."].exists)
        member.tap()
        let submit = app.buttons.matching(identifier: "home.newGroup.create").firstMatch
        XCTAssertTrue(submit.waitForExistence(timeout: 3))
        XCTAssertTrue(submit.isEnabled)
        submit.tap()
        XCTAssertTrue(app.descendants(matching: .any)["home.scripted.destination"]
            .waitForExistence(timeout: 3))
    }

    @MainActor
    func testNewAssistantShowsCloudDisclosureAndKeepsTheSameSetupRunning() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
            + probeArguments
        app.launch()

        let create = app.buttons.matching(identifier: "home.create").firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 15))
        create.tap()
        let newAssistant = app.buttons.matching(identifier: "home.startChat.newAssistant").firstMatch
        XCTAssertTrue(newAssistant.waitForExistence(timeout: 3))
        newAssistant.tap()

        let disclosure = app.staticTexts.matching(identifier: "home.newAssistant.disclosure").firstMatch
        let name = app.textFields.matching(identifier: "home.newAssistant.name").firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 3))
        let submit = app.buttons.matching(identifier: "home.newAssistant.create").firstMatch
        name.tap()
        // Not "Alfred": the scripted roster already has one, and the sheet
        // refuses a duplicate before anything is created (AS-3, desktop
        // `isDuplicateAssistantName`).
        name.typeText("Mây")
        XCTAssertTrue(submit.isEnabled)
        // At the decision, with the keyboard up and nothing scrolled: the
        // name, the Cloud terms and Create, in that order between the sheet's
        // bar and the keyboard. Frames, because a row under the keyboard can
        // still report itself hittable.
        let keyboard = app.keyboards.firstMatch
        let back = app.navigationBars.buttons.matching(identifier: "BackButton").firstMatch
        XCTAssertTrue(keyboard.exists, boundedHierarchy(app))
        XCTAssertTrue(name.isHittable && disclosure.isHittable && submit.isHittable, boundedHierarchy(app))
        XCTAssertGreaterThanOrEqual(name.frame.minY, back.frame.maxY, "the name is under the bar")
        XCTAssertGreaterThanOrEqual(disclosure.frame.minY, name.frame.maxY, "the terms come after the name")
        // Create's pinned bar starts 10 pt above the button.
        XCTAssertLessThanOrEqual(disclosure.frame.maxY, submit.frame.minY - 10, "the terms are under Create")
        XCTAssertLessThanOrEqual(submit.frame.maxY, keyboard.frame.minY, "Create is under the keyboard")
        keepScreenshot("new-assistant-terms-at-create-vi", of: app)
        submit.tap()
        XCTAssertTrue(waitFor(3) { submit.label == "Thử lại" && !name.isEnabled })
        submit.tap()
        XCTAssertTrue(waitFor(3) { self.probeLines("home-actions.txt").count == 2 })
        XCTAssertEqual(probeLines("home-actions.txt").map(\.text),
                       ["newAssistant Mây", "newAssistant Mây"])
    }

    @MainActor
    func testRosterAccessibilityAudit() throws {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let list = app.descendants(matching: .any).matching(identifier: "home.list").firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 15), "Home list did not appear")
        try auditIgnoringScrollEdges(app)
    }

    /// v1.0.1 roster typing (desktop #245, #250): with `-AtumDebugWorking`
    /// an assistant, a person and a group are typing. Each row swaps its
    /// preview for the small dots (a group's names beside them), keeps the
    /// time of its last message, and VoiceOver reads the typing sentence in
    /// the preview's place.
    @MainActor
    func testRosterTypingReplacesPreviewAndKeepsTime() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AtumDebugWorking", "-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN"]
        app.launch()
        let list = app.descendants(matching: .any).matching(identifier: "home.list").firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 15), "Home list did not appear")
        let typing = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH 'home.roster.row.' AND value CONTAINS 'typing'"))
        XCTAssertTrue(typing.firstMatch.waitForExistence(timeout: 5), "no typing roster row")
        let rows = typing.allElementsBoundByIndex
        XCTAssertGreaterThanOrEqual(rows.count, 3, "assistant, person and group rows type")
        for row in rows {
            XCTAssertTrue(row.label.contains("đang soạn tin"), row.label)
            XCTAssertFalse(row.label.contains("Nhắc mình gọi cho mẹ"), "stale preview read while typing: \(row.label)")
        }
        // The person's and the group's rows date a real message; typing
        // never takes the time's place (an assistant with no message has none).
        XCTAssertGreaterThanOrEqual(rows.filter { ($0.value as? String)?.contains("time") == true }.count, 2,
                                    "typing keeps the last message's time")
        XCTAssertTrue(rows.contains { $0.label.contains("Minh và Hoa đang soạn tin") },
                      "the group names its typers")
        keepScreenshot("roster-typing", of: app)
    }

    /// Evidence for the tab bar's Liquid Glass: the long roster scrolled so
    /// rows pass beneath the bar, in light and dark. The bar's bottom scroll
    /// edge is the system default soft edge (no hard line above the bar).
    @MainActor
    func testRosterUnderTabBarGlassAppearances() {
        for appearance in [XCUIDevice.Appearance.light, .dark] {
            XCUIDevice.shared.appearance = appearance
            let app = XCUIApplication()
            app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
                + ["-AtumDebugLongRoster", "-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN"]
            app.launch()
            let list = app.descendants(matching: .any).matching(identifier: "home.list").firstMatch
            XCTAssertTrue(list.waitForExistence(timeout: 15), "Home list did not appear")
            let window = app.windows.firstMatch
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
                .press(forDuration: 0.05,
                       thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)),
                       withVelocity: .slow, thenHoldForDuration: 0.5)
            keepScreenshot("roster-under-tabbar-\(appearance == .dark ? "dark" : "light")", of: app)
            app.terminate()
            XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
        }
        XCUIDevice.shared.appearance = .light
    }

    @MainActor
    func testRetappingHomeAtRootScrollsRosterToTop() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        let list = app.descendants(matching: .any).matching(identifier: "home.list").firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 15), "Home list did not appear")
        let atum = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Atum'")).firstMatch
        XCTAssertTrue(atum.exists)

        list.swipeUp()
        list.swipeUp()
        XCTAssertTrue(waitFor(2) { !atum.exists }, "Atum never moved offscreen")

        app.buttons.matching(identifier: "phone.tab.chats").firstMatch.tap()
        let restored = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Atum'")).firstMatch
        XCTAssertTrue(restored.waitForExistence(timeout: 2), "Home re-tap did not restore the roster top")
    }

    /// Owner report (28 Nov 2026): a tab return keeps Chats' own stack. The
    /// roster left showing is the roster on return; a chat left open is the
    /// same chat on return (a chat hides the tab bar, so it leaves through
    /// its Store link, as an assistant card's shelf link does).
    @MainActor
    func testChatsTabReturnKeepsRosterOrOpenChat() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN"]
        app.launch()
        let list = element(app, "home.list")
        XCTAssertTrue(list.waitForExistence(timeout: 15), "Home list did not appear")
        let chatsTab = app.buttons.matching(identifier: "phone.tab.chats").firstMatch
        let storeTab = app.buttons.matching(identifier: "phone.tab.store").firstMatch
        let destination = element(app, "home.scripted.destination")

        // Roster → Store → Chats: the roster, not a chat.
        storeTab.tap()
        XCTAssertTrue(element(app, "store.catalog").waitForExistence(timeout: 3))
        chatsTab.tap()
        XCTAssertTrue(waitFor(2) { chatsTab.isSelected })
        XCTAssertTrue(list.waitForExistence(timeout: 3), boundedHierarchy(app))
        XCTAssertFalse(destination.exists, "a tab return opened a chat over the roster")

        // Chat open → Store (the chat's Store link) → Chats: the same chat.
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Luna'")).firstMatch.tap()
        XCTAssertTrue(destination.waitForExistence(timeout: 5), boundedHierarchy(app))
        let opened = element(app, "home.scripted.destination.title").label
        XCTAssertTrue(opened.hasPrefix("Luna"), opened)
        element(app, "home.scripted.destination.store").tap()
        XCTAssertTrue(waitFor(3) { storeTab.isSelected })
        XCTAssertTrue(element(app, "store.catalog").waitForExistence(timeout: 3))
        chatsTab.tap()
        XCTAssertTrue(destination.waitForExistence(timeout: 3), boundedHierarchy(app))
        XCTAssertEqual(element(app, "home.scripted.destination.title").label, opened)
    }

    // MARK: Slice C: the voice capture hero in the bar

    /// Four destinations: the hero is the true centre of five slots. A tap
    /// runs the capture once and leaves the bar where it was: from a scrolled
    /// Home root (no scroll to top), twice in a row (no navigation claimed),
    /// from Team Space (still selected, its mention mark intact), and from
    /// Store with a chat left open on Home (that chat is still there on
    /// return). A pushed chat takes the hero away with the bar.
    @MainActor
    func testVoiceHeroCentresFourTabsAndCapturesWithoutSelecting() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
            + probeArguments
        app.launch()

        let list = element(app, "home.list")
        XCTAssertTrue(list.waitForExistence(timeout: 15), "Home list did not appear")
        let homeTab = phoneTab(app, "chats")
        let driveTab = phoneTab(app, "drive")
        let hero = phoneTab(app, "voiceCapture")
        let storeTab = phoneTab(app, "store")
        let teamSpaceTab = phoneTab(app, "team_space")
        XCTAssertTrue(hero.waitForExistence(timeout: 3), boundedHierarchy(app))
        XCTAssertTrue(homeTab.exists && driveTab.exists && storeTab.exists && teamSpaceTab.exists)
        XCTAssertEqual(hero.label, "Ghi âm nhanh")
        let centres = [homeTab, driveTab, hero, storeTab, teamSpaceTab].map(\.frame.midX)
        XCTAssertEqual(centres, centres.sorted(), "slot order is Home · Drive · hero · Store · Team Space")
        XCTAssertEqual(hero.frame.midX, (homeTab.frame.midX + teamSpaceTab.frame.midX) / 2, accuracy: 12,
                       "the hero is the bar's centre")
        XCTAssertTrue(homeTab.isSelected)
        XCTAssertFalse(hero.isSelected)
        XCTAssertTrue((teamSpaceTab.value as? String ?? "").contains("7"))

        // A scrolled Home root: a Home re-tap would scroll back to the top.
        let atum = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Atum'")).firstMatch
        XCTAssertTrue(atum.exists)
        list.swipeUp()
        list.swipeUp()
        XCTAssertTrue(waitFor(2) { !atum.exists }, "Atum never moved offscreen")
        hero.tap()
        XCTAssertTrue(waitFor(3) { self.voiceCaptures().count == 1 }, "\(voiceCaptures())")
        XCTAssertTrue(homeTab.isSelected)
        XCTAssertFalse(hero.isSelected, "the hero was selected")
        XCTAssertTrue(list.exists, "the hero replaced Home")
        XCTAssertFalse(atum.exists, "the hero scrolled Home to its top")
        hero.tap()
        XCTAssertTrue(waitFor(3) { self.voiceCaptures().count == 2 }, "\(voiceCaptures())")
        let homeTaps = voiceCaptures()
        XCTAssertTrue(homeTaps[0].hasPrefix("voiceCapture tab=home home=0 drive=0 store=0 team=0 nav="),
                      homeTaps[0])
        XCTAssertEqual(homeTaps[1], homeTaps[0], "the first tap moved a stack or claimed navigation")

        // A non-Home tab stays selected, with its content and mark.
        teamSpaceTab.tap()
        XCTAssertTrue(waitFor(2) { teamSpaceTab.isSelected })
        XCTAssertTrue(element(app, "teamSpace.screen").waitForExistence(timeout: 3))
        hero.tap()
        XCTAssertTrue(waitFor(3) { self.voiceCaptures().count == 3 }, "\(voiceCaptures())")
        XCTAssertTrue(voiceCaptures()[2].hasPrefix("voiceCapture tab=teamSpace "), voiceCaptures()[2])
        XCTAssertTrue(teamSpaceTab.isSelected)
        XCTAssertFalse(hero.isSelected)
        XCTAssertTrue(element(app, "teamSpace.screen").exists)
        XCTAssertTrue((teamSpaceTab.value as? String ?? "").contains("7"), "the mention mark went away")

        // A pushed chat hides the hero with the bar; Store brings both back.
        // Re-tap Home once returned so Luna is scrolled back below the sticky
        // root header instead of asking XCTest to drag-scroll mid-tap.
        homeTab.tap()
        XCTAssertTrue(waitFor(2) { homeTab.isSelected })
        homeTab.tap()
        XCTAssertTrue(atum.waitForExistence(timeout: 3), "Home re-tap did not scroll back to top")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Luna'")).firstMatch.tap()
        let destination = element(app, "home.scripted.destination")
        XCTAssertTrue(destination.waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertTrue(waitFor(5) { !hero.exists || !hero.isHittable }, "the hero stayed over a chat")
        let opened = element(app, "home.scripted.destination.title").label
        element(app, "home.scripted.destination.store").tap()
        XCTAssertTrue(waitFor(3) { storeTab.isSelected })
        XCTAssertTrue(hero.waitForExistence(timeout: 3) && hero.isHittable, boundedHierarchy(app))
        hero.tap()
        XCTAssertTrue(waitFor(3) { self.voiceCaptures().count == 4 }, "\(voiceCaptures())")
        XCTAssertTrue(voiceCaptures()[3].hasPrefix("voiceCapture tab=store home=1 "), voiceCaptures()[3])
        XCTAssertTrue(storeTab.isSelected)
        XCTAssertTrue(element(app, "store.catalog").exists)
        homeTab.tap()
        XCTAssertTrue(destination.waitForExistence(timeout: 3), boundedHierarchy(app))
        XCTAssertEqual(element(app, "home.scripted.destination.title").label, opened,
                       "the hero lost Home's open chat")
        XCTAssertEqual(voiceCaptures().count, 4, "a tap captured more than once")
    }

    /// Three destinations (no beta features): no centre, so the hero closes
    /// the bar as a trailing end-cap. A tap from Store keeps Store.
    @MainActor
    func testVoiceHeroEndCapsThreeTabsWithoutBetaFeatures() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL",
               "-AtumScriptedBetaFeatures", "NO"]
            + probeArguments
        app.launch()

        XCTAssertTrue(element(app, "home.list").waitForExistence(timeout: 15), "Home list did not appear")
        let homeTab = phoneTab(app, "chats")
        let driveTab = phoneTab(app, "drive")
        let storeTab = phoneTab(app, "store")
        let hero = phoneTab(app, "voiceCapture")
        XCTAssertTrue(hero.waitForExistence(timeout: 3), boundedHierarchy(app))
        XCTAssertFalse(phoneTab(app, "team_space").exists)
        XCTAssertTrue(homeTab.exists && driveTab.exists && storeTab.exists)
        let centres = [homeTab, driveTab, storeTab, hero].map(\.frame.midX)
        XCTAssertEqual(centres, centres.sorted(), "slot order is Home · Drive · Store · hero")

        storeTab.tap()
        XCTAssertTrue(waitFor(2) { storeTab.isSelected })
        XCTAssertTrue(element(app, "store.catalog").waitForExistence(timeout: 3))
        hero.tap()
        XCTAssertTrue(waitFor(3) { self.voiceCaptures().count == 1 }, "\(voiceCaptures())")
        XCTAssertTrue(voiceCaptures()[0].hasPrefix("voiceCapture tab=store "), voiceCaptures()[0])
        XCTAssertTrue(storeTab.isSelected)
        XCTAssertFalse(hero.isSelected)
        XCTAssertTrue(element(app, "store.catalog").exists)
        for identifier in ["chats", "drive", "store", "voiceCapture"] {
            XCTAssertTrue(phoneTab(app, identifier).exists, "phone.tab.\(identifier) stopped resolving")
        }
    }

    @MainActor
    private func phoneTab(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.buttons.matching(identifier: "phone.tab." + identifier).firstMatch
    }

    /// The scripted host's hero taps (`ScriptedHomeHost.scriptedVoiceCapture`).
    @MainActor
    private func voiceCaptures() -> [String] {
        probeLines("home-actions.txt").map(\.text).filter { $0.hasPrefix("voiceCapture ") }
    }

    /// Messaging slice 2: a request sits in the Requests inbox, and tapping it
    /// opens the safe invite preview. Nothing joins until Accept.
    @MainActor
    func testInvitationOpensPreviewThenAcceptJoinsAndPushes() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeInvite.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "home.section.requests")
            .firstMatch.waitForExistence(timeout: 15), "Requests inbox did not appear")
        let invite = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Đặng'")).firstMatch
        XCTAssertTrue(invite.waitForExistence(timeout: 15), "Invitation did not appear")
        XCTAssertTrue(invite.label.contains("Mời bạn trò chuyện"))

        invite.tap()
        let sheet = app.descendants(matching: .any).matching(identifier: "home.invite.sheet").firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 6), "Tapping a request must open the preview")
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "home.scripted.destination")
            .firstMatch.exists, "Tapping a request must not join or push")
        let accept = app.buttons.matching(identifier: "home.invite.accept").firstMatch
        XCTAssertTrue(accept.waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons.matching(identifier: "home.invite.decline").firstMatch.exists)

        accept.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "home.scripted.destination")
            .firstMatch.waitForExistence(timeout: 8), "Accepted invitation did not push")
        XCTAssertFalse(app.buttons.matching(identifier: "phone.tab.chats").firstMatch.exists,
                       "Tab bar remains visible in the pushed destination")
    }

    @MainActor
    func testSwipeActionsMutateRowsOnce() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
            + probeArguments
        app.launch()

        let list = app.descendants(matching: .any).matching(identifier: "home.list").firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 15))
        XCTAssertEqual(list.value as? String, "badge:9")

        var luna = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Luna'")).firstMatch
        XCTAssertTrue(luna.exists)
        luna.swipeRight()
        app.buttons["Đánh dấu đã đọc"].tap()
        XCTAssertTrue(waitFor(2) { (list.value as? String) == "badge:7" })

        luna = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Luna'")).firstMatch
        luna.swipeLeft()
        app.buttons["Tắt thông báo"].tap()
        XCTAssertTrue(waitFor(2) {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Luna' AND label CONTAINS 'Đã tắt thông báo'"))
                .firstMatch.exists
        })

        var family = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Gia đình'")).firstMatch
        family.swipeLeft()
        app.buttons["Ghim"].tap()
        family = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Gia đình'")).firstMatch
        XCTAssertTrue(waitFor(2) { family.label.contains("Đã ghim") })

        XCTAssertEqual(probeLines("home-actions.txt").map(\.text), [
            "unread !luna-plain:atum.test false",
            "muted !luna-plain:atum.test true",
            "pinned !gia-dinh:atum.test true",
        ])
    }

    @MainActor
    func testInvitationMenuDeclinesOnce() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeInvite.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
            + probeArguments
        app.launch()

        let invite = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Đặng'")).firstMatch
        XCTAssertTrue(invite.waitForExistence(timeout: 15))
        invite.press(forDuration: 1)
        let decline = app.buttons["Từ chối lời mời"]
        for _ in 0..<2 where !decline.waitForExistence(timeout: 5) {
            invite.press(forDuration: 1.2)
        }
        XCTAssertTrue(decline.waitForExistence(timeout: 5))
        decline.tap()
        XCTAssertTrue(waitFor(2) { !invite.exists })
        XCTAssertEqual(probeLines("home-actions.txt").map(\.text), [
            "declined !dang-invite:atum.test",
        ])
    }

    @MainActor
    func testPinLimitMenuKeepsDeleteAndDisablesPin() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homePinsFull.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
        app.launch()

        let list = app.descendants(matching: .any).matching(identifier: "home.list").firstMatch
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
        let pin = app.buttons["Ghim"]
        for _ in 0..<2 where !pin.waitForExistence(timeout: 5) {
            moon.press(forDuration: 1.2)
        }
        XCTAssertTrue(pin.waitForExistence(timeout: 5))
        XCTAssertFalse(pin.isEnabled)
        let delete = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Xóa cuộc trò chuyện'"))
            .firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 5), app.debugDescription)
    }

    @MainActor
    func testDeletingAppRoomLeavesReopenableAppRow() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
            + probeArguments
        app.launch()

        let list = app.descendants(matching: .any).matching(identifier: "home.list").firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 15))
        let moon = app.buttons["home.roster.row.!moon-plain:atum.test"]
        for _ in 0..<5 where !(moon.exists && moon.isHittable) {
            list.swipeUp()
        }
        guard moon.wait(for: \.isHittable, toEqual: true, timeout: 5) else {
            return XCTFail("Moon room never became hittable")
        }
        moon.press(forDuration: 1)
        let delete = app.buttons["Xóa cuộc trò chuyện"]
        if !delete.waitForExistence(timeout: 5), moon.isHittable {
            moon.press(forDuration: 1)
        }
        guard delete.waitForExistence(timeout: 5) else { return XCTFail("Missing room delete action") }
        delete.tap()
        let confirm = app.sheets.buttons["Xóa cuộc trò chuyện"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 2))
        confirm.tap()

        let replacement = app.buttons["home.roster.row.app:00000000-0000-4000-8000-00000000a001"]
        for _ in 0..<5 where !(replacement.exists && replacement.isHittable) {
            list.swipeUp()
        }
        guard replacement.wait(for: \.isHittable, toEqual: true, timeout: 5) else {
            return XCTFail("Synthetic app row did not replace the hidden room")
        }
        replacement.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "home.scripted.destination")
            .firstMatch.waitForExistence(timeout: 2))
        XCTAssertEqual(probeLines("home-actions.txt").map(\.text), [
            "hidden !moon-plain:atum.test",
        ])
    }

    // MARK: Home search: People (desktop roster global search)

    @MainActor
    private func launchPeopleSearch(language: String = "vi", size: String = "UICTContentSizeCategoryL",
                                    extraArguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AppleLanguages", "(\(language))", "-AppleLocale", language == "vi" ? "vi_VN" : "en_US",
               "-UIPreferredContentSizeCategoryName", size]
            + extraArguments
            + probeArguments
        app.launch()
        // SRCH1: the capsule opens the full-screen search, whose field takes focus.
        let open = element(app, "home.search.open")
        XCTAssertTrue(open.waitForExistence(timeout: 15), boundedHierarchy(app))
        open.tap()
        let search = element(app, "home.search")
        XCTAssertTrue(search.waitForExistence(timeout: 5), boundedHierarchy(app))
        // A loaded simulator can drop the first tap or be slow to hand the
        // field the keyboard: tap again until it has focus.
        var focused = false
        for _ in 0..<4 where !focused {
            search.tap()
            focused = waitFor(8) { (search.value(forKey: "hasKeyboardFocus") as? Bool) == true }
        }
        XCTAssertTrue(focused, "the Home search did not take focus")
        return app
    }

    @MainActor
    private func peopleSearches() -> [String] {
        probeLines("home-actions.txt").map(\.text).filter { $0.hasPrefix("peopleSearch ") }
    }

    /// The owner's report: an @handle typed into Home's search found nothing.
    /// Desktop's search lists People found by the directory under the
    /// roster's own matches' search block; tapping one opens their chat.
    @MainActor
    func testHomeSearchFindsAPersonByHandleAndOpensTheirChat() {
        let app = launchPeopleSearch()
        let search = element(app, "home.search")

        // One character asks nothing (desktop: two or more).
        search.typeText("@")
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertEqual(peopleSearches(), [], "a single character searched the directory")
        XCTAssertFalse(element(app, "home.section.people").exists)

        search.typeText("somehandle")
        let person = element(app, "home.people.@somehandle:atum.test")
        XCTAssertTrue(person.waitForExistence(timeout: 15), boundedHierarchy(app))
        XCTAssertTrue(element(app, "home.section.people").exists)
        XCTAssertTrue(person.label.contains("Thảo Nguyên") && person.label.contains("@somehandle"),
                      "row reads \(person.label)")
        XCTAssertEqual(peopleSearches().last, "peopleSearch @somehandle")
        XCTAssertFalse(element(app, "home.people.@some-assistant:atum.test").exists,
                       "an assistant is not a person")

        person.tap()
        XCTAssertTrue(element(app, "home.scripted.destination").waitForExistence(timeout: 15))
        XCTAssertTrue(probeLines("home-actions.txt").map(\.text).contains("openPerson @somehandle:atum.test"))
    }

    @MainActor
    func testHomeSearchDoesNotListAKnownChatAgainUnderPeople() {
        let app = launchPeopleSearch()
        element(app, "home.search").typeText("lan")
        XCTAssertTrue(waitFor(15) { self.peopleSearches().contains("peopleSearch lan") },
                      "the directory was not asked")
        // The answer has landed (Lan, already a chat); only the chat's own row shows,
        // in the search layer (by identifier: the covered roster has a "Lan" row too).
        XCTAssertTrue(waitFor(15) { !self.element(app, "home.people.searching").exists })
        XCTAssertFalse(element(app, "home.people.@lan:atum.test").exists, "Lan is listed twice")
        XCTAssertFalse(element(app, "home.section.people").exists)
        XCTAssertTrue(element(app, "home.search.row.!lan:atum.test").exists, "the search lost Lan's chat row")
    }

    /// Evidence of the People section: light and dark, English and
    /// Vietnamese, and the largest accessibility size.
    @MainActor
    func testHomeSearchPeopleAppearances() {
        addTeardownBlock { XCUIDevice.shared.appearance = .light }
        let runs: [(String, XCUIDevice.Appearance, String)] = [
            ("en", .light, "UICTContentSizeCategoryAccessibilityXXXL"),
            ("en", .light, "UICTContentSizeCategoryL"),
            ("en", .dark, "UICTContentSizeCategoryL"),
            ("vi", .light, "UICTContentSizeCategoryL"),
            ("vi", .dark, "UICTContentSizeCategoryL"),
        ]
        for (language, appearance, size) in runs {
            XCUIDevice.shared.appearance = appearance
            let app = showPeople(language: language, size: size)
            let tag = "\(language)-\(appearance == .dark ? "dark" : "light")-"
                + (size.hasSuffix("AccessibilityXXXL") ? "ax5" : "l")
            keepScreenshot("home-search-people-\(tag)", of: app)
            app.terminate()
            XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
        }
    }

    /// The accessibility audit of the People section at the largest size.
    @MainActor
    func testHomeSearchPeopleAccessibilityAudit() throws {
        let app = showPeople(language: "en", size: "UICTContentSizeCategoryAccessibilityXXXL")
        try auditIgnoringScrollEdges(app)
    }

    /// Control for the audit above: the same search header with only a
    /// roster match (Lan is a chat, so People stays empty).
    @MainActor
    func testHomeSearchRosterMatchAccessibilityAuditControl() throws {
        let app = launchPeopleSearch(language: "en", size: "UICTContentSizeCategoryAccessibilityXXXL")
        element(app, "home.search").typeText("lan\n")
        XCTAssertTrue(waitFor(15) { self.peopleSearches().contains("peopleSearch lan") })
        XCTAssertTrue(waitFor(15) { !self.element(app, "home.people.searching").exists })
        XCTAssertFalse(element(app, "home.section.people").exists)
        let row = element(app, "home.search.row.!lan:atum.test")
        XCTAssertTrue(row.isHittable, boundedHierarchy(app))
        let coveredRow = element(app, "home.roster.row.!luna-plain:atum.test")
        XCTAssertFalse(coveredRow.exists && coveredRow.isHittable,
                       "the covered roster row should be unreachable during search")
        try auditIgnoringScrollEdges(app) { issue in
            self.verifyRosterSearchContrast(issue, in: row, app: app)
        }
    }

    /// Xcode 27 sometimes judges the search row's AX5 time and unread count
    /// as one vision node (hosted runs 46967397133 and 46921611504). The
    /// timestamp is on the row ground and the count is on the pill fill.
    /// Xcode can label the node with the covered roster's preview and report
    /// a text rectangle inset from the native row. Its top must land within
    /// the visible row's lower half. Measure both pairs in the reported crop.
    @MainActor
    private func verifyRosterSearchContrast(
        _ issue: XCUIAccessibilityAuditIssue, in row: XCUIElement, app: XCUIApplication
    ) -> Bool {
        guard issue.compactDescription.contains("SwiftUI.AccessibilityNode")
                || issue.detailedDescription.contains("SwiftUI.AccessibilityNode"),
              let target = issue.element, row.exists else { return false }
        let frame = target.frame
        let rowFrame = row.frame
        let isRowMetadata = frame.minY >= rowFrame.midY && frame.minY < rowFrame.maxY
            && frame.midX >= rowFrame.minX && frame.midX <= rowFrame.maxX
        // The contrast-only retry can also label the Assistants tab's text
        // with Luna's unread count. Check the text that is actually drawn there.
        let assistants = element(app, "home.search.tab.assistants")
        let isCoveredBadge = target.label == "2" && assistants.exists
            && assistants.frame.contains(CGPoint(x: frame.midX, y: frame.midY))
        let appFrame = app.frame
        guard isRowMetadata || isCoveredBadge, !frame.isEmpty, appFrame.contains(frame),
              let image = app.screenshot().image.cgImage else { return false }
        let scale = CGFloat(image.width) / appFrame.width
        let box = CGRect(x: (frame.minX - appFrame.minX) * scale,
                         y: (frame.minY - appFrame.minY) * scale,
                         width: frame.width * scale, height: frame.height * scale).integral
        guard let crop = image.cropping(to: box) else { return false }
        if isCoveredBadge {
            guard let contrast = Self.searchTabTextContrast(in: crop), contrast >= 4.5 else { return false }
            record("audit.contrast.homeSearchAssistantsTab", String(format: "%.2f:1", contrast))
            return true
        }
        guard let ratios = Self.rosterMetadataContrast(in: crop, scale: scale),
              ratios.time >= 4.5, ratios.badge >= 4.5 else { return false }
        record("audit.contrast.homeSearchRosterMetadata",
               String(format: "time %.2f:1, unread count %.2f:1", ratios.time, ratios.badge))
        return true
    }

    private static func searchTabTextContrast(in crop: CGImage) -> Double? {
        var counts: [UInt32: Int] = [:]
        for pixel in sRGBPixels(in: crop) { counts[pixel, default: 0] += 1 }
        let colors = counts.sorted { $0.value > $1.value }
        guard colors.count >= 2, colors[1].value >= 3 else { return nil }
        return contrastRatio(relativeLuminance(colors[0].key), relativeLuminance(colors[1].key))
    }

    /// A horizontal slice through this fixture has time glyphs, a gap, a
    /// filled pill and blank ground to its right. Use the widest pill slice
    /// to stay inside its rounded ends. Sample the count in the middle half
    /// of the pill, where every pixel is either fill or glyph ink.
    private static func rosterMetadataContrast(
        in crop: CGImage, scale: CGFloat
    ) -> (time: Double, badge: Double)? {
        let pixels = sRGBPixels(in: crop)
        var widestPill: Range<Int> = 0..<0
        var sample: ArraySlice<UInt32> = []
        let minimumPillWidth = Int((24 * scale).rounded(.up))
        let minimumGap = Int((4 * scale).rounded(.up))
        for start in stride(from: 0, to: pixels.count, by: crop.width) {
            let line = pixels[start..<(start + crop.width)]
            guard let ground = line.last,
                  let last = line.lastIndex(where: { $0 != ground }),
                  line.endIndex - last > minimumPillWidth,
                  let gapEnd = line[..<last].lastIndex(of: ground) else { continue }
            let pill = (gapEnd + 1)..<(last + 1)
            guard pill.count >= minimumPillWidth, pill.count > widestPill.count,
                  pill.lowerBound - start >= 2 * pill.count,
                  let timeEnd = line[..<gapEnd].lastIndex(where: { $0 != ground }),
                  pill.lowerBound - timeEnd > minimumGap else { continue }
            widestPill = pill
            sample = line
        }
        guard let ground = sample.last else { return nil }
        let inset = widestPill.count / 8
        let fill = sample[widestPill.lowerBound + inset]
        guard fill == sample[widestPill.upperBound - inset - 1] else { return nil }

        func ink(in region: ArraySlice<UInt32>, on ground: UInt32) -> UInt32? {
            var counts: [UInt32: Int] = [:]
            for pixel in region where pixel != ground { counts[pixel, default: 0] += 1 }
            guard let mode = counts.max(by: { $0.value < $1.value }), mode.value >= 3 else { return nil }
            return mode.key
        }
        let time = sample[..<widestPill.lowerBound]
        let count = sample[(widestPill.lowerBound + 2 * inset)..<(widestPill.upperBound - 2 * inset)]
        guard let timeInk = ink(in: time, on: ground),
              let countInk = ink(in: count, on: fill) else { return nil }
        return (contrastRatio(relativeLuminance(timeInk), relativeLuminance(ground)),
                contrastRatio(relativeLuminance(countInk), relativeLuminance(fill)))
    }

    @MainActor
    private func showPeople(language: String, size: String) -> XCUIApplication {
        let app = launchPeopleSearch(language: language, size: size)
        // Return ends editing and keeps the query (`HomeSearchField`), so
        // the audit judges the app, not the system keyboard.
        element(app, "home.search").typeText("@somehandle\n")
        let person = element(app, "home.people.@somehandle:atum.test")
        XCTAssertTrue(person.waitForExistence(timeout: 15), boundedHierarchy(app))
        XCTAssertTrue(person.isHittable, "the person row is not reachable at \(size)")
        return app
    }

    // MARK: Channels, Messages and Files (desktop roster global search)

    @MainActor
    private func companySearches() -> [String] {
        probeLines("home-actions.txt").map(\.text).filter { $0.hasPrefix("companySearch ") }
    }

    /// Desktop's global search block in SRCH1's tabs: Chats draws the
    /// roster's matches, People and Channels; Messages draws Messages, then
    /// Files. Both keep desktop's order.
    @MainActor
    func testHomeSearchListsChannelsMessagesAndFilesInDesktopOrder() {
        let app = launchPeopleSearch(language: "en")
        let search = element(app, "home.search")
        search.typeText("l")
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertEqual(companySearches(), [], "a single character searched the companies")
        XCTAssertFalse(element(app, "home.section.channels").exists)

        search.typeText("aunch\n")
        let channelsHeader = element(app, "home.section.channels")
        XCTAssertTrue(channelsHeader.waitForExistence(timeout: 15), boundedHierarchy(app))
        XCTAssertTrue(waitFor(15) { !self.element(app, "home.people.searching").exists })
        let chatsHeaders = ["people", "channels"].map { element(app, "home.section.\($0)") }
        XCTAssertTrue(chatsHeaders.allSatisfy(\.exists), boundedHierarchy(app))
        XCTAssertLessThan(chatsHeaders[0].frame.minY, chatsHeaders[1].frame.minY, "People before Channels")
        XCTAssertEqual(channelsHeader.label, "Channels and teams")
        XCTAssertEqual(Set(companySearches()), ["companySearch messages launch", "companySearch files launch"])

        // Channels: the Team Space rooms named "launch…", not "general".
        XCTAssertTrue(element(app, "home.channels.!launch:atum.test").exists)
        XCTAssertTrue(element(app, "home.channels.!launch-vn:atum.test").exists)
        XCTAssertFalse(element(app, "home.channels.!general:atum.test").exists)
        XCTAssertFalse(element(app, "home.section.messages").exists, "messages belong to the Messages tab")
        // Messages and Files: the room's name, then the words or the file's name.
        showSearchTab(app, "messages")
        let headers = ["messages", "files"].map { element(app, "home.section.\($0)") }
        XCTAssertTrue(headers[1].waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertLessThan(headers[0].frame.minY, headers[1].frame.minY, "Messages before Files")
        let message = element(app, "home.messages.$launch-review")
        XCTAssertTrue(message.label.hasPrefix("general, Can we move the launch review"), message.label)
        XCTAssertEqual(element(app, "home.files.$launch-deck").label, "launch, launch-deck.pdf")

        message.tap()
        XCTAssertTrue(element(app, "home.scripted.destination").waitForExistence(timeout: 15))
        XCTAssertTrue(probeLines("home-actions.txt").map(\.text).contains("openResult $launch-review"))
    }

    /// Review should-fix 3: when the re-check or the navigation fails, the
    /// tap opens nothing and the row can be tried again (Home posts the
    /// generic error announcement and the error haptic).
    @MainActor
    func testHomeSearchResultThatCannotOpenStaysOnHome() {
        let app = launchPeopleSearch(language: "en")
        element(app, "home.search").typeText("launch\n")
        showSearchTab(app, "messages")
        let draft = element(app, "home.messages.$launch-draft")
        XCTAssertTrue(draft.waitForExistence(timeout: 15), boundedHierarchy(app))
        draft.tap()
        XCTAssertTrue(waitFor(10) { self.probeLines("home-actions.txt").map(\.text).contains("openResult $launch-draft") })
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertFalse(element(app, "home.scripted.destination").exists, "a refused result navigated")
        XCTAssertTrue(draft.exists && draft.isEnabled, "the row did not come back after the failure")
        // The next result still opens.
        element(app, "home.messages.$launch-review").tap()
        XCTAssertTrue(element(app, "home.scripted.destination").waitForExistence(timeout: 15))
    }

    /// Review round 2, Home rendering: rows already on screen follow the
    /// live eligibility. The account leaves "Launch Việt Nam" after the answer
    /// landed (same query, same companies, so no new search): its message row
    /// goes, the others stay.
    @MainActor
    func testHomeSearchHidesResultsOfARoomLeftWhileShown() throws {
        let app = launchPeopleSearch(language: "en",
                                     extraArguments: ["-AtumScriptedLeaveAfterSearch", "!launch-vn:atum.test"])
        element(app, "home.search").typeText("launch\n")
        showSearchTab(app, "messages")
        let draft = element(app, "home.messages.$launch-draft")
        XCTAssertTrue(element(app, "home.messages.$launch-review").waitForExistence(timeout: 15),
                      boundedHierarchy(app))
        let list = element(app, "home.list")
        XCTAssertTrue(revealByScrolling(draft, in: list), boundedHierarchy(app))
        try Data().write(to: probeFolder.appendingPathComponent("leave-search-room"), options: .atomic)
        XCTAssertTrue(waitFor(15) { self.probeLines("home-actions.txt").map(\.text).contains("left !launch-vn:atum.test") })
        XCTAssertTrue(waitFor(10) { !draft.exists }, "a left room's result stayed on screen")
        XCTAssertTrue(revealByScrolling(element(app, "home.messages.$launch-review"), in: list, up: false),
                      boundedHierarchy(app))
        XCTAssertTrue(revealByScrolling(element(app, "home.files.$launch-deck"), in: list), boundedHierarchy(app))
        let searches = probeLines("home-actions.txt").map(\.text).filter { $0 == "companySearch messages launch" }
        XCTAssertEqual(searches.count, 1, "the row went by rendering, not by a new search")
    }

    /// Tapping a channel opens its room, as desktop selects it.
    @MainActor
    func testHomeSearchChannelOpensItsRoom() {
        let app = launchPeopleSearch(language: "en")
        element(app, "home.search").typeText("launch viet\n")
        let channel = element(app, "home.channels.!launch-vn:atum.test")
        XCTAssertTrue(channel.waitForExistence(timeout: 15), boundedHierarchy(app))
        XCTAssertFalse(element(app, "home.channels.!launch:atum.test").exists)
        channel.tap()
        XCTAssertTrue(element(app, "home.scripted.destination").waitForExistence(timeout: 15))
    }

    /// Evidence of the new sections: light and dark, English and Vietnamese,
    /// and the largest accessibility size (top, then scrolled to Files).
    @MainActor
    func testHomeSearchChannelsMessagesFilesAppearances() {
        addTeardownBlock { XCUIDevice.shared.appearance = .light }
        let runs: [(String, XCUIDevice.Appearance, String)] = [
            ("en", .light, "UICTContentSizeCategoryL"),
            ("en", .dark, "UICTContentSizeCategoryL"),
            ("vi", .light, "UICTContentSizeCategoryL"),
            ("vi", .dark, "UICTContentSizeCategoryL"),
            ("en", .light, "UICTContentSizeCategoryAccessibilityXXXL"),
        ]
        for (language, appearance, size) in runs {
            XCUIDevice.shared.appearance = appearance
            let app = showGlobalSections(language: language, size: size)
            let tag = "\(language)-\(appearance == .dark ? "dark" : "light")-"
                + (size.hasSuffix("AccessibilityXXXL") ? "ax5" : "l")
            keepScreenshot("home-search-cmf-\(tag)", of: app)
            showSearchTab(app, "messages")
            XCTAssertTrue(element(app, "home.section.messages").waitForExistence(timeout: 5), boundedHierarchy(app))
            keepScreenshot("home-search-cmf-\(tag)-messages", of: app)
            if size.hasSuffix("AccessibilityXXXL") {
                let file = element(app, "home.files.$launch-deck")
                for _ in 0..<8 where !file.isHittable { app.swipeUp() }
                XCTAssertTrue(file.isHittable, "the Files row is not reachable at \(size)")
                keepScreenshot("home-search-cmf-\(tag)-files", of: app)
            }
            app.terminate()
            XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
        }
    }

    /// The accessibility audit of the new sections at the largest size.
    /// "kickoff" finds a channel, a message and a file and nobody in the
    /// directory, so the People row's quarantined monogram finding
    /// (`testHomeSearchPeopleAccessibilityAudit`) stays out of this one.
    @MainActor
    func testHomeSearchChannelsMessagesFilesAccessibilityAudit() throws {
        let app = launchPeopleSearch(language: "en", size: "UICTContentSizeCategoryAccessibilityXXXL")
        element(app, "home.search").typeText("kickoff\n")
        XCTAssertTrue(element(app, "home.section.channels").waitForExistence(timeout: 15), boundedHierarchy(app))
        XCTAssertTrue(waitFor(15) { !self.element(app, "home.people.searching").exists })
        XCTAssertFalse(element(app, "home.section.people").exists)
        XCTAssertTrue(element(app, "home.channels.!kickoff:atum.test").exists)
        try auditIgnoringScrollEdges(app)
        // Then the Messages and Files rows on their tab, scrolled into view.
        showSearchTab(app, "messages")
        let file = element(app, "home.files.$kickoff-agenda")
        for _ in 0..<8 where !file.isHittable { app.swipeUp() }
        XCTAssertTrue(file.isHittable, "the Files row is not reachable at AX XXXL")
        try auditIgnoringScrollEdges(app)
    }

    @MainActor
    private func showGlobalSections(language: String, size: String) -> XCUIApplication {
        let app = launchPeopleSearch(language: language, size: size)
        // Return ends editing and keeps the query, so the keyboard is gone.
        element(app, "home.search").typeText("launch\n")
        XCTAssertTrue(element(app, "home.section.channels").waitForExistence(timeout: 15), boundedHierarchy(app))
        XCTAssertTrue(waitFor(15) { !self.element(app, "home.people.searching").exists })
        return app
    }

    /// SRCH1: one of the full-screen search's result tabs.
    @MainActor
    private func showSearchTab(_ app: XCUIApplication, _ tab: String) {
        let button = element(app, "home.search.tab.\(tab)")
        XCTAssertTrue(button.waitForExistence(timeout: 5), boundedHierarchy(app))
        button.tap()
        XCTAssertTrue(waitFor(5) { button.isSelected }, "the \(tab) tab did not select")
    }

    // MARK: Verified @handles (desktop `PersonHandleLine`, `chatRowHandle`)

    @MainActor
    private func handleRequests() -> [String] {
        probeLines("handle-requests.txt").map(\.text)
    }

    /// A one-to-one chat is found by its partner's verified handle, which then
    /// stands in for the latest message (desktop shows it while searching);
    /// the row asks the directory for that handle when it appears.
    @MainActor
    func testHomeSearchFindsAChatByItsPartnersHandle() {
        let app = launchPeopleSearch()
        element(app, "home.search").typeText("lannguyen")
        // SRCH1: the search layer's row, by identifier. The roster's "Lan"
        // row (latest message, no handle) stays in the tree under the search
        // and matched a label query first (r18 shard 3, run 46586548709).
        let lan = element(app, "home.search.row.!lan:atum.test")
        XCTAssertTrue(lan.waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertTrue(waitFor(5) { lan.label.contains("@lannguyen") }, lan.label)
        XCTAssertTrue(waitFor(5) { self.handleRequests().contains { $0.contains("@lan:atum.test") } },
                      "the visible row did not ask for its handle")
    }

    /// Start chat captions a person with their @handle; New group fills a
    /// candidate's handle from the cache when its answer carried none.
    @MainActor
    func testStartChatAndNewGroupShowVerifiedHandles() {
        let app = launchHandleRoster(language: "vi", appearance: .light)
        let lan = element(app, "home.startChat.row.!lan:atum.test")
        XCTAssertTrue(lan.waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertTrue(lan.label.contains("@lannguyen"), lan.label)
        XCTAssertTrue(waitFor(5) { self.handleRequests().contains { $0.contains("@lan:atum.test") } })

        let newGroup = revealStartChatNewGroup(app)
        XCTAssertTrue(newGroup.exists, "no inline New group row")
        newGroup.tap()
        let member = app.buttons.matching(identifier: "home.newGroup.member.@lan:atum.test").firstMatch
        XCTAssertTrue(member.waitForExistence(timeout: 3), boundedHierarchy(app))
        XCTAssertTrue(member.label.contains("@lannguyen"), member.label)
    }

    /// Evidence: Home search by handle, Start chat and New group in English
    /// and Vietnamese, light and dark.
    @MainActor
    func testVerifiedHandlesAppearances() {
        addTeardownBlock { XCUIDevice.shared.appearance = .light }
        for language in ["en", "vi"] {
            for appearance in [XCUIDevice.Appearance.light, .dark] {
                let tag = "\(language)-\(appearance == .dark ? "dark" : "light")"
                XCUIDevice.shared.appearance = appearance
                let search = launchPeopleSearch(language: language)
                element(search, "home.search").typeText("lan\n")
                XCTAssertTrue(search.buttons.matching(NSPredicate(format: "label CONTAINS '@lannguyen'")).firstMatch
                    .waitForExistence(timeout: 5), boundedHierarchy(search))
                keepScreenshot("handles-home-search-\(tag)", of: search)
                search.terminate()
                XCTAssertTrue(search.wait(for: .notRunning, timeout: 5))

                let app = launchHandleRoster(language: language, appearance: appearance)
                XCTAssertTrue(element(app, "home.startChat.row.!lan:atum.test").waitForExistence(timeout: 5))
                keepScreenshot("handles-start-chat-\(tag)", of: app)
                let newGroup = revealStartChatNewGroup(app)
                newGroup.tap()
                XCTAssertTrue(app.buttons.matching(identifier: "home.newGroup.member.@lan:atum.test").firstMatch
                    .waitForExistence(timeout: 3))
                keepScreenshot("handles-new-group-\(tag)", of: app)
                app.terminate()
                XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
            }
        }
    }

    @MainActor
    private func launchHandleRoster(language: String, appearance: XCUIDevice.Appearance) -> XCUIApplication {
        XCUIDevice.shared.appearance = appearance
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AppleLanguages", "(\(language))", "-AppleLocale", language == "vi" ? "vi_VN" : "en_US",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
            + probeArguments
        app.launch()
        let create = app.buttons.matching(identifier: "home.create").firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 15), boundedHierarchy(app))
        create.tap()
        XCTAssertTrue(element(app, "home.startChat").waitForExistence(timeout: 3))
        return app
    }
}
