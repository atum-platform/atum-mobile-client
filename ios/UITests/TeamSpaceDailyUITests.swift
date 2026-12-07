import AtumChat
import XCTest

/// Workplace daily-use slice (U1/U2/U4) on the real `TeamSpaceScreen` and
/// `ChatComposer` with synthetic data: the channel list is the Workplace root
/// (not a sheet), marks render from counts, "Not now" clears an invitation,
/// mute goes through the same call as a Home row, and the `@` picker inserts a
/// name and sends `m.mentions.user_ids`.
final class TeamSpaceDailyUITests: TranscriptUITestCase {
    private static let vietnamese = ["-AppleLanguages", "(vi)", "-AppleLocale", "vi_VN",
                                     "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]

    @MainActor
    private func launchWorkplace() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AtumDebugTeamSpace"] + probeArguments + Self.vietnamese
        app.launch()
        XCTAssertTrue(element(app, "teamSpace.screen").waitForExistence(timeout: 15), "no Workplace")
        return app
    }

    /// Scrolls the channel list until `target` is on screen; false if it never is.
    @MainActor
    private func reveal(_ target: XCUIElement, in app: XCUIApplication, attempts: Int = 6) -> Bool {
        for _ in 0..<attempts where !(target.exists && target.isHittable) {
            app.swipeUp(velocity: .slow)
        }
        return target.exists && target.isHittable
    }

