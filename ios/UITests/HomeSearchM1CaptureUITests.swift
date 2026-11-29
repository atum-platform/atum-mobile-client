import AtumChat
import XCTest

/// ML3 S1/S2/S16 on the scripted Home (`-AtumScriptedMessageSearch`): the M1
/// results, the device-only scope and the list filters, light and dark, with
/// screenshots kept for comparison against the approved M1 frames.
final class HomeSearchM1CaptureUITests: TranscriptUITestCase {
    @MainActor
    func testResultsPrivateScopeAndFiltersLightAndDark() {
        addTeardownBlock { XCUIDevice.shared.appearance = .light }
        for appearance in [XCUIDevice.Appearance.light, .dark] {
            XCUIDevice.shared.appearance = appearance
            let suffix = appearance == .dark ? "dark" : "light"
            let app = XCUIApplication()
            app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
                + ["-AtumScriptedMessageSearch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                   "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
                + probeArguments
            app.launch()

            // S16 in desktop #190's funnel: Unread keeps only unread rows, and
            // the funnel says so.
            let funnel = element(app, "home.filter")
            XCTAssertTrue(funnel.waitForExistence(timeout: 15), boundedHierarchy(app))
            XCTAssertEqual(funnel.label, "Filter")
            XCTAssertTrue((funnel.value as? String ?? "").isEmpty, "a quiet funnel has no value")
            funnel.tap()
            let unread = menuItem(app, "Unread")
            XCTAssertTrue(unread.waitForExistence(timeout: 5), boundedHierarchy(app))
            keepScreenshot("s16-filters-\(suffix)", of: app)
            unread.tap()
            XCTAssertTrue(waitFor(5) { (funnel.value as? String) == "Unread" }, "Unread did not select")
            keepScreenshot("s16-unread-\(suffix)", of: app)
            funnel.tap()
            menuItem(app, "All").tap()
            XCTAssertTrue(waitFor(5) { (funnel.value as? String ?? "").isEmpty }, "All did not restore")

            // S1: plain results grouped by chat, company-only label, coverage.
            let search = element(app, "home.search")
            var focused = false
            for _ in 0..<4 where !focused {
                search.tap()
                focused = waitFor(8) { (search.value(forKey: "hasKeyboardFocus") as? Bool) == true }
            }
            XCTAssertTrue(focused, "the Home search did not take focus")
            XCTAssertTrue(funnel.waitForExistence(timeout: 5), "the funnel stays beside the field while searching")
            XCTAssertFalse(element(app, "home.search.scope").exists, "no raw scope row on the roster")
            keepScreenshot("m1-open-\(suffix)", of: app)
            search.typeText("launch\n")
            let list = element(app, "home.list")
            let personal = element(app, "home.messages.$luna-budget")
            XCTAssertTrue(personal.waitForExistence(timeout: 15), boundedHierarchy(app))
            let company = element(app, "home.messages.$launch-review")
            XCTAssertTrue(revealByScrolling(company, in: list), boundedHierarchy(app))
            let companyCard = element(app, "home.messages.room.!general:atum.test")
            XCTAssertTrue(companyCard.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "Atum Studio"))
                .firstMatch.exists, "company label missing")
            XCTAssertFalse(element(app, "home.messages.$lan-photos").exists, "a private hit in plain results")
            keepScreenshot("m1-results-\(suffix)", of: app)

            // The settled coverage lives at the bottom of the lazy results list.
            let coverage = element(app, "home.search.coverage")
            XCTAssertTrue(revealByScrolling(coverage, in: list), boundedHierarchy(app))
            XCTAssertTrue(coverage.label.hasPrefix("Searched "), coverage.label)

            // S2: choosing the private scope clears the field; the private
            // term reaches only the device index, never a remote source.
            let remoteBefore = remoteSearches()
            let privateProbeStart = probeLines("home-actions.txt").count
            funnel.tap()
            menuItem(app, "Private · This device").tap()
            XCTAssertTrue(waitFor(5) {
                (funnel.value as? String) == "Private · This device" && (search.value as? String) != "launch"
            })
            search.tap()
            search.typeText("launch\n")
            let privateHit = element(app, "home.messages.$lan-photos")
            XCTAssertTrue(privateHit.waitForExistence(timeout: 15), boundedHierarchy(app))
            XCTAssertFalse(personal.exists, "a plain hit in private results")
            keepScreenshot("m1-private-\(suffix)", of: app)
            XCTAssertTrue(revealByScrolling(coverage, in: list), boundedHierarchy(app))
            XCTAssertTrue(coverage.label.contains("private chats on this device"), coverage.label)
            XCTAssertEqual(remoteSearches(), remoteBefore, "the private term reached a remote source")
            let privateProbes = probeLines("home-actions.txt").dropFirst(privateProbeStart)
            XCTAssertTrue(privateProbes.contains { $0.text == "deviceSearch launch" })
            XCTAssertTrue(privateProbes.contains { $0.text == "backfill start" })
            // Opening routes the exact event.
            XCTAssertTrue(revealByScrolling(privateHit, in: list, up: false), boundedHierarchy(app))
            privateHit.tap()
            XCTAssertTrue(waitFor(5) {
                self.probeLines("home-actions.txt").dropFirst(privateProbeStart)
                    .contains { $0.text == "openHit $lan-photos deviceOnly" }
            })
            app.terminate()
            XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
        }
    }

    /// Desktop #190: "Search in" is the funnel menu's second group, offered
    /// before any search is open, and choosing the private scope opens the
    /// search in it (field cleared and focused, Cancel shown) with the funnel
    /// active. Plain chats goes back; Cancel leaves the funnel quiet.
    @MainActor
    func testSearchInLivesInTheRosterFilterMenu() {
        let app = XCUIApplication()
        app.launchArguments = ScriptedScenarios.arguments(name: ScriptedScenario.homeRoster.rawValue)
            + ["-AtumScriptedMessageSearch", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"]
            + probeArguments
        app.launch()
        let funnel = element(app, "home.filter")
        let search = element(app, "home.search")
        XCTAssertTrue(funnel.waitForExistence(timeout: 15), boundedHierarchy(app))
        XCTAssertTrue(funnel.isEnabled)
        XCTAssertLessThan(search.frame.maxX, funnel.frame.minX + 1, "the funnel follows the field")
        XCTAssertLessThan(funnel.frame.maxX, element(app, "home.create").frame.minX + 1, "and precedes the plus")
        XCTAssertFalse(element(app, "home.filters").exists, "no raw filter row on the roster")

        let plain = menuItem(app, "Plain chats")
        let privateScope = menuItem(app, "Private · This device")
        XCTAssertFalse(plain.exists)
        XCTAssertFalse(privateScope.exists)
        funnel.tap()
        // The native menu doesn't consistently expose Section titles as
        // static text. Verify the choices in the menu, including their order
        // after the category filter. The AppTests cover the title's copy.
        XCTAssertTrue(privateScope.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        XCTAssertTrue(plain.isHittable)
        let unread = menuItem(app, "Unread")
        XCTAssertTrue(unread.isHittable)
        XCTAssertLessThan(unread.frame.midY, plain.frame.midY)
        XCTAssertLessThan(plain.frame.midY, privateScope.frame.midY)
        keepScreenshot("w4-aj2-funnel-menu", of: app)
        privateScope.tap()
        let cancel = element(app, "home.search.cancel")
        XCTAssertTrue(cancel.waitForExistence(timeout: 5), "choosing the private scope opens the search")
        XCTAssertTrue(waitFor(5) { (funnel.value as? String) == "Private · This device" }, funnel.debugDescription)
        XCTAssertEqual(search.placeholderValue, "Search private messages on this device")
        let focused = NSPredicate(format: "hasKeyboardFocus == true")
        XCTAssertTrue(waitFor(5) { focused.evaluate(with: search) }, "the private scope did not focus the field")
        keepScreenshot("w4-aj2-funnel-private", of: app)

        // Review r1: a submitted private search (field unfocused), then Plain
        // chats keeps the search open: field cleared, focused, Cancel shown.
        search.typeText("photos\n")
        XCTAssertTrue(waitFor(5) { !focused.evaluate(with: search) }, "Return did not submit the search")
        XCTAssertTrue(cancel.exists, "a submitted private search is still a search")
        funnel.tap()
        XCTAssertTrue(plain.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        XCTAssertFalse(unread.exists, "category filters do not apply to search")
        plain.tap()
        XCTAssertTrue(waitFor(5) { (funnel.value as? String ?? "").isEmpty }, funnel.debugDescription)
        XCTAssertTrue(waitFor(5) { focused.evaluate(with: search) }, "Plain chats did not focus the field")
        XCTAssertTrue(cancel.exists, "Plain chats ended the search session")
        XCTAssertNotEqual(search.value as? String, "photos", "the private query stayed in the plain scope")

        // And back to the private scope: open, focused, the private prompt.
        funnel.tap()
        XCTAssertTrue(privateScope.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        privateScope.tap()
        XCTAssertTrue(waitFor(5) { (funnel.value as? String) == "Private · This device" }, funnel.debugDescription)
        XCTAssertTrue(waitFor(5) { focused.evaluate(with: search) }, "the private scope did not focus the field")
        XCTAssertEqual(search.placeholderValue, "Search private messages on this device")
        XCTAssertTrue(cancel.exists)

        funnel.tap()
        XCTAssertTrue(plain.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        plain.tap()
        XCTAssertTrue(waitFor(5) { (funnel.value as? String ?? "").isEmpty }, funnel.debugDescription)
        cancel.tap()
        XCTAssertTrue(element(app, "home.create").waitForExistence(timeout: 5))
        XCTAssertTrue((funnel.value as? String ?? "").isEmpty)
    }

    /// A menu row, by its exported words (menu rows carry no identifiers).
    @MainActor
    private func menuItem(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    @MainActor
    private func remoteSearches() -> Int {
        probeLines("home-actions.txt").map(\.text).filter {
            $0.hasPrefix("personalSearch ") || $0.hasPrefix("companySearch ") || $0.hasPrefix("peopleSearch ")
        }.count
    }
}
