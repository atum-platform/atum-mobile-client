import AtumChat
import XCTest

/// ML3 S1/S2 on the scripted Home (`-AtumScriptedMessageSearch`): the M1
/// results and the device-only scope in SRCH1's full-screen search (Messages
/// tab), light and dark, with screenshots kept for comparison against the
/// approved M1 frames. The S16 list filters left with the funnel (SRCH1).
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

            // SRCH1 (owner, 1 Dec 2026): no Filter button; the capsule opens
            // the full-screen search.
            XCTAssertFalse(element(app, "home.filter").exists, "Chats keeps no Filter button")
            let open = element(app, "home.search.open")
            XCTAssertTrue(open.waitForExistence(timeout: 15), boundedHierarchy(app))
            open.tap()

            // S1: plain results grouped by chat, company-only label, coverage.
            let search = element(app, "home.search")
            var focused = false
            for _ in 0..<4 where !focused {
                search.tap()
                focused = waitFor(8) { (search.value(forKey: "hasKeyboardFocus") as? Bool) == true }
            }
            XCTAssertTrue(focused, "the Home search did not take focus")
            XCTAssertFalse(element(app, "home.search.scope").exists, "the scope lives on the Messages tab")
            keepScreenshot("m1-open-\(suffix)", of: app)
            search.typeText("launch\n")
            let messagesTab = element(app, "home.search.tab.messages")
            messagesTab.tap()
            XCTAssertTrue(waitFor(5) { messagesTab.isSelected }, boundedHierarchy(app))
            let list = element(app, "home.list")
            let personal = element(app, "home.messages.$luna-budget")
            XCTAssertTrue(personal.waitForExistence(timeout: 15), boundedHierarchy(app))
            // Messages shares the tab with Files, so it opens collapsed.
            let seeAll = element(app, "home.section.messages.seeAll")
            if seeAll.exists { seeAll.tap() }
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
            let scope = element(app, "home.search.scope")
            XCTAssertTrue(revealByScrolling(scope, in: list, up: false), boundedHierarchy(app))
            scope.buttons["Private · This device"].tap()
            XCTAssertTrue(waitFor(5) {
                search.placeholderValue == "Search private messages on this device"
                    && (search.value as? String) != "launch"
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

    @MainActor
    private func remoteSearches() -> Int {
        probeLines("home-actions.txt").map(\.text).filter {
            $0.hasPrefix("personalSearch ") || $0.hasPrefix("companySearch ") || $0.hasPrefix("peopleSearch ")
        }.count
    }
}