    /// SMALL1 (coordinator decision, 1 Dec 2026): the Team Space root uses
    /// HDR1's one root row, with no navigation bar and no search drawer under
    /// it. UI-TEAMSPACE-REVAMP (owner, 7 Dec 2026): the row holds only the
    /// company switcher, the search field and "…" (no bell, no sliders view
    /// menu); Chat · Board is a tab strip under the row and Activity is the
    /// Chat page's first row. Focus swaps the switcher and menu for Cancel;
    /// Return ends editing. A pushed channel keeps the system bar and Back.
    @MainActor
    func testTeamSpaceRootHasOneHeaderRowAndPushedScreensKeepBack() {
        let app = launchWorkplace()
        let header = element(app, "phone.rootHeader")
        XCTAssertTrue(header.waitForExistence(timeout: 5), boundedHierarchy(app))
        let field = element(app, "company.search")
        let pieces = [companyTitle(app, "Anka"), field,
                      app.buttons.matching(identifier: "company.menu").firstMatch]
        for piece in pieces {
            XCTAssertTrue(piece.waitForExistence(timeout: 3), boundedHierarchy(app))
            XCTAssertEqual(piece.frame.midY, field.frame.midY, accuracy: 6,
                           "\(piece.identifier) is not on the search field's row")
        }
        // Four glass circles crowded the field; the bell and the sliders are gone from the row.
        XCTAssertEqual(header.buttons.matching(identifier: "company.activity.open").count, 0,
                       "Activity left the header row")
        XCTAssertEqual(header.buttons.matching(identifier: "company.pages").count, 0,
                       "the page menu left the header row")
        // The pages are a tab strip under the row (desktop `company-space-tabs.tsx`).
        let tabs = element(app, "company.pages")
        XCTAssertTrue(tabs.waitForExistence(timeout: 3), boundedHierarchy(app))
        XCTAssertGreaterThanOrEqual(tabs.frame.minY, header.frame.maxY - 1, "the tabs sit under the row")
        let chatTab = app.buttons.matching(identifier: "company.page.chat").firstMatch
        XCTAssertTrue(chatTab.exists, boundedHierarchy(app))
        XCTAssertTrue(chatTab.isSelected, "Chat is the open page")
        XCTAssertTrue(app.buttons.matching(identifier: "company.page.board").firstMatch.exists)
        // Activity leads the Chat page's quick-access rows, above Channels.
        let activity = app.buttons.matching(identifier: "company.activity.open").firstMatch
        XCTAssertTrue(activity.waitForExistence(timeout: 3), boundedHierarchy(app))
        let channels = element(app, "company.section")
        if channels.exists {
            XCTAssertLessThan(activity.frame.maxY, channels.frame.minY + 1, "Activity sits above Channels")
        }
        XCTAssertFalse(app.navigationBars.buttons.matching(identifier: "company.switcher").firstMatch.exists,
                       "the switcher left the navigation bar")
        XCTAssertEqual(app.searchFields.count, 0, "no search drawer under the row")
        keepScreenshot("small1-team-space-header", of: app)

        // Focus: Cancel replaces the switcher and the menu, as on Home.
        let focused = NSPredicate(format: "hasKeyboardFocus == true")
        field.tap()
        let cancel = element(app, "company.search.cancel")
        XCTAssertTrue(cancel.waitForExistence(timeout: 3), boundedHierarchy(app))
        XCTAssertTrue(waitFor(3) { !self.companyTitle(app, "Anka").exists }, "the switcher stayed while searching")
        // Return (nothing typed) ends editing: the keyboard goes and the row comes back.
        field.typeText("\n")
        XCTAssertTrue(waitFor(3) { !focused.evaluate(with: field) }, "Return left the keyboard up")
        XCTAssertTrue(waitFor(3) { self.companyTitle(app, "Anka").exists && !cancel.exists }, boundedHierarchy(app))

        // A pushed channel keeps the system bar and its Back.
        let general = app.buttons.matching(identifier: "company.channel.general").firstMatch
        XCTAssertTrue(general.waitForExistence(timeout: 3), boundedHierarchy(app))
        general.tap()
        XCTAssertTrue(element(app, "teamSpace.scripted.destination").waitForExistence(timeout: 3))
        XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 3), "a pushed screen lost its bar")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(waitFor(3) { header.exists && general.exists }, "Back did not return to the root row")
    }

    /// REL-B1 (App Store 1.0): an account without beta features has no Team
    /// Space tab. A route to Team Space (`-AtumDebugTeamSpace` selects it as
    /// a link would) stays on Chats; no "Coming soon" page or workspace shows.
    @MainActor
    func testWithoutBetaFeaturesTeamSpaceTabIsAbsent() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AtumDebugTeamSpace", "-AtumScriptedBetaFeatures", "NO"] + probeArguments + Self.vietnamese
        app.launch()
        let chats = app.buttons.matching(identifier: "phone.tab.chats").firstMatch
        XCTAssertTrue(chats.waitForExistence(timeout: 15), boundedHierarchy(app))
        XCTAssertTrue(waitFor(5) { chats.isSelected }, "a Team Space route left Chats")
        XCTAssertTrue(app.buttons.matching(identifier: "phone.tab.store").firstMatch.exists)
        XCTAssertFalse(app.buttons.matching(identifier: "phone.tab.team_space").firstMatch.exists,
                       "a Team Space tab without beta features")
        XCTAssertFalse(app.tabBars.buttons["Không gian nhóm · Sắp có"].exists)
        XCTAssertFalse(element(app, "teamSpace.comingSoon").exists)
        XCTAssertFalse(element(app, "teamSpace.screen").exists)
        XCTAssertFalse(element(app, "company.channels").exists)
        XCTAssertFalse(app.staticTexts["Chỗ này chưa sẵn sàng."].exists)
    }

    /// REL-B1: with beta features the Team Space tab is unchanged.
    @MainActor
    func testWithBetaFeaturesTeamSpaceTabIsPresent() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AtumDebugTeamSpace"] + probeArguments + Self.vietnamese
        app.launch()
        let tab = app.buttons.matching(identifier: "phone.tab.team_space").firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 15), boundedHierarchy(app))
        XCTAssertTrue(waitFor(5) { tab.isSelected })
        XCTAssertEqual(tab.label, "Không gian nhóm")
        XCTAssertFalse(element(app, "teamSpace.comingSoon").exists)
    }

    @MainActor
    func testWorkplaceRootIsTheChannelListAndAChannelPushesAndPopsBack() {
        let app = launchWorkplace()
        XCTAssertTrue(element(app, "company.section").waitForExistence(timeout: 3))
        let general = app.buttons.matching(identifier: "company.channel.general").firstMatch
        XCTAssertTrue(general.waitForExistence(timeout: 3), boundedHierarchy(app))
        XCTAssertTrue(companyTitle(app, "Anka").exists, "the company logo carries the switcher")
        XCTAssertFalse(element(app, "company.channels.sheet").exists)

        general.tap()
        XCTAssertTrue(element(app, "teamSpace.scripted.destination").waitForExistence(timeout: 3),
                      "a channel pushes instead of dismissing a sheet")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(waitFor(3) { self.element(app, "company.channel.general").exists },
                      "Back returns to the list")
    }

    @MainActor
    func testChannelMarksRenderFromCountsAndMutedStaysQuiet() {
        let app = launchWorkplace()
        let general = app.buttons.matching(identifier: "company.channel.general").firstMatch
        let random = app.buttons.matching(identifier: "company.channel.random").firstMatch
        let ops = app.buttons.matching(identifier: "company.channel.ops").firstMatch
        let design = app.buttons.matching(identifier: "company.channel.design").firstMatch
        XCTAssertTrue(general.waitForExistence(timeout: 3))
        XCTAssertTrue(general.label.contains("Nhắc đến bạn"), "mention: \(general.label)")
        // Since TS-13 the invitation card and Favorites sit above Channels, so
        // on a 6.1" phone (hosted CI's iPhone 16e) the later rows start below
        // the fold, where the List has not made them yet.
        XCTAssertTrue(reveal(random, in: app), boundedHierarchy(app))
        XCTAssertTrue(random.label.contains("3"), "unread count: \(random.label)")
        XCTAssertFalse(random.label.contains("Nhắc đến bạn"))
        XCTAssertTrue(reveal(ops, in: app), boundedHierarchy(app))
        XCTAssertTrue(ops.label.contains("Đã tắt thông báo"), "muted: \(ops.label)")
        XCTAssertTrue(reveal(design, in: app), boundedHierarchy(app))
        XCTAssertFalse(design.label.contains("Nhắc đến bạn"))
        XCTAssertFalse(design.label.contains("Đã tắt thông báo"))

        // The Workplace tab carries the company mention as its value.
        let tab = app.buttons.matching(identifier: "phone.tab.team_space").firstMatch
        XCTAssertTrue(tab.exists)
        let tabValue = tab.value as? String ?? ""
        XCTAssertTrue(tabValue.contains("Nhắc đến bạn"), "tab value: \(tabValue)")
        XCTAssertTrue(tabValue.contains("7"), "the tab folds all unmuted notifications: \(tabValue)")
    }

    @MainActor
    func testNotNowClearsTheInvitationCard() {
        let app = launchWorkplace()
        let card = element(app, "company.invitation.labs")
        XCTAssertTrue(card.waitForExistence(timeout: 3))
        let later = app.descendants(matching: .any)["Để sau"].firstMatch
        XCTAssertTrue(later.waitForExistence(timeout: 3))
        later.tap()
        XCTAssertTrue(waitFor(3) { !card.exists }, "Not now removes the invitation")
        XCTAssertTrue(app.buttons.matching(identifier: "company.channel.general").firstMatch.exists)
    }

    @MainActor
    func testSwipeMutesAndUnmutesThroughTheRoomMutePath() {
        let app = launchWorkplace()
        let random = app.buttons.matching(identifier: "company.channel.random").firstMatch
        XCTAssertTrue(random.waitForExistence(timeout: 3))
        random.swipeLeft()
        let mute = app.buttons.matching(identifier: "company.channel.mute.random").firstMatch
        XCTAssertTrue(mute.waitForExistence(timeout: 2), boundedHierarchy(app))
        mute.tap()
        XCTAssertTrue(waitFor(3) { random.label.contains("Đã tắt thông báo") })

        random.swipeLeft()
        app.buttons.matching(identifier: "company.channel.mute.random").firstMatch.tap()
        XCTAssertTrue(waitFor(3) { !random.label.contains("Đã tắt thông báo") })
        XCTAssertEqual(probeLines("team-actions.txt").map(\.text), [
            "mute !random:atum.test true",
            "mute !random:atum.test false",
        ])
    }

    @MainActor
    func testSwitcherChangesTheChannelList() {
        let app = launchWorkplace()
        // P6: the company title's menu lists the companies.
        XCTAssertTrue(openCompanyTitleMenu(app, "Anka"), boundedHierarchy(app))
        let studio = app.buttons.matching(identifier: "company.title.switch.studio").firstMatch
        (studio.exists ? studio : app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Studio'")).firstMatch)
            .tap()
        XCTAssertTrue(waitFor(3) { self.element(app, "company.channel.studio-general").exists })
        XCTAssertFalse(element(app, "company.channel.random").exists)
    }

    @MainActor
    func testTheHeaderOpensTheSwitcherSheetWithTheCurrentCompanyCheckedAndCreateOffered() {
        let app = launchWorkplace()
        // The company logo's Companies menu item opens the switcher sheet.
        XCTAssertTrue(openCompanyTitleMenu(app, "Anka"), boundedHierarchy(app))
        companiesMenuItem(app).tap()
        let sheet = element(app, "company.switcher.sheet")
        XCTAssertTrue(sheet.waitForExistence(timeout: 3), boundedHierarchy(app))
        XCTAssertTrue(element(app, "company.switch.current.anka").exists, "a check on the current company")
        XCTAssertFalse(element(app, "company.switch.current.studio").exists)
        XCTAssertTrue(app.buttons.matching(identifier: "company.switch.studio").firstMatch.exists)
        XCTAssertTrue(element(app, "company.switcher.invitations").exists, "invitations sit in the sheet too")
        XCTAssertTrue(element(app, "company.create.open").exists, "Create company is one tap from the header")
        app.buttons.matching(identifier: "company.switcher.close").firstMatch.tap()
        XCTAssertTrue(waitFor(3) { !sheet.exists }, boundedHierarchy(app))
        XCTAssertTrue(companyTitle(app, "Anka").exists, "the company logo remains in the workspace")
    }

    @MainActor
    func testCreateCompanyFromTheSwitcherSendsTheNameAndShowsTheNewCompany() {
        let app = launchWorkplace()
        XCTAssertTrue(openCompanyTitleMenu(app, "Anka"), boundedHierarchy(app))
        companiesMenuItem(app).tap()
        XCTAssertTrue(element(app, "company.create.open").waitForExistence(timeout: 3))
        element(app, "company.create.open").tap()
        let field = app.textFields.matching(identifier: "company.create.name").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3), boundedHierarchy(app))
        let submit = app.buttons.matching(identifier: "company.create.submit").firstMatch
        XCTAssertFalse(submit.isEnabled, "Create stays off until there is a name")
        field.typeText("Studio")
        XCTAssertTrue(waitFor(2) { submit.isEnabled })
        submit.tap()
        XCTAssertTrue(waitFor(5) { self.element(app, "company.channel.studio-general").exists },
                      "the new company's list is the Workplace root")
        XCTAssertTrue(element(app, "company.create").waitForNonExistence(timeout: 5),
                      "the form closes with the sheet")
        XCTAssertEqual(probeLines("team-actions.txt").map(\.text), ["create Studio"])
    }

    @MainActor
    func testAClosedCreateIsSaidUnderTheNameAndTheNameStays() {
        let app = launchWorkplace()
        XCTAssertTrue(openCompanyTitleMenu(app, "Anka"), boundedHierarchy(app))
        companiesMenuItem(app).tap()
        XCTAssertTrue(element(app, "company.create.open").waitForExistence(timeout: 3))
        element(app, "company.create.open").tap()
        let field = app.textFields.matching(identifier: "company.create.name").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.typeText("closed")
        app.buttons.matching(identifier: "company.create.submit").firstMatch.tap()
        let error = element(app, "company.create.error")
        XCTAssertTrue(error.waitForExistence(timeout: 5), boundedHierarchy(app))
        XCTAssertEqual(error.label, "Hiện chưa mở tạo công ty.")
        XCTAssertEqual(field.value as? String, "closed", "the name is kept so the person can change it")
    }

    @MainActor
    func testMentionPickerInsertsANameAndTheSendCarriesTheUserID() {
        let app = XCUIApplication()
        app.launchArguments = AtumLaunchArguments.arguments(scenario: .chatPeople)
            + probeArguments + Self.vietnamese
        app.launch()
        let field = element(app, AccessibilityID.composerField)
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        field.tap()
        field.typeText("chào @minh")

        let picker = element(app, "composer.mentions")
        XCTAssertTrue(picker.waitForExistence(timeout: 3), boundedHierarchy(app))
        let minhAnh = element(app, "composer.mention.@minh-anh:atum.test")
        XCTAssertTrue(minhAnh.exists)
        minhAnh.tap()
        XCTAssertTrue(waitFor(3) { !picker.exists }, "the picker closes after a pick")
        XCTAssertTrue((field.value as? String ?? "").hasPrefix("chào @"), "the pick is in the text")
        XCTAssertTrue((field.value as? String ?? "").hasSuffix(" "))

        element(app, AccessibilityID.composerSend).tap()
        XCTAssertTrue(waitFor(3) { !self.probeLines("chat-actions.txt").isEmpty })
        XCTAssertEqual(probeLines("chat-actions.txt").map(\.text),
                       ["send mentions=@minh-anh:atum.test html=true"])
    }

    @MainActor
    func testNoPickerForTextWithoutAnAt() {
        let app = XCUIApplication()
        app.launchArguments = AtumLaunchArguments.arguments(scenario: .chatPeople)
            + probeArguments + Self.vietnamese
        app.launch()
        let field = element(app, AccessibilityID.composerField)
        XCTAssertTrue(field.waitForExistence(timeout: 15))
        field.tap()
        field.typeText("không nhắc ai")
        XCTAssertFalse(element(app, "composer.mentions").exists)
    }
}
